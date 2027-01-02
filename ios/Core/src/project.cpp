// Models on the plate.
#include "project.hpp"
#include "calibration.hpp"
#include "engine.hpp"
#include "file_objects.hpp"
#include "layer_ranges.hpp"
#include "object_settings.hpp"
#include "parts.hpp"

#include <libslic3r/BuildVolume.hpp>
#include <libslic3r/TriangleMesh.hpp>

#include <boost/filesystem/path.hpp>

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

// Some damaged files have "nan", "inf" or 1e38 as a coordinate. The engine reads them, and crashes later.
bool core::is_usable(const Vec3d &point)
{
    return (point.array().abs() <= 1e7).all(); // 10 km. False for NaN.
}

bool core::has_usable_coordinates(const Model &model)
{
    for (const ModelObject *object : model.objects)
        for (const ModelVolume *volume : object->volumes)
            for (const ModelInstance *instance : object->instances) {
                const Transform3d matrix = instance->get_matrix() * volume->get_matrix();
                for (const stl_vertex &vertex : volume->mesh().its.vertices)
                    if (!is_usable(vertex.cast<double>()) || !is_usable(matrix * vertex.cast<double>()))
                        return false;
            }
    return true;
}

Vec2d core::plate_center(const Pointfs &shape)
{
    return BuildVolume(shape, 0., {}, {}).bed_center();
}

// Follows Plater::priv::load_model_objects(), so a single object ends up exactly where the desktop app puts it.
void core::place(Model &loaded, const Vec2d &center)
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

void core::describe_shape(const Transform3d &matrix, sc_placement &placement)
{
    const Geometry::Transformation shape(matrix);
    Vec3d                          rotation = shape.get_rotation();
    // Of the two ways to write a pose, the one with y between -90 and 90 degrees: 0, 0, -160 and not 180, 180, 20.
    if (std::abs(rotation.y()) > M_PI / 2.)
        rotation = {std::remainder(rotation.x() + M_PI, 2. * M_PI), std::copysign(M_PI, rotation.y()) - rotation.y(),
                    std::remainder(rotation.z() + M_PI, 2. * M_PI)};
    const Vec3d scale = shape.get_scaling_factor();
    for (int axis = 0; axis < 3; ++axis) {
        placement.rotation[axis] = Geometry::rad2deg(rotation[axis]) + 0.; // no "-0"
        placement.scale[axis]    = scale[axis];
    }
}

static sc_placement placement_of(const ModelObject &object)
{
    const ModelInstance &instance  = *object.instances.front();
    const Vec3d          centre    = pivot(object, instance);
    const double         height    = object.get_instance_min_z(0);
    sc_placement         placement = {{centre.x(), centre.y(), std::abs(height) < 1e-6 ? 0. : height}, {}, {}}; // without rounding errors
    core::describe_shape(instance.get_matrix(), placement);
    return placement;
}

bool core::same(const double (&a)[3], const double (&b)[3])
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
    const double       height     = object.auto_drop ? std::min(position[2], 0.) : position[2];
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

// Like GLCanvas3D::do_rotate() and do_scale() in the desktop app.
Transform3d core::reshaped(const Transform3d &old_matrix, const sc_placement &current, const sc_placement &wanted)
{
    Transform3d matrix = old_matrix;
    if (!same(wanted.rotation, current.rotation)) {
        Geometry::Transformation turned(matrix); // keeps scale and mirror
        turned.set_rotation(Vec3d(Geometry::deg2rad(wanted.rotation[0]), Geometry::deg2rad(wanted.rotation[1]),
                                  Geometry::deg2rad(wanted.rotation[2])));
        matrix = turned.get_matrix();
    }
    if (!same(wanted.scale, current.scale))
        for (int axis = 0; axis < 3; ++axis)
            matrix.linear().col(axis) *= wanted.scale[axis] / current.scale[axis];
    return matrix;
}

