#include "support.hpp"

#include "setting_rules.hpp"
#include "settings.hpp"

#include <slic3r/GUI/ConfigManipulation.hpp>

#include <catch2/catch_test_macros.hpp>
#include <catch2/generators/catch_generators.hpp>
#include <catch2/matchers/catch_matchers_exception.hpp>

#include <desktop.hpp>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <map>
#include <regex>
#include <set>
#include <sstream>
#include <thread>

namespace fs = boost::filesystem;
using namespace Slic3r;
using core::SettingRule;
using nlohmann::json;

static constexpr sc_preset_kind PRINTER = SC_PRESET_PRINTER, FILAMENT = SC_PRESET_FILAMENT, PROCESS = SC_PRESET_PROCESS;

static constexpr const char *H2D   = "Bambu Lab H2D 0.4 nozzle";
static constexpr const char *VORON = "Voron 2.4 350 0.4 nozzle";

// The rules at one moment.
struct Rules
{
    Rules(Engine &engine, sc_preset_kind kind, int32_t slot = 0) : list(core::setting_rules(*engine.handle, kind, slot)) {}

    SettingRule at(const std::string &key, int index = -1) const
    {
        for (const SettingRule &rule : list)
            if (rule.key == key && rule.index == index)
                return rule;
        return {key, index};
    }
    bool        enabled(const std::string &key, int index = -1) const { return at(key, index).enabled; }
    bool        visible(const std::string &key, int index = -1) const { return at(key, index).visible; }
    std::string reason(const std::string &key, int index = -1) const { return at(key, index).reason; }
    std::vector<std::string> choices(const std::string &key) const
    {
        std::vector<std::string> values;
        for (const core::SettingChoice &choice : at(key).choices)
            values.push_back(choice.value);
        return values;
    }

    std::vector<SettingRule> list;
};

static void set(Engine &engine, sc_preset_kind kind, const std::string &key, const json &value, int32_t slot = 0)
{
    const sc_status status = engine.set(kind, key, value, slot);
    INFO(key << ": " << engine.error.message());
    REQUIRE(status == SC_OK);
}

static void choose(Engine &engine, const char *vendor, const char *printer)
{
    REQUIRE(sc_vendor_install(engine.handle, vendor, engine.error.out()) == SC_OK);
    REQUIRE(engine.select(PRINTER, printer) == SC_OK);
}

