// Cutting an object with a plane, like the Cut tool of the desktop app: GLGizmoCut3D::perform_cut() and what it calls.
#include "project.hpp"

#include <libslic3r/ClipperUtils.hpp>
#include <libslic3r/CutUtils.hpp>
#include <libslic3r/TriangleMeshSlicer.hpp>

#include <algorithm>
#include <cmath>
#include <numeric>

using namespace Slic3r;
using core::Error;
using core::guard;
using core::require;
using nlohmann::json;

// How far an object must reach on both sides, in millimetres. Less is a plane that only touches it.
static constexpr double LEAST_HALF = 0.01;

namespace {
struct Plane
{
    Vec3d    point;
    Vec3d    normal;
    Matrix3d rotation; // turns the plate's z axis to the normal, by the shortest way
};
} // namespace

static bool is_finite(const double (&values)[3])
{
    return std::all_of(values, values + 3, [](double value) { return std::isfinite(value); });
}

static Matrix3d shortest_rotation(const Vec3d &normal)
{
    if (normal.z() < -1. + 1e-9) // the way is not unique
        return Eigen::AngleAxisd(M_PI, Vec3d::UnitX()).toRotationMatrix();
    return Eigen::Quaterniond::FromTwoVectors(Vec3d::UnitZ(), normal).toRotationMatrix();
}

// A groove also needs a direction on the plane.
static Plane plane_of(const sc_cut &cut)
{
    const Vec3d normal(cut.normal[0], cut.normal[1], cut.normal[2]);
    if (!is_finite(cut.point) || !is_finite(cut.normal) || normal.norm() < 1e-9)
        throw Error(SC_INVALID_ARGUMENT, "The plane needs a point and a direction.");
    const double direction = cut.groove != nullptr && std::isfinite(cut.groove->direction) ? cut.groove->direction : 0.;
    return {{cut.point[0], cut.point[1], cut.point[2]},
            normal.normalized(),
            shortest_rotation(normal.normalized()) * Eigen::AngleAxisd(Geometry::deg2rad(direction), Vec3d::UnitZ())};
}

static bool hits(const ModelObject &object, const Plane &plane)
{
    double lowest = 0., highest = 0.;
    for (const ModelVolume *volume : object.volumes) {
        if (!volume->is_model_part())
            continue;
        const Transform3d matrix = object.instances.front()->get_matrix() * volume->get_matrix();
        const Vec3d       along  = matrix.linear().transpose() * plane.normal;
        const double      offset = plane.normal.dot(matrix.translation() - plane.point);
        for (const stl_vertex &vertex : volume->mesh().its.vertices) {
            const double distance = along.dot(vertex.cast<double>()) + offset;
            lowest                = std::min(lowest, distance);
            highest               = std::max(highest, distance);
        }
    }
    return lowest < -LEAST_HALF && highest > LEAST_HALF;
}

// --- Connectors ------------------------------------------------------------------------------------------------------

static int corners_of(const sc_connector &connector, int circle)
{
    if (connector.type == SC_CONNECTOR_SNAP)
        return circle;
    switch (connector.shape) {
    case SC_CONNECTOR_TRIANGLE: return 3;
    case SC_CONNECTOR_SQUARE: return 4;
    case SC_CONNECTOR_HEXAGON: return 6;
    case SC_CONNECTOR_CIRCLE: return circle;
    }
    throw Error(SC_INVALID_ARGUMENT, "A connector has an unknown shape.");
}

static void check_values(const sc_groove &groove)
{
    for (const double value : {groove.depth, groove.width, groove.flap_angle, groove.taper_angle, groove.direction, groove.depth_tolerance,
                               groove.width_tolerance, groove.gap})
        if (!std::isfinite(value))
            throw Error(SC_INVALID_ARGUMENT, "The sizes of a groove must be numbers.");
    if (groove.depth < 0.1 || groove.width < 0.1 || groove.gap < 0. || groove.count < 1 || groove.count > 100)
        throw Error(SC_INVALID_ARGUMENT, "A groove must be at least 0.1 mm deep and wide, and there can be 1 to 100.");
    if (groove.flap_angle < 30. || groove.flap_angle > 120. || groove.taper_angle < 0. || groove.taper_angle > 15.)
        throw Error(SC_INVALID_ARGUMENT, "The sides of a groove must stand at 30 to 120 degrees, and it can taper by up to 15.");
    const double narrowest = groove.width + std::min(0., 2. * groove.depth / std::tan(Geometry::deg2rad(groove.flap_angle)));
    if (groove.depth_tolerance < 0. || groove.width_tolerance < 0. || groove.depth_tolerance >= groove.depth || groove.width_tolerance >= narrowest)
        throw Error(SC_INVALID_ARGUMENT, "The tolerances of a groove must be smaller than its depth and its width where it is narrowest.");
}

