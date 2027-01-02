#include "support.hpp"

#include <catch2/catch_test_macros.hpp>

#include <map>

using nlohmann::json;

static constexpr sc_preset_kind PRINTER = SC_PRESET_PRINTER, FILAMENT = SC_PRESET_FILAMENT, PROCESS = SC_PRESET_PROCESS;

static std::map<std::string, json> definitions(Engine &engine)
{
    std::map<std::string, json> result;
    for (json &item : engine.json([&](char **out, sc_error *e) { return sc_setting_definitions_json(engine.handle, out, e); }))
        result.emplace(item["key"], item);
    return result;
}

TEST_CASE("Setting definitions", "[settings]")
{
    Engine     engine;
    const auto all = definitions(engine);
    CHECK(all.size() > 650);

    json height = all.at("layer_height");
    CHECK_FALSE(height["tooltip"].get<std::string>().empty());
    height.erase("tooltip");
    CHECK(height == json({{"key", "layer_height"}, {"presets", {"process"}}, {"type", "float"}, {"list", false}, {"mode", "simple"},
                          {"label", "Layer height"}, {"category", "Quality"}, {"unit", "mm"}, {"min", 0}, {"default", "0.2"}}));

    const json &pattern = all.at("sparse_infill_pattern");
    CHECK(pattern["type"] == "enum");
    CHECK(pattern["values"].size() == pattern["valueLabels"].size());
    CHECK_FALSE(pattern.contains("open"));

    CHECK(all.at("filament_retraction_length")["nullable"] == true);
    CHECK_FALSE(all.at("filament_flow_ratio").contains("nullable"));
    CHECK(all.at("machine_start_gcode")["multiline"] == true);
    CHECK(all.at("printable_area")["type"] == "point");
    CHECK(all.at("printable_area")["list"] == true);
    CHECK(all.at("compatible_printers")["presets"] == json({"filament", "process"}));
    CHECK_FALSE(all.at("compatible_printers").contains("per"));
    CHECK(all.at("outer_wall_speed")["per"] == "variant");
    CHECK(all.at("machine_max_speed_x")["per"] == "variantMode");
    CHECK(all.at("nozzle_diameter")["per"] == "extruder");
    CHECK(all.at("filament_type")["per"] == "filament");

    for (const char *secret : {"printhost_apikey", "printhost_password", "print_host", "post_process", "inherits", "printer_model"})
        CHECK(all.count(secret) == 0);
}

// Writing back what was read must not change anything, for every setting there is.
TEST_CASE("Every setting can be read and written", "[settings]")
{
    for (const char *printer : {X1C, "Bambu Lab H2D 0.4 nozzle"}) {
        Engine     engine(printer);
        const auto all = definitions(engine);
        for (const sc_preset_kind kind : {PRINTER, FILAMENT, PROCESS}) {
            const json   settings  = engine.settings(kind);
            const json  &values    = settings["values"];
            const size_t variants  = settings["variants"].size();
            const size_t extruders = engine.settings(PRINTER)["values"]["nozzle_diameter"].size();
            CHECK(values.size() > 100);
            CHECK(variants > 0);
            for (const auto &[key, value] : values.items()) {
                INFO(printer << ", " << key << " = " << value);
                REQUIRE(all.count(key) == 1);
                CHECK(all.at(key)["list"] == value.is_array());
                CHECK(engine.set(kind, key, value) == SC_OK);
                const std::string per = all.at(key).value("per", "");
                if (per == "variant" || per == "variantMode")
                    CHECK(value.size() == variants * (per == "variant" ? 1 : 2));
                else if (per == "extruder" && key != "extruder_printable_area") // empty when it is the whole plate
                    CHECK(value.size() == extruders);
                else if (per == "filament")
                    CHECK(value.size() == 1);
            }
            CHECK(engine.settings(kind)["changed"] == json::object());
        }
    }
}