TEST_CASE("Process settings that depend on others", "[setting rules]")
{
    Engine     engine;
    const auto rules = [&] { return Rules(engine, PROCESS); };

    SECTION("ironing")
    {
        set(engine, PROCESS, "ironing_type", "no ironing");
        CHECK_FALSE(rules().visible("ironing_flow"));
        CHECK(rules().reason("ironing_flow") == "Enable ironing to use this setting.");
        set(engine, PROCESS, "ironing_type", "top");
        set(engine, PROCESS, "ironing_pattern", "rectilinear");
        CHECK(rules().visible("ironing_flow"));
        CHECK(rules().reason("ironing_flow").empty());
        CHECK(rules().enabled("ironing_angle"));
        set(engine, PROCESS, "ironing_pattern", "concentric");
        CHECK(rules().visible("ironing_angle"));
        CHECK_FALSE(rules().enabled("ironing_angle"));
        CHECK(rules().reason("ironing_angle") == "Enable ironing with the Rectilinear pattern to edit ironing angles.");
    }
    SECTION("support")
    {
        set(engine, PROCESS, "enable_support", "0");
        set(engine, PROCESS, "raft_layers", "0");
        CHECK_FALSE(rules().enabled("support_type"));
        CHECK(rules().visible("support_type"));
        CHECK(rules().reason("support_type") == "Enable support or add raft layers to edit this setting.");
        CHECK_FALSE(rules().visible("raft_expansion"));
        set(engine, PROCESS, "raft_layers", "2");
        CHECK(rules().enabled("support_type"));
        CHECK(rules().visible("raft_expansion"));

        set(engine, PROCESS, "enable_support", "1");
        set(engine, PROCESS, "support_type", "normal(auto)");
        CHECK_FALSE(rules().visible("tree_support_branch_angle"));
        CHECK(rules().choices("support_style") == std::vector<std::string>{"default", "grid", "snug"});
        CHECK(rules().visible("bridge_no_support"));
        set(engine, PROCESS, "support_type", "tree(auto)");
        set(engine, PROCESS, "support_style", "tree_slim");
        CHECK(rules().visible("tree_support_branch_angle"));
        CHECK_FALSE(rules().visible("tree_support_branch_angle_organic"));
        CHECK(rules().choices("support_style") ==
              std::vector<std::string>{"default", "tree_slim", "tree_strong", "tree_hybrid", "organic"});
        CHECK_FALSE(rules().visible("bridge_no_support"));
    }
    SECTION("prime tower")
    {
        set(engine, PROCESS, "enable_prime_tower", "1");
        set(engine, PROCESS, "wipe_tower_wall_type", "rectangle");
        CHECK(rules().visible("prime_tower_width"));
        CHECK(rules().enabled("prime_tower_width"));
        CHECK_FALSE(rules().visible("wipe_tower_rib_width"));
        set(engine, PROCESS, "wipe_tower_wall_type", "rib");
        CHECK_FALSE(rules().enabled("prime_tower_width"));
        CHECK(rules().visible("wipe_tower_rib_width"));
        set(engine, PROCESS, "enable_prime_tower", "0");
        CHECK_FALSE(rules().visible("prime_tower_width"));
        CHECK_FALSE(rules().enabled("flush_into_infill"));
        CHECK(rules().reason("prime_tower_brim_width") == "Enable the prime tower on a non-belt printer to use this setting.");
        // Cone walls are for other printers.
        CHECK(rules().choices("wipe_tower_wall_type") == std::vector<std::string>{"rectangle", "rib"});
    }
    SECTION("infill")
    {
        set(engine, PROCESS, "sparse_infill_density", "15%");
        set(engine, PROCESS, "sparse_infill_pattern", "gyroid");
        CHECK(rules().visible("sparse_infill_pattern"));
        CHECK_FALSE(rules().visible("infill_shift_step"));
        set(engine, PROCESS, "sparse_infill_pattern", "crosszag");
        CHECK(rules().visible("infill_shift_step"));
        CHECK_FALSE(rules().visible("skin_infill_density"));
        set(engine, PROCESS, "sparse_infill_pattern", "line");
        CHECK_FALSE(rules().enabled("infill_anchor_max"));
        set(engine, PROCESS, "sparse_infill_density", "0%");
        CHECK_FALSE(rules().visible("sparse_infill_pattern"));
        CHECK(rules().reason("sparse_infill_pattern") == "This setting is hidden because sparse infill density is zero.");
    }
    SECTION("spiral vase")
    {
        CHECK_FALSE(rules().visible("spiral_mode_smooth"));
        CHECK(rules().visible("overhang_reverse"));
        set(engine, PROCESS, "spiral_mode", "1");
        set(engine, PROCESS, "spiral_mode_smooth", "0");
        CHECK(rules().visible("spiral_mode_smooth"));
        CHECK_FALSE(rules().visible("spiral_mode_max_xy_smoothing"));
        CHECK_FALSE(rules().visible("overhang_reverse"));
        CHECK_FALSE(rules().enabled("top_shell_thickness"));
        CHECK_FALSE(rules().enabled("seam_slope_type"));
    }
    SECTION("names")
    {
        set(engine, PROCESS, "brim_type", "outer_only");
        CHECK(rules().at("brim_width").label.empty());
        set(engine, PROCESS, "brim_type", "brim_ears");
        CHECK(rules().at("brim_width").label == "Brim ear radius");
        CHECK(rules().visible("brim_ears_max_angle"));
    }
    SECTION("the printer")
    {
        CHECK(rules().visible("timelapse_type"));
        CHECK_FALSE(rules().visible("accel_to_decel_enable"));
        CHECK_FALSE(rules().visible("flush_into_objects")); // only for single objects
        // Only Bambu Lab's file about the printer knows this.
        CHECK_FALSE(rules().visible("enable_wrapping_detection"));
        REQUIRE(engine.select(PRINTER, H2D) == SC_OK);
        CHECK(rules().visible("enable_wrapping_detection"));
        choose(engine, "Voron", VORON);
        CHECK_FALSE(rules().visible("timelapse_type"));
        CHECK(rules().visible("accel_to_decel_enable"));
        // A change of the printer counts, too.
        set(engine, PRINTER, "gcode_flavor", "marlin2");
        CHECK_FALSE(rules().visible("accel_to_decel_enable"));
    }
}

