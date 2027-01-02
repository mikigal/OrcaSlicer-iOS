#include "settings.hpp"

#include "object_settings.hpp"

#include <libslic3r/GCode/Thumbnails.hpp>
#include <libslic3r/PrintConfig.hpp>

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <memory>
#include <regex>
#include <set>
#include <vector>

using namespace Slic3r;
using core::collection;
using core::Error;
using core::guard;
using core::require;
using core::selected_name;
using core::stored_preset;
using nlohmann::json;

using OptionPtr = std::unique_ptr<ConfigOption>;

static constexpr sc_preset_kind KINDS[] = {SC_PRESET_PRINTER, SC_PRESET_FILAMENT, SC_PRESET_PROCESS};

// --- Which settings there are ----------------------------------------------------------------------------------------

// Stored in presets, but not for a person to edit. The app's extract_settings.py leaves out the same ones.
static bool is_hidden(const std::string &key)
{
    static const std::set<std::string> HIDDEN = {
        // names and identifiers
        "inherits", "print_settings_id", "filament_settings_id", "printer_settings_id", "printer_model", "printer_variant",
        "printer_technology",
        // which extruder variant a value belongs to
        "print_extruder_id", "print_extruder_variant", "printer_extruder_id", "printer_extruder_variant",
        "filament_extruder_variant", "filament_self_index",
        // scripts and Python plugins are not part of the app
        "post_process", "slicing_pipeline_plugin", "print_plugin_config_overrides", "filament_plugin_config_overrides",
        "printer_plugin_config_overrides",
        // The connection to a printer. Passwords and keys belong in the Keychain, never in presets.
        "host_type", "print_host", "print_host_webui", "printhost_apikey", "printhost_cafile", "printhost_port",
        "printhost_authorization_type", "printhost_user", "printhost_password", "printhost_ssl_ignore_revoke",
        "flashforge_serial_number"};
    return HIDDEN.count(key) != 0;
}

static const char *kind_name(sc_preset_kind kind)
{
    switch (kind) {
    case SC_PRESET_PRINTER: return "printer";
    case SC_PRESET_FILAMENT: return "filament";
    case SC_PRESET_PROCESS: return "process";
    }
    throw Error(SC_INVALID_ARGUMENT, "Unknown kind of preset.");
}

static const std::set<std::string> &setting_keys(sc_preset_kind kind)
{
    static const auto visible = [](const std::vector<std::string> &keys) {
        std::set<std::string> result;
        for (const std::string &key : keys)
            if (!is_hidden(key) && print_config_def.has(key))
                result.insert(key);
        return result;
    };
    static const std::set<std::string> PRINTER  = visible(Preset::printer_options());
    static const std::set<std::string> FILAMENT = visible(Preset::filament_options());
    static const std::set<std::string> PROCESS  = visible(Preset::print_options());
    switch (kind) {
    case SC_PRESET_PRINTER: return PRINTER;
    case SC_PRESET_FILAMENT: return FILAMENT;
    case SC_PRESET_PROCESS: return PROCESS;
    }
    throw Error(SC_INVALID_ARGUMENT, "Unknown kind of preset.");
}

static const ConfigOptionDef &definition(sc_preset_kind kind, const std::string &key)
{
    if (setting_keys(kind).count(key) == 0)
        throw Error(SC_INVALID_ARGUMENT, std::string("There is no ") + kind_name(kind) + " setting \"" + key + "\".", key);
    return *print_config_def.get(key);
}

