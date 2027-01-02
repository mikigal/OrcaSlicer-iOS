// Text and drawings on objects, like GLGizmoEmboss.cpp, GLGizmoSVG.cpp and above all EmbossJob.cpp of the desktop app.
#include "emboss.hpp"
#include "calibration.hpp"
#include "drawing.hpp"
#include "engine.hpp"
#include "parts.hpp"
#include "text.hpp"

#include <libslic3r/AABBMesh.hpp>
#include <libslic3r/AABBTreeLines.hpp>
#include <libslic3r/ClipperUtils.hpp>
#include <libslic3r/CutSurface.hpp>
#include <libslic3r/ExPolygonsIndex.hpp>
#include <libslic3r/TriangleMesh.hpp>
#include <libslic3r/TriangleMeshSlicer.hpp>
#include <libslic3r/Utils.hpp>

#include <boost/algorithm/string/replace.hpp>
#include <boost/algorithm/string/trim.hpp>
#include <boost/filesystem/path.hpp>

#include <algorithm>
#include <cmath>
#include <cstring>
#include <set>

using namespace Slic3r;
namespace fs = boost::filesystem;
using core::Canceled;
using core::commit;
using core::engine_type;
using core::Error;
using core::guard;
using core::require;
using nlohmann::json;

static constexpr double INTO = 0.015; // mm, how far everything reaches into the surface or out of it, so that nothing only touches
static constexpr double UP   = 0.9;   // from the desktop app: how level a surface is when text on it has its top at the back

bool Canceled::operator()() const
{
    return cancel != nullptr && cancel->is_canceled != nullptr && cancel->is_canceled(cancel->context);
}

void Canceled::check() const
{
    if ((*this)())
        throw Error(SC_CANCELED, "Canceled.");
}

// --- The surface below -----------------------------------------------------------------------------------------------

struct Below
{
    std::shared_ptr<const TriangleMesh> mesh;
    Transform3d                         matrix; // in the object
};

// All printed parts but this one, as create_sources().
static std::vector<Below> parts_below(const ModelObject &object, const ModelVolume *part)
{
    std::vector<Below> result;
    for (const ModelVolume *other : object.volumes)
        if (other != part && other->is_model_part() && !other->mesh().empty())
            result.push_back({other->mesh_ptr(), other->get_matrix()});
    return result;
}

// How far along a line it is to the nearest surface, which can be behind the point.
static std::optional<double> distance_along(const std::vector<Below> &below, const Vec3d &point, const Vec3d &direction)
{
    std::optional<double> nearest;
    for (const Below &part : below) {
        const Transform3d           inverse = part.matrix.inverse();
        const Vec3d                 from = inverse * point, along = inverse.linear() * direction;
        const indexed_triangle_set &its = part.mesh->its;
        for (const auto &triangle : its.indices) { // Möller and Trumbore
            const Vec3d  corner = its.vertices[triangle[0]].cast<double>();
            const Vec3d  a = its.vertices[triangle[1]].cast<double>() - corner, b = its.vertices[triangle[2]].cast<double>() - corner;
            const Vec3d  p   = along.cross(b);
            const double det = a.dot(p);
            if (det == 0.)
                continue;
            const Vec3d  s = from - corner, q = s.cross(a);
            const double u = s.dot(p) / det, v = along.dot(q) / det, t = b.dot(q) / det;
            if (u >= -1e-9 && v >= -1e-9 && u + v <= 1. + 1e-9 && (!nearest || std::abs(t) < std::abs(*nearest)))
                nearest = t;
        }
    }
    return nearest;
}

// --- Letters around a bend -------------------------------------------------------------------------------------------

// Where the surface is at the height of each line of the text. As TextLinesModel::init() and select_closest_contour().
static Emboss::TextLines lines_on_surface(const std::vector<Below> &below, const Transform3d &matrix, const Emboss::FontFile &font, const FontProp &looks,
                                          unsigned count)
{
    const double      height = Emboss::get_line_height(font, looks) * Emboss::get_text_shape_scale(looks, font);
    const double      first  = looks.size_in_mm / 3. + Emboss::get_align_y_offset_in_mm(looks.align.second, count, font, looks);
    const Transform3d flat   = (matrix * Eigen::AngleAxisd(-M_PI_2, Vec3d::UnitX())).inverse();
    const auto        slice  = [&](double y) {
        Polygons result;
        for (const Below &part : below) {
            MeshSlicingParams params;
            params.trafo = flat * part.matrix;
            polygons_append(result, slice_mesh(part.mesh->its, float(y), params));
        }
        return result;
    };
    Emboss::TextLines lines;
    for (unsigned i = 0; i < count; ++i) {
        const double y       = first - i * height;
        Polygons     outline = slice(y);
        if (outline.empty()) // near an edge of the object
            outline = slice(0.);
        const ExPolygons         pieces  = union_ex(outline);
        const std::vector<Linef> borders = to_linesf(pieces);
        if (borders.empty())
            throw Error(SC_VALIDATION_ERROR, "There is no surface for the letters here.");
        const auto tree = AABBTreeLines::build_aabb_tree_over_indexed_lines(borders);
        size_t     line = 0;
        Vec2d      nearest;
        AABBTreeLines::squared_distance_to_indexed_lines(borders, tree, Vec2d(0., 0.), line, nearest);
        const ExPolygonsIndex index   = ExPolygonsIndices(pieces).cvt(uint32_t(line));
        const ExPolygon      &piece   = pieces[index.expolygons_index];
        const Polygon        &polygon = index.is_contour() ? piece.contour : piece.holes[index.hole_index()];
        lines.push_back({polygon, {index.point_index, nearest.cast<coord_t>()}, float(y)});
    }
    return lines;
}

