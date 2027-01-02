#include "support.hpp"

#include <catch2/catch_test_macros.hpp>
#include <catch2/generators/catch_generators.hpp>

#include <boost/filesystem/operations.hpp>

#include <algorithm>
#include <fstream>
#include <regex>
#include <sstream>

using nlohmann::json;
namespace fs = boost::filesystem;

static constexpr const char *STANDARD = "0.20mm Standard @BBL X1C";
static constexpr const char *A1_MINI  = "Bambu Lab A1 mini 0.4 nozzle";

static json describe(Engine &engine, const fs::path &file)
{
    return engine.json([&](char **out, sc_error *e) { return sc_file_settings_json(engine.handle, file.c_str(), out, e); });
}

static json apply(Engine &engine, const fs::path &file)
{
    return engine.json([&](char **out, sc_error *e) { return sc_file_settings_apply(engine.handle, file.c_str(), out, e); });
}

static sc_status try_to_apply(Engine &engine, const fs::path &file)
{
    char           *report = nullptr;
    const sc_status status = sc_file_settings_apply(engine.handle, file.c_str(), &report, engine.error.out());
    CHECK((report == nullptr) == (status != SC_OK));
    sc_string_free(report);
    return status;
}

// Everything a person sees of the selection.
static json everything(Engine &engine)
{
    json all = {{"selection", engine.selection()}, {"plate", engine.plate()}};
    all["printer"] = engine.settings(SC_PRESET_PRINTER);
    all["process"] = engine.settings(SC_PRESET_PROCESS);
    for (size_t slot = 0; slot < all["selection"]["filaments"].size(); ++slot)
        all["filaments"].push_back(engine.settings(SC_PRESET_FILAMENT, int32_t(slot)));
    return all;
}

// Copies of a project's settings in the folder for temporary files.
static bool left_something(const Engine &engine)
{
    const fs::directory_iterator files(engine.folder.path / "temp");
    return std::any_of(begin(files), end(files), [](const fs::directory_entry &file) {
        return file.path().filename().string().rfind("settings-", 0) == 0;
    });
}

static fs::path save(Engine &engine, const std::string &name = "project.3mf")
{
    Project         project(engine, {model("20mm_cube.obj")});
    const fs::path  path   = engine.folder.path / name;
    const sc_status status = sc_project_export_3mf(project.handle, path.c_str(), nullptr, engine.error.out());
    INFO(engine.error.message());
    REQUIRE(status == SC_OK);
    return path;
}

// A project as another program or version could have written it.
static void edit(const fs::path &file, const std::function<void(json &)> &change)
{
    json settings = saved_settings(file);
    settings["inherits_group"] = json(std::vector<std::string>(settings["filament_settings_id"].size() + 2));
    change(settings);
    write_zip_entry(file, "Metadata/project_settings.config", settings.dump(4));
}

static std::vector<json> warned_settings(const json &report)
{
    std::vector<json> settings;
    for (const json &warning : report["warnings"])
        settings.push_back(warning["setting"]);
    return settings;
}

static std::vector<std::string> changed_keys(const json &settings)
{
    std::vector<std::string> keys;
    for (const auto &[key, value] : settings["changed"].items())
        keys.push_back(key);
    return keys;
}

using Keys = std::vector<std::string>;

// The lines that are only in one of the texts, so that a failure can be read.
static Keys different_lines(const std::string &a, const std::string &b)
{
    const auto lines = [](const std::string &text) {
        std::vector<std::string> all;
        std::stringstream        stream(text);
        for (std::string line; std::getline(stream, line);)
            all.push_back(line);
        return all;
    };
    const std::vector<std::string> first = lines(a), second = lines(b);
    Keys                           found;
    for (size_t i = 0; i < std::max(first.size(), second.size()) && found.size() < 10; ++i)
        if (i >= first.size() || i >= second.size() || first[i] != second[i])
            found.push_back((i < first.size() ? first[i] : "") + " | " + (i < second.size() ? second[i] : ""));
    return found;
}

static Keys different_values(const json &a, const json &b)
{
    Keys found;
    for (const json &step : json::diff(a, b))
        found.push_back(step.dump());
    return found;
}

