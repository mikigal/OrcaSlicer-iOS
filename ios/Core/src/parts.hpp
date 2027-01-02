// The parts of an object: what it consists of, and modifiers and other helpers that are not printed.
#pragma once

#include "project.hpp"

namespace core {

// The keys of sc_project_objects_json() for how a part stands on the plate.
nlohmann::json describe_place(const Slic3r::ModelObject &object, const Slic3r::ModelVolume &part);

} // namespace core