TEST_CASE("Changing and resetting settings", "[settings]")
{
    Engine     engine;
    const json original = engine.settings(PROCESS);
    CHECK(original["preset"] == "0.20mm Standard @BBL X1C");
    CHECK(original["values"]["layer_height"] == "0.2");
    CHECK(original["changed"] == json::object());

    REQUIRE(engine.set(PROCESS, "layer_height", "0.28") == SC_OK);
    REQUIRE(engine.set(PROCESS, "sparse_infill_pattern", "gyroid") == SC_OK);
    REQUIRE(engine.set(PROCESS, "outer_wall_speed", json::array({"100", "120"})) == SC_OK);
    json now = engine.settings(PROCESS);
    CHECK(now["values"]["layer_height"] == "0.28");
    CHECK(now["values"]["outer_wall_speed"] == json::array({"100", "120"}));
    CHECK(now["changed"] == json({{"layer_height", "0.2"},
                                  {"sparse_infill_pattern", original["values"]["sparse_infill_pattern"]},
                                  {"outer_wall_speed", original["values"]["outer_wall_speed"]}}));

    // Going back by hand is the same as a reset.
    REQUIRE(engine.set(PROCESS, "layer_height", "0.20") == SC_OK);
    CHECK_FALSE(engine.settings(PROCESS)["changed"].contains("layer_height"));
    REQUIRE(engine.reset(PROCESS, "sparse_infill_pattern") == SC_OK);
    CHECK(engine.settings(PROCESS)["changed"].size() == 1);
    CHECK(engine.reset(PROCESS, "layer_height") == SC_OK); // not changed
    REQUIRE(engine.reset(PROCESS) == SC_OK);
    CHECK(engine.settings(PROCESS) == original);

    // Text survives with its line breaks and quotes.
    const std::string gcode = "G28 ; home\nM117 \"a; b\\c\"\n";
    REQUIRE(engine.set(PRINTER, "machine_start_gcode", gcode) == SC_OK);
    CHECK(engine.settings(PRINTER)["values"]["machine_start_gcode"] == gcode);
}

TEST_CASE("Values that make no sense are refused", "[settings]")
{
    Engine     engine;
    const json before  = engine.settings(PROCESS);
    const auto refused = [&](sc_preset_kind kind, const char *key, const json &value) {
        INFO(key << " = " << value);
        CHECK(engine.set(kind, key, value) == SC_VALIDATION_ERROR);
        CHECK(std::string(engine.error.raw.setting_key ? engine.error.raw.setting_key : "") == key);
        CHECK_FALSE(engine.error.message().empty());
    };
    refused(PROCESS, "layer_height", "thick");
    refused(PROCESS, "layer_height", "0.2mm");
    refused(PROCESS, "layer_height", "0,2");
    refused(PROCESS, "layer_height", "");
    refused(PROCESS, "layer_height", "-1");
    refused(PROCESS, "layer_height", "20%");
    refused(PROCESS, "layer_height", "nan");
    refused(PROCESS, "wall_loops", "2.5");
    refused(PROCESS, "wall_loops", "99999999999");
    refused(PROCESS, "sparse_infill_density", "101%");
    refused(PROCESS, "sparse_infill_pattern", "spaghetti");
    refused(PROCESS, "enable_support", "yes");
    refused(PROCESS, "outer_wall_speed", json::array({"200", "fast"}));
    refused(PROCESS, "outer_wall_speed", json::array({"200", "nil"}));
    refused(PRINTER, "printable_area", json::array({"0x0", "10"}));
    refused(PRINTER, "printable_area", json::array({"0x0,10x10"}));
    refused(PRINTER, "best_object_pos", "1x2");
    refused(PRINTER, "thumbnails", "large");
    refused(PRINTER, "thumbnails", "48x48/GIF");
    refused(PRINTER, "thumbnails", "48x48/PNG, 1000x1000/PNG");

    // Mistakes of the app
    CHECK(engine.set(PROCESS, "no_such_setting", "1") == SC_INVALID_ARGUMENT);
    CHECK(engine.set(PROCESS, "nozzle_temperature", json::array({"220"})) == SC_INVALID_ARGUMENT); // a filament's
    CHECK(engine.set(PRINTER, "printhost_apikey", "secret") == SC_INVALID_ARGUMENT);
    CHECK(engine.set(PROCESS, "layer_height", json::array({"0.2"})) == SC_INVALID_ARGUMENT);
    CHECK(engine.set(PROCESS, "layer_height", 0.2) == SC_INVALID_ARGUMENT);
    CHECK(engine.settings(PROCESS)["variants"] ==
          json::parse(R"([{"extruder": 0, "name": "Direct Drive Standard"}, {"extruder": 0, "name": "Direct Drive High Flow"}])"));
    CHECK(engine.set(PROCESS, "outer_wall_speed", "100") == SC_INVALID_ARGUMENT);
    CHECK(engine.set(PROCESS, "outer_wall_speed", json::array({"100"})) == SC_INVALID_ARGUMENT);
    CHECK(engine.set(PRINTER, "nozzle_diameter", json::array({"0.4", "0.4"})) == SC_INVALID_ARGUMENT);
    CHECK(engine.set(PROCESS, "layer_height", "0.2", 1) == SC_INVALID_ARGUMENT);
    CHECK(engine.set(FILAMENT, "nozzle_temperature", json::array({"220"}), 1) == SC_INVALID_ARGUMENT);
    CHECK(sc_setting_set(engine.handle, PROCESS, 0, "layer_height", "{", engine.error.out()) == SC_INVALID_ARGUMENT);
    CHECK(engine.reset(PROCESS, "no_such_setting") == SC_INVALID_ARGUMENT);
    CHECK(engine.settings(PROCESS) == before);
}