TEST_CASE("Filament settings that depend on others", "[setting rules]")
{
    Engine     engine;
    const auto rules = [&](int32_t slot = 0) { return Rules(engine, FILAMENT, slot); };

    SECTION("overrides")
    {
        // An override that is not set can be: nil is no reason to disable it.
        CHECK(engine.settings(FILAMENT)["values"]["filament_z_hop"][0] == "nil");
        CHECK(rules().enabled("filament_z_hop"));
        CHECK(rules().enabled("filament_ironing_flow"));
        set(engine, FILAMENT, "filament_retraction_length", {"0", "0"});
        CHECK(rules().enabled("filament_retraction_length"));
        CHECK_FALSE(rules().enabled("filament_z_hop"));
        CHECK(rules().reason("filament_z_hop") ==
              "Set the filament retraction length above zero, or use the printer's value, to edit this setting.");
        CHECK(rules().enabled("filament_retract_length_toolchange"));
        set(engine, FILAMENT, "filament_retraction_length", {"0.4", "0.4"});
        CHECK(rules().enabled("filament_z_hop"));
    }
    SECTION("overrides the printer has to allow")
    {
        set(engine, FILAMENT, "filament_long_retractions_when_cut", {"0", "0"});
        CHECK(rules().visible("filament_long_retractions_when_cut"));
        CHECK_FALSE(rules().visible("filament_retraction_distances_when_cut"));
        set(engine, FILAMENT, "filament_long_retractions_when_cut", {"1", "1"});
        CHECK(rules().visible("filament_retraction_distances_when_cut"));
        set(engine, PRINTER, "enable_long_retraction_when_cut", "0");
        CHECK_FALSE(rules().visible("filament_long_retractions_when_cut"));
    }
    SECTION("pressure advance")
    {
        set(engine, FILAMENT, "enable_pressure_advance", {"0", "0"});
        CHECK_FALSE(rules().enabled("pressure_advance"));
        CHECK_FALSE(rules().visible("adaptive_pressure_advance_model"));
        set(engine, FILAMENT, "enable_pressure_advance", {"1", "1"});
        set(engine, FILAMENT, "adaptive_pressure_advance", {"1", "1"});
        CHECK(rules().enabled("pressure_advance"));
        CHECK(rules().visible("adaptive_pressure_advance_model"));
    }
    SECTION("cooling")
    {
        set(engine, FILAMENT, "close_fan_the_first_x_layers", {"1"});
        CHECK_FALSE(rules().visible("initial_layer_fan_speed"));
        set(engine, FILAMENT, "close_fan_the_first_x_layers", {"0"});
        CHECK(rules().visible("initial_layer_fan_speed"));
        set(engine, FILAMENT, "enable_overhang_bridge_fan", {"0"});
        CHECK_FALSE(rules().enabled("overhang_fan_speed"));
    }
    SECTION("slots")
    {
        REQUIRE(engine.select(FILAMENT, X1C_PETG, 1) == SC_OK);
        set(engine, FILAMENT, "slow_down_for_layer_cooling", {"1"}, 0);
        set(engine, FILAMENT, "slow_down_for_layer_cooling", {"0"}, 1);
        CHECK(rules(0).enabled("dont_slow_down_outer_wall"));
        CHECK_FALSE(rules(1).enabled("dont_slow_down_outer_wall"));
        CHECK_THROWS_AS(rules(2), core::Error);
    }
    SECTION("rows with several settings")
    {
        for (const char *key : {"cool_plate_temp_initial_layer", "cool_plate_temp", "hot_plate_temp_initial_layer", "hot_plate_temp"})
            CHECK(rules().visible(key));
        choose(engine, "Voron", VORON); // has one plate, "High Temp Plate"
        for (const char *key : {"cool_plate_temp_initial_layer", "cool_plate_temp"})
            CHECK_FALSE(rules().visible(key));
        for (const char *key : {"hot_plate_temp_initial_layer", "hot_plate_temp"})
            CHECK(rules().visible(key));
        set(engine, PRINTER, "support_air_filtration", "0");
        CHECK_FALSE(rules().visible("during_print_exhaust_fan_speed"));
        CHECK_FALSE(rules().visible("activate_air_filtration_during_print"));
    }
    SECTION("lists of printers")
    {
        CHECK_FALSE(rules().enabled("compatible_printers_condition"));
        CHECK(rules().enabled("compatible_prints_condition"));
        set(engine, FILAMENT, "compatible_printers", json::array());
        CHECK(rules().enabled("compatible_printers_condition"));
    }
}

