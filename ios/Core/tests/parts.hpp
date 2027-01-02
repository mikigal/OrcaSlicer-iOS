// Objects with parts, settings and painting, which the contract can only read from files. So these look behind the contract.
#pragma once

#include "../src/project.hpp"
#include "support.hpp"

#include <libslic3r/Model.hpp>
#include <libslic3r/TriangleMesh.hpp>
#include <libslic3r/TriangleSelector.hpp>

#include <catch2/catch_test_macros.hpp>

using Slic3r::EnforcerBlockerType;
using Slic3r::FacetsAnnotation;
using Slic3r::ModelObject;
using Slic3r::ModelVolume;
using Slic3r::ModelVolumeType;

// The settings and filaments of an object through the contract. `part` is the position in the list of parts, or -1 for the object.
struct Settings
{
    explicit Settings(Project &project, size_t object = 0, int part = -1) : project(project), object(object), part(part) {}

    uint64_t object_id() { return project.objects().at(object)["id"]; }
    uint64_t part_id() { return part < 0 ? 0 : project.objects().at(object)["parts"].at(size_t(part))["id"].get<uint64_t>(); }

    nlohmann::json json()
    {
        return engine().json([this](char **out, sc_error *e) { return sc_project_settings_json(project.handle, object_id(), part_id(), out, e); });
    }
    nlohmann::json rules()
    {
        return engine().json([this](char **out, sc_error *e) { return sc_project_setting_rules_json(project.handle, object_id(), part_id(), out, e); });
    }
    nlohmann::json value(const std::string &key) { return json()["values"].at(key); }
    sc_status      set(const std::string &key, const nlohmann::json &value)
    {
        return sc_project_setting_set(project.handle, object_id(), part_id(), key.c_str(), value.dump().c_str(), engine().error.out());
    }
    sc_status reset(const char *key = nullptr)
    {
        return sc_project_setting_reset(project.handle, object_id(), part_id(), key, engine().error.out());
    }
    sc_status filament(int32_t slot) { return sc_project_filament_set(project.handle, object_id(), part_id(), slot, engine().error.out()); }

    Engine  &engine() { return project.engine; }
    Project &project;
    size_t   object;
    int      part;
};

// A step of undo.
struct Snapshot
{
    explicit Snapshot(Project &project) : project(project)
    {
        REQUIRE(sc_project_snapshot_take(project.handle, &handle, project.engine.error.out()) == SC_OK);
    }
    ~Snapshot() { sc_snapshot_destroy(handle); }
    void         restore() { REQUIRE(sc_project_snapshot_restore(project.handle, handle, project.engine.error.out()) == SC_OK); }
    Project     &project;
    sc_snapshot *handle = nullptr;
};

inline ModelObject &model_of(Project &project, size_t object = 0)
{
    return *project.handle->model.objects.at(object);
}

// Adds a box whose centre is this far from that of the object.
inline ModelVolume &add_box(ModelObject &object, ModelVolumeType type, const Slic3r::Vec3d &size, const Slic3r::Vec3d &centre = {0, 0, 0})
{
    Slic3r::TriangleMesh mesh = Slic3r::make_cube(size.x(), size.y(), size.z());
    mesh.translate((-size / 2.).cast<float>());
    ModelVolume &part = *object.add_volume(std::move(mesh), type, false);
    part.name         = "box";
    part.set_offset(object.volumes.front()->get_offset() + object.volumes.front()->mesh().bounding_box().center() + centre);
    object.invalidate_bounding_box();
    return part;
}

// Paints every second triangle, each with the next of these.
inline void paint(ModelVolume &part, FacetsAnnotation ModelVolume::*facets, const std::vector<int> &states)
{
    Slic3r::TriangleSelector selector(part.mesh());
    for (size_t i = 0; 2 * i < part.mesh().facets_count(); ++i)
        selector.set_facet(int(2 * i), EnforcerBlockerType(states[i % states.size()]));
    REQUIRE((part.*facets).set(selector));
}

// The numbers of the filaments a part is painted with, from 1.
inline std::vector<int> painted_filaments(const ModelVolume &part)
{
    std::vector<indexed_triangle_set> triangles;
    part.mmu_segmentation_facets.get_facets(part, triangles);
    std::vector<int> used;
    for (size_t state = 1; state < triangles.size(); ++state)
        if (!triangles[state].indices.empty())
            used.push_back(int(state));
    return used;
}

// What a slice needs: the time, and the length of each filament.
inline nlohmann::json slice_summary(Project &project)
{
    Slice           slice(project);
    const sc_status status = slice.started == SC_OK ? slice.wait() : slice.started;
    INFO(project.engine.error.message());
    REQUIRE(status == SC_OK);
    return slice.summary();
}

inline std::vector<int> used_slots(const nlohmann::json &summary)
{
    std::vector<int> slots;
    for (const nlohmann::json &filament : summary["filaments"])
        slots.push_back(filament["slot"]);
    return slots;
}