static void check_values(const sc_cut &cut)
{
    if (cut.connector_count > 0 && cut.connectors == nullptr)
        throw Error(SC_INVALID_ARGUMENT, "The list of connectors is missing.");
    for (const sc_cut_half half : {cut.upper, cut.lower})
        if (half != SC_CUT_DISCARD && half != SC_CUT_KEEP && half != SC_CUT_ON_CUT && half != SC_CUT_FLIP)
            throw Error(SC_INVALID_ARGUMENT, "It is not known what should become of a half.");
    if (cut.groove != nullptr)
        check_values(*cut.groove);
    for (size_t i = 0; i < cut.connector_count; ++i) {
        const sc_connector &connector = cut.connectors[i];
        const auto          is_size   = [](double value, double least) { return std::isfinite(value) && value >= least; };
        if (!is_finite(connector.position) || !std::isfinite(connector.angle) || !is_size(connector.diameter, 0.01) ||
            !is_size(connector.depth, 0.01) || !is_size(connector.diameter_tolerance, 0.) || !is_size(connector.depth_tolerance, 0.))
            throw Error(SC_INVALID_ARGUMENT, "The sizes of a connector must be numbers above 0, and its tolerances not below 0.");
        if (connector.type != SC_CONNECTOR_PLUG && connector.type != SC_CONNECTOR_DOWEL && connector.type != SC_CONNECTOR_SNAP)
            throw Error(SC_INVALID_ARGUMENT, "A connector has an unknown type.");
        if (connector.type == SC_CONNECTOR_SNAP && connector.depth < connector.diameter)
            throw Error(SC_INVALID_ARGUMENT, "A snap connector must be at least as deep as it is wide.");
        corners_of(connector, 1);
    }
}

// The engine's own model of a connector, of radius 1 and height 1. From GLGizmoCut3D::get_connector_mesh().
static indexed_triangle_set unit_shape(const sc_connector &connector)
{
    const double step = 2. * PI / corners_of(connector, 360);
    if (connector.type == SC_CONNECTOR_SNAP) {
        const CutConnectorParas sizes; // the desktop app's defaults
        return its_make_snap(1., 1., sizes.snap_space_proportion, sizes.snap_bulge_proportion);
    }
    if (connector.type == SC_CONNECTOR_PLUG && connector.tapered)
        return its_make_frustum(1., 1., step);
    return its_make_cylinder(1., 1., step);
}

// On the plane, as far as the centre of a unit shape stands from it.
static Vec3d place_of(const sc_connector &connector, const Plane &plane)
{
    const Vec3d position(connector.position[0], connector.position[1], connector.position[2]);
    return position - plane.normal * plane.normal.dot(position - plane.point);
}

// A plug and a snap reach into the upper half, a dowel into both.
static double height_of(const sc_connector &connector)
{
    return connector.type == SC_CONNECTOR_DOWEL ? 2. * connector.depth : connector.depth;
}

static Transform3d matrix_of(const sc_connector &connector, const Plane &plane, const Vec3d &origin)
{
    const double lift = connector.type == SC_CONNECTOR_DOWEL ? 0. : 0.5 * connector.depth;
    return Geometry::translation_transform(place_of(connector, plane) + lift * plane.normal - origin) *
           Transform3d(plane.rotation * Eigen::AngleAxisd(Geometry::deg2rad(connector.angle), Vec3d::UnitZ())) *
           Geometry::scale_transform(Vec3d(0.5 * connector.diameter, 0.5 * connector.diameter, height_of(connector)));
}