// Calls `add(letter, place)` for each letter. As create_mesh_per_glyph() and cut_per_glyph_surface().
template<class Add> static void for_each_letter(const EmbossShape &shape, const Emboss::TextLines &lines, const Canceled &canceled, Add &&add)
{
    static constexpr double WIDTH = 5.; // mm of the surface that say how a letter is turned
    size_t                  next  = 0;
    for (const Emboss::TextLine &line : lines) {
        BoundingBoxes boxes;
        const size_t  first = next;
        while (next < shape.shapes_with_ids.size()) {
            const ExPolygonsWithId &letter = shape.shapes_with_ids[next++];
            boxes.push_back(letter.expoly.empty() ? BoundingBox() : get_extents(letter.expoly));
            if (letter.id == '\n')
                break;
        }
        for (const BoundingBox &box : boxes)
            if (box.defined && std::abs(double(box.center().x())) * shape.scale > 1000.) // the engine has 32 bits for it
                throw Error(SC_VALIDATION_ERROR, "The text is too large.");
        const PolygonPoints       places = Emboss::sample_slice(line, boxes, shape.scale);
        const std::vector<double> angles = Emboss::calculate_angles(int32_t(std::round(scale_(WIDTH))), places, line.polygon);
        for (size_t i = 0; i < boxes.size(); ++i) {
            if (!boxes[i].defined)
                continue;
            canceled.check();
            const Vec2d place = unscale(places[i].point);
            Transform3d matrix = Transform3d::Identity();
            matrix.translate(Vec3d(place.x(), 0., -place.y()));
            matrix.rotate(Eigen::AngleAxisd(angles[i] + M_PI_2, Vec3d::UnitY()));
            ExPolygons letter = shape.shapes_with_ids[first + i].expoly;
            translate(letter, Point(-boxes[i].center().x(), 0));
            add(letter, matrix);
        }
    }
}

// --- Shapes that follow the surface ----------------------------------------------------------------------------------

// Between two heights, and a millimetre more at both ends. As create_projection_for_cut().
static Emboss::OrthoProject between(Transform3d matrix, double scale, float low, float high)
{
    const double bottom = low - 1.f, top = high + 1.f;
    const Vec3d  direction = matrix.linear() * Vec3d(0., 0., top - bottom);
    matrix.translate(Vec3d(0., 0., bottom));
    matrix.scale(scale);
    return Emboss::OrthoProject(matrix, direction);
}

// As cut_surface_to_its(). `matrix` is where the shapes are in the object. Empty when there is no surface below them.
static indexed_triangle_set cut_out(ExPolygons shapes, double scale, const Transform3d &matrix, const std::vector<Below> &below, bool is_raised, double depth)
{
    const BoundingBox box     = get_extents(shapes);
    const Below      *biggest = nullptr;
    std::vector<std::pair<const Below *, indexed_triangle_set>> pieces; // of the parts, only what is below the shapes
    size_t                                                      most = 0;
    for (const Below &part : below) {
        indexed_triangle_set its = its_cut_AoI(part.mesh->its, box, between(part.matrix.inverse() * matrix, scale, 0.f, 1.f));
        if (its.indices.empty())
            continue;
        if (its.vertices.size() > most) {
            most    = its.vertices.size();
            biggest = &part;
        }
        pieces.emplace_back(&part, std::move(its));
    }
    if (biggest == nullptr)
        return {};

    // All in the coordinates of the biggest. The desktop app has the two matrices the other way round, which is the same only for parts
    // that are not turned or scaled.
    const Transform3d                 to_biggest = biggest->matrix.inverse(), from_shape = to_biggest * matrix, to_shape = from_shape.inverse();
    std::vector<indexed_triangle_set> models;
    BoundingBoxf3                     extent;
    for (auto &[part, its] : pieces) {
        if (part != biggest)
            its_transform(its, Transform3d(to_biggest * part->matrix), true);
        extent.merge(bounding_box(its));
        models.push_back(std::move(its));
    }
    extent = extent.transformed(to_shape);

    const bool is_mirrored = has_reflection(matrix);
    if (is_mirrored)
        for (ExPolygon &shape : shapes) {
            shape.contour.reverse();
            for (Polygon &hole : shape.holes)
                hole.reverse();
        }
    const float low = float(extent.min.z()), high = float(extent.max.z()), ratio = (-low + 1.f) / (high - low + 2.f); // where 0 is between them
    SurfaceCut  cut = cut_surface(shapes, models, between(from_shape, scale, low, high), ratio);
    if (is_mirrored) {
        for (SurfaceCut::Contour &contour : cut.contours)
            std::reverse(contour.begin(), contour.end());
        for (Vec3i32 &triangle : cut.indices)
            std::swap(triangle[0], triangle[1]);
    }
    if (cut.empty())
        return {};
    const double front = is_raised ? depth : INTO, back = is_raised ? -INTO : -depth;
    its_transform(cut, Transform3d(Eigen::Translation3d(0., 0., front) * to_shape));
    return cut2model(cut, Emboss::OrthoProject3d(Vec3d(0., 0., back - front)));
}

