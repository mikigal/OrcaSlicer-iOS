// The name and the settings of a plate. See PartPlate.cpp, and TabPrintPlate in Tab.cpp, of the desktop app.
#include "plate_settings.hpp"
#include "calibration.hpp"
#include "engine.hpp"
#include "project.hpp"
#include "setting_rules.hpp"
#include "settings.hpp"

#include <libslic3r/FilamentMixer.hpp>
#include <libslic3r/ParameterUtils.hpp>

#include <algorithm>
#include <charconv>
#include <functional>
#include <limits>
#include <memory>
#include <numeric>
#include <set>
#include <sstream>

using namespace Slic3r;
using core::Error;
using core::FilePlateData;
using core::guard;
using core::Plate;
using core::require;
using nlohmann::json;

static constexpr const char *PLATE_TYPE = "curr_bed_type", *FIRST_LAYER = "first_layer_print_sequence", *OTHER_LAYERS = "other_layers_print_sequence",
                            *OTHER_LAYERS_COUNT = "other_layers_print_sequence_nums"; // the engine reads it together with the one before

// The desktop app has the same ones, and two more that only say whether an order of filaments is there.
static const std::set<std::string> &plate_settings()
{
    static const std::set<std::string> KEYS = {PLATE_TYPE, FIRST_LAYER, OTHER_LAYERS, "print_sequence", "skirt_start_angle", "spiral_mode"};
    return KEYS;
}

static void check_key(const std::string &key)
{
    if (plate_settings().count(key) == 0)
        throw Error(SC_INVALID_ARGUMENT, "A plate has no setting \"" + key + "\".", key);
}

// --- Orders of filaments ---------------------------------------------------------------------------------------------

// Each range has a first and a last layer, and then the numbers of all filaments.

static constexpr int TOP_LAYER = std::numeric_limits<int>::max() - 1; // as in the desktop app. One more is "nil" for the engine.

static std::vector<LayerPrintSequence> layer_ranges(const DynamicPrintConfig &config)
{
    const auto *order = config.option<ConfigOptionInts>(OTHER_LAYERS);
    const auto *count = config.option<ConfigOptionInt>(OTHER_LAYERS_COUNT);
    return order == nullptr || count == nullptr ? std::vector<LayerPrintSequence>() : get_other_layers_print_sequence(count->value, order->values);
}

static void set_layer_ranges(DynamicPrintConfig &config, const std::vector<LayerPrintSequence> &ranges)
{
    int              count = 0;
    std::vector<int> order;
    get_other_layers_print_sequence(ranges, count, order);
    config.set_key_value(OTHER_LAYERS, new ConfigOptionInts(order));
    config.set_key_value(OTHER_LAYERS_COUNT, new ConfigOptionInt(count));
}

template<class Change> static void change_orders(DynamicPrintConfig &config, Change &&change)
{
    if (auto *first = config.option<ConfigOptionInts>(FIRST_LAYER))
        change(first->values);
    if (config.has(OTHER_LAYERS)) {
        std::vector<LayerPrintSequence> ranges = layer_ranges(config);
        for (auto &[layers, order] : ranges)
            change(order);
        set_layer_ranges(config, ranges);
    }
}

void core::forget_filament(Plate &plate, const RemovedFilament &filament)
{
    const int removed = filament.slot + 1;
    change_orders(plate.config, [removed](std::vector<int> &order) {
        order.erase(std::remove(order.begin(), order.end(), removed), order.end());
        for (int &number : order)
            number -= number > removed;
    });
    forget_filament(plate.layer_actions, filament);
}

void core::fit_filaments(Plate &plate, size_t count)
{
    const int last = int(std::max<size_t>(count, 1));
    change_orders(plate.config, [last](std::vector<int> &order) {
        order.erase(std::remove_if(order.begin(), order.end(), [last](int number) { return number > last; }), order.end());
        for (int number = 1; number <= last; ++number)
            if (std::find(order.begin(), order.end(), number) == order.end())
                order.push_back(number);
    });
    fit_filaments(plate.layer_actions, count);
}

static std::string name_of_order(const std::string &key)
{
    return key == FIRST_LAYER ? "First layer filament sequence: " : "Other layers filament sequence: ";
}

// Whether the numbers from `begin` are 1, 2, 3 and so on in any order.
static bool names_each_once(std::vector<int>::const_iterator begin, std::vector<int>::const_iterator end)
{
    std::vector<int> sorted(begin, end), expected(sorted.size());
    std::sort(sorted.begin(), sorted.end());
    std::iota(expected.begin(), expected.end(), 1);
    return !sorted.empty() && sorted == expected;
}

