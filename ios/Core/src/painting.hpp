// What is painted on the surface of objects.
#pragma once

#include "common.hpp"

#include <libslic3r/Model.hpp>

namespace core {

// The kinds that are painted on an object, by their names in the contract.
nlohmann::json painted_kinds(const Slic3r::ModelObject &object);

} // namespace core