TEST_CASE("Printer settings that depend on others", "[setting rules]")
{
    Engine     engine;
    const auto rules = [&] { return Rules(engine, PRINTER); };

    CHECK_FALSE(rules().visible("use_firmware_retraction"));
    CHECK(rules().reason("use_firmware_retraction") == "This setting is unavailable for Bambu Lab printers.");
    CHECK(rules().visible("scan_first_layer"));

    choose(engine, "Voron", VORON);
    CHECK_FALSE(rules().visible("scan_first_layer"));

    SECTION("retraction")
    {
        set(engine, PRINTER, "use_firmware_retraction", "0");
        set(engine, PRINTER, "retraction_length", {"0.5"});
        set(engine, PRINTER, "z_hop", {"0.2"});
        set(engine, PRINTER, "wipe", {"1"});
        set(engine, PRINTER, "retract_before_wipe", {"70%"});
        CHECK(rules().enabled("retraction_speed"));
        CHECK(rules().enabled("z_hop"));
        CHECK(rules().enabled("retract_lift_above"));
        CHECK(rules().enabled("wipe_distance"));
        set(engine, PRINTER, "z_hop", {"0"});
        CHECK_FALSE(rules().enabled("retract_lift_above"));
        set(engine, PRINTER, "retraction_length", {"0"});
        CHECK_FALSE(rules().enabled("retraction_speed"));
        CHECK_FALSE(rules().enabled("z_hop"));
        CHECK_FALSE(rules().enabled("wipe_distance"));

        // The desktop app asks a question at this point. Here it stays open, and the rules follow the values as they are.
        set(engine, PRINTER, "use_firmware_retraction", "1");
        CHECK_FALSE(rules().enabled("retraction_speed"));
        CHECK(rules().enabled("z_hop"));
        CHECK(rules().enabled("retraction_minimum_travel"));
    }
    SECTION("firmware")
    {
        set(engine, PRINTER, "gcode_flavor", "klipper");
        CHECK_FALSE(rules().enabled("machine_max_acceleration_travel"));
        CHECK_FALSE(rules().enabled("machine_max_junction_deviation"));
        CHECK(rules().enabled("machine_max_jerk_x"));
        CHECK_FALSE(rules().enabled("emit_machine_limits_to_gcode"));
        CHECK_FALSE(rules().visible("input_shaping_type"));
        set(engine, PRINTER, "gcode_flavor", "marlin2");
        set(engine, PRINTER, "machine_max_junction_deviation", {"0.02", "0.02"});
        CHECK(rules().enabled("machine_max_acceleration_travel"));
        CHECK(rules().enabled("machine_max_junction_deviation"));
        CHECK_FALSE(rules().enabled("machine_max_jerk_x"));
        CHECK(rules().visible("input_shaping_type"));
        CHECK(rules().choices("input_shaping_type") == std::vector<std::string>{"ZV", "Disable"});
        CHECK(rules().visible("machine_max_speed_x"));
        // The page "Motion ability" is not for every firmware.
        set(engine, PRINTER, "gcode_flavor", "smoothie");
        for (const char *key : {"machine_max_speed_x", "machine_max_jerk_e", "emit_machine_limits_to_gcode", "resonance_avoidance"})
            CHECK_FALSE(rules().visible(key));
    }
    SECTION("several filaments with one nozzle")
    {
        set(engine, PRINTER, "single_extruder_multi_material", "0");
        CHECK_FALSE(rules().enabled("manual_filament_change"));
        set(engine, PRINTER, "single_extruder_multi_material", "1");
        CHECK(rules().enabled("manual_filament_change"));
        set(engine, PRINTER, "wipe_tower_type", "type1");
        CHECK_FALSE(rules().enabled("cooling_tube_length"));
        set(engine, PRINTER, "wipe_tower_type", "type2");
        CHECK(rules().enabled("cooling_tube_length"));
    }
    SECTION("several toolheads")
    {
        set(engine, PRINTER, "is_imex", "0");
        CHECK_FALSE(rules().enabled("imex_gantry_count"));
        CHECK_FALSE(rules().visible("imex_mode_names"));
        set(engine, PRINTER, "is_imex", "1");
        set(engine, PRINTER, "imex_gantry_count", "1");
        CHECK(rules().enabled("imex_gantry_count"));
        CHECK(rules().visible("imex_mode_names"));
        const std::vector<core::SettingChoice> places = rules().at("imex_tool_layout").choices;
        REQUIRE(places.size() == 2);
        CHECK(places[0].label == "Left");
        CHECK(places[1].label == "Right");
        set(engine, PRINTER, "imex_gantry_count", "2");
        CHECK(rules().choices("imex_tool_layout").empty());
    }
}

