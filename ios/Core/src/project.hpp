#pragma once

#include "common.hpp"

#include <libslic3r/Model.hpp>

#include <map>
#include <memory>

namespace core {

// What the file of an object says about it besides its shape. It waits here until someone takes it over.
struct FileObject
{
    Slic3r::Model  model; // only the object, with the same parts. The middle of the file's plate is at 0, 0.
    bool           has_places = false;
    nlohmann::json warnings   = nlohmann::json::array(); // settings that are left out
};

} // namespace core

using FileObjects = std::map<uint64_t, std::shared_ptr<const core::FileObject>>; // by ID of the object

struct sc_project
{
    explicit sc_project(sc_engine &engine);
    ~sc_project();
    sc_project(const sc_project &)            = delete;
    sc_project &operator=(const sc_project &) = delete;

    sc_engine    &engine;
    Slic3r::Model model;
    FileObjects   files;
};

struct sc_snapshot
{
    const Slic3r::Model model; // shares the meshes, which nobody changes
    const FileObjects   files;
    const size_t        removed_filaments; // how many the engine had removed by then
};

namespace core {

Slic3r::ModelObject &find_object(const Slic3r::Model &model, uint64_t id);
Slic3r::ModelObject &find_object(sc_project &project, uint64_t id);
Slic3r::ModelVolume &find_part(const Slic3r::ModelObject &object, uint64_t id);

// The point where the engine puts a single object.
Slic3r::Vec2d plate_center(const Slic3r::Pointfs &shape);

// Whether all points of the objects are where the engine can count with them.
bool has_usable_coordinates(const Slic3r::Model &model);

// Turns an object on the plate around its own centre and puts it down on the plate.
void turn_object(Slic3r::ModelObject &object, const Slic3r::Matrix3d &rotation);

void write_mesh(const indexed_triangle_set &its, sc_mesh &mesh);

// Puts down an object that floats, and lifts one that is below the plate. One that is sunk into the plate stays. Returns
// whether it floated.
bool put_on_plate(Slic3r::ModelObject &object);

} // namespace core