// --- Meshes ----------------------------------------------------------------------------------------------------------

// The lowest point of a shape that does not follow the surface.
static double bottom_of(bool is_raised, double depth) { return is_raised ? -INTO : INTO - depth; }

static ExPolygons joined(EmbossShape &shape, const Canceled &canceled)
{
    if (!shape.final_shape.expolygons.empty())
        return shape.final_shape.expolygons;
    Polygons outlines;
    for (const ExPolygonsWithId &piece : shape.shapes_with_ids)
        polygons_append(outlines, to_polygons(piece.expoly));
    core::check_effort(outlines, "The shape is too complicated.");
    canceled.check();
    return union_with_delta(shape, 50.f, 10); // as in the desktop app
}

// As try_create_mesh() and cut_surface(). `matrix` is where the part will be in the object.
static indexed_triangle_set build(EmbossShape &shape, const Emboss::TextLines &lines, const std::vector<Below> &below, const Transform3d &matrix, bool is_raised,
                                  double distance, const Canceled &canceled)
{
    const double         depth = shape.projection.depth;
    indexed_triangle_set result;
    // Each piece is a solid of its own, in front of the surface at 0.
    const auto raise = [&](const ExPolygons &shapes, const Transform3d &place, double bottom) {
        const Transform3d to_part = place * Eigen::Translation3d(0., 0., bottom) * Eigen::Scaling(shape.scale);
        its_merge(result, Emboss::polygons2model(shapes, Emboss::ProjectTransform(std::make_unique<Emboss::ProjectZ>(depth / shape.scale), to_part)));
    };
    const auto cut = [&](const ExPolygons &shapes, const Transform3d &place) {
        indexed_triangle_set its = cut_out(shapes, shape.scale, matrix * place, below, is_raised, depth);
        its_transform(its, place);
        its_merge(result, its);
    };
    if (!lines.empty())
        for_each_letter(shape, lines, canceled, [&](const ExPolygons &letter, const Transform3d &place) {
            shape.projection.use_surface ? cut(letter, place) : raise(letter, place, bottom_of(is_raised, depth) + distance);
        });
    else if (const ExPolygons shapes = joined(shape, canceled); !shapes.empty())
        shape.projection.use_surface ? cut(shapes, Transform3d::Identity()) :
                                       raise(shapes, Transform3d::Identity(), bottom_of(is_raised, depth) + distance);
    canceled.check();
    if (result.indices.empty())
        throw Error(SC_VALIDATION_ERROR, shape.projection.use_surface ? "There is no surface below this that it could follow." :
                                                                        "There is nothing to see of this shape.");
    return result;
}

// --- Places ----------------------------------------------------------------------------------------------------------

// Where a part was made. Saving moves the mesh into the middle, and writes down here how to get back.
static Transform3d made_matrix(const ModelVolume &part)
{
    const std::optional<Transform3d> &fix = part.emboss_shape->fix_3mf_tr;
    return fix ? Transform3d(part.get_matrix() * fix->inverse()) : part.get_matrix();
}

static Vec3d scale_of(const Transform3d &matrix)
{
    return {matrix.linear().col(0).norm(), matrix.linear().col(1).norm(), matrix.linear().col(2).norm()};
}

static Transform3d matrix_of(const sc_surface_place &place, bool has_distance)
{
    const Vec3d point(place.point), normal(place.normal);
    if (!core::is_usable(point) || !core::is_usable(normal) || !(normal.norm() > 1e-9) || !std::isfinite(place.angle) ||
        !core::is_usable(Vec3d(place.distance, 0., 0.)))
        throw Error(SC_INVALID_ARGUMENT, "This is not a place on a surface.");
    Transform3d matrix = Emboss::create_transformation_onto_surface(point, normal.normalized(), UP);
    Emboss::apply_transformation(float(Geometry::deg2rad(std::remainder(place.angle, 360.))), has_distance ? float(place.distance) : 0.f, matrix);
    return matrix;
}