static std::vector<Vec3d> outline_of(const sc_connector &connector, const Plane &plane)
{
    const int          corners = corners_of(connector, 60);
    const Transform3d  matrix  = Geometry::translation_transform(place_of(connector, plane)) *
                               Transform3d(plane.rotation * Eigen::AngleAxisd(Geometry::deg2rad(connector.angle), Vec3d::UnitZ()));
    std::vector<Vec3d> outline;
    for (int i = 0; i < corners; ++i) {
        const double angle = 2. * PI * i / corners;
        outline.push_back(matrix * Vec3d(-0.5 * connector.diameter * std::sin(angle), 0.5 * connector.diameter * std::cos(angle), 0.));
    }
    return outline;
}

// What the plane cuts through, in its own coordinates. Without the holes that negative parts make.
static ExPolygons section_of(const ModelObject &object, const Plane &plane)
{
    const Transform3d to_plane = Transform3d(plane.rotation.transpose()) * Geometry::translation_transform(-plane.point);
    ExPolygons        section, holes;
    for (const ModelVolume *volume : object.volumes)
        if (volume->is_model_part() || volume->is_negative_volume()) {
            MeshSlicingParams params;
            params.trafo = to_plane * object.instances.front()->get_matrix() * volume->get_matrix();
            append(volume->is_model_part() ? section : holes, union_ex(slice_mesh(volume->mesh().its, 0.f, params)));
        }
    return diff_ex(union_ex(section), holes);
}

// For each connector why it cannot be there, or an empty text. By the rules of GLGizmoCut3D::is_conflict_for_connector().
static std::vector<std::string> problems_of(const ModelObject &object, const ExPolygons &section, const sc_cut &cut, const Plane &plane)
{
    std::vector<std::string> problems(cut.connector_count);
    const Transform3d   to_plane = Transform3d(plane.rotation.transpose()) * Geometry::translation_transform(-plane.point);
    const BoundingBoxf3 box      = object.instance_bounding_box(0);
    const auto          inside   = [&](const Vec3d &point) {
        const Point on_plane = Point::new_scale(to_2d(Vec3d(to_plane * point)));
        return std::any_of(section.begin(), section.end(), [&](const ExPolygon &island) { return island.contains(on_plane); });
    };
    for (size_t i = 0; i < cut.connector_count; ++i) {
        const sc_connector      &connector = cut.connectors[i];
        const std::vector<Vec3d> outline   = outline_of(connector, plane);
        const Vec3d              place     = place_of(connector, plane);
        const double             down      = connector.type == SC_CONNECTOR_DOWEL ? -connector.depth : 0.;
        if (!inside(place) || !std::all_of(outline.begin(), outline.end(), inside))
            problems[i] = "outside";
        else if (!std::all_of(outline.begin(), outline.end(), [&](const Vec3d &point) {
                     return box.contains(Vec3d(point + connector.depth * plane.normal)) && box.contains(Vec3d(point + down * plane.normal));
                 }))
            problems[i] = "too_deep";
        for (size_t other = 0; other < cut.connector_count && problems[i].empty(); ++other)
            if (other != i && (place_of(cut.connectors[other], plane) - place).norm() < 0.5 * (connector.diameter + cut.connectors[other].diameter))
                problems[i] = "overlap";
    }
    return problems;
}

// From GLGizmoCut3D::apply_connectors_in_model() and apply_cut_connectors(). The engine turns these parts into pins and holes.
static void add_connectors(ModelObject &object, const sc_cut &cut, const Plane &plane)
{
    for (size_t i = 0; i < cut.connector_count; ++i) {
        const sc_connector &connector = cut.connectors[i];
        ModelVolume        *volume    = object.add_volume(TriangleMesh(unit_shape(connector)), ModelVolumeType::NEGATIVE_VOLUME);
        // The engine has moved the shape to the middle of its box, which for a triangle is not the middle of its circle.
        const Vec3d centre(volume->get_offset().x(), volume->get_offset().y(), 0.);
        volume->set_transformation(matrix_of(connector, plane, object.instances.front()->get_offset()) * Geometry::translation_transform(centre));
        volume->cut_info = {connector.type == SC_CONNECTOR_SNAP  ? CutConnectorType::Snap :
                            connector.type == SC_CONNECTOR_DOWEL ? CutConnectorType::Dowel :
                                                                   CutConnectorType::Plug,
                            float(0.5 * connector.diameter_tolerance), float(connector.depth_tolerance)};
        volume->name = "Connector-" + std::to_string(i + 1);
    }
}

// --- Grooves ---------------------------------------------------------------------------------------------------------

