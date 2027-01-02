// The parts of an object: what it consists of, and modifiers and other helpers that are not printed.
#pragma once

#include "project.hpp"

namespace core {

// The keys of sc_project_objects_json() for how a part stands on the plate.
nlohmann::json describe_place(const Slic3r::ModelObject &object, const Slic3r::ModelVolume &part);

Slic3r::ModelVolumeType engine_type(sc_part_type type);
// Puts the changed objects into the project, and nothing when it fails. The file of the object does not fit its parts any more.
void commit(sc_project &project, Slic3r::Model &changed, Slic3r::ModelObject &object, bool is_printed);

} // namespace core
