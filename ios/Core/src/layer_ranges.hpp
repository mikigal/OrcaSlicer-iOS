// Ranges of layers of an object, with settings of their own.
#pragma once

#include "project.hpp"

#include <cstdint>
#include <string>
#include <vector>

namespace core {

// Gives an ID to each range that has none, for example because it comes from a file, and forgets those of ranges that are gone.
void update_layer_range_ids(sc_project &project);

// NULL when the object has no range with this ID.
Slic3r::t_layer_config_ranges::value_type *find_layer_range(sc_project &project, Slic3r::ModelObject &object, uint64_t id);

// The height of layers outside of ranges: that of the object or the process.
double inherited_layer_height(sc_engine &engine, const Slic3r::ModelObject &object);

// Fails when the nozzle cannot print layers of this height.
void check_layer_height(sc_engine &engine, double height);

// Warnings for ranges whose layers the nozzle cannot print, for example after choosing another printer. The engine does not check them.
std::vector<std::string> describe_unprintable_ranges(const Slic3r::DynamicPrintConfig &config, const Slic3r::ModelObject &object);

} // namespace core
