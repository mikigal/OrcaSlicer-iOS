// Adding, changing and removing parts of an object, like "Add Part", "Add Modifier" and so on in the desktop app. See
// load_generic_subobject(), load_modifier(), set_volume_type() and del_subobject_from_object() in GUI_ObjectList.cpp.
#include "parts.hpp"
#include "engine.hpp"
#include "file_objects.hpp"
#include "object_settings.hpp"

#include <libslic3r/TriangleMesh.hpp>

#include <boost/algorithm/string/predicate.hpp>
#include <boost/algorithm/string/trim.hpp>
#include <boost/filesystem/path.hpp>

#include <algorithm>
#include <cmath>
#include <iterator>

using namespace Slic3r;
namespace fs = boost::filesystem;
using core::Error;
using core::guard;
using core::require;
using nlohmann::json;

// --- Places ----------------------------------------------------------------------------------------------------------

static Transform3d plate_matrix(const ModelObject &object, const ModelVolume &part)
{
    return object.instances.front()->get_matrix() * part.get_matrix();
}

// The point a part is turned around, in its own coordinates.
static Vec3d centre_of(const ModelVolume &part)
{
    return part.mesh().bounding_box().center();
}

// The box around a part whose mesh is moved by this matrix.
static BoundingBoxf3 box_of(const ModelVolume &part, const Transform3d &matrix)
{
    const std::shared_ptr<const TriangleMesh> &hull = part.get_convex_hull_shared_ptr(); // has far fewer corners; a flat part has none
    return (hull == nullptr || hull->empty() ? part.mesh() : *hull).transformed_bounding_box(matrix);
}

static sc_placement placement_of(const ModelVolume &part, const Transform3d &matrix)
{
    const Vec3d  centre    = matrix * centre_of(part);
    sc_placement placement = {{centre.x(), centre.y(), centre.z()}, {}, {}};
    core::describe_shape(matrix, placement);
    return placement;
}

json core::describe_place(const ModelObject &object, const ModelVolume &part)
{
    const Transform3d  matrix    = plate_matrix(object, part);
    const sc_placement placement = placement_of(part, matrix);
    const Vec3d        size      = box_of(part, matrix).size();
    return {{"size", {size.x(), size.y(), size.z()}},
            {"position", placement.position},
            {"rotation", placement.rotation},
            {"scale", placement.scale},
            {"matrix", std::vector<double>(matrix.data(), matrix.data() + 16)}};
}

static void check_coordinates(const ModelVolume &part, const Transform3d &matrix)
{
    const BoundingBoxf3 box = box_of(part, matrix);
    if (!core::is_usable(box.min) || !core::is_usable(box.max))
        throw Error(SC_INVALID_ARGUMENT, "The part would be far too large, or too far away.");
}

// After its printed parts have changed, an object that floats goes down on the plate, as sc_project_object_place() does it.
static void put_down(ModelObject &object)
{
    object.invalidate_bounding_box();
    if (object.auto_drop)
        core::put_on_plate(object);
}

// --- Shapes ----------------------------------------------------------------------------------------------------------

// As in the desktop app, which has a tenth of the plate as the size of everything.
static std::vector<double> default_size(sc_engine &engine, sc_shape shape)
{
    core::require_printer(engine);
    const Vec2d  plate = BoundingBoxf(engine.presets.printers.get_edited_preset().config.option<ConfigOptionPoints>("printable_area")->values).size();
    const double side  = 0.1 * std::max(plate.x(), plate.y());
    switch (shape) {
    case SC_SHAPE_CUBE: return {side, side, side};
    case SC_SHAPE_CYLINDER:
    case SC_SHAPE_CONE: return {side, side};
    case SC_SHAPE_SPHERE: return {side};
    case SC_SHAPE_DISC: return {side, 0.2};
    case SC_SHAPE_TORUS: return {0.75 * side, 0.25 * side};
    case SC_SHAPE_SLAB: return {};
    }
    throw Error(SC_INVALID_ARGUMENT, "There is no such shape.");
}

// In radians. Keeps the edges of a circle within 0.002 mm of it, as primitive_angle_step().
static double angle_step(double radius)
{
    return std::clamp(2. * std::acos(1. - std::min(1., 0.002 / radius)), 2. * M_PI / 720., 2. * M_PI / 16.);
}

