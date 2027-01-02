#pragma once

#include "common.hpp"
#include "plate_settings.hpp"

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
// By ID of the object. The engine only knows a range of layers by its limits, which a person can change.
using LayerRangeIds = std::map<uint64_t, std::map<Slic3r::t_layer_height_range, uint64_t>>;

struct sc_project
{
    explicit sc_project(sc_engine &engine);
    ~sc_project();
    sc_project(const sc_project &)            = delete;
    sc_project &operator=(const sc_project &) = delete;

    sc_engine    &engine;
    Slic3r::Model model;
    FileObjects   files;
    LayerRangeIds layer_range_ids; // can be out of date, see core::update_layer_range_ids()
    core::Plate   plate;
};

struct sc_snapshot
{
    const Slic3r::Model model; // shares the meshes, which nobody changes
    const FileObjects   files;
    const LayerRangeIds layer_range_ids;
    const size_t        removed_filaments; // how many the engine had removed by then
    const core::Plate   plate;
};

namespace core {

Slic3r::ModelObject &find_object(const Slic3r::Model &model, uint64_t id);
Slic3r::ModelObject &find_object(sc_project &project, uint64_t id);
Slic3r::ModelVolume &find_part(const Slic3r::ModelObject &object, uint64_t id);

// The point where the engine puts a single object.
Slic3r::Vec2d plate_center(const Slic3r::Pointfs &shape);

// Puts what was read from a file in the middle of the plate. Gives instances to the objects that have none.
void place(Slic3r::Model &loaded, const Slic3r::Vec2d &center);

// Whether a point, or all points of the objects, are where the engine can count with them.
bool is_usable(const Slic3r::Vec3d &point);
bool has_usable_coordinates(const Slic3r::Model &model);

// Fails for a placement that nothing can have.
void check_placement(const sc_placement &placement);
// Writes down the rotation and the scale of a matrix, and gives it those of another placement. Only what differs from the
// current ones is touched, so that there are no rounding errors in the rest.
void                describe_shape(const Slic3r::Transform3d &matrix, sc_placement &placement);
Slic3r::Transform3d reshaped(const Slic3r::Transform3d &matrix, const sc_placement &current, const sc_placement &wanted);
bool                same(const double (&a)[3], const double (&b)[3]);

// Turns an object on the plate around its own centre and puts it down on the plate.
void turn_object(Slic3r::ModelObject &object, const Slic3r::Matrix3d &rotation);

void write_mesh(const indexed_triangle_set &its, sc_mesh &mesh);

// Puts down an object that floats, and lifts one that is below the plate. One that is sunk into the plate stays. Returns
// whether it floated.
bool put_on_plate(Slic3r::ModelObject &object);

} // namespace core