TEST_CASE("Rules for one value of a list", "[setting rules]")
{
    Engine     engine(H2D);
    const json process = engine.settings(PROCESS), printer = engine.settings(PRINTER);
    REQUIRE(process["variants"].size() > 2);

    json accelerations = process["values"]["default_acceleration"];
    accelerations[1]   = "0";
    set(engine, PROCESS, "default_acceleration", accelerations);
    const Rules rules(engine, PROCESS);
    CHECK(rules.enabled("outer_wall_acceleration"));
    CHECK(rules.enabled("outer_wall_acceleration", 0));
    CHECK_FALSE(rules.enabled("outer_wall_acceleration", 1));
    CHECK(rules.reason("outer_wall_acceleration", 1) ==
          "Set default acceleration above zero to edit acceleration for individual extrusion roles.");
    CHECK(rules.enabled("outer_wall_acceleration", 2));

    json lengths = printer["values"]["retraction_length"];
    lengths[2]   = "0";
    set(engine, PRINTER, "retraction_length", lengths);
    const Rules printer_rules(engine, PRINTER);
    CHECK(printer_rules.enabled("retraction_speed", 1));
    CHECK_FALSE(printer_rules.enabled("retraction_speed", 2));
    CHECK(printer_rules.enabled("retraction_speed", 3));

    for (const sc_preset_kind kind : {PRINTER, FILAMENT, PROCESS}) {
        const json values = engine.settings(kind)["values"];
        for (const SettingRule &rule : Rules(engine, kind).list) {
            INFO(rule.key << ", " << rule.index);
            if (values.contains(rule.key) && rule.index >= 0)
                CHECK(size_t(rule.index) < values[rule.key].size());
        }
    }
}

TEST_CASE("Rules through the contract", "[setting rules]")
{
    Engine     engine(H2D);
    const auto read = [&](sc_preset_kind kind, int32_t slot = 0) {
        char *text = nullptr;
        INFO(engine.error.message());
        REQUIRE(sc_setting_rules_json(engine.handle, kind, slot, &text, engine.error.out()) == SC_OK);
        const json rules = json::parse(text);
        sc_string_free(text);
        return rules;
    };
    const auto find = [](const json &rules, const std::string &key) {
        const auto found = std::find_if(rules.begin(), rules.end(), [&](const json &rule) { return rule["key"] == key; });
        return found == rules.end() ? json() : *found;
    };
    set(engine, PROCESS, "ironing_type", "no ironing");
    set(engine, PROCESS, "enable_support", "1");
    set(engine, PROCESS, "support_type", "normal(auto)");
    set(engine, PROCESS, "brim_type", "brim_ears");
    json accelerations = engine.settings(PROCESS)["values"]["default_acceleration"];
    accelerations[1]   = "0";
    set(engine, PROCESS, "default_acceleration", accelerations);
    const json process = read(PROCESS);
    CHECK(find(process, "ironing_flow") ==
          json{{"key", "ironing_flow"}, {"enabled", true}, {"visible", false}, {"reason", "Enable ironing to use this setting."}});
    CHECK(find(process, "support_style") == json{{"key", "support_style"},
                                                 {"enabled", true},
                                                 {"visible", true},
                                                 {"values", {"default", "grid", "snug"}},
                                                 {"valueLabels", {"Default (Grid/Organic)", "Grid", "Snug"}}});
    CHECK(find(process, "brim_width") == json{{"key", "brim_width"}, {"enabled", true}, {"visible", true}, {"label", "Brim ear radius"}});
    CHECK(find(process, "outer_wall_acceleration")["index"] == 1);
    CHECK(find(process, "layer_height").is_null());

    // Only settings that the app knows, and only choices they have.
    char *text = nullptr;
    REQUIRE(sc_setting_definitions_json(engine.handle, &text, engine.error.out()) == SC_OK);
    const json definitions = json::parse(text);
    sc_string_free(text);
    for (const auto &[kind, name] : {std::pair(PRINTER, "printer"), {FILAMENT, "filament"}, {PROCESS, "process"}}) {
        const json rules = read(kind), values = engine.settings(kind)["values"];
        CHECK(rules.size() > 10);
        std::set<std::pair<std::string, int>> seen;
        for (const json &rule : rules) {
            CAPTURE(rule.dump());
            CHECK(seen.emplace(rule["key"], rule.value("index", -1)).second);
            const json definition = find(definitions, rule["key"]);
            REQUIRE(definition.is_object());
            CHECK(std::count(definition["presets"].begin(), definition["presets"].end(), name) == 1);
            CHECK(values.contains(rule["key"].get<std::string>()));
            for (const json &value : rule.value("values", json::array()))
                CHECK(std::count(definition["values"].begin(), definition["values"].end(), value) == 1);
            CHECK(rule.value("values", json::array()).size() == rule.value("valueLabels", json::array()).size());
        }
    }

    CHECK(sc_setting_rules_json(engine.handle, FILAMENT, 1, &text, engine.error.out()) == SC_INVALID_ARGUMENT);
    CHECK(sc_setting_rules_json(engine.handle, PROCESS, 0, nullptr, engine.error.out()) == SC_INVALID_ARGUMENT);
}