// How far a part is from the surface, as calc_distance(), which only looks near it.
static double distance_of(const ModelVolume &part, const std::vector<Below> &below, const Transform3d &made, const Transform3d &to_plate)
{
    const Transform3d           on_plate = to_plate * made;
    const Vec3d                 outwards = on_plate.linear().col(2).normalized();
    const std::optional<double> found    = distance_along(below, made.translation(), to_plate.linear().inverse() * outwards);
    const double                limit    = std::max(2. * part.mesh().bounding_box().size().z() * scale_of(on_plate).z(), std::sqrt(10.));
    return !found || std::abs(*found) < 0.01 || std::abs(*found) > limit ? 0. : -*found;
}

// As calc_surface_offset(), for a shape that begins to follow the surface. In the object.
static Vec3d onto_surface(const std::vector<Below> &below, const Transform3d &made, const Transform3d &to_plate)
{
    const Vec3d point = made.translation(), direction = to_plate.linear().inverse() * (to_plate * made).linear().col(2).normalized();
    if (const std::optional<double> found = distance_along(below, point, direction))
        return point + *found * direction;
    Vec3d  nearest = point;
    double least   = std::numeric_limits<double>::max();
    for (const Below &part : below) {
        int         triangle = 0;
        Vec3d       found;
        const Vec3d from = part.matrix.inverse() * point;
        AABBMesh(*part.mesh).squared_distance(from, triangle, found);
        found = part.matrix * found;
        if (const double distance = (to_plate.linear() * (found - point)).norm(); distance < least) {
            least   = distance;
            nearest = found;
        }
    }
    return nearest;
}

// --- Making ----------------------------------------------------------------------------------------------------------

struct Made
{
    Transform3d                      to_plate; // of the object
    Transform3d                      matrix;   // of the part
    indexed_triangle_set             its;
    bool                             is_new_shape = true; // or only the place has changed
    EmbossShape                      shape;
    std::optional<TextConfiguration> text;
};

static void check_number(double number, double least, double most, const char *name)
{
    if (!(number >= least && number <= most)) // false for NaN
        throw Error(SC_INVALID_ARGUMENT, std::string("The ") + name + " is out of range.");
}

static TextConfiguration text_of(const sc_font &font, const sc_text &text)
{
    check_number(text.size, 0.1, 1000., "size");
    check_number(text.boldness, -500000., 500000., "boldness");
    check_number(text.slant, -100., 100., "slant");
    check_number(text.letter_gap, -20000, 20000, "letter gap");
    check_number(text.line_gap, -20000, 20000, "line gap");
    check_number(int(text.align), 0, 2, "alignment");
    check_number(int(text.anchor), 0, 2, "alignment");
    TextConfiguration result;
    result.text    = text.text;
    FontProp &prop = result.style.prop;
    prop           = FontProp(float(text.size));
    if (text.boldness != 0.)
        prop.boldness = float(text.boldness);
    if (text.slant != 0.)
        prop.skew = float(text.slant);
    if (text.letter_gap != 0)
        prop.char_gap = text.letter_gap;
    if (text.line_gap != 0)
        prop.line_gap = text.line_gap;
    prop.align     = {FontProp::HorizontalAlign(text.align), FontProp::VerticalAlign(text.anchor)};
    prop.per_glyph = text.per_letter;
    core::describe_font(font.file, result.style);
    return result;
}

