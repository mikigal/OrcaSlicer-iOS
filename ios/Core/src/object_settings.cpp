// Settings and filaments of objects, parts and ranges of layers, like the mode "Objects" of the desktop app. See TabPrintModel in Tab.cpp for
// the settings, and GUI_ObjectList.cpp for the filaments.
#include "object_settings.hpp"
#include "emboss.hpp"
#include "engine.hpp"
#include "layer_ranges.hpp"
#include "painting.hpp"
#include "settings.hpp"

#include <libslic3r/PrintConfig.hpp>

#include <algorithm>
#include <memory>
#include <numeric>

using namespace Slic3r;
using core::Error;
using core::guard;
using core::require;
using core::Scope;
using nlohmann::json;

// --- Settings --------------------------------------------------------------------------------------------------------

static constexpr const char *LAYER_HEIGHT = "layer_height";

const std::set<std::string> &core::own_settings(Scope scope)
{
    static const auto find = [](const t_config_option_keys &keys) {
        std::set<std::string> found;
        for (const std::string &key : keys)
            if (process_settings().count(key))
                found.insert(key);
        return found;
    };
    static const auto join = [](std::set<std::string> keys, const std::set<std::string> &more) {
        keys.insert(more.begin(), more.end());
        return keys;
    };
    static const std::set<std::string> PART   = find(PrintRegionConfig().keys());
    static const std::set<std::string> OBJECT = join(find(PrintObjectConfig().keys()), PART);
    static const std::set<std::string> LAYERS = join({LAYER_HEIGHT}, PART);
    return scope == Scope::Object ? OBJECT : scope == Scope::Part ? PART : LAYERS;
}

static t_config_option_keys changed_keys(const ModelConfig &own, Scope scope)
{
    t_config_option_keys keys;
    for (const std::string &key : own.keys())
        if (core::own_settings(scope).count(key))
            keys.push_back(key);
    return keys;
}

// As Print::apply() does it. An object can have fewer values than there are variants, and "nil" for some of them.
static void override_settings(DynamicPrintConfig &config, const ModelConfig &own, Scope scope)
{
    DynamicPrintConfig values;
    values.apply_only(own.get(), changed_keys(own, scope));
    const auto      *names = config.option<ConfigOptionStrings>("print_extruder_variant");
    std::vector<int> variants(names == nullptr || names->empty() ? 1 : names->size());
    std::iota(variants.begin(), variants.end(), 0);
    update_static_print_config_from_dynamic(config, values, variants, print_options_with_variant);
}

// Negative parts, and those that only place supports or seams, have neither settings nor a filament.
static bool has_settings(const ModelVolume &part)
{
    return part.is_model_part() || part.is_modifier();
}

namespace {

// An object, one of its parts or a range of its layers.
struct Target
{
    ModelObject &object;
    ModelVolume *part;
    ModelConfig *layers;

    Scope        scope() const { return part != nullptr ? Scope::Part : layers != nullptr ? Scope::Layers : Scope::Object; }
    ModelConfig &own() const
    {
        return part != nullptr ? static_cast<ModelConfig &>(part->config) : layers != nullptr ? *layers : static_cast<ModelConfig &>(object.config);
    }
    void check(const std::string &key) const
    {
        static constexpr const char *NAMES[] = {"An object", "A part", "A range of layers"};
        if (core::own_settings(scope()).count(key) == 0)
            throw Error(SC_INVALID_ARGUMENT, NAMES[int(scope())] + std::string(" has no setting \"") + key + "\".", key);
    }
    // The values where the target has none of its own.
    DynamicPrintConfig inherited(const sc_project &project) const
    {
        DynamicPrintConfig config = core::process_config(project);
        if (scope() != Scope::Object)
            override_settings(config, object.config, Scope::Object);
        return config;
    }
    // Goes back to the inherited value. The engine needs the layer height of each range.
    void reset(sc_engine &engine, const std::string &key) const
    {
        if (layers != nullptr && key == LAYER_HEIGHT)
            layers->set_key_value(key, new ConfigOptionFloat(core::inherited_layer_height(engine, object)));
        else
            own().erase(key);
    }
};

} // namespace

