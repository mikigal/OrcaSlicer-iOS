// The place of the prime tower on the plate.
#pragma once

#include "engine.hpp"

#include <libslic3r/Print.hpp>

#include <vector>

namespace core {

// Call after the printer changed.
void place_prime_tower(sc_engine &engine);

// The size of the tower, as the engine estimates it before slicing. Null when the plate prints none.
const Slic3r::WipeTowerData *printed_prime_tower(const Slic3r::Print &print);

// Moves the tower in `config` when it does not fit on the plate where it stands, if possible to a place without `objects`.
// More filaments and higher objects make it larger. `config` are the settings of `print`, which does not get the new place.
// Returns whether the tower moved.
bool fit_prime_tower(const Slic3r::Print &print, Slic3r::DynamicPrintConfig &config,
                     const std::vector<const Slic3r::ModelInstance *> &objects);
std::vector<const Slic3r::ModelInstance *> all_instances(const Slic3r::Model &model);

} // namespace core
