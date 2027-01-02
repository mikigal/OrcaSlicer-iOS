// Which settings are enabled and shown for the current values.
#pragma once

#include "engine.hpp"
#include "upstream_rules.hpp"

#include <string>
#include <vector>

namespace core {

// What the rules say about one setting, or about one value of a list.
struct SettingRule
{
    std::string                key;
    int                        index   = -1;   // position in the list, or -1 for the setting as a whole
    bool                       enabled = true; // whether it can be edited
    bool                       visible = true;
    std::string                reason;  // why it is hidden, or else why it is disabled. English; empty when upstream does not say.
    std::string                label;   // replaces the name of the setting, if not empty
    std::vector<SettingChoice> choices; // the values that can be chosen, if not all of them can
};

// The rules of the desktop app for the selected preset and its changes, sorted by key and index. Settings that are not in
// the list are enabled, visible and keep their names. Changes nothing. `slot` is the filament's, or 0.
std::vector<SettingRule> setting_rules(sc_engine &engine, sc_preset_kind kind, int32_t slot);

// The same for an object or a part. `config` is the process with the settings of the object or part.
std::vector<SettingRule> object_setting_rules(sc_engine &engine, const Slic3r::DynamicPrintConfig &config);

} // namespace core