static std::vector<int> read_numbers(const std::string &key, const json &value)
{
    if (!value.is_array() || !std::all_of(value.begin(), value.end(), [](const json &item) { return item.is_string(); }))
        throw Error(SC_INVALID_ARGUMENT, "The setting \"" + key + "\" needs an array of texts.", key);
    std::vector<int> numbers;
    for (const json &item : value) {
        const std::string &text = item.get_ref<const std::string &>();
        const char        *end  = text.data() + text.size();
        int                number = 0;
        const auto         read   = std::from_chars(text.data(), end, number);
        if (read.ec != std::errc() || read.ptr != end)
            throw Error(SC_VALIDATION_ERROR, name_of_order(key) + "\"" + text + "\" is not a whole number.", key);
        numbers.push_back(number);
    }
    return numbers;
}

// `count` is the number of filaments.
static void set_order(DynamicPrintConfig &config, const std::string &key, const std::vector<int> &numbers, size_t count)
{
    const auto refuse = [&key](const std::string &reason) { throw Error(SC_VALIDATION_ERROR, name_of_order(key) + reason, key); };
    const std::string each = count == 1 ? "the filament" : "each of the " + std::to_string(count) + " filaments";
    if (key == FIRST_LAYER) {
        if (numbers.size() != count || !names_each_once(numbers.begin(), numbers.end()))
            refuse("name " + each + " once.");
        config.set_key_value(key, new ConfigOptionInts(numbers));
        return;
    }
    const size_t length = count + 2;
    if (numbers.size() % length != 0)
        refuse("a range needs its first and last layer, and then " + each + " once.");
    std::vector<LayerPrintSequence> ranges = get_other_layers_print_sequence(int(numbers.size() / length), numbers);
    for (const auto &[layers, order] : ranges) {
        if (layers.first < 2 || layers.second < layers.first || layers.second > TOP_LAYER)
            refuse("layers " + std::to_string(layers.first) + " to " + std::to_string(layers.second) + " cannot be used. A range starts at layer 2 or higher, and ends at " +
                   std::to_string(TOP_LAYER) + " at most.");
        if (!names_each_once(order.begin(), order.end()))
            refuse("name " + each + " once in a range of layers.");
    }
    set_layer_ranges(config, ranges);
}

// --- Values ----------------------------------------------------------------------------------------------------------

static bool has_plate_type(sc_engine &engine, const DynamicPrintConfig &config)
{
    const std::vector<BedType> types = core::selectable_plate_types(engine);
    return std::find(types.begin(), types.end(), config.opt_enum<BedType>(PLATE_TYPE)) != types.end();
}

DynamicPrintConfig core::used_settings(const sc_project &project)
{
    DynamicPrintConfig settings = project.plate.config;
    settings.erase("wipe_tower_x");
    settings.erase("wipe_tower_y");
    if (settings.has(PLATE_TYPE) && !has_plate_type(project.engine, settings))
        settings.erase(PLATE_TYPE);
    return settings;
}

DynamicPrintConfig core::process_config(const sc_project &project)
{
    DynamicPrintConfig config = current_process(project);
    for (const std::string &key : project.plate.config.keys())
        if (process_settings().count(key))
            config.set_key_value(key, project.plate.config.option(key)->clone());
    return config;
}

DynamicPrintConfig core::slicing_config(const sc_project &project)
{
    const CalibrationSettings calibration(project);
    DynamicPrintConfig        config = slicing_config(project.engine);
    config.apply(used_settings(project));
    if (project.plate.config.has("wipe_tower_x"))
        config.apply_only(project.plate.config, {"wipe_tower_x", "wipe_tower_y"});
    return config;
}

bool core::is_plate(uint64_t object_id, uint64_t part_id)
{
    if (object_id == 0 && part_id != 0)
        throw Error(SC_INVALID_ARGUMENT, "A plate has no part " + std::to_string(part_id) + ".");
    return object_id == 0;
}

// An order that the engine chooses itself is an empty list.
static json value_of(const DynamicPrintConfig &config, const std::string &key)
{
    if (key == FIRST_LAYER || key == OTHER_LAYERS)
        return config.has(key) ? core::value_json(*config.option(key)) : json::array();
    return core::value_json(*config.option(key));
}

// The values the plate has without its own.
static DynamicPrintConfig inherited_config(const sc_project &project)
{
    DynamicPrintConfig config = core::current_process(project);
    config.apply_only(project.engine.presets.project_config, {PLATE_TYPE});
    return config;
}

