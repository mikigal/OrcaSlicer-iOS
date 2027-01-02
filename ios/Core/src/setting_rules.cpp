#include "setting_rules.hpp"
#include "settings.hpp"

#include <libslic3r/PrintConfig.hpp>

#include <algorithm>
#include <map>
#include <set>

using namespace Slic3r;
using core::SettingRule;
using core::SettingState;

// The extruder each variant belongs to. The position is the one in the lists with a value for each variant.
static std::vector<int> extruders_of_variants(sc_preset_kind kind, const DynamicPrintConfig &config)
{
    const char *names_key = kind == SC_PRESET_PRINTER  ? "printer_extruder_variant" :
                            kind == SC_PRESET_FILAMENT ? "filament_extruder_variant" :
                                                         "print_extruder_variant";
    const auto *names     = config.option<ConfigOptionStrings>(names_key);
    const auto *extruders = kind == SC_PRESET_FILAMENT ? nullptr :
                            config.option<ConfigOptionInts>(kind == SC_PRESET_PRINTER ? "printer_extruder_id" : "print_extruder_id");
    size_t      count     = std::max<size_t>(names == nullptr ? 0 : names->size(), 1);
    if (kind == SC_PRESET_PRINTER)
        count = std::max(count, config.option<ConfigOptionFloats>("nozzle_diameter")->size());

    std::vector<int> result;
    for (size_t i = 0; i < count; ++i)
        result.push_back(kind == SC_PRESET_FILAMENT ? 0 : extruders != nullptr && i < extruders->size() ? extruders->values[i] - 1 : int(i));
    return result;
}

static const std::vector<std::string> &stored_keys(sc_preset_kind kind)
{
    return kind == SC_PRESET_PRINTER ? Preset::printer_options() : kind == SC_PRESET_FILAMENT ? Preset::filament_options() : Preset::print_options();
}

// The values of a setting that the pages for this variant and extruder show: positions in its list, or -1 for all of it.
static std::vector<int> positions(const std::string &key, int variant, int extruder)
{
    if (printer_options_with_variant_2.count(key))
        return {2 * variant, 2 * variant + 1}; // for normal and silent mode
    for (const std::set<std::string> *keys : {&print_options_with_variant, &filament_options_with_variant, &printer_options_with_variant_1})
        if (keys->count(key))
            return {variant};
    const std::vector<std::string> &per_extruder = Preset::nozzle_options();
    return {std::find(per_extruder.begin(), per_extruder.end(), key) == per_extruder.end() ? -1 : extruder};
}

static bool is_less_restricted(const SettingState &a, const SettingState &b)
{
    return std::make_pair(a.visible, a.enabled) > std::make_pair(b.visible, b.enabled);
}

static SettingRule to_rule(const std::string &key, int index, const SettingState &state)
{
    return {key, index, state.enabled, state.visible, state.visible ? state.disabled_reason : state.hidden_reason, state.label, state.choices};
}

static std::vector<SettingRule> find_rules(sc_engine &engine, sc_preset_kind kind, const DynamicPrintConfig &config, bool of_object)
{
    const std::vector<int>                           extruders = extruders_of_variants(kind, config);
    std::vector<std::map<std::string, SettingState>> variants;
    for (size_t i = 0; i < extruders.size(); ++i)
        variants.push_back(core::upstream_setting_states(engine.presets, kind, config, int(i), extruders[i], of_object));

    static const SettingState FREE;
    std::vector<SettingRule>  rules;
    for (const std::string &key : std::set<std::string>(stored_keys(kind).begin(), stored_keys(kind).end())) {
        std::vector<SettingState> states;
        for (const auto &variant : variants) {
            const auto found = variant.find(key);
            states.push_back(found == variant.end() ? FREE : found->second);
        }
        if (std::equal(states.begin() + 1, states.end(), states.begin())) { // one rule for all
            if (!(states.front() == FREE))
                rules.push_back(to_rule(key, -1, states.front()));
            continue;
        }
        // Some values belong to several variants. They matter as long as one of these uses them.
        std::map<int, SettingState> by_position;
        for (size_t i = 0; i < states.size(); ++i)
            for (const int position : positions(key, int(i), extruders[i])) {
                const auto [found, added] = by_position.emplace(position, states[i]);
                if (!added && is_less_restricted(states[i], found->second))
                    found->second = states[i];
            }
        for (const auto &[position, state] : by_position)
            if (!(state == FREE))
                rules.push_back(to_rule(key, position, state));
    }
    return rules;
}

std::vector<SettingRule> core::setting_rules(sc_engine &engine, sc_preset_kind kind, int32_t slot)
{
    return find_rules(engine, kind, current_config(engine, kind, slot), false);
}

std::vector<SettingRule> core::object_setting_rules(sc_engine &engine, const DynamicPrintConfig &config)
{
    return find_rules(engine, SC_PRESET_PROCESS, config, true);
}