// What the values of a list belong to, or NULL for a list of any length. The engine reads the others by position.
static const char *list_scope(const ConfigOptionDef &def)
{
    static const std::set<std::string> PER_EXTRUDER(Preset::nozzle_options().begin(), Preset::nozzle_options().end());
    const std::string &key = def.opt_key;
    if (def.is_scalar())
        return nullptr;
    if (print_options_with_variant.count(key) || filament_options_with_variant.count(key) || printer_options_with_variant_1.count(key))
        return "variant";
    if (printer_options_with_variant_2.count(key))
        return "variantMode";
    if (key == "default_filament_profile" || key == "compatible_printers" || key == "compatible_prints")
        return nullptr;
    if (PER_EXTRUDER.count(key) || def.type == coPointsGroups)
        return "extruder";
    if (key.compare(0, 24, "filament_dev_ams_drying_") == 0)
        return "other";
    return setting_keys(SC_PRESET_FILAMENT).count(key) ? "filament" : nullptr;
}

static bool has_nil(const ConfigOption &option)
{
    if (option.is_scalar())
        return false;
    const auto &list = static_cast<const ConfigOptionVectorBase &>(option);
    for (size_t i = 0; i < list.size(); ++i)
        if (list.is_nil(i))
            return true;
    return false;
}

// Whether "nil" means something to a person. filament_z_hop replaces the printer's z_hop, and nil leaves that as it is.
// The engine has more nullable settings, but a nil there is a missing number.
static bool can_be_nil(const ConfigOptionDef &def)
{
    static const std::string PREFIX = "filament_";
    return def.nullable && def.opt_key.compare(0, PREFIX.size(), PREFIX) == 0 && print_config_def.has(def.opt_key.substr(PREFIX.size()));
}

// --- Values ----------------------------------------------------------------------------------------------------------

static json to_json(const ConfigOption &option)
{
    if (!option.is_scalar())
        return static_cast<const ConfigOptionVectorBase &>(option).vserialize();
    if (option.type() == coString)
        return static_cast<const ConfigOptionString &>(option).value; // serialize() would escape line breaks
    return option.serialize();
}

static ConfigOptionType item_type(const ConfigOptionDef &def)
{
    return ConfigOptionType(int(def.type) & ~int(coVectorType));
}

static std::string name_of(const ConfigOptionDef &def)
{
    return !def.full_label.empty() ? def.full_label : !def.label.empty() ? def.label : def.opt_key;
}

[[noreturn]] static void refuse(const ConfigOptionDef &def, const std::string &reason)
{
    throw Error(SC_VALIDATION_ERROR, name_of(def) + ": " + reason, def.opt_key);
}

static std::string number_text(double number)
{
    char text[32];
    std::snprintf(text, sizeof(text), "%.7g", number); // the limits are floats
    return text;
}

// The engine's own parsers ignore what follows a number, so the text is checked first.
static void check_item(const ConfigOptionDef &def, const std::string &text, bool nil_allowed)
{
    static const std::regex INTEGER("[+-]?[0-9]+"), NUMBER("[+-]?([0-9]+\\.?[0-9]*|\\.[0-9]+)"),
        POINT("[+-]?[0-9]+(\\.[0-9]*)?,[+-]?[0-9]+(\\.[0-9]*)?"),
        POINTS("([+-]?[0-9]+(\\.[0-9]*)?x[+-]?[0-9]+(\\.[0-9]*)?(,(?!$)|$))+");

    const ConfigOptionType type = item_type(def);
    if (nil_allowed && text == "nil")
        return;
    std::string number     = text;
    const bool  is_percent = !text.empty() && text.back() == '%';
    if (is_percent && (type == coPercent || type == coFloatOrPercent))
        number.pop_back();

    switch (type) {
    case coInt:
    case coFloat:
    case coPercent:
    case coFloatOrPercent: {
        if (number.size() > 30 || !std::regex_match(number, type == coInt ? INTEGER : NUMBER))
            refuse(def, "\"" + text + "\" is not a number.");
        const double value = std::strtod(number.c_str(), nullptr);
        if (!def.is_value_valid(value) || (type == coInt && std::abs(value) > INT_MAX)) {
            const bool has_min = def.min > -FLT_MAX, has_max = def.max < FLT_MAX;
            refuse(def, text + " is out of range." +
                            (has_min && has_max ? " Use " + number_text(def.min) + " to " + number_text(def.max) + "." :
                             has_min            ? " Use " + number_text(def.min) + " or more." :
                             has_max            ? " Use " + number_text(def.max) + " or less." :
                                                  ""));
        }
        break;
    }
    case coBool:
        if (text != "0" && text != "1")
            refuse(def, "\"" + text + "\" is neither 0 nor 1.");
        break;
    case coEnum:
        if (def.enum_keys_map == nullptr || def.enum_keys_map->count(text) == 0)
            refuse(def, "there is no choice \"" + text + "\".");
        break;
    case coPoint:
        if (def.is_scalar() ? !std::regex_match(text, POINT) : !std::regex_match(text, POINTS) || text.find(',') != std::string::npos)
            refuse(def, "\"" + text + "\" is not a point like " + (def.is_scalar() ? "10,20." : "10x20."));
        break;
    default:
        if (def.type == coPointsGroups && !std::regex_match(text, POINTS))
            refuse(def, "\"" + text + "\" is not a list of points like 0x0,10x0,10x20.");
        break;
    }
}