TEST_CASE("A project brings back everything it was saved with", "[file settings]")
{
    // The second printer has two extruders, and two kinds of nozzles for each.
    const char *printer = GENERATE(X1C, "Bambu Lab H2D 0.4 nozzle");
    CAPTURE(printer);
    Engine            engine(printer);
    const std::string first  = engine.selection()["filaments"][0];
    std::string       second = X1C_PETG;
    if (printer != std::string(X1C))
        second = "Bambu PETG Basic @BBL H2D 0.4 nozzle";
    REQUIRE(engine.select(SC_PRESET_FILAMENT, second.c_str(), 1) == SC_OK);
    REQUIRE(engine.select(SC_PRESET_FILAMENT, first.c_str(), 2) == SC_OK);

    const auto raise_last = [&engine](sc_preset_kind kind, const char *key, const char *value, int32_t slot = 0) {
        json values   = engine.settings(kind, slot)["values"][key];
        values.back() = value; // only for the last nozzle, so that its place counts
        CAPTURE(key);
        REQUIRE(engine.set(kind, key, values, slot) == SC_OK);
    };
    raise_last(SC_PRESET_PRINTER, "retraction_speed", "26");
    raise_last(SC_PRESET_PROCESS, "outer_wall_speed", "91");
    raise_last(SC_PRESET_FILAMENT, "nozzle_temperature", "213");
    raise_last(SC_PRESET_FILAMENT, "nozzle_temperature", "243", 1);
    REQUIRE(engine.set(SC_PRESET_PROCESS, "wall_loops", "5") == SC_OK);
    REQUIRE(engine.set(SC_PRESET_PRINTER, "machine_end_gcode", "; \"quoted\"\nM84\n") == SC_OK);
    REQUIRE(sc_plate_type_select(engine.handle, "Textured PEI Plate", engine.error.out()) == SC_OK);
    const json        before = everything(engine);
    const std::string gcode  = slice_cube(engine);
    const fs::path    file   = save(engine);

    // Another selection, with changes that must not survive.
    REQUIRE(engine.select(SC_PRESET_PRINTER, A1_MINI) == SC_OK);
    for (int32_t slot = 2; slot > 0; --slot)
        REQUIRE(sc_filament_remove(engine.handle, slot, engine.error.out()) == SC_OK);
    REQUIRE(engine.set(SC_PRESET_PROCESS, "wall_loops", "7") == SC_OK);
    if (GENERATE(false, true)) { // the same presets with other changes
        REQUIRE(engine.select(SC_PRESET_PRINTER, printer) == SC_OK);
        REQUIRE(engine.select(SC_PRESET_FILAMENT, first.c_str()) == SC_OK);
        REQUIRE(engine.set(SC_PRESET_PROCESS, "top_shell_layers", "9") == SC_OK);
        REQUIRE(engine.set(SC_PRESET_FILAMENT, "filament_cost", {"99"}) == SC_OK);
    }

    const json report = apply(engine, file);
    CHECK(different_values(before, everything(engine)) == Keys{});
    CHECK(report["printer"] == json({{"name", printer}, {"preset", printer}}));
    CHECK(report["filaments"].size() == 3);
    CHECK(report["filaments"][1]["preset"] == second);
    CHECK(report["gcode"] == json({"machine_end_gcode"}));
    CHECK(report["warnings"].empty());

    const auto toolpaths = [](const std::string &text) { // without the numbers of objects, which are never the same
        static const std::regex LABELS("(label id: |\nM62[45] ).*");
        return std::regex_replace(text.substr(text.find("; HEADER_BLOCK_END")), LABELS, "$1");
    };
    CHECK(different_lines(toolpaths(gcode), toolpaths(slice_cube(engine))) == Keys{}); // with the settings block
    CHECK_FALSE(left_something(engine));

    // The changes are ordinary ones.
    REQUIRE(engine.reset(SC_PRESET_PROCESS) == SC_OK);
    CHECK(engine.settings(SC_PRESET_PROCESS)["changed"].empty());
}

