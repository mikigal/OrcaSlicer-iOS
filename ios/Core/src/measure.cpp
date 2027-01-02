// Measuring on the plate. The engine's Measure.cpp does the work; how it is called follows GLGizmoMeasure.cpp of the desktop app.
#include "project.hpp"

#include <libslic3r/Measure.hpp>
#include <libslic3r/TriangleMesh.hpp>

#include <algorithm>
#include <cmath>
#include <map>
#include <memory>
#include <optional>
#include <set>

using namespace Slic3r;
using core::Error;
using core::guard;
using core::require;
using nlohmann::json;
using Measure::SurfaceFeature;
using Measure::SurfaceFeatureType;

// What the engine has found out about the surface of a part, as it is turned and scaled on the plate but not moved.
struct Surface
{
    std::shared_ptr<const TriangleMesh> mesh;
    Matrix3d                            shape;
    std::unique_ptr<Measure::Measuring> measuring;
};

struct Found
{
    SurfaceFeature       feature;
    indexed_triangle_set surface; // of a plane, on the plate
};

struct sc_measuring
{
    sc_project                 &project;
    std::map<ObjectID, Surface> surfaces; // by part
    std::vector<Found>          found;    // the ID of a feature is its index + 1
};

static const Measure::Measuring &surface_of(sc_measuring &measuring, const ModelVolume &part, const Matrix3d &shape)
{
    Surface &surface = measuring.surfaces[part.id()];
    if (surface.measuring == nullptr || surface.mesh != part.mesh_ptr() || surface.shape != shape) {
        indexed_triangle_set its    = part.mesh().its;
        Transform3d          matrix = Transform3d::Identity();
        matrix.linear()             = shape;
        its_transform(its, matrix, true);
        surface = {part.mesh_ptr(), shape, std::make_unique<Measure::Measuring>(its)};
    }
    return *surface.measuring;
}

// Like MeasuringImpl::get_feature(), which only knows a distance of 0.5 mm. With that, both find the same.
static SurfaceFeature nearest_feature(const Measure::Measuring &measuring, int plane, const Vec3d &point, double distance)
{
    const std::vector<SurfaceFeature> &features = measuring.get_plane_features(plane);
    const SurfaceFeature              *nearest  = nullptr;
    double                             least    = distance;
    for (const SurfaceFeature &feature : features) {
        if (feature.get_type() == SurfaceFeatureType::Plane)
            continue;
        const auto measured = Measure::get_measurement(feature, SurfaceFeature(point)).distance_strict;
        if (measured && measured->dist < least) {
            least   = measured->dist;
            nearest = &feature;
        }
    }
    if (nearest == nullptr)
        return features.back(); // the plane itself
    if (nearest->get_type() == SurfaceFeatureType::Edge) {
        const auto [from, to] = nearest->get_edge();
        const double limit    = std::clamp(0.1 * (to - from).norm(), 0.05 * distance, distance);
        for (const Vec3d &end : {from, to})
            if ((point - end).norm() < limit)
                return SurfaceFeature(end);
    }
    return *nearest;
}

static json to_json(const Vec3d &point) { return {point.x(), point.y(), point.z()}; }

static uint64_t add(sc_measuring &measuring, Found found, char **out)
{
    const SurfaceFeature &feature = found.feature;
    const uint64_t        id      = measuring.found.size() + 1;
    json                  result  = {{"id", id}};
    switch (feature.get_type()) {
    case SurfaceFeatureType::Point: result.update({{"type", "point"}, {"point", to_json(feature.get_point())}}); break;
    case SurfaceFeatureType::Edge: {
        const auto [from, to] = feature.get_edge();
        const auto centre     = feature.get_extra_point();
        result.update({{"type", "edge"}, {"from", to_json(from)}, {"to", to_json(to)}, {"center", centre ? to_json(*centre) : json()}});
        break;
    }
    case SurfaceFeatureType::Circle: {
        const auto [centre, radius, normal] = feature.get_circle();
        result.update({{"type", "circle"}, {"center", to_json(centre)}, {"normal", to_json(normal)}, {"radius", radius}});
        break;
    }
    case SurfaceFeatureType::Plane: {
        const auto [index, normal, point] = feature.get_plane();
        result.update({{"type", "plane"}, {"point", to_json(point)}, {"normal", to_json(normal)}});
        break;
    }
    default: throw Error(SC_INTERNAL_ERROR, "The engine found something unknown to measure.");
    }
    char *text = core::to_c_json(result);
    measuring.found.push_back(std::move(found));
    *out = text;
    return id;
}

static const Found &find(const sc_measuring &measuring, uint64_t id)
{
    if (id == 0 || id > measuring.found.size())
        throw Error(SC_INVALID_ARGUMENT, "There is nothing to measure with the ID " + std::to_string(id) + ".");
    return measuring.found[id - 1];
}

sc_status sc_measuring_open(sc_project *project, sc_measuring **measuring, sc_error *error)
{
    return guard(error, SC_INTERNAL_ERROR, [&] {
        require(__func__, project, measuring);
        *measuring = new sc_measuring{*project, {}, {}};
    });
}

void sc_measuring_destroy(sc_measuring *measuring) { delete measuring; }