void core::check_placement(const sc_placement &placement)
{
    for (int axis = 0; axis < 3; ++axis) {
        if (!std::isfinite(placement.position[axis]) || !std::isfinite(placement.rotation[axis]) || !std::isfinite(placement.scale[axis]))
            throw Error(SC_INVALID_ARGUMENT, "Position, rotation and scale must be numbers.");
        if (placement.scale[axis] <= 0.)
            throw Error(SC_INVALID_ARGUMENT, "The scale must be more than 0.");
    }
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

bool core::put_on_plate(ModelObject &object)
{
    bool floated = false;
    for (size_t i = 0; i < object.instances.size(); ++i) {
        const double lowest = object.get_instance_min_z(i);
        if (lowest > 0. || object.get_instance_max_z(i) <= 0.)
            object.instances[i]->set_offset(Z, object.instances[i]->get_offset(Z) - lowest);
        floated |= lowest > SINKING_MIN_Z_THRESHOLD; // less is not worth telling
    }
    object.invalidate_bounding_box();
    return floated;
}

ModelObject &core::find_object(const Model &model, uint64_t id)
{
    for (ModelObject *object : model.objects)
        if (object->id().id == id)
            return *object;
    throw Error(SC_INVALID_ARGUMENT, "There is no object " + std::to_string(id) + " in this project.");
}

ModelVolume &core::find_part(const ModelObject &object, uint64_t id)
{
    for (ModelVolume *part : object.volumes)
        if (part->id().id == id)
            return *part;
    throw Error(SC_INVALID_ARGUMENT, "The object \"" + object.name + "\" has no part " + std::to_string(id) + ".");
}

sc_project::sc_project(sc_engine &engine) : engine(engine)
{
    engine.projects.insert(this);
}

sc_project::~sc_project()
{
    engine.projects.erase(this);
}

ModelObject &core::find_object(sc_project &project, uint64_t id)
{
    return find_object(project.model, id);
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

sc_status sc_project_add_file(sc_project *project, const char *path, int32_t plate, sc_error *error)
{
    return guard(error, SC_FILE_ERROR, [&] {
        require(__func__, project, path);
        core::refuse_calibration(*project, "Nothing can be added to");
        ConfigSubstitutionContext replaced(ForwardCompatibilitySubstitutionRule::Enable);
        Model                     loaded = core::read_model(path, plate, replaced);
        if (loaded.objects.empty())
            throw Error(SC_FILE_ERROR, "There is no model in this file.");
        for (ModelObject *object : loaded.objects)
            if (object->name.empty())
                object->name = fs::path(path).stem().string();
        std::vector<core::FileObject> files = core::split_off_settings(project->engine, path, plate, loaded, replaced);
        // This also gives instances to the objects that have none.
        core::place(loaded, core::plate_center(project->engine.presets.printers.get_edited_preset().config.option<ConfigOptionPoints>("printable_area")->values));
        if (!core::has_usable_coordinates(loaded))
            throw Error(SC_FILE_ERROR, "This file is damaged: it has coordinates that are not numbers, or far too large.");
        for (size_t i = 0; i < loaded.objects.size(); ++i) {
            const ModelObject *added = project->model.add_object(*loaded.objects[i]);
            if (i < files.size())
                project->files.emplace(added->id().id, std::make_shared<const core::FileObject>(std::move(files[i])));
        }
    });
}

sc_status sc_project_objects_json(sc_project *project, char **out, sc_error *error)
{
    return guard(error, SC_INTERNAL_ERROR, [&] {
        require(__func__, project, out);
        core::update_layer_range_ids(*project);
        json objects = json::array();
        for (const ModelObject *object : project->model.objects) {
            const Vec3d        size      = object->instance_bounding_box(0).size();
            const sc_placement placement = placement_of(*object);
            const Transform3d  matrix    = object->instances.front()->get_matrix();
            json               entry     = core::describe_settings(*project, *object);
            entry.update({{"id", object->id().id},
                               {"name", object->name},
                               {"instances", object->instances.size()},
                               {"triangles", object->facets_count()},
                               {"size", {size.x(), size.y(), size.z()}},
                               {"position", placement.position},
                               {"rotation", placement.rotation},
                               {"scale", placement.scale},
                               {"matrix", std::vector<double>(matrix.data(), matrix.data() + 16)},
                               {"file", core::describe_file(*project, *object)}});
            for (size_t i = 0; i < object->volumes.size(); ++i)
                entry["parts"][i].update(core::describe_place(*object, *object->volumes[i]));
            objects.push_back(std::move(entry));
        }
        *out = core::to_c_json(objects);
    });
}

sc_status sc_project_object_place(sc_project *project, uint64_t object_id, const sc_placement *placement, sc_error *error)
{
    return guard(error, SC_INTERNAL_ERROR, [&] {
        require(__func__, project, placement);
        ModelObject &object = find_object(*project, object_id);
        core::check_placement(*placement);
        pose_object(object, core::reshaped(object.instances.front()->get_matrix(), placement_of(object), *placement), placement->position);
    });
}

sc_status sc_project_remove_object(sc_project *project, uint64_t object_id, sc_error *error)
{
    return guard(error, SC_INTERNAL_ERROR, [&] {
        require(__func__, project);
        project->model.delete_object(&find_object(*project, object_id));
        project->files.erase(object_id);
    });
}

void core::write_mesh(const indexed_triangle_set &its, sc_mesh &mesh)
{
    using Buffer = std::unique_ptr<void, decltype(&std::free)>;
    Buffer positions(std::malloc(std::max<size_t>(its.vertices.size() * 3 * sizeof(float), 1)), &std::free);
    Buffer indices(std::malloc(std::max<size_t>(its.indices.size() * 3 * sizeof(uint32_t), 1)), &std::free);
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

    mesh.vertex_count = its.vertices.size();
    mesh.index_count  = its.indices.size() * 3;
    mesh.positions    = static_cast<float *>(positions.release());
    mesh.indices      = static_cast<uint32_t *>(indices.release());
}

// Copies of a model have the same IDs and share the meshes.

sc_status sc_project_snapshot_take(sc_project *project, sc_snapshot **snapshot, sc_error *error)
{
    return guard(error, SC_INTERNAL_ERROR, [&] {
        require(__func__, project, snapshot);
        core::update_layer_range_ids(*project); // so that they are the same after restoring
        *snapshot = new sc_snapshot{project->model, project->files, project->layer_range_ids, project->engine.removed_filaments.size(),
                                    project->plate};
    });
}

sc_status sc_project_snapshot_restore(sc_project *project, const sc_snapshot *snapshot, sc_error *error)
{
    return guard(error, SC_INTERNAL_ERROR, [&] {
        require(__func__, project, snapshot);
        const sc_engine &engine = project->engine;
        Model            model  = snapshot->model;
        auto             files  = snapshot->files;
        auto             ids    = snapshot->layer_range_ids;
        core::Plate      plate  = snapshot->plate;
        for (size_t i = snapshot->removed_filaments; i < engine.removed_filaments.size(); ++i)
            core::forget_filament(plate, engine.removed_filaments[i]);
        core::fit_filaments(plate, engine.presets.filament_presets.size());
        for (ModelObject *object : model.objects) {
            for (size_t i = snapshot->removed_filaments; i < engine.removed_filaments.size(); ++i)
                core::forget_filament(*object, engine.removed_filaments[i]);
            core::fit_filaments(*object, engine.presets.filament_presets.size());
        }
        project->model           = std::move(model); // cannot fail halfway
        project->files           = std::move(files);
        project->layer_range_ids = std::move(ids);
        project->plate           = std::move(plate);
    });
}

void sc_snapshot_destroy(sc_snapshot *snapshot)
{
    delete snapshot;
}

sc_status sc_project_object_mesh(sc_project *project, uint64_t object_id, sc_mesh *mesh, sc_error *error)
{
    return guard(error, SC_INTERNAL_ERROR, [&] {
        require(__func__, project, mesh);
        const ModelObject   &object = find_object(*project, object_id);
        indexed_triangle_set its    = object.raw_indexed_triangle_set();
        its_transform(its, object.instances.front()->get_matrix());
        core::write_mesh(its, *mesh);
    });
}

sc_status sc_project_part_mesh(sc_project *project, uint64_t object_id, uint64_t part_id, sc_mesh *mesh, sc_error *error)
{
    return guard(error, SC_INTERNAL_ERROR, [&] {
        require(__func__, project, mesh);
        const ModelObject   &object = find_object(*project, object_id);
        const ModelVolume   &part   = core::find_part(object, part_id);
        indexed_triangle_set its    = part.mesh().its;
        its_transform(its, object.instances.front()->get_matrix() * part.get_matrix());
        core::write_mesh(its, *mesh);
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