static Made make_part(const sc_project &project, const sc_emboss *emboss, const sc_emboss_target &target, const Canceled &canceled)
{
    const ModelObject *object = target.object_id == 0 ? nullptr : &core::find_object(project.model, target.object_id);
    const ModelVolume *part   = object == nullptr || target.part_id == 0 ? nullptr : &core::find_part(*object, target.part_id);
    const sc_surface_place *place = object == nullptr ? nullptr : target.place;
    const bool              is_raised = object == nullptr || engine_type(target.type) == ModelVolumeType::MODEL_PART;
    if (object != nullptr && (target.type == SC_PART_SUPPORT_BLOCKER || target.type == SC_PART_SUPPORT_ENFORCER))
        throw Error(SC_UNSUPPORTED, "A text or a drawing cannot place supports.");
    if (emboss != nullptr && ((emboss->font == nullptr) != (emboss->text == nullptr) || (emboss->font == nullptr) == (emboss->drawing == nullptr)))
        throw Error(SC_INVALID_ARGUMENT, "This needs either a text with its font, or a drawing.");
    if (part == nullptr && (emboss == nullptr || (object != nullptr && place == nullptr)))
        throw Error(SC_INVALID_ARGUMENT, "Something new needs a shape and a place.");
    if (part != nullptr && (!part->emboss_shape || (emboss != nullptr && part->is_text() != (emboss->text != nullptr))))
        throw Error(SC_INVALID_ARGUMENT, "A part can only be changed into what it is: a text or a drawing.");
    if (part != nullptr && part->is_model_part() && !is_raised && object->parts_count() == 1)
        throw Error(SC_INVALID_ARGUMENT, "The type of the last printed part of an object cannot be changed.");

    Made made;
    made.to_plate                  = object == nullptr ? Transform3d::Identity() : object->instances.front()->get_matrix();
    const std::vector<Below> below = object == nullptr ? std::vector<Below>() : parts_below(*object, part);
    const Transform3d        old   = part == nullptr ? Transform3d::Identity() : Transform3d(made.to_plate * made_matrix(*part));
    if (part != nullptr) {
        made.shape = *part->emboss_shape;
        made.text  = part->text_configuration;
    }
    const bool was_following = part != nullptr && made.shape.projection.use_surface;
    if (emboss != nullptr)
        made.shape.projection.use_surface = emboss->follow_surface;
    const bool follows = made.shape.projection.use_surface;

    // Where it goes, on the plate. A part that was scaled or mirrored stays like that.
    Vec3d scale = scale_of(old);
    if (!core::is_usable(scale) || !(scale.minCoeff() > 1e-6))
        throw Error(SC_UNSUPPORTED, "This part is too thin to be changed.");
    Transform3d on_plate = old;
    if (place != nullptr)
        on_plate = matrix_of(*place, !follows) * Eigen::Scaling(has_reflection(old) ? -scale.x() : scale.x(), scale.y(), scale.z());

    // What it looks like.
    std::unique_ptr<sc_drawing> stored;
    const sc_drawing           *drawing = emboss == nullptr ? nullptr : emboss->drawing;
    if (emboss == nullptr && !part->is_text() && follows && place != nullptr) {
        stored  = core::open_drawing(*part);
        drawing = stored.get();
    }
    if (emboss != nullptr) {
        check_number(emboss->depth, 0.01, 10000., "depth");
        made.shape.projection.depth = emboss->depth / scale.z();
    }
    Emboss::TextLines lines;
    bool              is_per_letter = made.text && made.text->style.prop.per_glyph;
    if (emboss != nullptr && emboss->text != nullptr) {
        require("sc_emboss", emboss->text->text);
        TextConfiguration text  = text_of(*emboss->font, *emboss->text);
        FontProp         &prop  = text.style.prop;
        const std::wstring words = core::checked_text(text.text);
        text.text.erase(std::remove(text.text.begin(), text.text.end(), '\r'), text.text.end());
        prop.size_in_mm = float(emboss->text->size / scale.y());
        FontProp looks  = prop;
        looks.collection_number.reset(); // the engine only knows this one
        made.shape.shapes_with_ids = core::shapes_of(*emboss->font, words, looks, canceled);
        made.shape.final_shape     = {};
        made.shape.scale           = Emboss::get_text_shape_scale(looks, *emboss->font->letters.font_file);
        made.shape.svg_file.reset();
        made.text     = std::move(text);
        is_per_letter = looks.per_glyph;
    } else if (drawing != nullptr) {
        if (emboss != nullptr) {
            check_number(emboss->width, 0.01, 10000., "width");
            check_number(emboss->height, 0.01, 10000., "height");
            const Vec2d wanted = Vec2d(emboss->width, emboss->height).cwiseQuotient(drawing->size);
            on_plate           = on_plate * Eigen::Scaling(wanted.x() / scale.x(), wanted.y() / scale.y(), 1.);
            scale.head<2>()    = wanted;
        }
        const EmbossProjection projection = made.shape.projection;
        made.shape                        = drawing->shape(std::max(scale.x(), scale.y()));
        made.shape.projection             = projection;
    }
    if (emboss == nullptr && made.text && (follows || is_per_letter) && (place != nullptr || part->is_model_part() != is_raised))
        throw Error(SC_UNSUPPORTED, "This text has to be made again to fit the surface there. Choose its font first.");
    if ((follows || is_per_letter) && below.empty())
        throw Error(SC_VALIDATION_ERROR, "There is no other printed part whose surface this could follow.");

    made.matrix = made.to_plate.inverse() * on_plate;
    if (follows && !was_following && place == nullptr)
        made.matrix.translation() = onto_surface(below, made.matrix, made.to_plate);

    if (emboss == nullptr && drawing == nullptr) {
        // Only the place, and in or out of the surface.
        const Transform3d fix = made.shape.fix_3mf_tr.value_or(Transform3d::Identity());
        made.matrix           = made.matrix * fix;
        made.its              = part->mesh().its;
        made.is_new_shape     = false;
        if (!follows && !is_per_letter && (place != nullptr || part->is_model_part() != is_raised)) {
            const double bottom = part->mesh().bounding_box().min.z() + fix.translation().z();
            const double move   = bottom_of(is_raised, made.shape.projection.depth) - bottom;
            if (std::abs(move) > 1e-4)
                its_translate(made.its, Vec3f(0.f, 0.f, float(move)));
        }
        return made;
    }

    // A text that was lifted in the desktop app can be so far from its origin once more.
    double distance = 0.;
    if (is_per_letter && !follows)
        distance = place != nullptr ? place->distance / scale.z() : distance_of(*part, below, made.matrix, made.to_plate) / scale.z();
    else if (!follows && !was_following && part != nullptr && place == nullptr && !(part->is_text() && part->text_configuration->style.prop.per_glyph)) {
        const double depth  = part->emboss_shape->projection.depth;
        const double fix    = part->emboss_shape->fix_3mf_tr ? part->emboss_shape->fix_3mf_tr->translation().z() : 0.;
        const double bottom = part->mesh().bounding_box().min.z() + fix;
        if (std::abs(bottom - bottom_of(true, depth)) > 1e-3 && std::abs(bottom - bottom_of(false, depth)) > 1e-3)
            distance = bottom - bottom_of(part->is_model_part(), depth);
    }
    if (is_per_letter)
        lines = lines_on_surface(below, made.matrix, *emboss->font->letters.font_file, made.text->style.prop,
                                 Emboss::get_count_lines(made.shape.shapes_with_ids));
    made.shape.fix_3mf_tr.reset();
    made.its = build(made.shape, lines, below, made.matrix, is_raised, distance, canceled);
    return made;
}