TEST_CASE("A project says what it was saved with", "[file settings]")
{
    Engine         engine;
    const fs::path file = save(engine, "Zażółć.3MF");
    REQUIRE(engine.select(SC_PRESET_PRINTER, A1_MINI) == SC_OK);
    const json before = everything(engine);
    CHECK(describe(engine, file) == json({{"printer", X1C},
                                          {"process", STANDARD},
                                          {"filaments", {X1C_PLA}},
                                          {"vendor", "BBL"},
                                          {"installed", true}}));
    edit(file, [](json &settings) {
        settings["printer_settings_id"] = "My MK4";
        settings["printer_model"]       = "Prusa MK4";
    });
    json other = describe(engine, file);
    CHECK(other["printer"] == "My MK4");
    CHECK(other["vendor"] == "Prusa");
    CHECK(other["installed"] == false);
    edit(file, [](json &settings) { settings["printer_model"] = "Nobody's printer"; });
    other = describe(engine, file);
    CHECK(other["vendor"] == nullptr);
    CHECK(other["installed"] == false);
    CHECK(different_values(before, everything(engine)) == Keys{});
}

TEST_CASE("The vendor of the project's printer is installed", "[file settings]")
{
    const TempFolder folder;
    const fs::path   file = folder.path / "mk4.3mf";
    json             before;
    {
        Engine engine(nullptr);
        REQUIRE(sc_vendor_install(engine.handle, "Prusa", engine.error.out()) == SC_OK);
        REQUIRE(engine.select(SC_PRESET_PRINTER, "Prusa MK4 0.4 nozzle") == SC_OK);
        REQUIRE(engine.set(SC_PRESET_PROCESS, "wall_loops", "5") == SC_OK);
        before = everything(engine);
        fs::copy_file(save(engine), file);
    }
    Engine engine(GENERATE(static_cast<const char *>(nullptr), X1C)); // without Prusa
    CHECK(describe(engine, file)["installed"] == false);
    apply(engine, file);
    CHECK(different_values(before, everything(engine)) == Keys{});
    CHECK(describe(engine, file)["installed"] == true);
}

TEST_CASE("Presets a person made become changes of the ones they are based on", "[file settings]")
{
    Engine engine;
    REQUIRE(engine.select(SC_PRESET_FILAMENT, X1C_PETG, 1) == SC_OK);
    const fs::path file = save(engine);
    edit(file, [](json &settings) {
        settings["print_settings_id"]            = "Strong";
        settings["filament_settings_id"]         = {X1C_PLA, "My PETG"};
        settings["printer_settings_id"]          = "My X1C";
        settings["inherits_group"]               = {STANDARD, "", X1C_PETG, X1C};
        settings["different_settings_to_system"] = {"wall_loops;top_shell_layers", "", "filament_cost", "machine_start_gcode"};
        settings["wall_loops"]                   = "6";
        settings["top_shell_layers"]             = "8";
        settings["filament_cost"]                = {"20", "77"};
        settings["machine_start_gcode"]          = "G28 ; mine";
    });
    const json report = apply(engine, file);
    CHECK(report["printer"] == json({{"name", "My X1C"}, {"preset", X1C}}));
    CHECK(report["process"] == json({{"name", "Strong"}, {"preset", STANDARD}}));
    CHECK(report["filaments"][1] == json({{"name", "My PETG"}, {"preset", X1C_PETG}}));
    CHECK(report["gcode"] == json({"machine_start_gcode"}));
    CHECK(report["warnings"].empty());
    CHECK(engine.selection()["filaments"] == json({X1C_PLA, X1C_PETG}));
    CHECK(changed_keys(engine.settings(SC_PRESET_PROCESS)) == Keys{"top_shell_layers", "wall_loops"});
    CHECK(engine.settings(SC_PRESET_PROCESS)["values"]["wall_loops"] == "6");
    CHECK(engine.settings(SC_PRESET_PRINTER)["values"]["machine_start_gcode"] == "G28 ; mine");
    CHECK(changed_keys(engine.settings(SC_PRESET_FILAMENT, 0)).empty());
    CHECK(engine.settings(SC_PRESET_FILAMENT, 1)["values"]["filament_cost"] == json({"77"}));
}