static Cut::Groove groove_of(const sc_groove &wanted)
{
    Cut::Groove groove;
    groove.depth           = float(wanted.depth);
    groove.width           = float(wanted.width);
    groove.flaps_angle     = float(Geometry::deg2rad(wanted.flap_angle));
    groove.angle           = float(Geometry::deg2rad(wanted.taper_angle));
    groove.depth_tolerance = float(wanted.depth_tolerance);
    groove.width_tolerance = float(wanted.width_tolerance);
    return groove;
}

// Whether the edges of all grooves go through the object. From GLGizmoCut3D::has_valid_groove(). Without it, the engine crashes.
static bool groove_fits(const ModelObject &object, const sc_groove &groove, const Plane &plane)
{
    const double radius  = object.instance_bounding_box(0).radius();
    const double spacing = groove.gap + Cut::calculate_groove_width(groove_of(groove), float(radius));
    const double flare   = groove.depth / std::tan(Geometry::deg2rad(groove.flap_angle)), lean = std::tan(Geometry::deg2rad(groove.taper_angle));
    for (const bool is_top : {true, false}) {
        Plane level = plane;
        level.point += (is_top ? 0.5 : -0.5) * groove.depth * plane.normal;
        const ExPolygons section = section_of(object, level);
        const double     half    = 0.5 * groove.width + (is_top ? 0. : flare);
        for (int i = 0; i < groove.count; ++i)
            for (const double side : {-1., 1.}) {
                const double   middle = (i - 0.5 * (groove.count - 1)) * spacing, begin = -2. * radius;
                const double   end    = half > -lean * begin ? -begin : half / lean; // where both edges meet
                const Polyline edge(Point::new_scale(middle + side * (half - lean * begin), begin),
                                    Point::new_scale(middle + side * (half - lean * end), end));
                double         length = 0.;
                for (const Polyline &piece : intersection_pl(Polylines{edge}, section))
                    length += unscale<double>(piece.length());
                if (length < 0.1)
                    return false;
            }
    }
    return true;
}

// --- Cutting ---------------------------------------------------------------------------------------------------------

// The engine leaves cracks in the surface that are thinner than a thousandth of a millimetre: where a cut face ends at a corner that
// another piece has in the same place, and where the planes of a groove meet.
static void close_cracks(indexed_triangle_set &its)
{
    const std::vector<Vec3i32> neighbors = its_face_neighbors(its);
    std::vector<int>           corners; // of triangles without a neighbour
    for (size_t face = 0; face < neighbors.size(); ++face)
        for (int edge = 0; edge < 3; ++edge)
            if (neighbors[face][edge] < 0) {
                corners.push_back(its.indices[face][edge]);
                corners.push_back(its.indices[face][(edge + 1) % 3]);
            }
    sort_remove_duplicates(corners);
    if (corners.size() > 10000) // is not a model with cracks, but one that is in pieces
        return;
    std::sort(corners.begin(), corners.end(), [&](int a, int b) { return its.vertices[a].x() < its.vertices[b].x(); });
    std::vector<int> same(its.vertices.size());
    std::iota(same.begin(), same.end(), 0);
    for (size_t i = 0; i < corners.size(); ++i)
        for (size_t j = i + 1; j < corners.size() && its.vertices[corners[j]].x() - its.vertices[corners[i]].x() < 1e-3f; ++j)
            if ((its.vertices[corners[j]] - its.vertices[corners[i]]).norm() < 1e-3f)
                same[corners[j]] = same[corners[i]];
    for (stl_triangle_vertex_indices &face : its.indices)
        for (int &corner : face)
            corner = same[corner];
    its_remove_degenerate_faces(its);
    its_compactify_vertices(its);
}

// Returns whether the surface of an object has holes.
static bool stays_open(ModelObject &object)
{
    bool is_open = false;
    for (ModelVolume *volume : object.volumes) {
        if (!volume->is_model_part() || its_num_open_edges(volume->mesh().its) == 0)
            continue;
        indexed_triangle_set its = volume->mesh().its;
        close_cracks(its);
        is_open |= its_num_open_edges(its) > 0;
        volume->set_mesh(std::move(its));
    }
    return is_open;
}