static Made make(const sc_project &project, const sc_emboss *emboss, const sc_emboss_target &target, const Canceled &canceled)
{
    if (target.object_id == 0)
        core::refuse_calibration(project, "Nothing can be added to");
    Made                made = make_part(project, emboss, target, canceled);
    const BoundingBoxf3 box  = bounding_box(made.its).transformed(made.to_plate * made.matrix);
    if (!core::is_usable(box.min) || !core::is_usable(box.max))
        throw Error(SC_INVALID_ARGUMENT, "The part would be far too large, or too far away.");
    return made;
}

// --- Into the project ------------------------------------------------------------------------------------------------

// A name that a person may give, see sc_project_rename().
static std::string name_of(const std::optional<TextConfiguration> &text, const EmbossShape &shape)
{
    std::string name = text ? text->text : shape.svg_file ? fs::path(shape.svg_file->path).stem().string() : "";
    for (char &c : name)
        if (static_cast<unsigned char>(c) < 0x20)
            c = ' ';
    name.erase(std::remove_if(name.begin(), name.end(), [](char c) { return std::strchr("<>:/\\|?*\"", c) != nullptr; }), name.end());
    boost::algorithm::trim(name);
    return name.empty() ? (text ? "Text" : "SVG") : name;
}

static void write(ModelVolume &part, Made &&made)
{
    if (made.is_new_shape)
        part.reset_extra_facets(); // painting belongs to the old triangles
    part.set_mesh(TriangleMesh(std::move(made.its)));
    part.calculate_convex_hull();
    part.invalidate_convex_hull_2d();
    part.set_transformation(Geometry::Transformation(made.matrix));
    part.emboss_shape       = std::move(made.shape);
    part.text_configuration = std::move(made.text);
}

static ModelObject &add_object(sc_project &project, Model &model, Made &&made)
{
    core::require_printer(project.engine);
    ModelObject &object = *model.add_object();
    object.name         = name_of(made.text, made.shape);
    ModelInstance &instance = *object.add_instance();
    ModelVolume   &part     = *object.add_volume(TriangleMesh(made.its), ModelVolumeType::MODEL_PART, false);
    part.name                           = object.name;
    part.source.is_from_builtin_objects = true;
    write(part, std::move(made));
    const BoundingBoxf3 box = object.instance_bounding_box(0);
    const Vec2d centre = core::plate_center(project.engine.presets.printers.get_edited_preset().config.option<ConfigOptionPoints>("printable_area")->values);
    instance.set_offset(to_3d(Vec2d(centre - to_2d(box.center())), -box.min.z()));
    object.invalidate_bounding_box();
    return object;
}

sc_status sc_project_emboss_preview(sc_project *project, const sc_emboss *emboss, const sc_emboss_target *target, const sc_cancel *cancel, sc_mesh *mesh,
                                    sc_error *error)
{
    return guard(error, SC_INTERNAL_ERROR, [&] {
        require(__func__, project, target, mesh);
        Made made = make(*project, emboss, *target, {cancel});
        if (target->object_id == 0) {
            Model        alone;
            ModelObject &object = add_object(*project, alone, std::move(made));
            core::write_mesh(object.mesh().its, *mesh);
            return;
        }
        its_transform(made.its, Transform3d(made.to_plate * made.matrix), true);
        core::write_mesh(made.its, *mesh);
    });
}