TEST_CASE("Slots with the same filament get the settings of the first one", "[file settings]")
{
    Engine engine;
    REQUIRE(engine.select(SC_PRESET_FILAMENT, X1C_PLA, 1) == SC_OK);
    const json     stored = engine.settings(SC_PRESET_FILAMENT)["values"]["filament_cost"][0];
    const fs::path file   = save(engine);
    const auto [first, second] = GENERATE_COPY(table<json, json>({{"77", stored}, {stored, "77"}, {"77", "78"}, {"77", "77"}}));
    CAPTURE(first, second);
    const bool own_name = GENERATE(false, true); // a preset a person made, based on the one of the other slot
    CAPTURE(own_name);
    edit(file, [&, first = first, second = second](json &settings) {
        settings["filament_cost"]                = {first, second};
        settings["different_settings_to_system"] = {"", first == stored ? "" : "filament_cost", second == stored ? "" : "filament_cost", ""};
        if (own_name) {
            settings["filament_settings_id"] = {"My PLA", X1C_PLA};
            settings["inherits_group"]       = {"", X1C_PLA, "", ""};
        }
    });
    const json report = apply(engine, file);
    CHECK(engine.selection()["filaments"] == json({X1C_PLA, X1C_PLA}));
    CHECK(engine.settings(SC_PRESET_FILAMENT, 1)["values"]["filament_cost"] == json(std::vector<json>{first}));
    CHECK(report["warnings"].size() == (first == second ? 0 : 1));
}

TEST_CASE("Presets this app does not know keep all their values", "[file settings]")
{
    Engine engine;
    REQUIRE(engine.select(SC_PRESET_PROCESS, "0.08mm Extra Fine @BBL X1C") == SC_OK);
    REQUIRE(engine.select(SC_PRESET_FILAMENT, X1C_PETG) == SC_OK);
    const json     fine = engine.settings(SC_PRESET_PROCESS);
    json           petg = engine.settings(SC_PRESET_FILAMENT);
    const fs::path file = save(engine);
    edit(file, [](json &settings) {
        settings["print_settings_id"]    = "Made from scratch";
        settings["filament_settings_id"] = {"Somebody's PETG"};
        settings["printer_settings_id"]  = "Workshop";
    });
    REQUIRE(engine.select(SC_PRESET_PRINTER, A1_MINI) == SC_OK);

    const json report = apply(engine, file);
    CHECK(report["printer"] == json({{"name", "Workshop"}, {"preset", X1C}})); // the same model and nozzle
    CHECK(report["process"] == json({{"name", "Made from scratch"}, {"preset", STANDARD}}));
    CHECK(engine.selection()["filaments"][0].get<std::string>().find("PETG") != std::string::npos);
    CHECK(report["warnings"].empty());
    CHECK(different_values(fine["values"], engine.settings(SC_PRESET_PROCESS)["values"]) == Keys{});
    json filament = engine.settings(SC_PRESET_FILAMENT);
    for (json *settings : {&petg, &filament})
        (*settings)["values"].erase("compatible_printers"); // belongs to the preset, not to the project
    CHECK(different_values(petg["values"], filament["values"]) == Keys{});
    CHECK(changed_keys(engine.settings(SC_PRESET_PRINTER)) == Keys{});
}

TEST_CASE("Values the project does not mark as changed come from our presets", "[file settings]")
{
    Engine         engine;
    const fs::path file = save(engine);
    edit(file, [](json &settings) {
        settings["wall_loops"]       = "9"; // as an older version of the preset could have it
        settings["top_shell_layers"] = "9";
        settings["different_settings_to_system"][0] = "top_shell_layers";
    });
    apply(engine, file);
    CHECK(changed_keys(engine.settings(SC_PRESET_PROCESS)) == Keys{"top_shell_layers"});
}