static Target find_target(sc_project &project, uint64_t object_id, uint64_t part_id)
{
    ModelObject &object = core::find_object(project, object_id);
    if (part_id == 0)
        return {object, nullptr, nullptr};
    if (auto *range = core::find_layer_range(project, object, part_id))
        return {object, nullptr, &range->second};
    ModelVolume &part = core::find_part(object, part_id);
    if (!has_settings(part))
        throw Error(SC_INVALID_ARGUMENT, "Only the types \"part\" and \"modifier\" have settings and a filament.");
    return {object, &part, nullptr};
}

// --- Filaments -------------------------------------------------------------------------------------------------------

// The engine counts filaments from 1. An object without a number has the first one, and a part without one that of its object.

static constexpr const char *EXTRUDER = "extruder";

// Settings that are the number of a filament, or 0 for the one the object has anyway.
static const std::vector<std::string> FILAMENT_KEYS = {"support_filament",        "support_interface_filament", "outer_wall_filament_id",
                                                       "inner_wall_filament_id",  "sparse_infill_filament_id",  "internal_solid_filament_id",
                                                       "top_surface_filament_id", "bottom_surface_filament_id"};

static int filament_number(const ModelConfig &config)
{
    return config.has(EXTRUDER) ? std::max(config.extruder(), 0) : 0;
}

static void set_filament_number(ModelConfig &config, int number)
{
    config.set_key_value(EXTRUDER, new ConfigOptionInt(number));
}

static json to_slot(int number)
{
    return number == 0 ? json(nullptr) : json(number - 1);
}

int core::last_filament(const ModelObject &object)
{
    int        last = 0;
    const auto look = [&last](const ModelConfig &config) {
        last = std::max(last, filament_number(config));
        for (const std::string &key : FILAMENT_KEYS)
            if (config.has(key))
                last = std::max(last, config.opt_int(key));
    };
    look(object.config);
    for (const auto &[layers, config] : object.layer_config_ranges)
        look(config);
    for (const ModelVolume *part : object.volumes) {
        look(part->config);
        const std::vector<bool> &used = part->mmu_segmentation_facets.get_data().used_states;
        for (size_t state = 1; !part->mmu_segmentation_facets.empty() && state < used.size(); ++state)
            if (used[state])
                last = std::max(last, int(state));
    }
    return last;
}

void core::fit_filaments(ModelObject &object, size_t count)
{
    const int  last = int(std::max<size_t>(count, 1));
    const auto fit  = [last](ModelConfig &config, int instead) {
        if (config.has(EXTRUDER) && (config.extruder() < 0 || config.extruder() > last))
            set_filament_number(config, instead);
        for (const std::string &key : FILAMENT_KEYS)
            if (config.has(key) && config.opt_int(key) > last)
                config.erase(key);
    };
    fit(object.config, 1);
    for (ModelVolume *part : object.volumes) {
        fit(part->config, 0);
        if (!part->mmu_segmentation_facets.empty()) // the engine would look through all triangles
            part->update_extruder_count(size_t(last));
    }
    for (auto &[layers, config] : object.layer_config_ranges)
        fit(config, 0);
}

// 0 for the removed filament itself.
static int renumber(int number, int removed)
{
    return number == removed ? 0 : number > removed ? number - 1 : number;
}

static void renumber_filaments(ModelConfig &config, int removed, int instead)
{
    if (const int number = filament_number(config); number > 0) {
        const int changed = renumber(number, removed);
        set_filament_number(config, changed == 0 ? instead : changed);
    }
    for (const std::string &key : FILAMENT_KEYS) {
        const int number = config.has(key) ? config.opt_int(key) : 0;
        if (number == removed)
            config.erase(key);
        else if (number > removed)
            config.set_key_value(key, new ConfigOptionInt(number - 1));
    }
}

// As Plater::on_filaments_delete(). That one leaves out the filaments of walls, infill and the prime tower, and ranges of layers.
void core::forget_filament(ModelObject &object, const RemovedFilament &filament)
{
    const int removed = filament.slot + 1;
    for (ModelVolume *part : object.volumes) {
        if (!part->mmu_segmentation_facets.empty())
            part->update_extruder_count_when_delete_filament(filament.left, size_t(removed), 0, {});
        renumber_filaments(part->config, removed, 1);
    }
    renumber_filaments(object.config, removed, 1);
    for (auto &[layers, config] : object.layer_config_ranges)
        renumber_filaments(config, removed, 0);
}