json core::plate_settings_json(const sc_project &project)
{
    const DynamicPrintConfig inherited = inherited_config(project), own = used_settings(project);
    json                     values = json::object(), changed = json::object();
    for (const std::string &key : plate_settings()) {
        values[key] = value_of(own.has(key) ? own : inherited, key);
        if (own.has(key))
            changed[key] = value_of(inherited, key);
    }
    return {{"values", std::move(values)}, {"changed", std::move(changed)}, {"variants", variants_json(SC_PRESET_PROCESS, inherited)}};
}

// As TabPrintModel::update_model_config() and TabPrintPlate::update_mixed_filament_seq_state() in the desktop app.
json core::plate_rules_json(const sc_project &project)
{
    std::vector<SettingRule> rules   = object_setting_rules(project.engine, process_config(project));
    const auto               disable = [&rules](const char *key, const char *reason) {
        SettingRule &rule = rules.emplace_back();
        rule.key          = key;
        rule.enabled      = false;
        rule.reason       = reason;
    };
    if (!has_plate_types(project.engine))
        disable(PLATE_TYPE, "The selected printer does not support multiple bed types.");
    const auto *mixed = project.engine.presets.project_config.option<ConfigOptionBools>("filament_is_mixed");
    if (mixed != nullptr && has_any_mixed_filament(mixed->values))
        for (const char *key : {FIRST_LAYER, OTHER_LAYERS})
            disable(key, "Custom filament print order is unavailable while the plate contains mixed-color filaments.");
    return rules_json(rules, plate_settings());
}

// Puts a value into `config`, which are settings of a plate.
static void set_setting(sc_engine &engine, DynamicPrintConfig &config, const std::string &key, const json &value)
{
    if (key == FIRST_LAYER || key == OTHER_LAYERS) {
        const std::vector<int> numbers = read_numbers(key, value);
        config.erase(key);
        if (key == OTHER_LAYERS)
            config.erase(OTHER_LAYERS_COUNT);
        if (!numbers.empty())
            set_order(config, key, numbers, engine.presets.filament_presets.size());
        return;
    }
    DynamicPrintConfig changed;
    changed.set_key_value(key, core::parse_override(key, value).release());
    if (key == PLATE_TYPE && !has_plate_type(engine, changed))
        throw Error(SC_VALIDATION_ERROR, "This printer has no plate type \"" + changed.opt_serialize(key) + "\" to choose.", key);
    config.apply(changed);
}

void core::set_plate_setting(sc_project &project, const std::string &key, const json &value)
{
    check_key(key);
    require_printer(project.engine);
    DynamicPrintConfig changed = project.plate.config;
    set_setting(project.engine, changed, key, value);
    project.plate.config = std::move(changed);
}

void core::reset_plate_setting(sc_project &project, const char *key)
{
    if (key != nullptr)
        check_key(key);
    for (const std::string &own : plate_settings())
        if (key == nullptr || own == key)
            project.plate.config.erase(own);
    if (!project.plate.config.has(OTHER_LAYERS))
        project.plate.config.erase(OTHER_LAYERS_COUNT);
}

void core::forget_tower_places(sc_engine &engine)
{
    for (sc_project *project : engine.projects) {
        project->plate.config.erase("wipe_tower_x");
        project->plate.config.erase("wipe_tower_y");
    }
}

// --- Name ------------------------------------------------------------------------------------------------------------

static void check_name(const std::string &name)
{
    static constexpr size_t LONGEST = 250; // as in the desktop app
    if (std::any_of(name.begin(), name.end(), [](char c) { return (unsigned char) c < ' ' || c == 127; }))
        throw Error(SC_VALIDATION_ERROR, "The name of a plate cannot have line breaks or other control characters.");
    try {
        json(name).dump();
    } catch (const json::exception &) {
        throw Error(SC_INVALID_ARGUMENT, "The name of the plate is not UTF-8.");
    }
    if (size_t(std::count_if(name.begin(), name.end(), [](char c) { return (c & 0xC0) != 0x80; })) > LONGEST)
        throw Error(SC_VALIDATION_ERROR, "The name of a plate can have at most " + std::to_string(LONGEST) + " characters.");
}

// --- Files -----------------------------------------------------------------------------------------------------------

static std::string find_text(const FilePlateData &data, const char *name)
{
    const auto found = data.find(name);
    return found == data.end() ? "" : found->second;
}