TEST_CASE("What cannot be taken over is reported", "[file settings]")
{
    Engine engine;
    REQUIRE(engine.select(SC_PRESET_FILAMENT, X1C_PLA, 1) == SC_OK);
    const fs::path file = save(engine);
    const auto     mark = [&file](const std::string &key, const json &value, size_t place = 0) {
        edit(file, [&](json &settings) {
            settings["different_settings_to_system"][place] = key;
            settings[key]                                   = value;
        });
    };
    const json before = everything(engine);

    SECTION("a setting of a newer version")
    {
        mark("setting_of_the_future", "1");
        const json report = apply(engine, file);
        REQUIRE(warned_settings(report) == std::vector<json>{nullptr});
        CHECK(report["warnings"][0]["text"].get<std::string>().find("setting_of_the_future") != std::string::npos);
        CHECK(different_values(before, everything(engine)) == Keys{});
    }
    SECTION("a choice of a newer version")
    {
        mark("seam_position", "moonside");
        CHECK(warned_settings(apply(engine, file)) == std::vector<json>{"seam_position"});
    }
    SECTION("a number out of range")
    {
        mark("wall_loops", "-3");
        CHECK(warned_settings(apply(engine, file)) == std::vector<json>{"wall_loops"});
        CHECK(different_values(before, everything(engine)) == Keys{});
    }
    SECTION("a script")
    {
        mark("post_process", {"/usr/bin/true"});
        CHECK(warned_settings(apply(engine, file)) == std::vector<json>{"post_process"});
        CHECK(different_values(before, everything(engine)) == Keys{});
    }
    SECTION("two ways to change one filament")
    {
        edit(file, [](json &settings) {
            settings["filament_cost"]                = {"11", "12"};
            settings["different_settings_to_system"] = {"", "filament_cost", "filament_cost", ""};
        });
        const json report = apply(engine, file);
        REQUIRE(report["warnings"].size() == 1);
        CHECK(report["warnings"][0]["text"].get<std::string>().find("for filament 2") != std::string::npos);
        CHECK(engine.settings(SC_PRESET_FILAMENT, 0)["values"]["filament_cost"] == json({"11"}));
    }
    SECTION("a plate the printer does not have")
    {
        edit(file, [](json &settings) { settings["curr_bed_type"] = "Default Plate"; });
        CHECK(apply(engine, file)["warnings"].size() == 1);
        CHECK(different_values(before, everything(engine)) == Keys{});
    }
    SECTION("the address of a printer, which nobody needs to know about")
    {
        mark("print_host", "192.0.2.7", 3);
        CHECK(apply(engine, file)["warnings"].empty());
        CHECK(different_values(before, everything(engine)) == Keys{});
        CHECK(slice_cube(engine).find("192.0.2.7") == std::string::npos);
    }
}

TEST_CASE("Projects keep their colours, and lists of a wrong length do no harm", "[file settings]")
{
    Engine engine;
    REQUIRE(engine.select(SC_PRESET_FILAMENT, X1C_PETG, 1) == SC_OK);
    REQUIRE(engine.select(SC_PRESET_FILAMENT, X1C_PLA, 2) == SC_OK);
    const fs::path file = save(engine);
    edit(file, [](json &settings) {
        settings["filament_colour"] = {"#FF0000", "#00FF00", "#0000FF"};
        settings["filament_map"]    = {"7"}; // this printer has one extruder
        for (const char *key : {"filament_multi_colour", "filament_colour_type", "filament_volume_map", "filament_nozzle_map",
                                "flush_volumes_matrix", "flush_volumes_vector", "nozzle_volume_type"})
            settings.erase(key);
    });
    REQUIRE(sc_filament_remove(engine.handle, 2, engine.error.out()) == SC_OK);
    CHECK(apply(engine, file)["warnings"].empty());
    CHECK(engine.selection()["filaments"].size() == 3);
    slice_cube(engine);
    const json again = saved_settings(save(engine, "again.3mf"));
    CHECK(again["filament_colour"] == json({"#FF0000", "#00FF00", "#0000FF"}));
    CHECK(again["filament_map"] == json({"1", "1", "1"}));
    CHECK(again["flush_volumes_matrix"].size() == 9);
}

TEST_CASE("A filament nobody knows, for a printer that names no usual filament", "[file settings]")
{
    Engine engine(nullptr);
    REQUIRE(sc_vendor_install(engine.handle, "Eryone", engine.error.out()) == SC_OK);
    REQUIRE(engine.select(SC_PRESET_PRINTER, "Eryone ER20 Klipper 0.2 nozzle") == SC_OK);
    const fs::path file = save(engine);
    edit(file, [](json &settings) { settings["filament_settings_id"] = {"Somebody's filament"}; });
    const json report = apply(engine, file);
    CHECK(report["filaments"][0]["name"] == "Somebody's filament");
    CHECK(engine.selection()["filaments"][0] == report["filaments"][0]["preset"]);
}

TEST_CASE("Projects from before version 2 keep their prime tower", "[file settings]")
{
    Engine         engine;
    const fs::path file = save(engine);
    edit(file, [](json &settings) {
        settings["version"] = "01.09.00.70";
        settings.erase("wipe_tower_wall_type");
        settings.erase("prime_tower_infill_gap");
    });
    CHECK(apply(engine, file)["warnings"].empty());
    const json process = engine.settings(SC_PRESET_PROCESS);
    CHECK(process["values"]["wipe_tower_wall_type"] == "rectangle");
    CHECK(process["values"]["prime_tower_infill_gap"] == "100%");
}