void core::forget_filament(sc_engine &engine, const RemovedFilament &filament)
{
    for (sc_project *project : engine.projects)
        for (ModelObject *object : project->model.objects)
            forget_filament(*object, filament);

    const int                removed = filament.slot + 1;
    const DynamicPrintConfig process = current_config(engine, SC_PRESET_PROCESS, 0);
    std::vector<std::string> keys    = FILAMENT_KEYS;
    keys.push_back("wipe_tower_filament");
    for (const std::string &key : keys)
        if (const auto *number = process.option<ConfigOptionInt>(key); number != nullptr && number->value >= removed)
            change_process(engine, key, ConfigOptionInt(renumber(number->value, removed)));
}

void core::give_settings_to_object(ModelObject &object, ModelVolume &part)
{
    DynamicPrintConfig config = part.config.get();
    if (filament_number(part.config) == 0) // it has that of the object
        config.erase(EXTRUDER);
    object.config.apply(config);
    part.config.reset();
}

// --- Description -----------------------------------------------------------------------------------------------------

static const char *type_name(const ModelVolume &part)
{
    switch (part.type()) {
    case ModelVolumeType::MODEL_PART: return "part";
    case ModelVolumeType::NEGATIVE_VOLUME: return "negative";
    case ModelVolumeType::PARAMETER_MODIFIER: return "modifier";
    case ModelVolumeType::SUPPORT_BLOCKER: return "supportBlocker";
    case ModelVolumeType::SUPPORT_ENFORCER: return "supportEnforcer";
    default: return "seam";
    }
}

json core::describe_settings(const sc_project &project, const ModelObject &object)
{
    json parts = json::array(), ranges = json::array();
    for (const ModelVolume *part : object.volumes)
        parts.push_back({{"id", part->id().id},
                         {"name", part->name},
                         {"type", type_name(*part)},
                         {"triangles", part->mesh().facets_count()},
                         {"filament", to_slot(has_settings(*part) ? filament_number(part->config) : 0)},
                         {"changed", has_settings(*part) ? changed_keys(part->config, Scope::Part) : t_config_option_keys()},
                         {"emboss", core::emboss_kind(*part)}});
    for (const auto &[layers, config] : object.layer_config_ranges)
        ranges.push_back({{"id", project.layer_range_ids.at(object.id().id).at(layers)},
                          {"from", layers.first},
                          {"to", layers.second},
                          {"filament", to_slot(filament_number(config))},
                          {"changed", changed_keys(config, Scope::Layers)}});
    return {{"filament", std::max(filament_number(object.config), 1) - 1},
            {"changed", changed_keys(object.config, Scope::Object)},
            {"parts", std::move(parts)},
            {"layerRanges", std::move(ranges)},
            {"painted", painted_kinds(object)}};
}

// --- Contract --------------------------------------------------------------------------------------------------------

sc_status sc_project_settings_json(sc_project *project, uint64_t object_id, uint64_t part_id, char **out, sc_error *error)
{
    return guard(error, SC_INTERNAL_ERROR, [&] {
        require(__func__, project, out);
        if (core::is_plate(object_id, part_id)) {
            *out = core::to_c_json(core::plate_settings_json(*project));
            return;
        }
        const Target             target    = find_target(*project, object_id, part_id);
        const DynamicPrintConfig inherited = target.inherited(*project);
        DynamicPrintConfig       config    = inherited;
        override_settings(config, target.own(), target.scope());
        json values = json::object(), changed = json::object();
        for (const std::string &key : core::own_settings(target.scope()))
            if (const ConfigOption *option = config.option(key))
                values[key] = core::value_json(*option);
        for (const std::string &key : changed_keys(target.own(), target.scope()))
            if (const ConfigOption *option = inherited.option(key))
                changed[key] = core::value_json(*option);
        *out = core::to_c_json({{"values", std::move(values)},
                                {"changed", std::move(changed)},
                                {"variants", core::variants_json(SC_PRESET_PROCESS, config)}});
    });
}

