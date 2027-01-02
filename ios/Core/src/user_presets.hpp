// Presets a person made.
#pragma once

#include "engine.hpp"

#include <nlohmann/json.hpp>

namespace core {

// Adds what sc_presets_json() says about presets that are not part of the system.
void describe_user_preset(sc_engine &engine, sc_preset_kind kind, const Slic3r::Preset &preset, nlohmann::json &item);

} // namespace core