// Everything in the engine that the rules could change.
static std::string state(sc_engine &engine)
{
    std::ostringstream text;
    const auto         add = [&text](const std::string &name, const DynamicPrintConfig &config) {
        text << "[" << name << "]\n";
        for (const std::string &key : config.keys())
            text << key << " = " << config.opt_serialize(key) << "\n";
    };
    for (const sc_preset_kind kind : {PRINTER, FILAMENT, PROCESS}) {
        PresetCollection &presets = core::collection(engine, kind);
        add("edited " + presets.get_edited_preset().name, presets.get_edited_preset().config);
        add("selected " + presets.get_selected_preset().name, presets.get_selected_preset().config);
        for (const auto &[name, changes] : engine.changes[kind])
            add("changes of " + name, changes);
    }
    add("project", engine.presets.project_config);
    for (const std::string &filament : engine.presets.filament_presets)
        text << filament << "\n";
    return text.str();
}

TEST_CASE("Reading the rules changes nothing", "[setting rules]")
{
    Engine engine(nullptr);
    choose(engine, "Voron", VORON);
    // The desktop app corrects each of these while it looks at the rules.
    set(engine, PROCESS, "max_volumetric_extrusion_rate_slope", "100");
    set(engine, PROCESS, "enable_arc_fitting", "enabled");
    set(engine, PROCESS, "sparse_infill_pattern", "crosszag");
    set(engine, PROCESS, "fill_multiline", "3");
    set(engine, PROCESS, "overhang_reverse_internal_only", "1");
    set(engine, FILAMENT, "close_fan_the_first_x_layers", {"2"});
    set(engine, FILAMENT, "initial_layer_fan_speed", {"50"});
    set(engine, PRINTER, "single_extruder_multi_material", "0");
    set(engine, PRINTER, "manual_filament_change", "1");
    set(engine, PRINTER, "use_firmware_retraction", "1");
    set(engine, PRINTER, "wipe", {"1"});
    set(engine, PRINTER, "retract_before_wipe", {"70%"});
    set(engine, PRINTER, "is_imex", "1");
    set(engine, PRINTER, "imex_gantry_count", "1");
    set(engine, PRINTER, "imex_tool_layout", "rear-right");
    set(engine, PRINTER, "gcode_flavor", "marlin2");
    set(engine, PRINTER, "input_shaping_type", "MZV");

    const std::string before = state(*engine.handle);
    for (const sc_preset_kind kind : {PRINTER, FILAMENT, PROCESS})
        CHECK_FALSE(Rules(engine, kind).list.empty());
    CHECK(state(*engine.handle) == before);
}

static std::string text(const std::vector<SettingRule> &rules)
{
    std::ostringstream text;
    for (const SettingRule &rule : rules) {
        text << rule.key << " " << rule.index << " " << rule.enabled << rule.visible << " " << rule.reason << " " << rule.label;
        for (const core::SettingChoice &choice : rule.choices)
            text << " " << choice.value << "=" << choice.label;
        text << "\n";
    }
    return text.str();
}