sc_status sc_project_emboss(sc_project *project, const sc_emboss *emboss, const sc_emboss_target *target, const sc_cancel *cancel, uint64_t *object_id,
                            uint64_t *part_id, sc_error *error)
{
    return guard(error, SC_INTERNAL_ERROR, [&] {
        require(__func__, project, target);
        Made made    = make(*project, emboss, *target, {cancel});
        Model changed = project->model; // so that a failure leaves the project as it was
        uint64_t     new_object = target->object_id, new_part = target->part_id;
        if (target->object_id == 0) {
            ModelObject &object = add_object(*project, changed, std::move(made));
            new_object     = object.id().id;
            new_part       = object.volumes.front()->id().id;
            project->model = std::move(changed);
        } else {
            ModelObject          &object = core::find_object(changed, target->object_id);
            const ModelVolumeType type   = engine_type(target->type);
            const std::string     name   = name_of(made.text, made.shape);
            ModelVolume          *part   = nullptr;
            bool                  is_printed = type == ModelVolumeType::MODEL_PART;
            if (target->part_id == 0) {
                part       = object.add_volume(TriangleMesh(made.its), type, false);
                part->name = name;
                part->source.is_from_builtin_objects = true;
            } else {
                part = &core::find_part(object, target->part_id);
                is_printed |= part->is_model_part();
                const std::string old = name_of(part->text_configuration, *part->emboss_shape);
                if (object.volumes.size() == 1 && object.name == old)
                    object.name = name;
                if (part->name == old)
                    part->name = name;
                if (part->type() != type)
                    part->set_type(type);
            }
            write(*part, std::move(made));
            new_part = part->id().id;
            commit(*project, changed, object, is_printed);
        }
        if (object_id != nullptr)
            *object_id = new_object;
        if (part_id != nullptr)
            *part_id = new_part;
    });
}

// --- Description -----------------------------------------------------------------------------------------------------

// Without the noise of 32 bits.
static double neat(double number)
{
    char text[32];
    std::snprintf(text, sizeof(text), "%.6g", number);
    return std::strtod(text, nullptr);
}

static json neat(const Vec3d &vector)
{
    json numbers = json::array();
    for (int axis = 0; axis < 3; ++axis)
        numbers.push_back(std::round(vector[axis] * 1e6) / 1e6 + 0.); // without -0
    return numbers;
}

json core::emboss_kind(const ModelVolume &part)
{
    return part.is_text() ? json("text") : part.is_svg() ? json("drawing") : json();
}

std::unique_ptr<sc_drawing> core::open_drawing(const ModelVolume &part)
{
    if (!part.is_svg() || !part.emboss_shape->svg_file || part.emboss_shape->svg_file->file_data == nullptr)
        throw Error(SC_INVALID_ARGUMENT, "This part is not a drawing.");
    return std::make_unique<sc_drawing>(*part.emboss_shape->svg_file->file_data, part.emboss_shape->svg_file->path);
}

sc_status sc_project_part_drawing(sc_project *project, uint64_t object_id, uint64_t part_id, sc_drawing **drawing, sc_error *error)
{
    return guard(error, SC_FILE_ERROR, [&] {
        require(__func__, project, drawing);
        *drawing = core::open_drawing(core::find_part(core::find_object(*project, object_id), part_id)).release();
    });
}

static json describe_text(const TextConfiguration &text, double scale)
{
    const FontProp &prop = text.style.prop;
    return {{"text", text.text},
            {"size", neat(prop.size_in_mm * scale)},
            {"boldness", neat(prop.boldness.value_or(0.f))},
            {"slant", neat(prop.skew.value_or(0.f))},
            {"letterGap", prop.char_gap.value_or(0)},
            {"lineGap", prop.line_gap.value_or(0)},
            {"align", int(prop.align.first)},
            {"anchor", int(prop.align.second)},
            {"perLetter", prop.per_glyph}};
}

static json describe_font(const EmbossStyle &style)
{
    const FontProp &prop    = style.prop;
    const bool      is_file = style.type == EmbossStyle::Type::file_path && !style.path.empty();
    return {{"family", prop.face_name ? *prop.face_name : is_file ? fs::path(style.path).stem().string() : style.name},
            {"weight", core::weight_of(prop)},
            {"italic", prop.style && (*prop.style == "italic" || *prop.style == "slant")},
            {"file", is_file ? json(style.path) : json()},
            {"number", is_file ? json(prop.collection_number.value_or(0)) : json()}};
}

