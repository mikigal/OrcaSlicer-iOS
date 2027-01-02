// Changed settings of the selected presets.
#pragma once

#include "engine.hpp"
#include "setting_rules.hpp"

#include <map>
#include <memory>
#include <set>
#include <string>
#include <vector>

namespace core {

// The name of the selected preset. Needs a printer, and the slot must exist.
std::string selected_name(sc_engine &engine, sc_preset_kind kind, int32_t slot);

// A preset as it is stored, without changes.
Slic3r::Preset &stored_preset(sc_engine &engine, sc_preset_kind kind, const std::string &name);

// Call after presets were loaded or selected. Forgets the changes of presets that are no longer selected, and puts the
// others back into the presets the engine works with.
void apply_changes(sc_engine &engine);

// The values of a selected preset, with its changes.
Slic3r::DynamicPrintConfig current_config(sc_engine &engine, sc_preset_kind kind, int32_t slot);

// The settings in which a preset read from a file differs from a stored one. What sc_setting_set() would refuse is left out,
// and the reasons go to `refused`.
Slic3r::DynamicPrintConfig find_changes(sc_preset_kind kind, const Slic3r::DynamicPrintConfig &stored,
                                        const Slic3r::DynamicPrintConfig &read, std::vector<Error> &refused);

// For settings of single objects, which replace those of the process.
const std::set<std::string> &process_settings(); // that a person can edit
// A value as it is in the contract's JSON.
nlohmann::json value_json(const Slic3r::ConfigOption &option);
// Reads and checks a value as sc_setting_set() does. Items of a list with a value for each variant can be "nil".
std::unique_ptr<Slic3r::ConfigOption> parse_override(const std::string &key, const nlohmann::json &value);
// As sc_setting_set() for the selected process.
void change_process(sc_engine &engine, const std::string &key, const Slic3r::ConfigOption &value);

// The "variants" of sc_settings_json(), and the rules of sc_setting_rules_json() for some settings.
nlohmann::json variants_json(sc_preset_kind kind, const Slic3r::DynamicPrintConfig &config);
nlohmann::json rules_json(const std::vector<SettingRule> &rules, const std::set<std::string> &keys);

// Puts the usual value in place of each one that sc_setting_set() would refuse, and of an empty list that cannot be empty. The
// reasons go to `refused`. A value that only looks different in a file, like a rounded number, becomes the usual one too.
void check_values(sc_preset_kind kind, Slic3r::DynamicPrintConfig &config, const Slic3r::DynamicPrintConfig &usual,
                  std::vector<Error> &refused);

// The engine keeps one filament with changes, the "edited" one, and reads the others as they are stored. While this
// object lives, those have their changes too.
class ChangedFilaments
{
public:
    explicit ChangedFilaments(sc_engine &engine);
    ~ChangedFilaments();
    ChangedFilaments(const ChangedFilaments &)            = delete;
    ChangedFilaments &operator=(const ChangedFilaments &) = delete;

private:
    std::map<Slic3r::Preset *, Slic3r::DynamicPrintConfig> m_stored;
};

} // namespace core