// As create_mesh(). `box` is the one around the object.
static indexed_triangle_set mesh_of(sc_shape shape, const std::vector<double> &size, const BoundingBoxf3 &box)
{
    const double radius = size.empty() ? 0. : size[0] / 2.;
    switch (shape) {
    case SC_SHAPE_CUBE: return its_make_cube(size[0], size[1], size[2]);
    case SC_SHAPE_CYLINDER:
    case SC_SHAPE_DISC: return its_make_cylinder(radius, size[1], angle_step(radius));
    case SC_SHAPE_SPHERE: return its_make_sphere(radius, angle_step(radius));
    case SC_SHAPE_CONE: return its_make_cone(radius, size[1], angle_step(radius));
    case SC_SHAPE_TORUS: {
        const double tube = size[1] / 2.;
        return its_make_torus(radius + tube, tube, angle_step(radius + 2. * tube), angle_step(tube));
    }
    case SC_SHAPE_SLAB: break;
    }
    return its_make_cube(1.5 * box.size().x(), 1.5 * box.size().y(), 0.5 * box.size().z());
}

static const char *name_of(sc_shape shape)
{
    switch (shape) {
    case SC_SHAPE_CUBE: return "Generic-Cube";
    case SC_SHAPE_CYLINDER: return "Generic-Cylinder";
    case SC_SHAPE_SPHERE: return "Generic-Sphere";
    case SC_SHAPE_CONE: return "Generic-Cone";
    case SC_SHAPE_DISC: return "Generic-Disc";
    case SC_SHAPE_TORUS: return "Generic-Torus";
    case SC_SHAPE_SLAB: break;
    }
    return "Generic-Slab";
}

// --- Adding ----------------------------------------------------------------------------------------------------------

static ModelVolumeType engine_type(sc_part_type type)
{
    switch (type) {
    case SC_PART_PRINTED: return ModelVolumeType::MODEL_PART;
    case SC_PART_NEGATIVE: return ModelVolumeType::NEGATIVE_VOLUME;
    case SC_PART_MODIFIER: return ModelVolumeType::PARAMETER_MODIFIER;
    case SC_PART_SUPPORT_BLOCKER: return ModelVolumeType::SUPPORT_BLOCKER;
    case SC_PART_SUPPORT_ENFORCER: return ModelVolumeType::SUPPORT_ENFORCER;
    }
    throw Error(SC_INVALID_ARGUMENT, "There is no such type of part.");
}

// Upright on the plate, with the middle of its box here.
static void stand(const ModelObject &object, ModelVolume &part, const Vec3d &centre)
{
    const Transform3d to_object = object.instances.front()->get_matrix().inverse();
    Transform3d       matrix    = Transform3d::Identity();
    matrix.linear()             = to_object.linear();
    matrix.translation()        = to_object * centre - matrix.linear() * centre_of(part);
    part.set_transformation(Geometry::Transformation(matrix));
}

// Behind its right edge, at its front and its bottom, so that it can be seen and dragged.
static Vec3d beside(const BoundingBoxf3 &object, const ModelVolume &part)
{
    return Vec3d(object.max.x(), object.min.y(), object.min.z()) + part.mesh().bounding_box().size() / 2.;
}

// Puts the changed objects into the project, and nothing when it fails. The file of the object does not fit its parts any more.
static void commit(sc_project &project, Model &changed, ModelObject &object, bool is_printed)
{
    object.sort_volumes(true); // the engine needs a printed part first
    object.invalidate_cut();   // only the desktop app could use it, to find the other half
    if (is_printed)
        put_down(object);
    project.files.erase(object.id().id);
    project.model = std::move(changed);
}

sc_status sc_project_shape_size(sc_project *project, sc_shape shape, double size[3], sc_error *error)
{
    return guard(error, SC_INTERNAL_ERROR, [&] {
        require(__func__, project, size);
        std::vector<double> numbers = default_size(project->engine, shape);
        numbers.resize(3, 0.);
        std::copy(numbers.begin(), numbers.end(), size);
    });
}