TEST_CASE("Settings need a printer", "[settings]")
{
    Engine engine(nullptr);
    char  *text = nullptr;
    CHECK(sc_settings_json(engine.handle, PROCESS, 0, &text, engine.error.out()) == SC_PRESET_ERROR);
    CHECK(engine.set(PROCESS, "layer_height", "0.2") == SC_PRESET_ERROR);
    CHECK(engine.reset(PROCESS) == SC_PRESET_ERROR);
    CHECK_FALSE(definitions(engine).empty());
}

TEST_CASE("Changes last as long as their preset is selected", "[settings]")
{
    Engine engine;
    REQUIRE(engine.set(PROCESS, "layer_height", "0.28") == SC_OK);
    REQUIRE(engine.set(PRINTER, "printable_height", "200") == SC_OK);
    REQUIRE(engine.set(FILAMENT, "nozzle_temperature", json::array({"205", "205"})) == SC_OK);
    const auto changed = [&](sc_preset_kind kind, int32_t slot = 0) { return engine.settings(kind, slot)["changed"].size(); };

    // Selecting the same presets, and installing a vendor, keep them.
    REQUIRE(engine.select(PROCESS, "0.20mm Standard @BBL X1C") == SC_OK);
    REQUIRE(engine.select(PRINTER, X1C) == SC_OK);
    REQUIRE(sc_vendor_install(engine.handle, "BBL", engine.error.out()) == SC_OK);
    CHECK(changed(PROCESS) == 1);
    CHECK(changed(PRINTER) == 1);
    CHECK(changed(FILAMENT) == 1);
    CHECK(engine.plate()["height"] == 200);
    CHECK(used_setting(slice_cube(engine), "layer_height") == "0.28");

    // Another process starts clean, and so does the first one afterwards.
    REQUIRE(engine.select(PROCESS, "0.16mm Optimal @BBL X1C") == SC_OK);
    CHECK(changed(PROCESS) == 0);
    REQUIRE(engine.select(PROCESS, "0.20mm Standard @BBL X1C") == SC_OK);
    CHECK(engine.settings(PROCESS)["values"]["layer_height"] == "0.2");
    CHECK(changed(PRINTER) == 1);

    REQUIRE(engine.select(PRINTER, "Bambu Lab A1 mini 0.4 nozzle") == SC_OK);
    REQUIRE(engine.select(PRINTER, X1C) == SC_OK);
    CHECK(changed(PRINTER) == 0);
}

TEST_CASE("Each filament slot has its own changes", "[settings]")
{
    static constexpr const char *MATTE = "Bambu PLA Matte @BBL X1C";
    Engine                       engine;
    REQUIRE(engine.select(FILAMENT, MATTE, 1) == SC_OK);
    REQUIRE(engine.select(FILAMENT, X1C_PLA, 2) == SC_OK);
    REQUIRE(engine.set(FILAMENT, "nozzle_temperature", json::array({"205", "205"}), 0) == SC_OK);
    REQUIRE(engine.set(FILAMENT, "nozzle_temperature", json::array({"231", "231"}), 1) == SC_OK);
    CHECK(engine.settings(FILAMENT, 1)["values"]["nozzle_temperature"] == json::array({"231", "231"}));
    CHECK(engine.settings(FILAMENT, 2)["values"]["nozzle_temperature"] == json::array({"205", "205"})); // the same preset as slot 0

    CHECK(used_setting(slice_cube(engine), "nozzle_temperature") == "205,231,205");
    // Slicing leaves the stored preset alone.
    const json matte = engine.settings(FILAMENT, 1);
    CHECK(matte["changed"]["nozzle_temperature"] != json::array({"231", "231"}));

    // The changes follow their filament when slots move.
    REQUIRE(sc_filament_remove(engine.handle, 0, engine.error.out()) == SC_OK);
    CHECK(engine.selection()["filaments"] == json({MATTE, X1C_PLA}));
    CHECK(used_setting(slice_cube(engine), "nozzle_temperature") == "231,205");
    REQUIRE(sc_filament_remove(engine.handle, 1, engine.error.out()) == SC_OK);
    CHECK(used_setting(slice_cube(engine), "nozzle_temperature") == "231");
    REQUIRE(engine.reset(FILAMENT, "nozzle_temperature") == SC_OK);
    CHECK(used_setting(slice_cube(engine), "nozzle_temperature") == matte["changed"]["nozzle_temperature"][0]);

    CHECK(sc_filament_remove(engine.handle, 0, engine.error.out()) == SC_INVALID_ARGUMENT); // the last one
    CHECK(sc_filament_remove(engine.handle, 1, engine.error.out()) == SC_INVALID_ARGUMENT);
    CHECK(sc_filament_remove(engine.handle, -1, engine.error.out()) == SC_INVALID_ARGUMENT);
}