sc_status sc_project_part_emboss_json(sc_project *project, uint64_t object_id, uint64_t part_id, char **out, sc_error *error)
{
    return guard(error, SC_INTERNAL_ERROR, [&] {
        require(__func__, project, out);
        const ModelObject &object = core::find_object(*project, object_id);
        const ModelVolume &part   = core::find_part(object, part_id);
        if (!part.emboss_shape) {
            *out = core::to_c_json(json());
            return;
        }
        const Transform3d to_plate = object.instances.front()->get_matrix(), made = made_matrix(part), on_plate = to_plate * made;
        const Vec3d       scale = scale_of(on_plate), normal = on_plate.linear().col(2).normalized();
        const bool        follows  = part.emboss_shape->projection.use_surface;
        const double      distance = follows ? 0. : neat(distance_of(part, parts_below(object, &part), made, to_plate));
        const Vec3d       point    = on_plate.translation() - distance * normal;
        // Of what the eye sees, so without the mirror.
        const double angle = Geometry::rad2deg(double(Emboss::calc_up(on_plate, UP).value_or(0.f)));
        json         text, font, drawing;
        if (part.is_text()) {
            text = describe_text(*part.text_configuration, scale.y());
            font = describe_font(part.text_configuration->style);
        } else {
            const std::unique_ptr<sc_drawing> opened = core::open_drawing(part);
            drawing = {{"name", fs::path(opened->name).stem().string()},
                       {"width", neat(opened->size.x() * scale.x())},
                       {"height", neat(opened->size.y() * scale.y())}};
        }
        *out = core::to_c_json({{"text", std::move(text)},
                                {"font", std::move(font)},
                                {"drawing", std::move(drawing)},
                                {"depth", neat(part.emboss_shape->projection.depth * scale.z())},
                                {"followSurface", follows},
                                {"place",
                                 {{"point", neat(point)},
                                  {"normal", neat(normal)},
                                  {"angle", neat(angle)},
                                  {"distance", distance}}}});
    });
}

// --- Files -----------------------------------------------------------------------------------------------------------

// Folders of whoever saved it, on any system.
static std::string without_folders(const std::string &path)
{
    return path.substr(path.find_last_of("/\\") + 1);
}

// The engine writes the name of a drawing escaped twice and reads it once, so each time the desktop app saves it adds one more.
static std::string unescaped(std::string text)
{
    for (int i = 0; i < 20; ++i)
        text = xml_unescape(text);
    return text;
}

static bool is_good(double number, double least, double most) { return number >= least && number <= most; } // false for NaN

static bool is_good(const EmbossShape &shape)
{
    const auto &fix = shape.fix_3mf_tr;
    return is_good(shape.projection.depth, 1e-6, 1e6) &&
           (!fix || (core::is_usable(fix->translation()) && fix->matrix().allFinite() && std::abs(fix->linear().determinant()) > 1e-9));
}

static bool is_good(const TextConfiguration &text)
{
    const FontProp &prop = text.style.prop;
    return is_good(prop.size_in_mm, 1e-4, 1e6) && is_good(prop.boldness.value_or(0.f), -1e6, 1e6) && is_good(prop.skew.value_or(0.f), -1e6, 1e6);
}

void core::clean_emboss(Model &loaded)
{
    for (ModelObject *object : loaded.objects)
        for (ModelVolume *part : object->volumes) {
            if (!part->emboss_shape) {
                part->text_configuration.reset();
                continue;
            }
            EmbossShape &shape = *part->emboss_shape;
            if (!is_good(shape.scale, 1e-12, 1e6))
                shape.scale = SCALING_FACTOR; // it is found again from the font or the drawing
            if (part->is_text()) {
                shape.svg_file.reset();
                core::clean_font(part->text_configuration->style);
                if (is_good(shape) && is_good(*part->text_configuration))
                    continue;
            } else if (shape.svg_file && shape.svg_file->file_data != nullptr && is_good(shape)) {
                shape.svg_file->path = without_folders(unescaped(shape.svg_file->path));
                continue;
            }
            // The engine would look for the file of a drawing on this device.
            part->emboss_shape.reset();
            part->text_configuration.reset();
        }
}

void core::name_drawings(Model &model)
{
    std::set<std::string> used;
    for (ModelObject *object : model.objects)
        for (ModelVolume *part : object->volumes) {
            if (!part->is_svg() || !part->emboss_shape->svg_file)
                continue;
            EmbossShape::SvgFile &svg  = *part->emboss_shape->svg_file;
            std::string           name = name_of({}, *part->emboss_shape);
            for (char &c : name) // not every program reads other names in an archive
                if (std::strchr("-_0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ", c) == nullptr)
                    c = '_';
            std::string path = "3D/" + name + ".svg";
            for (int i = 2; !used.insert(path).second; ++i)
                path = "3D/" + name + "_" + std::to_string(i) + ".svg";
            svg.path_in_3mf = path;
        }
}