// As sc_project_setting_set() takes it. Null when the file leaves the setting to the process or to the engine.
static json value_in_file(const FilePlateData &data, const std::string &key)
{
    std::string text = find_text(data, key == PLATE_TYPE ? "bed_type" : key.c_str());
    if (text.empty())
        return nullptr;
    if (key == FIRST_LAYER || key == OTHER_LAYERS) {
        std::istringstream stream(text);
        json               numbers = json::array();
        while (stream >> text)
            numbers.push_back(text);
        return numbers.empty() || numbers == json({"0"}) ? json(nullptr) : numbers;
    }
    if (key == PLATE_TYPE && text == "SuperTack Plate") // its name in older files
        return "Supertack Plate";
    if (key == "spiral_mode" && (text == "true" || text == "false"))
        return text == "true" ? "1" : "0";
    return text;
}

std::vector<std::string> core::settings_in_file(const FilePlateData &data)
{
    std::vector<std::string> keys;
    for (const std::string &key : plate_settings())
        if (!value_in_file(data, key).is_null())
            keys.push_back(key);
    return keys;
}

// The file can have been written with another number of filaments.
static void take_over_order(DynamicPrintConfig &config, const std::string &key, const json &value, const FilePlateData &data, size_t count,
                            const std::function<void(const std::string &, const std::string &)> &warn)
{
    std::vector<int> numbers = read_numbers(key, value);
    int              ranges  = 1;
    if (key == OTHER_LAYERS) {
        ranges = std::atoi(find_text(data, OTHER_LAYERS_COUNT).c_str());
        if (ranges < 1 || numbers.size() % size_t(ranges) != 0 || numbers.size() / size_t(ranges) < 3)
            throw Error(SC_VALIDATION_ERROR, name_of_order(key) + "its layers cannot be read.", key);
        for (size_t first = 0; first < numbers.size(); first += numbers.size() / size_t(ranges))
            numbers[first] = std::max(numbers[first], 2); // the first layer has its own order
    }
    const size_t filaments = numbers.size() / size_t(ranges) - (key == OTHER_LAYERS ? 2 : 0);
    Plate        plate;
    set_order(plate.config, key, numbers, filaments);
    core::fit_filaments(plate, count);
    if (filaments > count)
        warn(name_of_order(key) + "the file has " + std::to_string(filaments) + " filaments. Those that are missing here are left out.", key);
    config.apply(plate.config);
}

json core::take_over(sc_project &project, const std::string &name, const FilePlateData &data)
{
    refuse_calibration(project, "The settings of a file cannot be taken over for");
    require_printer(project.engine);
    json       warnings = json::array();
    const auto warn     = [&warnings](const std::string &text, const std::string &setting) {
        warnings.push_back({{"text", text}, {"setting", setting.empty() ? json(nullptr) : json(setting)}});
    };
    Plate plate;
    try {
        check_name(name);
        plate.name = name;
    } catch (const Error &error) {
        warn(std::string(error.what()) + " The name in the file is not used.", "");
    }
    for (const std::string &key : settings_in_file(data))
        try {
            const json value = value_in_file(data, key);
            if (key == FIRST_LAYER || key == OTHER_LAYERS)
                take_over_order(plate.config, key, value, data, project.engine.presets.filament_presets.size(), warn);
            else
                set_setting(project.engine, plate.config, key, value);
        } catch (const Error &error) {
            warn(std::string(error.what()) + (key == PLATE_TYPE                          ? " The selected type is used." :
                                              key == FIRST_LAYER || key == OTHER_LAYERS ? " The order is chosen when slicing." :
                                                                                          " The value of the process is used."), key);
        }

    // What this app does not have.
    std::string mode = find_text(data, "imex_parallel_mode");
    if (mode.empty())
        mode = find_text(data, "ixex_parallel_mode");
    if (!mode.empty())
        warn("The plate is printed with several heads at once in its file (\"" + mode + "\"). This app does not do that.", "imex_parallel_mode");
    const std::string grouping = find_text(data, "filament_map_mode");
    if (!grouping.empty() && grouping.compare(0, 4, "Auto") != 0 && project.engine.presets.get_printer_extruder_count() > 1)
        warn("In the file, a person chose the nozzle for each filament of the plate. This app chooses them itself.", "filament_map_mode");

    project.plate = std::move(plate);
    return warnings;
}

// --- Contract --------------------------------------------------------------------------------------------------------

sc_status sc_project_name(sc_project *project, char **name, sc_error *error)
{
    return guard(error, SC_INTERNAL_ERROR, [&] {
        require(__func__, project, name);
        *name = core::duplicate(project->plate.name);
    });
}

sc_status sc_project_name_set(sc_project *project, const char *name, sc_error *error)
{
    return guard(error, SC_INTERNAL_ERROR, [&] {
        require(__func__, project, name);
        check_name(name);
        project->plate.name = name;
    });
}
