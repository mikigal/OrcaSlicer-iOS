// Several projects are the plates of one in the desktop app. These functions take objects from one to another.
#include "calibration.hpp"
#include "engine.hpp"
#include "layer_ranges.hpp"
#include "project.hpp"

#include <libslic3r/Model.hpp>

#include <algorithm>
#include <memory>

using namespace Slic3r;
using core::Error;
using core::find_object;
using core::guard;
using core::require;

// After undo, an object can be in the project it came from and in the other one. Its parts then have the same IDs too, and never
// without the object: whatever makes a new object gives new IDs to all of it.
static bool has_object(const Model &model, uint64_t id)
{
    return std::any_of(model.objects.begin(), model.objects.end(), [id](const ModelObject *object) { return object->id().id == id; });
}

// A calibration needs its own models and settings, and other objects would get those settings.
static void refuse_calibrations(const sc_project &project, const sc_project &target)
{
    core::refuse_calibration(project, "Objects cannot be taken from");
    core::refuse_calibration(target, "Nothing can be added to");
}

// Adds a copy with new IDs, and what the file says about the object.
static ModelObject &add_copy(const ModelObject &object, const FileObjects &files, sc_project &target)
{
    ModelObject &copy = *target.model.add_object(object);
    try {
        if (const auto file = files.find(object.id().id); file != files.end())
            target.files.emplace(copy.id().id, std::shared_ptr(file->second));
    } catch (...) {
        target.model.delete_object(&copy);
        throw;
    }
    return copy;
}

sc_status sc_project_object_move(sc_project *project, uint64_t object_id, sc_project *target, uint64_t *moved_id, sc_error *error)
{
    return guard(error, SC_INTERNAL_ERROR, [&] {
        require(__func__, project, target, moved_id);
        if (project == target)
            throw Error(SC_INVALID_ARGUMENT, "The object is on this plate already.");
        refuse_calibrations(*project, *target);
        ModelObject &object = find_object(*project, object_id);
        if (has_object(target->model, object_id)) {
            *moved_id = add_copy(object, project->files, *target).id().id;
            project->model.delete_object(&object);
            project->files.erase(object_id);
            return;
        }
        ModelObjectPtrs &from = project->model.objects, &to = target->model.objects;
        to.reserve(to.size() + 1);
        core::update_layer_range_ids(*project);
        target->files.erase(object_id);
        target->layer_range_ids.erase(object_id);
        target->files.insert(project->files.extract(object_id)); // from here on, nothing fails
        target->layer_range_ids.insert(project->layer_range_ids.extract(object_id));
        to.push_back(&object);
        from.erase(std::find(from.begin(), from.end(), &object));
        Model whole   = std::move(target->model); // tells its objects where they are
        target->model = std::move(whole);
        *moved_id     = object_id;
    });
}

sc_status sc_project_object_copy(sc_project *project, uint64_t object_id, sc_project *target, uint64_t *copy_id, sc_error *error)
{
    return guard(error, SC_INTERNAL_ERROR, [&] {
        require(__func__, project, target, copy_id);
        refuse_calibrations(*project, *target);
        *copy_id = add_copy(find_object(*project, object_id), project->files, *target).id().id;
    });
}