// `stored` gives the exact type: the definition does not know all of it.
static OptionPtr parse(const ConfigOptionDef &def, const ConfigOption &stored, const json &value, bool any_nil = false)
{
    const bool is_text  = value.is_string();
    const bool is_texts = value.is_array() && std::all_of(value.begin(), value.end(), [](const json &item) { return item.is_string(); });
    if (def.is_scalar() ? !is_text : !is_texts)
        throw Error(SC_INVALID_ARGUMENT,
                    "The setting \"" + def.opt_key + "\" needs " + (def.is_scalar() ? "a text." : "an array of texts."), def.opt_key);

    OptionPtr  option(stored.clone());
    const bool nil_allowed = any_nil || can_be_nil(def) || has_nil(stored);
    if (def.type == coString) {
        const std::string text = value.get<std::string>();
        // The engine checks this one only after slicing, when it writes the pictures.
        if (def.opt_key == "thumbnails" && GCodeThumbnails::make_and_check_thumbnail_list(text).second != ThumbnailErrors())
            refuse(def, "\"" + text + "\" is not a list of sizes below 1000 x 1000. Write them like \"48x48/PNG, 300x300/PNG\". The formats "
                        "are PNG, JPG, QOI, BTT_TFT and COLPIC.");
        static_cast<ConfigOptionString &>(*option).value = text;
        return option;
    }
    if (def.type == coStrings) {
        static_cast<ConfigOptionStrings &>(*option).values = value.get<std::vector<std::string>>();
        return option;
    }
    const auto read = [&](const std::string &text, bool append) {
        check_item(def, text, nil_allowed);
        bool done = false;
        try {
            done = option->deserialize(text, append);
        } catch (const std::exception &) {} // reported below
        if (!done)
            refuse(def, "\"" + text + "\" cannot be read.");
    };
    if (def.is_scalar()) {
        read(value.get<std::string>(), false);
    } else {
        static_cast<ConfigOptionVectorBase &>(*option).clear();
        for (const json &item : value)
            read(item.get<std::string>(), true);
    }
    return option;
}

const std::set<std::string> &core::process_settings()
{
    return setting_keys(SC_PRESET_PROCESS);
}

json core::value_json(const ConfigOption &option)
{
    return to_json(option);
}

OptionPtr core::parse_override(const std::string &key, const json &value)
{
    const ConfigOptionDef &def = *print_config_def.get(key);
    return parse(def, *OptionPtr(def.create_default_option()), value, print_options_with_variant.count(key) != 0);
}

// --- Changes ---------------------------------------------------------------------------------------------------------