TEST_CASE("Two engines at once do not disturb each other", "[setting rules]")
{
    Engine engine;
    // The contract allows one engine, so the second one is made by hand.
    sc_engine second;
    second.presets = engine.handle->presets;
    choose(engine, "Voron", VORON);
    set(engine, PROCESS, "enable_support", "1");

    std::map<sc_preset_kind, std::string> first_rules, second_rules;
    for (const sc_preset_kind kind : {PRINTER, FILAMENT, PROCESS}) {
        first_rules[kind]  = text(core::setting_rules(*engine.handle, kind, 0));
        second_rules[kind] = text(core::setting_rules(second, kind, 0));
        CHECK(first_rules[kind] != second_rules[kind]);
    }
    std::atomic<int> wrong{0};
    const auto       read = [&wrong](sc_engine &handle, const std::map<sc_preset_kind, std::string> &expected) {
        for (int i = 0; i < 20; ++i)
            for (const auto &[kind, rules] : expected)
                wrong += text(core::setting_rules(handle, kind, 0)) != rules;
    };
    std::thread a(read, std::ref(*engine.handle), std::cref(first_rules)), b(read, std::ref(second), std::cref(second_rules)),
        c(read, std::ref(second), std::cref(second_rules));
    a.join();
    b.join();
    c.join();
    CHECK(wrong == 0);
}

// The stand-ins in ios/compat/desktop must never answer for a person.
TEST_CASE("The desktop's dialogs stop with an error", "[setting rules]")
{
    Engine engine;
    CHECK_THROWS_WITH(GUI::wxGetApp(), "The window of the desktop app is not available here.");

    DynamicPrintConfig config = core::current_config(*engine.handle, PROCESS, 0);
    config.set_key_value("layer_height", new ConfigOptionFloat(0));
    const GUI::CurrentApp   app(engine.handle->presets);
    GUI::ConfigManipulation rules(nullptr, [](auto &&...) {}, [](auto &&...) {}, nullptr);
    CHECK_THROWS_WITH(rules.update_print_fff_config(&config, true),
                      "The desktop app would ask here: Layer height too small\nIt has been reset to 0.2");
}

// ios/Core/upstream_rules.cmake takes the rules from these functions, so they change together with upstream. This finds rules in
// other places after an upgrade: take them over as well, or add the function here with the reason why not.
TEST_CASE("All rules in Tab.cpp are known", "[setting rules]")
{
    const std::set<std::string> taken_over = {
        "TabPrint::toggle_options", "TabFilament::toggle_options", "TabFilament::update_filament_overrides_page",
        "TabPrinter::toggle_options", "toggle_compatible_condition", "Tab::compatible_widget_reload"};
    const std::map<std::string, std::string> left_out = {
        {"Tab::toggle_option", "carries the rules out"},
        {"Tab::toggle_line", "carries the rules out"},
        {"Tab::set_option_label", "carries the rules out"},
        {"Tab::get_config_manipulation", "connects ConfigManipulation.cpp to the three above"},
        {"Tab::compatible_widget_create", "does the same as compatible_widget_reload() after a click"},
        {"TabFilament::add_filament_overrides_page", "the box of an override: what is not checked has no value"},
        {"TabPrintPlate::update_mixed_filament_seq_state", "settings of a single plate, which are in no preset"},
        {"TabSLAMaterial::toggle_options", "resin printing"},
        {"TabSLAPrint::toggle_options", "resin printing"}};

    const std::regex head("^[A-Za-z].*?((\\w+::)?\\w+)\\(.*"), comment("//.*"),
        rule("\\b(toggle_option|toggle_line|set_option_label|toggle_field|toggle_print_\\w+|toggle_compatible_condition|set_enabled|"
             "set_visible|set_applicable)\\(|->toggle\\(|toggle_visible\\s*=");
    std::set<std::string> found;
    size_t                unrecorded = 0; // Field::toggle(), which Tab's functions do not see
    std::istringstream    source(read_file(fs::path(GUI_DIR) / "Tab.cpp"));
    std::string           function;
    for (std::string line; std::getline(source, line);) {
        std::smatch match;
        line = std::regex_replace(line, comment, "");
        if (!line.empty() && line.back() != ';' && std::regex_match(line, match, head))
            function = match[1];
        if (!std::regex_search(line, rule))
            continue;
        found.insert(function);
        unrecorded += taken_over.count(function) && line.find("->toggle(") != std::string::npos;
    }
    for (const std::string &name : found) {
        INFO(name);
        CHECK(taken_over.count(name) + left_out.count(name) == 1);
    }
    CHECK(found.size() == taken_over.size() + left_out.size());
    // The four in update_filament_overrides_page() also disable overrides that are not checked. The part of them that
    // depends on other settings is recorded in another way.
    CHECK(unrecorded == 4);
}