TEST_CASE("The prime tower stands where the project has it, or where its printer gets one", "[file settings][tower]")
{
    Engine         engine;
    const fs::path file     = save(engine);
    const auto     place    = [](const json &settings) { return json({settings["wipe_tower_x"], settings["wipe_tower_y"]}); };
    json           expected = place(saved_settings(file));
    SECTION("its own place")
    {
        expected = {{"100"}, {"120"}};
        edit(file, [](json &settings) {
            settings["wipe_tower_x"] = {"100"};
            settings["wipe_tower_y"] = {"120"};
        });
    }
    SECTION("none")
    {
        edit(file, [](json &settings) {
            settings.erase("wipe_tower_x");
            settings.erase("wipe_tower_y");
        });
    }
    REQUIRE(engine.select(SC_PRESET_PRINTER, A1_MINI) == SC_OK);
    REQUIRE(place(saved_settings(save(engine, "a1-mini.3mf"))) != expected);
    apply(engine, file);
    CHECK(place(saved_settings(save(engine, "opened.3mf"))) == expected);
}

TEST_CASE("Files without usable settings change nothing", "[file settings]")
{
    Engine engine;
    REQUIRE(engine.set(SC_PRESET_PROCESS, "wall_loops", "5") == SC_OK);
    const json     before = everything(engine);
    const fs::path file   = save(engine);
    const auto     expect = [&](const fs::path &path, sc_status applied, bool described) {
        CHECK(try_to_apply(engine, path) == applied);
        CHECK_FALSE(engine.error.message().empty());
        if (described) {
            CHECK(describe(engine, path).is_null() == (applied == SC_UNSUPPORTED));
        } else {
            char *out = nullptr;
            CHECK(sc_file_settings_json(engine.handle, path.c_str(), &out, engine.error.out()) == applied);
            CHECK(out == nullptr);
        }
    };
    const auto overwrite = [&file](const std::string &text) { write_zip_entry(file, "Metadata/project_settings.config", text); };

    SECTION("no file") { expect(engine.folder.path / "missing.3mf", SC_FILE_ERROR, false); }
    SECTION("another type") { expect(model("20mm_cube.obj"), SC_UNSUPPORTED, true); }
    SECTION("only a model") { expect(std::string(RESOURCES_DIR) + "/calib/filament_flow/flowrate-test-pass1.3mf", SC_UNSUPPORTED, true); }
    SECTION("empty settings") { expect(std::string(RESOURCES_DIR) + "/handy_models/OrcaBadge.3mf", SC_UNSUPPORTED, true); }
    SECTION("not an archive")
    {
        std::ofstream(file.string()) << "This is not a 3MF file.";
        expect(file, SC_FILE_ERROR, false);
    }
    SECTION("damaged settings")
    {
        overwrite(GENERATE("{\"printer_settings_id\": ", "[1, 2]", "{\"layer_height\": \"tall\", \"printer_settings_id\": \"x\"}"));
        expect(file, SC_FILE_ERROR, false);
    }
    SECTION("too many filaments")
    {
        edit(file, [](json &settings) { settings["filament_colour"] = std::vector<std::string>(5000, "#FFFFFF"); });
        expect(file, SC_FILE_ERROR, false);
    }
    SECTION("a resin printer")
    {
        edit(file, [](json &settings) { settings["printer_technology"] = "SLA"; });
        expect(file, SC_UNSUPPORTED, true);
    }
    SECTION("a printer nobody knows")
    {
        edit(file, [](json &settings) {
            settings["printer_settings_id"] = "Nobody's printer";
            settings["printer_model"]       = "Nobody's";
        });
        CHECK(try_to_apply(engine, file) == SC_PRESET_ERROR);
        CHECK(engine.error.message().find("Nobody's printer") != std::string::npos);
    }
    SECTION("more extruders than the printer it is based on")
    {
        edit(file, [](json &settings) { settings["nozzle_diameter"] = {"0.4", "0.4"}; });
        CHECK(try_to_apply(engine, file) == SC_UNSUPPORTED);
        CHECK(std::string(engine.error.raw.setting_key) == "nozzle_diameter");
    }
    CHECK(different_values(before, everything(engine)) == Keys{});
    CHECK_FALSE(left_something(engine));
}