std::string core::selected_name(sc_engine &engine, sc_preset_kind kind, int32_t slot)
{
    core::require_printer(engine);
    if (kind != SC_PRESET_FILAMENT) {
        if (slot != 0)
            throw Error(SC_INVALID_ARGUMENT, "Only filaments have slots.");
        return collection(engine, kind).get_edited_preset().name;
    }
    const std::vector<std::string> &slots = engine.presets.filament_presets;
    if (slot < 0 || (size_t) slot >= slots.size())
        throw Error(SC_INVALID_ARGUMENT, "There is no filament slot " + std::to_string(slot) + ".");
    return slots[slot];
}

Preset &core::stored_preset(sc_engine &engine, sc_preset_kind kind, const std::string &name)
{
    Preset *preset = collection(engine, kind).find_preset(name, false, true);
    if (preset == nullptr)
        throw Error(SC_PRESET_ERROR, "There is no preset named \"" + name + "\".");
    return *preset;
}

DynamicPrintConfig core::current_config(sc_engine &engine, sc_preset_kind kind, int32_t slot)
{
    const std::string  name   = selected_name(engine, kind, slot);
    DynamicPrintConfig config = stored_preset(engine, kind, name).config;
    if (const auto found = engine.changes[kind].find(name); found != engine.changes[kind].end())
        config.apply(found->second);
    return config;
}

static void store_change(sc_engine &engine, sc_preset_kind kind, const std::string &name, const std::string &key, OptionPtr value)
{
    auto               &changes = engine.changes[kind];
    const ConfigOption *stored  = stored_preset(engine, kind, name).config.option(key);
    if (value && to_json(*value) == to_json(*stored))
        value.reset(); // the same text means the same value

    Preset &edited = collection(engine, kind).get_edited_preset();
    if (edited.name == name)
        edited.config.set_key_value(key, value ? value->clone() : stored->clone());
    if (value) {
        changes[name].set_key_value(key, value.release());
    } else if (const auto found = changes.find(name); found != changes.end()) {
        found->second.erase(key);
        if (found->second.empty())
            changes.erase(found);
    }
}

// Call after a setting changed. Filaments and processes can depend on any setting of the printer, and say themselves
// which printers they fit.
static void update_dependent(sc_engine &engine)
{
    engine.presets.update_compatible(PresetSelectCompatibleType::Never);
    core::update_plate_type(engine);
}

void core::change_process(sc_engine &engine, const std::string &key, const ConfigOption &value)
{
    store_change(engine, SC_PRESET_PROCESS, selected_name(engine, SC_PRESET_PROCESS, 0), key, OptionPtr(value.clone()));
}

void core::apply_changes(sc_engine &engine)
{
    const std::vector<std::string> &slots = engine.presets.filament_presets;
    for (const sc_preset_kind kind : KINDS) {
        Preset &edited  = collection(engine, kind).get_edited_preset();
        auto   &changes = engine.changes[kind];
        for (auto it = changes.begin(); it != changes.end();) {
            const bool selected = kind == SC_PRESET_FILAMENT ? std::find(slots.begin(), slots.end(), it->first) != slots.end() :
                                                               it->first == edited.name;
            it = selected ? std::next(it) : changes.erase(it);
        }
        if (const auto found = changes.find(edited.name); found != changes.end())
            edited.config.apply(found->second);
    }
    for (sc_project *project : engine.projects) {
        for (ModelObject *object : project->model.objects)
            fit_filaments(*object, slots.size());
        fit_filaments(project->plate, slots.size());
    }
    update_plate_type(engine);
}

// The engine writes the sizes into a file with other spaces than they have in the preset.
static bool same_pictures(const std::string &a, const std::string &b)
{
    return GCodeThumbnails::make_and_check_thumbnail_list(a).first == GCodeThumbnails::make_and_check_thumbnail_list(b).first;
}