sc_status sc_measuring_find_json(sc_measuring *measuring, uint64_t object_id, const sc_surface_hit *hit, double distance, char **out,
                                 sc_error *error)
{
    return guard(error, SC_INTERNAL_ERROR, [&] {
        require(__func__, measuring, hit, out);
        const Vec3d point = Vec3f(hit->point[0], hit->point[1], hit->point[2]).cast<double>();
        if (!point.allFinite() || !std::isfinite(distance) || distance < 0)
            throw Error(SC_INVALID_ARGUMENT, "This point or distance cannot be used for measuring.");
        const ModelObject &object   = core::find_object(measuring->project, object_id);
        size_t             triangle = hit->triangle;
        for (const ModelVolume *part : object.volumes) {
            if (!part->is_model_part())
                continue;
            if (triangle >= part->mesh().its.indices.size()) {
                triangle -= part->mesh().its.indices.size();
                continue;
            }
            const Transform3d         matrix = object.instances.front()->get_matrix() * part->get_matrix();
            const Measure::Measuring &engine = surface_of(*measuring, *part, matrix.linear());
            const Vec3d               shift  = matrix.translation();
            const auto                whole  = engine.get_feature(triangle, point - shift, Transform3d::Identity(), true);
            if (!whole)
                throw Error(SC_INTERNAL_ERROR, "The engine does not know this triangle.");
            const int plane = std::get<0>(whole->get_plane());

            Found found{nearest_feature(engine, plane, point - shift, distance), {}};
            found.feature.translate(shift);
            if (found.feature.get_type() == SurfaceFeatureType::Plane) {
                // The engine measures to the edges of the plane.
                found.feature.world_plane_features = std::make_shared<std::vector<SurfaceFeature>>(engine.get_plane_features(plane));
                for (SurfaceFeature &edge : *found.feature.world_plane_features)
                    edge.translate(shift);
                const indexed_triangle_set &its = engine.get_its();
                const std::vector<int>     &triangles = engine.get_plane_triangle_indices(plane);
                for (const int index : std::set<int>(triangles.begin(), triangles.end())) { // the engine has some of them twice
                    const int first = int(found.surface.vertices.size());
                    for (const int corner : its.indices[index])
                        found.surface.vertices.push_back(its.vertices[corner] + shift.cast<float>());
                    found.surface.indices.emplace_back(first, first + 1, first + 2);
                }
            }
            add(*measuring, std::move(found), out);
            return;
        }
        throw Error(SC_INVALID_ARGUMENT, "This point is not on the object.");
    });
}

sc_status sc_measuring_point_json(sc_measuring *measuring, const double point[3], char **out, sc_error *error)
{
    return guard(error, SC_INTERNAL_ERROR, [&] {
        require(__func__, measuring, point, out);
        const Vec3d place(point[0], point[1], point[2]);
        if (!place.allFinite())
            throw Error(SC_INVALID_ARGUMENT, "This point cannot be used for measuring.");
        add(*measuring, {SurfaceFeature(place), {}}, out);
    });
}

sc_status sc_measuring_surface(sc_measuring *measuring, uint64_t feature_id, sc_mesh *mesh, sc_error *error)
{
    return guard(error, SC_INTERNAL_ERROR, [&] {
        require(__func__, measuring, mesh);
        core::write_mesh(find(*measuring, feature_id).surface, *mesh);
    });
}

static json to_json(const std::optional<Measure::DistAndPoints> &distance)
{
    return distance ? json{{"value", distance->dist}, {"from", to_json(distance->from)}, {"to", to_json(distance->to)}} : json();
}

sc_status sc_measuring_result_json(sc_measuring *measuring, uint64_t first_id, uint64_t second_id, char **out, sc_error *error)
{
    return guard(error, SC_INTERNAL_ERROR, [&] {
        require(__func__, measuring, out);
        const SurfaceFeature            &first    = find(*measuring, first_id).feature, &second = find(*measuring, second_id).feature;
        const Measure::MeasurementResult measured = Measure::get_measurement(first, second, true);
        json result = {{"angle", nullptr}, {"distance", to_json(measured.distance_infinite)}, {"direct", to_json(measured.distance_strict)}};
        if (!measured.distance_infinite)
            std::swap(result["distance"], result["direct"]);
        else if (measured.distance_strict && std::abs(measured.distance_strict->dist - measured.distance_infinite->dist) <= EPSILON)
            result["direct"] = nullptr;
        // For parallel edges the engine gives an angle of 0, or 180 degrees around a point that is not a number.
        const bool parallel = first.get_type() == SurfaceFeatureType::Edge && second.get_type() == SurfaceFeatureType::Edge &&
                              Measure::are_parallel(Measure::edge_direction(first), Measure::edge_direction(second));
        if (const auto &angle = measured.angle; angle && !parallel) {
            const auto end = [&](const std::pair<Vec3d, Vec3d> &edge) {
                return to_json(angle->center + angle->radius * Measure::edge_direction(edge));
            };
            result["angle"] = {{"degrees", Geometry::rad2deg(angle->angle)}, {"center", to_json(angle->center)},
                               {"from", end(angle->e1)}, {"to", end(angle->e2)}};
        }
        *out = core::to_c_json(result);
    });
}