static json preset_settings(Engine &engine, sc_preset_kind kind, const std::string &name)
{
    return engine.json([&](char **out, sc_error *e) { return sc_preset_settings_json(engine.handle, kind, name.c_str(), out, e); });
}

TEST_CASE("The settings of any preset can be read to compare it", "[settings]")
{
    Engine            engine;
    const std::string fine = "0.12mm Fine @BBL X1C", a1 = "0.20mm Standard @BBL A1";
    const json        standard = engine.settings(PROCESS);

    // What it says of a preset is what selecting that preset gives, also for one that does not fit the printer.
    const json stored = preset_settings(engine, PROCESS, fine), other = preset_settings(engine, PROCESS, a1);
    CHECK(other["preset"] == a1);
    CHECK(other["values"]["outer_wall_speed"] != standard["values"]["outer_wall_speed"]);
    CHECK(engine.selection()["process"] == standard["preset"]);
    REQUIRE(engine.select(PROCESS, fine.c_str()) == SC_OK);
    CHECK(engine.settings(PROCESS) == stored);
    CHECK(stored["values"]["layer_height"] == "0.12");
    for (const sc_preset_kind kind : {PRINTER, FILAMENT, PROCESS}) {
        const json selected = engine.settings(kind);
        CHECK(preset_settings(engine, kind, selected["preset"]) == selected);
    }

    // Changes that are not saved stay out of it, and stay.
    REQUIRE(engine.set(PROCESS, "layer_height", "0.1") == SC_OK);
    REQUIRE(engine.set(FILAMENT, "filament_flow_ratio", json::array({"0.9", "0.9"})) == SC_OK);
    CHECK(preset_settings(engine, PROCESS, fine) == stored);
    CHECK(preset_settings(engine, FILAMENT, engine.settings(FILAMENT)["preset"])["changed"] == json::object());
    CHECK(engine.settings(PROCESS)["values"]["layer_height"] == "0.1");
    CHECK(engine.settings(PROCESS)["changed"] == json({{"layer_height", "0.12"}}));

    // Saved ones are in it.
    REQUIRE(sc_preset_save(engine.handle, PROCESS, 0, "Finest", false, engine.error.out()) == SC_OK);
    REQUIRE(engine.select(PROCESS, "0.20mm Standard @BBL X1C") == SC_OK);
    CHECK(preset_settings(engine, PROCESS, "Finest")["values"]["layer_height"] == "0.1");
    CHECK(preset_settings(engine, PROCESS, fine) == stored);

    // The printer's secrets are not among the values.
    const json printer = preset_settings(engine, PRINTER, X1C);
    for (const char *key : {"print_host", "printhost_apikey", "printhost_password", "printhost_user"})
        CHECK_FALSE(printer["values"].contains(key));

    // Every preset the app is shown can be read, and no other.
    for (const sc_preset_kind kind : {PRINTER, FILAMENT, PROCESS})
        for (const json &item : engine.json([&](char **out, sc_error *e) { return sc_presets_json(engine.handle, kind, out, e); }))
            CHECK(preset_settings(engine, kind, item["name"])["values"].size() > 100);
    const auto refuses = [&](sc_preset_kind kind, const char *name, sc_status status = SC_PRESET_ERROR) {
        INFO((name == nullptr ? "null" : name));
        char *out = nullptr;
        CHECK(sc_preset_settings_json(engine.handle, kind, name, &out, engine.error.out()) == status);
        CHECK(out == nullptr);
    };
    refuses(PROCESS, "No such preset");
    CHECK(engine.error.message() == "There is no preset named \"No such preset\".");
    refuses(PROCESS, "");
    refuses(FILAMENT, fine.c_str());
    refuses(PROCESS, "Default Setting"); // the engine's own, which the app is not shown
    refuses(PRINTER, "Default Printer");
    refuses(FILAMENT, "Default Filament");
    refuses(sc_preset_kind(7), fine.c_str(), SC_INVALID_ARGUMENT);
    refuses(PROCESS, nullptr, SC_INVALID_ARGUMENT);
    CHECK(engine.settings(PROCESS) == standard);
}