sc_status sc_project_part_add_shape(sc_project *project, uint64_t object_id, sc_part_type type, sc_shape shape, const double *size,
                                    uint64_t *part_id, sc_error *error)
{
    return guard(error, SC_INTERNAL_ERROR, [&] {
        require(__func__, project, part_id);
        const ModelVolumeType volume_type = engine_type(type);
        Model                 changed     = project->model; // so that a failure leaves the project as it was
        ModelObject          &object      = core::find_object(changed, object_id);
        std::vector<double>   numbers     = default_size(project->engine, shape);
        if (size != nullptr)
            std::copy(size, size + numbers.size(), numbers.begin());
        if (!std::all_of(numbers.begin(), numbers.end(), [](double number) { return number >= 0.001 && number <= 10000.; })) // false for NaN
            throw Error(SC_INVALID_ARGUMENT, "The size must be between 0.001 and 10000 mm.");

        const BoundingBoxf3 box  = object.instance_bounding_box(0); // without the new part
        ModelVolume        &part = *object.add_volume(TriangleMesh(mesh_of(shape, numbers, box)), volume_type);
        part.name                           = name_of(shape);
        part.source.is_from_builtin_objects = true;
        Vec3d centre                        = beside(box, part);
        if (shape == SC_SHAPE_SLAB) // around the origin of the object, from its bottom
            centre.head<2>() = to_2d(object.instances.front()->get_offset());
        stand(object, part, centre);
        check_coordinates(part, plate_matrix(object, part));
        const uint64_t id = part.id().id;
        commit(*project, changed, object, part.is_model_part());
        *part_id = id;
    });
}

sc_status sc_project_part_add_file(sc_project *project, uint64_t object_id, sc_part_type type, const char *path, uint64_t *part_id, sc_error *error)
{
    return guard(error, SC_FILE_ERROR, [&] {
        require(__func__, project, path, part_id);
        const ModelVolumeType volume_type = engine_type(type);
        Model                 changed     = project->model;
        ModelObject          &object      = core::find_object(changed, object_id);

        ConfigSubstitutionContext replaced(ForwardCompatibilitySubstitutionRule::Enable);
        Model                     loaded = core::read_model(path, 0, replaced);
        loaded.add_default_instances();
        if (!core::has_usable_coordinates(loaded))
            throw Error(SC_FILE_ERROR, "This file is damaged: it has coordinates that are not numbers, or far too large.");
        TriangleMesh mesh = loaded.mesh(); // of all printed parts
        if (mesh.empty())
            throw Error(SC_FILE_ERROR, "There is no model in this file.");

        // The point of a file's coordinates that is now the origin of the part. An object that was split or cut does not know its own.
        const auto          found   = std::find_if(object.volumes.begin(), object.volumes.end(),
                                                   [](const ModelVolume *volume) { return !volume->source.input_file.empty(); });
        const ModelVolume  *first   = found == object.volumes.end() ? nullptr : *found;
        const bool          is_one  = loaded.objects.size() == 1 && loaded.objects.front()->volumes.size() == 1;
        const bool          fits    = first != nullptr && (is_one || !boost::algorithm::iends_with(path, ".3mf"));
        const BoundingBoxf3 box     = object.instance_bounding_box(0);
        ModelVolume        &part    = *object.add_volume(std::move(mesh), volume_type);
        part.name                   = fs::path(path).filename().string();
        part.source.input_file      = path;
        if (is_one) // a 3MF project keeps it
            part.source.mesh_offset = loaded.objects.front()->volumes.front()->source.mesh_offset;
        if (fits)
            part.set_transformation(Geometry::Transformation(
                first->get_matrix() * Geometry::translation_transform(part.source.mesh_offset - first->source.mesh_offset)));
        else
            stand(object, part, beside(box, part));
        check_coordinates(part, plate_matrix(object, part));
        const uint64_t id = part.id().id;
        commit(*project, changed, object, part.is_model_part());
        *part_id = id;
    });
}

// --- Changing --------------------------------------------------------------------------------------------------------