DynamicPrintConfig core::find_changes(sc_preset_kind kind, const DynamicPrintConfig &stored, const DynamicPrintConfig &read,
                                      std::vector<Error> &refused)
{
    DynamicPrintConfig changes;
    for (const std::string &key : setting_keys(kind)) {
        const ConfigOption *old = stored.option(key), *found = read.option(key);
        if (old == nullptr || found == nullptr || *old == *found)
            continue;
        const ConfigOptionDef &def = *print_config_def.get(key);
        try {
            OptionPtr value(found->clone());
            if (list_scope(def) != nullptr) { // the length says how many extruders there are
                auto        &list   = static_cast<ConfigOptionVectorBase &>(*value);
                const size_t length = static_cast<const ConfigOptionVectorBase *>(old)->size();
                if (list.empty() && length > 0)
                    continue;
                list.resize(length, found);
            }
            value = parse(def, *old, to_json(*value));
            if (to_json(*value) == to_json(*old))
                continue;
            if (key == "thumbnails" && same_pictures(stored.opt_string(key), read.opt_string(key)))
                continue;
            changes.set_key_value(key, value.release());
        } catch (const Error &error) {
            refused.push_back(error);
        }
    }
    return changes;
}

void core::check_values(sc_preset_kind kind, DynamicPrintConfig &config, const DynamicPrintConfig &usual, std::vector<Error> &refused)
{
    for (const std::string &key : config.keys()) {
        const ConfigOption *value = config.option(key), *usual_value = usual.option(key);
        if (usual_value == nullptr || *value == *usual_value)
            continue;
        if (to_json(*value) == to_json(*usual_value) ||
            (key == "thumbnails" && same_pictures(config.opt_string(key), usual.opt_string(key)))) {
            config.set_key_value(key, usual_value->clone());
            continue;
        }
        if (setting_keys(kind).count(key) == 0)
            continue;
        const ConfigOptionDef &def = *print_config_def.get(key);
        try {
            if (list_scope(def) != nullptr && static_cast<const ConfigOptionVectorBase *>(value)->empty() &&
                !static_cast<const ConfigOptionVectorBase *>(usual_value)->empty())
                refuse(def, "there is no value.");
            parse(def, *usual_value, to_json(*value));
        } catch (const Error &error) {
            refused.push_back(error);
            config.set_key_value(key, usual_value->clone());
        }
    }
}

core::ChangedFilaments::ChangedFilaments(sc_engine &engine)
{
    const std::string edited = engine.presets.filaments.get_edited_preset().name;
    for (const auto &[name, changes] : engine.changes[SC_PRESET_FILAMENT]) {
        if (name == edited)
            continue;
        Preset &preset = stored_preset(engine, SC_PRESET_FILAMENT, name);
        m_stored.emplace(&preset, preset.config);
        preset.config.apply(changes);
    }
}

core::ChangedFilaments::~ChangedFilaments()
{
    for (auto &[preset, config] : m_stored)
        preset->config = std::move(config);
}

// --- Contract --------------------------------------------------------------------------------------------------------

static const char *type_name(const ConfigOptionDef &def)
{
    if (def.type == coPointsGroups)
        return "points";
    switch (item_type(def)) {
    case coFloat: return "float";
    case coInt: return "int";
    case coBool: return "bool";
    case coPercent: return "percent";
    case coFloatOrPercent: return "floatOrPercent";
    case coString: return "string";
    case coEnum: return "enum";
    case coPoint: return "point";
    default: throw Error(SC_INTERNAL_ERROR, "The setting \"" + def.opt_key + "\" has an unknown type.", def.opt_key);
    }
}

static const char *mode_name(ConfigOptionMode mode)
{
    switch (mode) {
    case comSimple: return "simple";
    case comAdvanced: return "advanced";
    case comExpert: return "expert";
    case comDevelop: return "develop";
    }
    return "develop";
}