// How the engine turns a half, in CutUtils.cpp. There it turns around the origin of the object, and here around the half.
static void turn_half(ModelObject &half, bool is_upper, sc_cut_half how, const Plane &plane)
{
    const Matrix3d over = Eigen::AngleAxisd(M_PI, Vec3d::UnitX()).toRotationMatrix(), to_cut = shortest_rotation(plane.normal).transpose();
    if (how == SC_CUT_ON_CUT)
        core::turn_object(half, is_upper ? to_cut : Matrix3d(over * to_cut));
    else if (how == SC_CUT_FLIP)
        core::turn_object(half, over);
    else
        core::put_on_plate(half);
}

static const ModelVolume &first_part(const ModelObject &object)
{
    return **std::find_if(object.volumes.begin(), object.volumes.end(), [](const ModelVolume *volume) { return volume->is_model_part(); });
}

// Replaces the object with what the plane makes of it. Null when the plane does not cut it, and then nothing has changed.
static json cut_to_objects(Model &model, ModelObject &object, const sc_cut &cut, const Plane &plane)
{
    Model        copy;
    ModelObject &source = *copy.add_object(object);
    add_connectors(source, cut, plane);
    const size_t dowels = std::count_if(cut.connectors, cut.connectors + cut.connector_count,
                                        [](const sc_connector &connector) { return connector.type == SC_CONNECTOR_DOWEL; });
    const Transform3d matrix = Geometry::translation_transform(plane.point - source.instances.front()->get_offset()) *
                               Transform3d(plane.rotation);
    Cut                    engine(&source, 0, matrix, ModelObjectCutAttribute::KeepUpper | ModelObjectCutAttribute::KeepLower |
                                                         only_if(dowels > 0, ModelObjectCutAttribute::CreateDowels));
    const ModelObjectPtrs &pieces = // the upper half, the lower one, the dowels
        cut.groove == nullptr ? engine.perform_with_plane() :
                                engine.perform_with_groove(groove_of(*cut.groove), Transform3d(plane.rotation), cut.groove->count, float(cut.groove->gap),
                                                           float(object.instance_bounding_box(0).radius()));
    if (pieces.size() != 2 + dowels || pieces[0]->parts_count() == 0 || pieces[1]->parts_count() == 0)
        return nullptr;
    if (cut.groove != nullptr && object.parts_count() == 1) // the engine makes a new part for each half, without settings
        for (const ModelObject *piece : pieces)
            for (ModelVolume *volume : piece->volumes)
                if (volume->is_model_part())
                    volume->config.assign_config(first_part(object).config);

    json       result = {{"upper", nullptr}, {"lower", nullptr}, {"dowels", json::array()}, {"open", json::array()}};
    const auto add    = [&](const ModelObject &piece) -> ModelObject & {
        ModelObject &added = *model.add_object(piece);
        added.invalidate_cut(); // only the desktop app could use it, to find the other half
        added.sort_volumes(true);
        return added;
    };
    for (const bool is_upper : {true, false})
        if (const sc_cut_half how = is_upper ? cut.upper : cut.lower; how != SC_CUT_DISCARD) {
            ModelObject &half = add(*pieces[is_upper ? 0 : 1]);
            turn_half(half, is_upper, how, plane);
            result[is_upper ? "upper" : "lower"] = half.id().id;
            if (stays_open(half))
                result["open"].push_back(half.id().id);
        }
    for (size_t i = 2; i < pieces.size(); ++i) {
        ModelObject &dowel = add(*pieces[i]);
        core::put_on_plate(dowel);
        result["dowels"].push_back(dowel.id().id);
    }
    model.delete_object(&object);
    return result;
}

// Cuts in the object's own coordinates, so that it keeps its rotation and scale, and a mesh that is on the screen stays right.
static json cut_to_parts(ModelObject &object, const Plane &plane)
{
    Model             copy;
    ModelObject      &source   = *copy.add_object(object);
    const Transform3d to_plate = object.instances.front()->get_matrix();
    const Vec3d       normal   = (to_plate.linear().transpose() * plane.normal).normalized();
    source.instances.front()->set_transformation(Geometry::Transformation());
    Cut engine(&source, 0, Geometry::translation_transform(to_plate.inverse() * plane.point) * Transform3d(shortest_rotation(normal)),
               ModelObjectCutAttribute::KeepUpper | ModelObjectCutAttribute::KeepLower | ModelObjectCutAttribute::KeepAsParts);
    const ModelObjectPtrs &pieces = engine.perform_with_plane();
    if (pieces.empty() || pieces.front()->parts_count() <= object.parts_count())
        return nullptr;

    object.clear_volumes();
    for (const ModelVolume *volume : pieces.front()->volumes)
        object.add_volume(*volume);
    object.invalidate_cut();
    object.sort_volumes(true);
    object.invalidate_bounding_box();
    const uint64_t id = object.id().id;
    return {{"upper", id}, {"lower", id}, {"dowels", json::array()}, {"open", stays_open(object) ? json::array({id}) : json::array()}};
}