sc_status sc_project_part_place(sc_project *project, uint64_t object_id, uint64_t part_id, const sc_placement *placement, sc_error *error)
{
    return guard(error, SC_INTERNAL_ERROR, [&] {
        require(__func__, project, placement);
        ModelObject &object = core::find_object(*project, object_id);
        ModelVolume &part   = core::find_part(object, part_id);
        core::check_placement(*placement);

        const Transform3d  to_plate = object.instances.front()->get_matrix(), old_matrix = plate_matrix(object, part);
        const sc_placement current  = placement_of(part, old_matrix);
        const Transform3d  shape    = core::reshaped(old_matrix, current, *placement);
        const bool         reshape  = shape.linear() != old_matrix.linear();
        if (!reshape && core::same(placement->position, current.position))
            return;
        Transform3d matrix = part.get_matrix();
        if (reshape)
            matrix.linear() = to_plate.linear().inverse() * shape.linear();
        matrix.translation() = to_plate.inverse() * Vec3d(placement->position[0], placement->position[1], placement->position[2]) -
                               matrix.linear() * centre_of(part);
        check_coordinates(part, to_plate * matrix);
        part.set_transformation(Geometry::Transformation(matrix));
        if (part.is_model_part())
            put_down(object);
    });
}

sc_status sc_project_part_set_type(sc_project *project, uint64_t object_id, uint64_t part_id, sc_part_type type, sc_error *error)
{
    return guard(error, SC_INTERNAL_ERROR, [&] {
        require(__func__, project);
        const ModelVolumeType volume_type = engine_type(type);
        Model                 changed     = project->model;
        ModelObject          &object      = core::find_object(changed, object_id);
        ModelVolume          &part        = core::find_part(object, part_id);
        if (part.type() == volume_type)
            return;
        if (part.is_model_part() && object.parts_count() == 1)
            throw Error(SC_INVALID_ARGUMENT, "The type of the last printed part of an object cannot be changed.");
        // The desktop app cannot edit such a text any more.
        if ((part.is_text() || part.is_svg()) && (type == SC_PART_SUPPORT_BLOCKER || type == SC_PART_SUPPORT_ENFORCER))
            throw Error(SC_UNSUPPORTED, "A text or a drawing cannot place supports.");
        const bool is_printed = part.is_model_part() || volume_type == ModelVolumeType::MODEL_PART;
        part.set_type(volume_type);
        commit(*project, changed, object, is_printed);
    });
}

sc_status sc_project_part_remove(sc_project *project, uint64_t object_id, uint64_t part_id, sc_error *error)
{
    return guard(error, SC_INTERNAL_ERROR, [&] {
        require(__func__, project);
        Model        changed = project->model;
        ModelObject &object  = core::find_object(changed, object_id);
        ModelVolume &part    = core::find_part(object, part_id);
        if (part.is_model_part() && object.parts_count() == 1)
            throw Error(SC_INVALID_ARGUMENT, "The last printed part of an object cannot be removed.");
        const bool is_printed = part.is_model_part();
        // ModelObject::delete_volume() gives the last part that is left another ID, and the object another place.
        ModelVolumePtrs others;
        std::copy_if(object.volumes.begin(), object.volumes.end(), std::back_inserter(others), [&part](const ModelVolume *volume) { return volume != &part; });
        object.volumes = {&part};
        object.clear_volumes();
        object.volumes = std::move(others);
        if (object.volumes.size() == 1)
            core::give_settings_to_object(object, *object.volumes.front());
        commit(*project, changed, object, is_printed);
    });
}

sc_status sc_project_rename(sc_project *project, uint64_t object_id, uint64_t part_id, const char *name, sc_error *error)
{
    return guard(error, SC_INTERNAL_ERROR, [&] {
        require(__func__, project, name);
        ModelObject      &object = core::find_object(*project, object_id);
        ModelVolume      *part   = part_id == 0 ? nullptr : &core::find_part(object, part_id);
        const std::string wanted = boost::algorithm::trim_copy(std::string(name));
        if (wanted.empty())
            throw Error(SC_VALIDATION_ERROR, "The name is empty.");
        // As Plater::has_illegal_filename_characters(). A new line would end a comment in the G-code.
        if (wanted.find_first_of("<>:/\\|?*\"") != std::string::npos ||
            std::any_of(wanted.begin(), wanted.end(), [](unsigned char c) { return c < 0x20 || c == 0x7f; }))
            throw Error(SC_VALIDATION_ERROR, "A name cannot have these characters: <>:/\\|?*\"");
        if (part == nullptr || object.volumes.size() == 1)
            object.name = wanted;
        if (part == nullptr && object.volumes.size() == 1)
            part = object.volumes.front();
        if (part != nullptr)
            part->name = wanted;
    });
}
