// Splitting an object into the pieces that do not hang together, like "Split to objects" and "Split to parts" in the desktop
// app: Plater::priv::split_object() and ObjectList::split().
#include "project.hpp"

#include <libslic3r/TriangleMesh.hpp>

#include <algorithm>

using namespace Slic3r;
using core::guard;
using core::require;
using nlohmann::json;

// ModelVolume::split() puts the pieces where they belong only when the part is not rotated and not scaled inside its object.
static void bake_rotation_and_scale(ModelVolume &part)
{
    Transform3d shape = part.get_matrix();
    shape.translation().setZero();
    TriangleMesh mesh = part.mesh();
    mesh.transform(shape, true);
    part.set_mesh(std::move(mesh));
    part.set_transformation(Geometry::translation_transform(part.get_offset()));
    part.calculate_convex_hull();
}

// Puts one part for each piece in the place of this one. Returns false when there is only one piece.
static bool split_part(ModelVolume &part)
{
    if (!part.get_matrix().linear().isIdentity()) {
        if (!part.is_splittable())
            return false;
        bake_rotation_and_scale(part);
    }
    ModelObject &object  = *part.get_object();
    const bool   follows = !part.config.has("extruder") || part.config.extruder() == 0;
    const size_t first   = std::find(object.volumes.begin(), object.volumes.end(), &part) - object.volumes.begin();
    const size_t count   = part.split(0, false);
    for (size_t i = first; count > 1 && i < first + count; ++i) // the engine forgets the text, but a piece of a drawing is not one either
        object.volumes[i]->emboss_shape.reset();
    if (follows && count > 1) // the engine writes down the filament of the object, which a person can change later
        for (size_t i = first; i < first + count; ++i)
            object.volumes[i]->config.erase("extruder");
    return count > 1;
}

// Like ModelObject::split(), for the pieces of a part that is split already. That function also looks for the outer faces of the
// object, with rays 1 mm apart in the object's own coordinates. Only desktop programs could read the marks it leaves, and for a
// model that is drawn 20 m large it takes hours.
static ModelObject *object_of_part(Model &model, const ModelObject &source, const ModelVolume &part, const std::string &name)
{
    ModelObject *object = model.add_object();
    object->name        = name;
    object->config.assign_config(source.config);
    object->config.apply(part.config, true);
    if (part.config.has("extruder") && part.config.extruder() == 0) // it has that of its object
        object->config.set("extruder", source.config.extruder());
    ModelVolume *volume = object->add_volume(part);
    volume->config.reset(); // is in the object now
    volume->source = ModelVolume::Source();
    if (volume->is_text()) // as in the desktop app, which keeps a drawing
        volume->emboss_shape.reset();
    volume->text_configuration.reset();
    for (const ModelInstance *instance : source.instances) {
        ModelInstance *copy = object->add_instance(*instance);
        copy->set_offset(copy->get_matrix() * part.get_offset());
    }
    volume->set_offset(Vec3d::Zero());
    return object;
}

// Empty when there is nothing to split.
static ModelObjectPtrs split_to_objects(Model &model, const ModelObject &object)
{
    Model        pieces; // with IDs of their own
    ModelObject &source   = *pieces.add_object(object);
    const bool   one_part = source.volumes.size() == 1;
    if (one_part)
        split_part(*source.volumes.front());
    std::vector<const ModelVolume *> parts;
    for (const ModelVolume *volume : source.volumes)
        if (volume->is_model_part() && volume->mesh().facets_count() > 2)
            parts.push_back(volume);
    if (parts.size() < 2)
        return {};

    ModelObjectPtrs objects;
    for (const ModelVolume *part : parts) {
        const std::string numbered = object.name + "_" + std::to_string(objects.size() + 1);
        objects.push_back(object_of_part(model, source, *part, one_part || part->name.empty() ? numbered : part->name));
    }
    return objects;
}

sc_status sc_project_split_to_objects(sc_project *project, uint64_t object_id, char **out, sc_error *error)
{
    return guard(error, SC_INTERNAL_ERROR, [&] {
        require(__func__, project, out);
        Model        changed = project->model; // so that a failure leaves the project as it was
        ModelObject &object  = core::find_object(changed, object_id);
        json         objects = json::array(), dropped = json::array();
        for (ModelObject *piece : split_to_objects(changed, object)) {
            objects.push_back(piece->id().id);
            if (core::put_on_plate(*piece))
                dropped.push_back(piece->id().id);
        }
        char *result = core::to_c_json({{"objects", objects}, {"dropped", dropped}});
        if (!objects.empty()) {
            changed.delete_object(&object);
            project->model = std::move(changed);
            project->files.erase(object_id);
        }
        *out = result;
    });
}

sc_status sc_project_split_to_parts(sc_project *project, uint64_t object_id, size_t *part_count, sc_error *error)
{
    return guard(error, SC_INTERNAL_ERROR, [&] {
        require(__func__, project, part_count);
        Model                 changed = project->model;
        ModelObject          &object  = core::find_object(changed, object_id);
        const ModelVolumePtrs parts   = object.volumes;
        bool                  split   = false;
        for (ModelVolume *part : parts)
            if (part->is_model_part())
                split |= split_part(*part);
        *part_count = split ? object.parts_count() : 0;
        if (split) {
            object.invalidate_bounding_box();
            project->model = std::move(changed);
            project->files.erase(object_id);
        }
    });
}
