// Models on the plate.
#include "project.hpp"
#include "engine.hpp"

#include <libslic3r/BuildVolume.hpp>
#include <libslic3r/Format/STEP.hpp>
#include <libslic3r/TriangleMesh.hpp>

#include <boost/algorithm/string/case_conv.hpp>
#include <boost/filesystem/operations.hpp>

#include <algorithm>
#include <cmath>
#include <cstdlib>
#include <memory>

using namespace Slic3r;
namespace fs = boost::filesystem;
using core::Error;
using core::find_object;
using core::guard;
using core::require;
using nlohmann::json;

// How finely curved STEP surfaces become triangles; the desktop app's defaults.
static constexpr double STEP_LINEAR_DEFLECTION  = 0.003;
static constexpr double STEP_ANGULAR_DEFLECTION = 0.5;

static Model read_file(const std::string &path)
{
    if (!fs::is_regular_file(path))
        throw Error(SC_FILE_ERROR, "The file does not exist: " + path);

    const std::string type = boost::algorithm::to_lower_copy(fs::path(path).extension().string());
    if (type == ".step" || type == ".stp")
        return Model::read_from_step(path, LoadStrategy::Default, nullptr, nullptr, nullptr, STEP_LINEAR_DEFLECTION,
                                     STEP_ANGULAR_DEFLECTION, false);
    if (type == ".3mf")
        return Model::read_from_file(path, nullptr, nullptr, LoadStrategy::LoadModel);
    if (type == ".stl" || type == ".obj")
        return Model::read_from_file(path, nullptr, nullptr, LoadStrategy::Default);
    throw Error(SC_UNSUPPORTED, "Files of the type \"" + type + "\" cannot be opened.");
}

// Overrides and painting refer to presets and filaments of the project the file came from.
static void keep_geometry_only(ModelObject &object)
{
    object.config.reset();
    object.layer_config_ranges.clear();
    object.auto_drop = true; // the desktop app can switch it off to let an object float
    for (ModelVolume *volume : object.volumes) {
        volume->config.reset();
        volume->supported_facets.reset();
        volume->seam_facets.reset();
        volume->mmu_segmentation_facets.reset();
        volume->fuzzy_skin_facets.reset();
    }
}

// Some damaged files have "nan", "inf" or 1e38 as a coordinate. The engine reads them, and crashes later.
static bool has_usable_coordinates(const Model &model)
{
    static constexpr double LIMIT  = 1e7; // 10 km
    const auto              usable = [](const auto &point) { return (point.array().abs() <= LIMIT).all(); }; // false for NaN
    for (const ModelObject *object : model.objects)
        for (const ModelVolume *volume : object->volumes)
            for (const ModelInstance *instance : object->instances) {
                const Transform3d matrix = instance->get_matrix() * volume->get_matrix();
                for (const stl_vertex &vertex : volume->mesh().its.vertices)
                    if (!usable(vertex) || !usable(matrix * vertex.cast<double>()))
                        return false;
            }
    return true;
}

static Vec2d plate_center(sc_engine &engine)
{
    const DynamicPrintConfig &printer = engine.presets.printers.get_edited_preset().config;
    return BuildVolume(printer.option<ConfigOptionPoints>("printable_area")->values, printer.opt_float("printable_height"), {}, {})
        .bed_center();
}

// Follows Plater::priv::load_model_objects(), so a single object ends up exactly where the desktop app puts it.
static void place(Model &loaded, const Vec2d &center)
{
    for (ModelObject *object : loaded.objects) {
        object->sort_volumes(true);
        if (object->instances.empty()) {
            object->center_around_origin();
            object->add_instance()->set_offset(loaded.objects.size() == 1 ?
                                                   to_3d(center, -object->origin_translation.z()) :
                                                   Vec3d(-object->origin_translation)); // back to its place among the others
        }
    }
    loaded.center_instances_around_point(center);
    for (ModelObject *object : loaded.objects)
        object->ensure_on_bed();
}

// The point of an object that stays in place when it is rotated or scaled, on the plate. Objects of a 3MF file are not
// always centred around their own origin.
static Vec3d pivot(const ModelObject &object, const ModelInstance &instance)
{
    return instance.get_matrix() * object.raw_mesh_bounding_box().center();
}