static json describe(const ConfigOptionDef &def)
{
    json       item = {{"key", def.opt_key}, {"type", type_name(def)}, {"list", !def.is_scalar()}, {"mode", mode_name(def.mode)}};
    const auto text = [&item](const char *name, const std::string &value) {
        if (!value.empty())
            item[name] = value;
    };
    const auto flag = [&item](const char *name, bool value) {
        if (value)
            item[name] = true;
    };
    text("label", def.label);
    text("fullLabel", def.full_label);
    text("tooltip", def.tooltip);
    text("category", def.category);
    text("unit", def.sidetext);
    if (const char *scope = list_scope(def))
        item["per"] = scope;
    flag("nullable", can_be_nil(def));
    flag("multiline", def.multiline);
    flag("color", def.gui_type == ConfigOptionDef::GUIType::color);
    if (def.min > -FLT_MAX)
        item["min"] = std::strtod(number_text(def.min).c_str(), nullptr);
    if (def.max < FLT_MAX)
        item["max"] = std::strtod(number_text(def.max).c_str(), nullptr);
    if (!def.enum_values.empty()) {
        item["values"]      = def.enum_values;
        item["valueLabels"] = def.enum_labels.size() == def.enum_values.size() ? def.enum_labels : def.enum_values;
        flag("open", item_type(def) != coEnum);
    }
    const OptionPtr value(def.create_default_option());
    item["default"] = to_json(*value);
    return item;
}

// Which extruder and nozzle the values of a "variant" list belong to.
json core::variants_json(sc_preset_kind kind, const DynamicPrintConfig &config)
{
    const char *names_key     = kind == SC_PRESET_PRINTER  ? "printer_extruder_variant" :
                                kind == SC_PRESET_FILAMENT ? "filament_extruder_variant" :
                                                             "print_extruder_variant";
    const char *extruders_key = kind == SC_PRESET_PRINTER ? "printer_extruder_id" : "print_extruder_id";
    const auto *names         = config.option<ConfigOptionStrings>(names_key);
    const auto *extruders     = kind == SC_PRESET_FILAMENT ? nullptr : config.option<ConfigOptionInts>(extruders_key);
    json        list          = json::array();
    for (size_t i = 0; names != nullptr && i < names->size(); ++i) {
        json item = {{"name", names->values[i]}};
        if (extruders != nullptr && i < extruders->size())
            item["extruder"] = extruders->values[i] - 1;
        list.push_back(std::move(item));
    }
    return list;
}

sc_status sc_setting_definitions_json(sc_engine *engine, char **out, sc_error *error)
{
    return guard(error, SC_INTERNAL_ERROR, [&] {
        require(__func__, engine, out);
        std::map<std::string, json> kinds;
        for (const sc_preset_kind kind : KINDS)
            for (const std::string &key : setting_keys(kind))
                kinds[key].push_back(kind_name(kind));
        json list = json::array();
        for (const auto &[key, presets] : kinds) {
            json item       = describe(*print_config_def.get(key));
            item["presets"] = presets;
            list.push_back(std::move(item));
        }
        *out = core::to_c_json(list);
    });
}

static json stored_values(sc_preset_kind kind, const DynamicPrintConfig &stored)
{
    json values = json::object();
    for (const std::string &key : setting_keys(kind))
        if (const ConfigOption *option = stored.option(key))
            values[key] = to_json(*option);
    return values;
}

sc_status sc_settings_json(sc_engine *engine, sc_preset_kind kind, int32_t slot, char **out, sc_error *error)
{
    return guard(error, SC_PRESET_ERROR, [&] {
        require(__func__, engine, out);
        const std::string         name   = selected_name(*engine, kind, slot);
        const DynamicPrintConfig &stored = stored_preset(*engine, kind, name).config;
        json                      values = stored_values(kind, stored), changed = json::object();
        const auto &changes = engine->changes[kind];
        if (const auto found = changes.find(name); found != changes.end())
            for (const std::string &key : found->second.keys()) {
                changed[key] = values[key];
                values[key]  = to_json(*found->second.option(key));
            }
        *out = core::to_c_json({{"preset", name},
                                {"values", std::move(values)},
                                {"changed", std::move(changed)},
                                {"variants", core::variants_json(kind, stored)}});
    });
}

