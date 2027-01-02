// Several projects are the plates of one in the desktop app. These functions take objects from one to another.
#include "engine.hpp"
#include "layer_ranges.hpp"
#include "project.hpp"

#include <libslic3r/Model.hpp>

#include <algorithm>
#include <memory>
#include <set>

using namespace Slic3r;
using core::Error;
using core::find_object;
using core::guard;
using core::require;

static void require_same_engine(const sc_project &project, const sc_project &target)
{
    if (&project.engine != &target.engine)
        throw Error(SC_INVALID_ARGUMENT, "The two projects belong to different engines.");
}

static void collect_ids(const ModelObject &object, std::set<size_t> &ids)
{
    ids.insert(object.id().id);
    for (const ModelVolume *part : object.volumes)
        ids.insert(part->id().id);
    for (const ModelInstance *instance : object.instances)
        ids.insert(instance->id().id);
}

// After undo, an object can be in the project it came from and in the other one.
static bool share_ids(const Model &model, const ModelObject &object)
{
    std::set<size_t> ids, known;
    collect_ids(object, ids);
    for (const ModelObject *other : model.objects)
        collect_ids(*other, known);
    return std::any_of(ids.begin(), ids.end(), [&known](size_t id) { return known.count(id) != 0; });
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
        require_same_engine(*project, *target);
        if (project == target)
            throw Error(SC_INVALID_ARGUMENT, "The object is on this plate already.");
        ModelObject &object = find_object(*project, object_id);
        if (share_ids(target->model, object)) {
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
        require_same_engine(*project, *target);
        *copy_id = add_copy(find_object(*project, object_id), project->files, *target).id().id;
    });
}