static sc_placement placement_of(const ModelObject &object)
{
    const ModelInstance &instance = *object.instances.front();
    const Vec3d          centre   = pivot(object, instance);
    Vec3d                rotation = instance.get_rotation();
    // Of the two ways to write a pose, the one with y between -90 and 90 degrees: 0, 0, -160 and not 180, 180, 20.
    if (std::abs(rotation.y()) > M_PI / 2.)
        rotation = {std::remainder(rotation.x() + M_PI, 2. * M_PI), std::copysign(M_PI, rotation.y()) - rotation.y(),
                    std::remainder(rotation.z() + M_PI, 2. * M_PI)};
    const Vec3d          scale    = instance.get_scaling_factor();
    const double         height   = object.get_instance_min_z(0);
    sc_placement         placement;
    for (int axis = 0; axis < 3; ++axis) {
        placement.position[axis] = axis < 2 ? centre[axis] : std::abs(height) < 1e-6 ? 0. : height; // without rounding errors
        placement.rotation[axis] = Geometry::rad2deg(rotation[axis]) + 0.;                          // no "-0"
        placement.scale[axis]    = scale[axis];
    }
    return placement;
}

static bool same(const double (&a)[3], const double (&b)[3])
{
    return std::equal(a, a + 3, b, [](double x, double y) { return std::abs(x - y) < 1e-9; });
}

// Gives the first instance this shape, centre and height, and takes the others along. Only touches what changes, so that
// moving an object does not disturb its rotation with rounding errors.
static void pose_object(ModelObject &object, const Transform3d &matrix, const double (&position)[3])
{
    const sc_placement current    = placement_of(object);
    const Transform3d  old_matrix = object.instances.front()->get_matrix();
    const Matrix3d     change     = old_matrix.linear().inverse() * matrix.linear();
    const bool         reshape    = matrix.linear() != old_matrix.linear();
    const double       height     = std::min(position[2], 0.);
    const Vec3d        centre     = object.raw_mesh_bounding_box().center(); // in the object's own coordinates
    const Vec2d        shift(position[0] - current.position[0], position[1] - current.position[1]);
    for (size_t i = 0; i < object.instances.size(); ++i) {
        ModelInstance &instance = *object.instances[i];
        // Computed from the wanted place and not by adding steps, so that no rounding errors pile up.
        const Vec2d place  = i == 0 ? Vec2d(position[0], position[1]) : Vec2d(to_2d(pivot(object, instance)) + shift);
        Vec3d       offset = instance.get_offset();
        if (reshape) {
            Transform3d changed = instance.get_matrix();
            changed.linear()    = i == 0 ? matrix.linear() : Matrix3d(changed.linear() * change);
            instance.set_transformation(Geometry::Transformation(changed));
        }
        if (reshape || shift != Vec2d::Zero())
            offset.head<2>() = place - to_2d(instance.get_matrix().linear() * centre);
        if (reshape || height != current.position[2]) {
            instance.set_offset(Z, 0.);
            offset.z() = height - object.get_instance_min_z(i);
        }
        instance.set_offset(offset);
    }
    object.invalidate_bounding_box();
}

// Like GLCanvas3D::do_move(), do_rotate() and do_scale() in the desktop app.
static void place_object(ModelObject &object, const sc_placement &wanted)
{
    const sc_placement current    = placement_of(object);
    const Transform3d  old_matrix = object.instances.front()->get_matrix();
    Transform3d        matrix     = old_matrix;
    if (!same(wanted.rotation, current.rotation)) {
        Geometry::Transformation turned(matrix); // keeps scale and mirror
        turned.set_rotation(Vec3d(Geometry::deg2rad(wanted.rotation[0]), Geometry::deg2rad(wanted.rotation[1]),
                                  Geometry::deg2rad(wanted.rotation[2])));
        matrix = turned.get_matrix();
    }
    if (!same(wanted.scale, current.scale))
        for (int axis = 0; axis < 3; ++axis)
            matrix.linear().col(axis) *= wanted.scale[axis] / current.scale[axis];
    pose_object(object, matrix, wanted.position);
}

void core::turn_object(ModelObject &object, const Matrix3d &rotation)
{
    sc_placement             placement = placement_of(object);
    Geometry::Transformation turned(object.instances.front()->get_matrix());
    if (!rotation.isIdentity(1e-6)) // rounding errors only
        turned.set_rotation(Geometry::Transformation(Transform3d(rotation * turned.get_rotation_matrix())).get_rotation());
    placement.position[2] = 0.;
    pose_object(object, turned.get_matrix(), placement.position);
}

ModelObject &core::find_object(sc_project &project, uint64_t id)
{
    for (ModelObject *object : project.model.objects)
        if (object->id().id == id)
            return *object;
    throw Error(SC_INVALID_ARGUMENT, "There is no object " + std::to_string(id) + " in this project.");
}

sc_status sc_project_create(sc_engine *engine, sc_project **project, sc_error *error)
{
    return guard(error, SC_INTERNAL_ERROR, [&] {
        require(__func__, engine, project);
        *project = new sc_project(*engine);
    });
}

