// The desktop app's own rules for which settings are enabled and shown. They are compiled from its source code, see
// ios/Core/upstream_rules.cmake, so an upgrade of the engine brings its new rules along.
#pragma once

#include <slicer_core.h>

#include <libslic3r/PresetBundle.hpp>

#include <map>
#include <string>
#include <vector>

namespace core {

struct SettingChoice
{
    std::string value, label;

    bool operator==(const SettingChoice &other) const { return value == other.value && label == other.label; }
};

struct SettingState
{
    bool                       enabled = true, visible = true;
    std::string                disabled_reason, hidden_reason; // English, can be empty
    std::string                label;                          // empty when the setting keeps its name
    std::vector<SettingChoice> choices;                        // empty when all values can be chosen

    bool operator==(const SettingState &other) const
    {
        return enabled == other.enabled && visible == other.visible && disabled_reason == other.disabled_reason &&
               hidden_reason == other.hidden_reason && label == other.label && choices == other.choices;
    }
};

// What the desktop app's pages for this kind of preset say about its settings, by key. `config` is the preset with its
// changes. The pages show the values of one extruder and nozzle at a time: `variant` is their position in the lists with a
// value for each variant, `extruder` the one in the lists with a value for each extruder.
// The rules also name things that are no settings of the preset. With `of_object`, they are the ones for a process whose values
// are replaced by those of an object or a part.
std::map<std::string, SettingState> upstream_setting_states(Slic3r::PresetBundle &presets, sc_preset_kind kind,
                                                            const Slic3r::DynamicPrintConfig &config, int variant, int extruder,
                                                            bool of_object = false);

// The kinds of input shaping the firmware knows, in the order of the menu.
std::vector<Slic3r::InputShaperType> input_shaper_types(Slic3r::GCodeFlavor flavor);

} // namespace core