sc_status sc_preset_settings_json(sc_engine *engine, sc_preset_kind kind, const char *name, char **out, sc_error *error)
{
    return guard(error, SC_PRESET_ERROR, [&] {
        require(__func__, engine, name, out);
        const Preset &preset = stored_preset(*engine, kind, name);
        if (!core::is_usable(preset, kind)) // one that sc_presets_json() leaves out
            throw Error(SC_PRESET_ERROR, std::string("There is no preset named \"") + name + "\".");
        *out = core::to_c_json({{"preset", name},
                                {"values", stored_values(kind, preset.config)},
                                {"changed", json::object()},
                                {"variants", core::variants_json(kind, preset.config)}});
    });
}

json core::rules_json(const std::vector<core::SettingRule> &rules, const std::set<std::string> &keys)
{
    json list = json::array();
    for (const core::SettingRule &rule : rules) {
        if (keys.count(rule.key) == 0) // one that sc_setting_definitions_json() leaves out
            continue;
        json entry = {{"key", rule.key}, {"enabled", rule.enabled}, {"visible", rule.visible}};
        if (rule.index >= 0)
            entry["index"] = rule.index;
        if (!rule.reason.empty())
            entry["reason"] = rule.reason;
        if (!rule.label.empty())
            entry["label"] = rule.label;
        for (const core::SettingChoice &choice : rule.choices) {
            entry["values"].push_back(choice.value);
            entry["valueLabels"].push_back(choice.label);
        }
        list.push_back(std::move(entry));
    }
    return list;
}

sc_status sc_setting_rules_json(sc_engine *engine, sc_preset_kind kind, int32_t slot, char **out, sc_error *error)
{
    return guard(error, SC_INTERNAL_ERROR, [&] {
        require(__func__, engine, out);
        const std::set<std::string> &keys = setting_keys(kind);
        *out = core::to_c_json(core::rules_json(core::setting_rules(*engine, kind, slot), keys));
    });
}

sc_status sc_setting_set(sc_engine *engine, sc_preset_kind kind, int32_t slot, const char *key, const char *value, sc_error *error)
{
    return guard(error, SC_INTERNAL_ERROR, [&] {
        require(__func__, engine, key, value);
        const ConfigOptionDef &def    = definition(kind, key);
        const std::string      name   = selected_name(*engine, kind, slot);
        const ConfigOption    *stored = stored_preset(*engine, kind, name).config.option(key);
        if (stored == nullptr)
            throw Error(SC_INVALID_ARGUMENT, "\"" + name + "\" has no setting \"" + key + "\".", key);
        OptionPtr option = parse(def, *stored, json::parse(value, nullptr, false));
        if (list_scope(def) != nullptr) {
            const size_t needed = static_cast<const ConfigOptionVectorBase *>(stored)->size();
            if (static_cast<const ConfigOptionVectorBase &>(*option).size() != needed)
                throw Error(SC_INVALID_ARGUMENT, "The setting \"" + def.opt_key + "\" needs " + std::to_string(needed) + " values.", key);
        }
        store_change(*engine, kind, name, key, std::move(option));
        update_dependent(*engine);
    });
}

sc_status sc_setting_reset(sc_engine *engine, sc_preset_kind kind, int32_t slot, const char *key, sc_error *error)
{
    return guard(error, SC_INTERNAL_ERROR, [&] {
        require(__func__, engine);
        if (key != nullptr)
            definition(kind, key); // a wrong key is an error, an unchanged setting is not
        const std::string name  = selected_name(*engine, kind, slot);
        const auto        found = engine->changes[kind].find(name);
        if (found == engine->changes[kind].end())
            return;
        for (const std::string &changed : found->second.keys()) // a copy: store_change() removes them
            if (key == nullptr || changed == key)
                store_change(*engine, kind, name, changed, nullptr);
        update_dependent(*engine);
    });
}