void sc_project_destroy(sc_project *project)
{
    delete project;
}

sc_status sc_project_add_file(sc_project *project, const char *path, sc_error *error)
{
    return guard(error, SC_FILE_ERROR, [&] {
        require(__func__, project, path);
        Model loaded = read_file(path);
        if (loaded.objects.empty())
            throw Error(SC_FILE_ERROR, "There is no model in this file.");
        for (ModelObject *object : loaded.objects) {
            keep_geometry_only(*object);
            if (object->name.empty())
                object->name = fs::path(path).stem().string();
        }
        place(loaded, plate_center(project->engine)); // also gives instances to the objects that have none
        if (!has_usable_coordinates(loaded))
            throw Error(SC_FILE_ERROR, "This file is damaged: it has coordinates that are not numbers, or far too large.");
        for (const ModelObject *object : loaded.objects)
            project->model.add_object(*object);
    });
}

sc_status sc_project_objects_json(sc_project *project, char **out, sc_error *error)
{
    return guard(error, SC_INTERNAL_ERROR, [&] {
        require(__func__, project, out);
        json objects = json::array();
        for (const ModelObject *object : project->model.objects) {
            const Vec3d        size      = object->instance_bounding_box(0).size();
            const sc_placement placement = placement_of(*object);
            const Transform3d  matrix    = object->instances.front()->get_matrix();
            objects.push_back({{"id", object->id().id},
                               {"name", object->name},
                               {"instances", object->instances.size()},
                               {"triangles", object->facets_count()},
                               {"size", {size.x(), size.y(), size.z()}},
                               {"position", placement.position},
                               {"rotation", placement.rotation},
                               {"scale", placement.scale},
                               {"matrix", std::vector<double>(matrix.data(), matrix.data() + 16)}});
        }
        *out = core::to_c_json(objects);
    });
}

sc_status sc_project_object_place(sc_project *project, uint64_t object_id, const sc_placement *placement, sc_error *error)
{
    return guard(error, SC_INTERNAL_ERROR, [&] {
        require(__func__, project, placement);
        ModelObject &object = find_object(*project, object_id);
        for (int axis = 0; axis < 3; ++axis) {
            if (!std::isfinite(placement->position[axis]) || !std::isfinite(placement->rotation[axis]) ||
                !std::isfinite(placement->scale[axis]))
                throw Error(SC_INVALID_ARGUMENT, "Position, rotation and scale must be numbers.");
            if (placement->scale[axis] <= 0.)
                throw Error(SC_INVALID_ARGUMENT, "The scale must be more than 0.");
        }
        place_object(object, *placement);
    });
}

sc_status sc_project_remove_object(sc_project *project, uint64_t object_id, sc_error *error)
{
    return guard(error, SC_INTERNAL_ERROR, [&] {
        require(__func__, project);
        project->model.delete_object(&find_object(*project, object_id));
    });
}

sc_status sc_project_object_mesh(sc_project *project, uint64_t object_id, sc_mesh *mesh, sc_error *error)
{
    return guard(error, SC_INTERNAL_ERROR, [&] {
        require(__func__, project, mesh);
        const ModelObject   &object = find_object(*project, object_id);
        indexed_triangle_set its    = object.raw_indexed_triangle_set();
        its_transform(its, object.instances.front()->get_matrix());

        using Buffer = std::unique_ptr<void, decltype(&std::free)>;
        Buffer positions(std::malloc(its.vertices.size() * 3 * sizeof(float)), &std::free);
        Buffer indices(std::malloc(its.indices.size() * 3 * sizeof(uint32_t)), &std::free);
        if (!positions || !indices)
            throw std::bad_alloc();

        float *position = static_cast<float *>(positions.get());
        for (const stl_vertex &vertex : its.vertices)
            for (int axis = 0; axis < 3; ++axis)
                *position++ = vertex[axis];
        uint32_t *index = static_cast<uint32_t *>(indices.get());
        for (const stl_triangle_vertex_indices &triangle : its.indices)
            for (int corner = 0; corner < 3; ++corner)
                *index++ = uint32_t(triangle[corner]);

        mesh->vertex_count = its.vertices.size();
        mesh->index_count  = its.indices.size() * 3;
        mesh->positions    = static_cast<float *>(positions.release());
        mesh->indices      = static_cast<uint32_t *>(indices.release());
    });
}

void sc_mesh_clear(sc_mesh *mesh)
{
    if (mesh == nullptr)
        return;
    std::free(mesh->positions);
    std::free(mesh->indices);
    *mesh = {};
}