TEST_CASE("No other file has rules", "[setting rules]")
{
    std::set<std::string> found;
    for (const fs::directory_entry &entry : fs::recursive_directory_iterator(GUI_DIR)) {
        if (entry.path().extension() != ".cpp")
            continue;
        const std::string source = read_file(entry.path());
        for (const char *rule : {"toggle_line(", "toggle_option(", "set_option_label("})
            if (source.find(rule) != std::string::npos)
                found.insert(entry.path().filename().string());
    }
    CHECK(found == std::set<std::string>{"ConfigManipulation.cpp", "Tab.cpp", // taken over
                                         "ParamsPanel.cpp",                   // one rule, see below
                                         "GUI_ObjectSettings.cpp"});          // settings of single objects

    // upstream_rules.cpp has this rule by hand. The panel applies it in both branches of an "if".
    const std::string panel = read_file(fs::path(GUI_DIR) / "ParamsPanel.cpp");
    const std::string rule  = "tab_print->toggle_line(\"print_flow_ratio\", false, -1, process_flow_ratio_reason);";
    size_t            count = 0;
    for (size_t at = 0; (at = panel.find("toggle_line(", at)) != std::string::npos; ++at)
        ++count;
    CHECK(count == 2);
    CHECK(panel.find(rule) != panel.rfind(rule));
    Engine            engine;
    const SettingRule ours = Rules(engine, PROCESS).at("print_flow_ratio");
    CHECK_FALSE(ours.visible);
    CHECK(panel.find("_L(\"" + ours.reason + "\")") != std::string::npos);
}

// A rule for a name that does not exist has no effect on the desktop, and none here.
TEST_CASE("The rules name settings that exist", "[setting rules]")
{
    Engine                      engine;
    const std::set<std::string> known = {
        "bbl_calib_mark_logo",            // in no preset
        "extruders_count",                // the number of nozzle diameters
        "retract_length",                 // the setting is called retraction_length
        "single_extruder_multi_material"  // a printer setting that the process page mentions
    };
    std::set<std::string> unknown, read_only;
    for (const auto &[kind, keys] : {std::pair(PRINTER, &Preset::printer_options()), std::pair(FILAMENT, &Preset::filament_options()),
                                     std::pair(PROCESS, &Preset::print_options())}) {
        for (const auto &[key, rule] : core::upstream_setting_states(engine.handle->presets, kind,
                                                                     core::current_config(*engine.handle, kind, 0), 0, 0))
            if (std::find(keys->begin(), keys->end(), key) == keys->end())
                unknown.insert(key);
        for (const std::string &key : *keys)
            if (const ConfigOptionDef *def = print_config_def.get(key); def != nullptr && def->readonly)
                read_only.insert(key);
    }
    CHECK(unknown == known);
    // The desktop's fields disable themselves for these. So far none is in a preset; setting_rules() has to add one that is.
    CHECK(read_only.empty());
}

// Prints how long the app waits after an edit. Hidden: run it with "[.time]".
TEST_CASE("Time to read the rules", "[.time]")
{
    Engine engine(GENERATE(X1C, H2D));
    for (const auto &[kind, name] : {std::pair(PROCESS, "process"), std::pair(FILAMENT, "filament"), std::pair(PRINTER, "printer")}) {
        const size_t count = Rules(engine, kind).list.size();
        const auto   start = std::chrono::steady_clock::now();
        for (int i = 0; i < 100; ++i)
            core::setting_rules(*engine.handle, kind, 0);
        const std::chrono::duration<double, std::milli> time = std::chrono::steady_clock::now() - start;
        WARN(name << ": " << count << " rules, " << time.count() / 100 << " ms");
    }
}