static json to_json(const std::vector<Vec3d> &points)
{
    json list = json::array();
    for (const Vec3d &point : points)
        list.push_back({point.x(), point.y(), point.z()});
    return list;
}

sc_status sc_project_cut_check_json(sc_project *project, uint64_t object_id, const sc_cut *cut, char **out, sc_error *error)
{
    return guard(error, SC_INTERNAL_ERROR, [&] {
        require(__func__, project, cut, out);
        const ModelObject &object = core::find_object(*project, object_id);
        const Plane        plane  = plane_of(*cut);
        check_values(*cut);
        const bool                     hit        = hits(object, plane);
        const ExPolygons               section    = hit ? section_of(object, plane) : ExPolygons();
        const bool                     fits       = cut->groove == nullptr || (hit && groove_fits(object, *cut->groove, plane));
        const std::vector<std::string> problems   = problems_of(object, section, *cut, plane);
        json                           connectors = json::array(), lines = json::array();
        for (size_t i = 0; i < cut->connector_count; ++i)
            connectors.push_back({{"problem", problems[i].empty() ? json() : json(problems[i])}, {"outline", to_json(outline_of(cut->connectors[i], plane))}});
        for (const Polygon &line : to_polygons(section)) {
            std::vector<Vec3d> points;
            for (const Point &point : line)
                points.push_back(plane.point + plane.rotation * to_3d(unscaled(point), 0.));
            lines.push_back(to_json(points));
        }
        *out = core::to_c_json({{"hits", hit}, {"section", lines}, {"connectors", connectors}, {"groove_fits", fits}});
    });
}

sc_status sc_project_cut(sc_project *project, uint64_t object_id, const sc_cut *cut, char **out, sc_error *error)
{
    return guard(error, SC_INTERNAL_ERROR, [&] {
        require(__func__, project, cut, out);
        Model        changed = project->model; // so that a failure leaves the project as it was
        ModelObject &object  = core::find_object(changed, object_id);
        const Plane  plane   = plane_of(*cut);
        check_values(*cut);
        const bool both = cut->upper != SC_CUT_DISCARD && cut->lower != SC_CUT_DISCARD;
        if (!cut->as_parts && cut->upper == SC_CUT_DISCARD && cut->lower == SC_CUT_DISCARD)
            throw Error(SC_INVALID_ARGUMENT, "At least one half must be kept.");
        if (cut->connector_count > 0 && (cut->as_parts || !both))
            throw Error(SC_INVALID_ARGUMENT, "Connectors need both halves, as objects of their own.");
        if (cut->groove != nullptr && (cut->as_parts || cut->connector_count > 0))
            throw Error(SC_INVALID_ARGUMENT, "A groove needs halves that are objects of their own, and no connectors.");

        json result = nullptr;
        if (hits(object, plane)) {
            const ExPolygons               section  = cut->connector_count > 0 ? section_of(object, plane) : ExPolygons();
            const std::vector<std::string> problems = problems_of(object, section, *cut, plane);
            for (size_t i = 0; i < problems.size(); ++i)
                if (!problems[i].empty())
                    throw Error(SC_INVALID_ARGUMENT, "Connector " + std::to_string(i + 1) + " cannot be there: " + problems[i] + ".");
            if (cut->groove != nullptr && !groove_fits(object, *cut->groove, plane))
                throw Error(SC_INVALID_ARGUMENT, "The groove does not fit into the object.");
            result = cut->as_parts ? cut_to_parts(object, plane) : cut_to_objects(changed, object, *cut, plane);
        }
        char *text = core::to_c_json(result);
        if (!result.is_null()) {
            project->model = std::move(changed);
            project->files.erase(object_id);
        }
        *out = text;
    });
}