sc_status sc_project_setting_rules_json(sc_project *project, uint64_t object_id, uint64_t part_id, char **out, sc_error *error)
{
    return guard(error, SC_INTERNAL_ERROR, [&] {
        require(__func__, project, out);
        if (core::is_plate(object_id, part_id)) {
            *out = core::to_c_json(core::plate_rules_json(*project));
            return;
        }
        const Target       target = find_target(*project, object_id, part_id);
        DynamicPrintConfig config = target.inherited(*project);
        override_settings(config, target.own(), target.scope());
        *out = core::to_c_json(core::rules_json(core::object_setting_rules(project->engine, config), core::own_settings(target.scope())));
    });
}

sc_status sc_project_setting_set(sc_project *project, uint64_t object_id, uint64_t part_id, const char *key, const char *value, sc_error *error)
{
    return guard(error, SC_INTERNAL_ERROR, [&] {
        require(__func__, project, key, value);
        if (core::is_plate(object_id, part_id))
            return core::set_plate_setting(*project, key, json::parse(value, nullptr, false));
        const Target target = find_target(*project, object_id, part_id);
        target.check(key);
        const DynamicPrintConfig inherited = target.inherited(*project);
        const ConfigOption      *replaced  = inherited.option(key);
        if (replaced == nullptr)
            throw Error(SC_INVALID_ARGUMENT, std::string("The process has no setting \"") + key + "\".", key);
        std::unique_ptr<ConfigOption> option = core::parse_override(key, json::parse(value, nullptr, false));
        if (!option->is_scalar()) {
            const size_t needed = static_cast<const ConfigOptionVectorBase *>(replaced)->size();
            if (static_cast<const ConfigOptionVectorBase &>(*option).size() != needed)
                throw Error(SC_INVALID_ARGUMENT, std::string("The setting \"") + key + "\" needs " + std::to_string(needed) + " values.", key);
            if (option->is_nil()) { // all of them
                target.own().erase(key);
                return;
            }
        }
        if (target.scope() == Scope::Layers && std::string(key) == LAYER_HEIGHT)
            core::check_layer_height(project->engine, option->getFloat());
        target.own().set_key_value(key, option.release());
    });
}

sc_status sc_project_setting_reset(sc_project *project, uint64_t object_id, uint64_t part_id, const char *key, sc_error *error)
{
    return guard(error, SC_INTERNAL_ERROR, [&] {
        require(__func__, project);
        if (core::is_plate(object_id, part_id))
            return core::reset_plate_setting(*project, key);
        const Target target = find_target(*project, object_id, part_id);
        if (key != nullptr)
            target.check(key);
        for (const std::string &changed : changed_keys(target.own(), target.scope()))
            if (key == nullptr || changed == key)
                target.reset(project->engine, changed);
    });
}

sc_status sc_project_filament_set(sc_project *project, uint64_t object_id, uint64_t part_id, int32_t slot, sc_error *error)
{
    return guard(error, SC_INTERNAL_ERROR, [&] {
        require(__func__, project);
        const Target target = find_target(*project, object_id, part_id);
        if (slot < -1 || (slot >= 0 && size_t(slot) >= project->engine.presets.filament_presets.size()))
            throw Error(SC_INVALID_ARGUMENT, "There is no filament slot " + std::to_string(slot) + ".");
        if (slot == -1) {
            if (target.scope() == Scope::Object)
                throw Error(SC_INVALID_ARGUMENT, "An object always has a filament.");
            if (target.layers != nullptr) // the desktop app does not show a range without a number
                set_filament_number(*target.layers, 0);
            else
                target.part->config.erase(EXTRUDER);
        } else if (target.layers != nullptr) {
            set_filament_number(*target.layers, slot + 1);
        } else if (target.part != nullptr && target.object.volumes.size() > 1) {
            set_filament_number(target.part->config, slot + 1);
        } else { // files keep no filament for the only part
            set_filament_number(target.object.config, slot + 1);
            for (ModelVolume *part : target.object.volumes)
                if (part->is_model_part())
                    part->config.erase(EXTRUDER);
        }
    });
}
