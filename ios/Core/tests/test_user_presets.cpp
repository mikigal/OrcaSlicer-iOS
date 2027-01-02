#include "support.hpp"

#include <catch2/catch_test_macros.hpp>
#include <catch2/generators/catch_generators.hpp>

#include <boost/filesystem/operations.hpp>

#include <csignal>
#include <fstream>
#include <sys/resource.h>

using nlohmann::json;
namespace fs = boost::filesystem;

static constexpr sc_preset_kind PRINTER = SC_PRESET_PRINTER, FILAMENT = SC_PRESET_FILAMENT, PROCESS = SC_PRESET_PROCESS;

static constexpr const char *STANDARD = "0.20mm Standard @BBL X1C";
static constexpr const char *H2D      = "Bambu Lab H2D 0.4 nozzle";
static constexpr const char *A1_MINI  = "Bambu Lab A1 mini 0.4 nozzle";
static constexpr const char *LIBRARY  = "Eolas Prints PETG @System"; // fits every printer

static sc_status save(Engine &engine, sc_preset_kind kind, const std::string &name, int32_t slot = 0, bool replace = false)
{
    return sc_preset_save(engine.handle, kind, slot, name.c_str(), replace, engine.error.out());
}

static sc_status remove(Engine &engine, sc_preset_kind kind, const std::string &name)
{
    return sc_preset_delete(engine.handle, kind, name.c_str(), engine.error.out());
}

static json check_name(Engine &engine, sc_preset_kind kind, const std::string &name, int32_t slot = 0)
{
    return engine.json([&](char **out, sc_error *e) { return sc_preset_name_json(engine.handle, kind, slot, name.c_str(), out, e); });
}

// Null when the list does not have it.
static json find(Engine &engine, sc_preset_kind kind, const std::string &name)
{
    for (const json &item : engine.json([&](char **out, sc_error *e) { return sc_presets_json(engine.handle, kind, out, e); }))
        if (item["name"] == name)
            return item;
    return nullptr;
}

static fs::path user_folder(const Engine &engine, sc_preset_kind kind)
{
    return engine.folder.path / "data" / "user" / "default" / (kind == PRINTER ? "machine" : kind == FILAMENT ? "filament" : "process");
}

static fs::path file_of(const Engine &engine, sc_preset_kind kind, const std::string &name)
{
    return user_folder(engine, kind) / (name + ".json");
}

// Everything a person sees of the selection, and the files of their presets.
static json everything(Engine &engine)
{
    json all = {{"selection", engine.selection()}, {"plate", engine.plate()}};
    all["printer"] = engine.settings(PRINTER);
    all["process"] = engine.settings(PROCESS);
    for (size_t slot = 0; slot < all["selection"]["filaments"].size(); ++slot)
        all["filaments"].push_back(engine.settings(FILAMENT, int32_t(slot)));
    for (const fs::directory_entry &entry : fs::recursive_directory_iterator(engine.folder.path / "data" / "user"))
        if (fs::is_regular_file(entry.path()))
            all["files"][entry.path().string()] = read_file(entry.path());
    return all;
}

// What a failed test has to say. The documents themselves are too long to read.
static std::vector<std::string> differences(const json &a, const json &b)
{
    std::vector<std::string> found;
    for (const json &step : json::diff(a, b))
        found.push_back(step.dump());
    return found;
}
static const std::vector<std::string> NONE;

static bool left_something(const Engine &engine)
{
    for (const fs::directory_entry &entry : fs::directory_iterator(engine.folder.path / "temp"))
        if (entry.path().filename().string().rfind("preset-", 0) == 0)
            return true;
    return false;
}

// A preset as another program could have put it into the folder.
static void write_preset(const Engine &engine, sc_preset_kind kind, const std::string &name, json settings, const std::string &subfolder = {})
{
    settings["name"] = name;
    settings["from"] = "User";
    if (!settings.contains("version"))
        settings["version"] = "2.5.5.0";
    const fs::path folder = user_folder(engine, kind) / subfolder;
    fs::create_directories(folder);
    std::ofstream((folder / (name + ".json")).string()) << settings.dump(4);
}

// A printer that is based on no other, with everything the X1 Carbon has.
static void write_own_printer(Engine &engine, const std::string &name)
{
    REQUIRE(engine.select(PRINTER, X1C) == SC_OK);
    json settings                   = engine.settings(PRINTER)["values"];
    settings["inherits"]            = "";
    settings["printer_model"]       = "Workshop";
    settings["printer_variant"]     = "0.4";
    settings["printer_settings_id"] = name;
    write_preset(engine, PRINTER, name, settings, "base");
}

TEST_CASE("A preset saved under a new name has the changed settings", "[user presets]")
{
    const char *printer = GENERATE(X1C, H2D); // the second has values for several nozzles
    CAPTURE(printer);
    Engine engine(printer);
    const auto [kind, old_name, changes] = GENERATE(table<sc_preset_kind, std::string, json>({
        {PROCESS, "process", {{"wall_loops", "5"}, {"outer_wall_speed", "91"}, {"sparse_infill_density", "22%"}}},
        {FILAMENT, "filament", {{"nozzle_temperature", "213"}, {"filament_retraction_length", "0.9"}, {"filament_notes", "zażółć\n\"2\""}}},
        {PRINTER, "printer", {{"retraction_speed", "26"}, {"machine_end_gcode", "; \"quoted\"\nM84\n"}, {"printable_height", "200"}}},
    }));
    const std::string name = "Zażółć 5% & 'gęślą'";
    json              old  = engine.settings(kind);
    for (const auto &[key, value] : changes.items()) {
        json changed = old["values"][key];
        (changed.is_array() ? changed.back() : changed) = value; // only for the last nozzle
        CAPTURE(key);
        REQUIRE(engine.set(kind, key, changed) == SC_OK);
    }
    json expected = engine.settings(kind);
    REQUIRE(expected["changed"].size() == 3);
    const std::string parent = old["preset"];

    INFO(engine.error.message());
    REQUIRE(save(engine, kind, name) == SC_OK);
    expected["preset"]  = name;
    expected["changed"] = json::object();
    CHECK(differences(expected, engine.settings(kind)) == NONE);
    CHECK(find(engine, kind, name)["system"] == false);
    CHECK(find(engine, kind, name)["vendor"] == nullptr);
    CHECK(find(engine, kind, name)["parent"] == parent);
    CHECK(find(engine, kind, name)["selected"] == true);
    CHECK(find(engine, kind, name)["compatible"] == true);
    CHECK_FALSE(find(engine, kind, name).contains("attached"));
    CHECK_FALSE(find(engine, kind, parent).contains("parent"));
    const json selection = engine.selection();
    CHECK((kind == FILAMENT ? selection["filaments"][0] : selection[old_name]) == name);

    const std::string gcode = slice_cube(engine);
    CHECK(used_setting(gcode, kind == PRINTER ? "printer_settings_id" : kind == PROCESS ? "print_settings_id" : "filament_settings_id")
              .find("5% & 'g") != std::string::npos);
    if (kind == PROCESS)
        CHECK(used_setting(gcode, "wall_loops") == "5");

    // The file has only what is different.
    const json file = json::parse(read_file(file_of(engine, kind, name)));
    CHECK(file["inherits"] == parent);
    CHECK(file.size() < 15);

    // The old preset is as it was.
    REQUIRE(engine.select(kind, parent.c_str()) == SC_OK);
    CHECK(differences(old, engine.settings(kind)) == NONE);

    engine.restart();
    REQUIRE(engine.select(PRINTER, kind == PRINTER ? name.c_str() : printer) == SC_OK);
    REQUIRE(engine.select(kind, name.c_str()) == SC_OK);
    CHECK(differences(expected, engine.settings(kind)) == NONE);
    CHECK(find(engine, kind, name)["parent"] == parent);
    CHECK_FALSE(left_something(engine));
}

TEST_CASE("Every filament slot with the saved preset gets the new one", "[user presets]")
{
    Engine engine;
    REQUIRE(engine.select(FILAMENT, X1C_PETG, 1) == SC_OK);
    REQUIRE(engine.select(FILAMENT, X1C_PLA, 2) == SC_OK);
    REQUIRE(engine.set(FILAMENT, "nozzle_temperature", {"213", "213"}, 2) == SC_OK);
    REQUIRE(engine.set(FILAMENT, "nozzle_temperature", {"243", "243"}, 1) == SC_OK);

    REQUIRE(save(engine, FILAMENT, "My PLA", 2) == SC_OK);
    CHECK(engine.selection()["filaments"] == json({"My PLA", X1C_PETG, "My PLA"}));
    for (const int32_t slot : {0, 2}) {
        CHECK(engine.settings(FILAMENT, slot)["values"]["nozzle_temperature"] == json({"213", "213"}));
        CHECK(engine.settings(FILAMENT, slot)["changed"].empty());
    }
    CHECK(engine.settings(FILAMENT, 1)["changed"].size() == 1); // somebody else's changes

    // The engine itself knows the changes of slot 0 only. They must survive saving another one.
    REQUIRE(engine.set(FILAMENT, "nozzle_temperature", {"214", "214"}) == SC_OK);
    REQUIRE(save(engine, FILAMENT, "My PETG", 1) == SC_OK);
    CHECK(engine.settings(FILAMENT, 0)["changed"].size() == 1);
    CHECK(engine.settings(FILAMENT, 1)["changed"].empty());
    CHECK(used_setting(slice_cube(engine), "nozzle_temperature") == "214,243,214");

    engine.restart();
    REQUIRE(engine.select(PRINTER, X1C) == SC_OK);
    REQUIRE(engine.select(FILAMENT, "My PLA") == SC_OK);
    REQUIRE(engine.select(FILAMENT, "My PETG", 1) == SC_OK);
    CHECK(used_setting(slice_cube(engine), "nozzle_temperature") == "213,243");
}

TEST_CASE("Changes can go into a person's own preset", "[user presets]")
{
    Engine engine;
    REQUIRE(engine.set(PROCESS, "wall_loops", "5") == SC_OK);
    CHECK(save(engine, PROCESS, STANDARD) == SC_VALIDATION_ERROR); // part of the system
    CHECK(engine.settings(PROCESS)["changed"].size() == 1);
    REQUIRE(save(engine, PROCESS, "Strong") == SC_OK);

    REQUIRE(engine.set(PROCESS, "wall_loops", "6") == SC_OK);
    REQUIRE(engine.set(PROCESS, "top_shell_layers", "8") == SC_OK);
    REQUIRE(save(engine, PROCESS, "Strong") == SC_OK);
    CHECK(engine.settings(PROCESS)["changed"].empty());
    CHECK(engine.settings(PROCESS)["values"]["wall_loops"] == "6");
    CHECK(find(engine, PROCESS, "Strong")["parent"] == STANDARD);

    engine.restart();
    REQUIRE(engine.select(PRINTER, X1C) == SC_OK);
    REQUIRE(engine.select(PROCESS, "Strong") == SC_OK);
    CHECK(engine.settings(PROCESS)["values"]["wall_loops"] == "6");
    CHECK(engine.settings(PROCESS)["values"]["top_shell_layers"] == "8");

    // Going back to the parent's value takes the setting out of the file.
    REQUIRE(engine.set(PROCESS, "wall_loops", "2") == SC_OK);
    REQUIRE(save(engine, PROCESS, "Strong") == SC_OK);
    CHECK_FALSE(json::parse(read_file(file_of(engine, PROCESS, "Strong"))).contains("wall_loops"));
}

TEST_CASE("Names of presets", "[user presets]")
{
    Engine engine;
    REQUIRE(save(engine, PROCESS, "Mine") == SC_OK);
    REQUIRE(engine.select(PROCESS, STANDARD) == SC_OK);

    for (const std::string &name : std::vector<std::string>{
             "", " first", "last ", "a/b", "a\\b", "what?", "a:b", "a*", "<a>", "a|b", "\"a\"", "[a]", "tab\there", "new\nline", "con", "NUL.x",
             "LPT1 ", "Mine (modified)", "Default Setting", "Default Filament", "Default Printer", std::string(151, 'a'), std::string(80, 'a') + "ą" + std::string(70, 'b'),
             "Fast.json", "fast.INI", STANDARD, "0.28mm Extra Draft @BBL X1C"}) {
        CAPTURE(name);
        const json checked = check_name(engine, PROCESS, name);
        CHECK(checked["problem"].is_string());
        CHECK(checked["exists"] == false);
        CHECK(save(engine, PROCESS, name, 0, true) == SC_VALIDATION_ERROR);
        CHECK(engine.error.message() == checked.value("problem", json("")));
    }
    CHECK(check_name(engine, FILAMENT, "Bambu PLA Basic")["problem"].is_string()); // short for the one with "@BBL X1C"
    CHECK(engine.selection()["process"] == STANDARD);
    CHECK(check_name(engine, PROCESS, "Mine") == json({{"problem", nullptr}, {"exists", true}}));
    if (fs::exists(file_of(engine, PROCESS, "mine"))) { // the disk of a Mac takes it for the same file, that of an iPhone does not
        CHECK(check_name(engine, PROCESS, "mine")["problem"].is_string());
        CHECK(save(engine, PROCESS, "mine", 0, true) == SC_VALIDATION_ERROR);
    }

    for (const std::string &name : {std::string("0.2"), std::string("ąćę 😀"), std::string(150, 'a'), std::string("Mine @X1C, 50% (2)")}) {
        CAPTURE(name);
        CHECK(check_name(engine, PROCESS, name) == json({{"problem", nullptr}, {"exists", false}}));
        CHECK(save(engine, PROCESS, name) == SC_OK);
        CHECK(check_name(engine, PROCESS, name) == json({{"problem", nullptr}, {"exists", false}})); // its own
    }
    engine.restart();
    for (const char *name : {"0.2", "ąćę 😀", "Mine @X1C, 50% (2)"})
        CHECK_FALSE(find(engine, PROCESS, name).is_null());

    CHECK(save(engine, PROCESS, "Mine") == SC_PRESET_ERROR); // no printer
    REQUIRE(engine.select(PRINTER, X1C) == SC_OK);
    CHECK(save(engine, PROCESS, "\xff") == SC_INVALID_ARGUMENT);
    CHECK(save(engine, PROCESS, "Other", 1) == SC_INVALID_ARGUMENT);
    CHECK(sc_preset_save(engine.handle, PROCESS, 0, nullptr, false, engine.error.out()) == SC_INVALID_ARGUMENT);
}

TEST_CASE("Another preset is only replaced on demand", "[user presets]")
{
    Engine engine;
    REQUIRE(engine.select(FILAMENT, X1C_PETG, 1) == SC_OK);
    REQUIRE(engine.set(FILAMENT, "filament_cost", {"77"}, 1) == SC_OK);
    REQUIRE(save(engine, FILAMENT, "Mine", 1) == SC_OK);
    REQUIRE(engine.set(FILAMENT, "filament_cost", {"78"}, 1) == SC_OK);
    REQUIRE(engine.set(FILAMENT, "filament_cost", {"11"}, 0) == SC_OK);

    const json before = everything(engine);
    CHECK(save(engine, FILAMENT, "Mine") == SC_PRESET_ERROR);
    CHECK(differences(before, everything(engine)) == NONE);

    REQUIRE(save(engine, FILAMENT, "Mine", 0, true) == SC_OK);
    CHECK(engine.selection()["filaments"] == json({"Mine", "Mine"}));
    CHECK(engine.settings(FILAMENT, 1)["values"]["filament_cost"] == json({"11"}));
    CHECK(engine.settings(FILAMENT, 1)["values"]["filament_type"] == json({"PLA"}));
    CHECK(engine.settings(FILAMENT, 1)["changed"].empty());
    CHECK(find(engine, FILAMENT, "Mine")["parent"] == X1C_PLA);

    engine.restart();
    REQUIRE(engine.select(PRINTER, X1C) == SC_OK);
    REQUIRE(engine.select(FILAMENT, "Mine") == SC_OK);
    CHECK(engine.settings(FILAMENT)["values"]["filament_cost"] == json({"11"}));
}

TEST_CASE("A preset that stands alone can be replaced, though its file is in another folder", "[user presets]")
{
    Engine engine;
    json   settings          = engine.settings(FILAMENT)["values"];
    settings["inherits"]      = "";
    settings["filament_cost"] = {"33"};
    write_preset(engine, FILAMENT, "Mine", settings, "base");
    engine.restart();
    REQUIRE(engine.select(PRINTER, X1C) == SC_OK);
    CHECK(find(engine, FILAMENT, "Mine")["parent"] == nullptr);
    REQUIRE(engine.set(FILAMENT, "filament_cost", {"11"}) == SC_OK);

    const json     before = everything(engine);
    const fs::path folder = user_folder(engine, FILAMENT) / "base";
    fs::permissions(folder, fs::owner_read | fs::owner_exe);
    CHECK(save(engine, FILAMENT, "Mine", 0, true) == SC_FILE_ERROR);
    fs::permissions(folder, fs::owner_all);
    CHECK(differences(before, everything(engine)) == NONE);

    REQUIRE(save(engine, FILAMENT, "Mine", 0, true) == SC_OK);
    CHECK(fs::is_empty(folder));
    for (int run = 0; run < 2; ++run) {
        REQUIRE(engine.select(PRINTER, X1C) == SC_OK);
        REQUIRE(engine.select(FILAMENT, "Mine") == SC_OK);
        CHECK(find(engine, FILAMENT, "Mine")["parent"] == X1C_PLA);
        CHECK(engine.settings(FILAMENT)["values"]["filament_cost"] == json({"11"}));
        engine.restart();
    }
}

TEST_CASE("Saved presets fit the same printers as before", "[user presets]")
{
    Engine engine;
    REQUIRE(save(engine, PROCESS, "My process") == SC_OK);
    REQUIRE(save(engine, FILAMENT, "My PLA") == SC_OK);
    REQUIRE(engine.select(FILAMENT, LIBRARY, 1) == SC_OK);
    REQUIRE(save(engine, FILAMENT, "My PP", 1) == SC_OK);
    REQUIRE(sc_plate_type_select(engine.handle, "Textured PEI Plate", engine.error.out()) == SC_OK);
    const json plate = engine.plate();
    REQUIRE(save(engine, PRINTER, "My printer") == SC_OK);
    REQUIRE(save(engine, PRINTER, "My other printer") == SC_OK);
    REQUIRE(save(engine, PROCESS, "My other process") == SC_OK);

    CHECK(engine.plate() == plate);
    CHECK(find(engine, PRINTER, "My other printer")["parent"] == X1C); // a copy of a copy
    CHECK(find(engine, PRINTER, "My other printer")["model"] == "Bambu Lab X1 Carbon");
    CHECK(find(engine, PROCESS, "My other process")["parent"] == STANDARD);
    if (GENERATE(false, true)) {
        engine.restart();
        REQUIRE(engine.select(PRINTER, "My other printer") == SC_OK);
        CHECK(engine.selection()["process"] == STANDARD); // what its vendor recommends
        CHECK(engine.plate()["types"] == plate["types"]);
    }
    const auto fits = [&engine](sc_preset_kind kind, const char *name) { return find(engine, kind, name)["compatible"].get<bool>(); };
    for (const char *name : {"My process", "My other process", STANDARD})
        CHECK(fits(PROCESS, name));
    for (const char *name : {"My PLA", "My PP", X1C_PLA, LIBRARY})
        CHECK(fits(FILAMENT, name));

    REQUIRE(engine.select(PRINTER, "Bambu Lab X1 0.4 nozzle") == SC_OK); // shares the presets of the X1 Carbon
    CHECK(fits(PROCESS, "My process") == fits(PROCESS, STANDARD));
    CHECK(fits(FILAMENT, "My PLA") == fits(FILAMENT, X1C_PLA));
    CHECK(fits(PROCESS, "My process"));
    CHECK_FALSE(fits(FILAMENT, "My PP")); // as in the desktop app, only for the printer it was saved with
    REQUIRE(engine.select(PRINTER, A1_MINI) == SC_OK);
    CHECK_FALSE(fits(PROCESS, "My process"));
    CHECK_FALSE(fits(FILAMENT, "My PLA"));
}

TEST_CASE("Installing vendors leaves a person's presets alone", "[user presets]")
{
    Engine engine;
    REQUIRE(engine.set(PROCESS, "wall_loops", "5") == SC_OK);
    REQUIRE(save(engine, PROCESS, "Strong") == SC_OK);
    REQUIRE(engine.set(FILAMENT, "filament_cost", {"11"}) == SC_OK);
    REQUIRE(save(engine, FILAMENT, "Cheap") == SC_OK);
    REQUIRE(engine.set(PRINTER, "printable_height", "200") == SC_OK);
    REQUIRE(save(engine, PRINTER, "Low") == SC_OK);
    REQUIRE(engine.set(PROCESS, "top_shell_layers", "8") == SC_OK); // not saved yet
    const json before = everything(engine);
    REQUIRE(sc_vendor_install(engine.handle, GENERATE("BBL", "Prusa"), engine.error.out()) == SC_OK);
    CHECK(differences(before, everything(engine)) == NONE);
    CHECK(find(engine, PROCESS, "Strong")["parent"] == STANDARD);
}

TEST_CASE("Deleting a selected preset selects the one it is based on", "[user presets]")
{
    Engine engine;
    REQUIRE(engine.select(FILAMENT, X1C_PETG, 1) == SC_OK);
    REQUIRE(engine.select(FILAMENT, X1C_PLA, 2) == SC_OK);
    const json before = everything(engine);
    REQUIRE(engine.set(PRINTER, "printable_height", "200") == SC_OK);
    REQUIRE(engine.set(PROCESS, "wall_loops", "5") == SC_OK);
    REQUIRE(engine.set(FILAMENT, "filament_cost", {"11"}) == SC_OK);
    REQUIRE(save(engine, PRINTER, "A printer") == SC_OK);
    REQUIRE(save(engine, PROCESS, "A process") == SC_OK);
    REQUIRE(save(engine, FILAMENT, "A filament") == SC_OK);
    REQUIRE(engine.set(FILAMENT, "filament_cost", {"12"}) == SC_OK); // lost with it
    REQUIRE(engine.set(FILAMENT, "filament_cost", {"13"}, 1) == SC_OK);

    REQUIRE(remove(engine, PRINTER, "A printer") == SC_OK);
    CHECK(engine.selection() == json({{"printer", X1C}, {"process", "A process"}, {"filaments", {"A filament", X1C_PETG, "A filament"}}}));
    REQUIRE(remove(engine, PROCESS, "A process") == SC_OK);
    REQUIRE(remove(engine, FILAMENT, "A filament") == SC_OK);
    CHECK(engine.settings(FILAMENT, 1)["changed"].size() == 1); // not its changes
    REQUIRE(engine.reset(FILAMENT, nullptr, 1) == SC_OK);
    CHECK(differences(before, everything(engine)) == NONE);
    for (const sc_preset_kind kind : {PRINTER, FILAMENT, PROCESS})
        CHECK(fs::is_empty(user_folder(engine, kind)));
    CHECK_FALSE(left_something(engine));

    engine.restart();
    CHECK(find(engine, PRINTER, "A printer").is_null());
    CHECK(find(engine, PROCESS, "A process").is_null());
}

TEST_CASE("Deleting a preset that is not selected keeps the selection", "[user presets]")
{
    Engine engine;
    REQUIRE(save(engine, PROCESS, "0 before the others") == SC_OK);
    REQUIRE(save(engine, PROCESS, "zz selected") == SC_OK);
    REQUIRE(engine.set(PROCESS, "wall_loops", "5") == SC_OK);
    REQUIRE(remove(engine, PROCESS, "0 before the others") == SC_OK);
    CHECK(engine.selection()["process"] == "zz selected");
    CHECK(engine.settings(PROCESS)["changed"].size() == 1);
    CHECK(used_setting(slice_cube(engine), "wall_loops") == "5");

    CHECK(remove(engine, PROCESS, "0 before the others") == SC_PRESET_ERROR);
    CHECK(remove(engine, PROCESS, STANDARD) == SC_PRESET_ERROR);
    CHECK(remove(engine, PROCESS, "Default Setting") == SC_PRESET_ERROR);
    CHECK(engine.selection()["process"] == "zz selected");

    // A copy that no longer fits the printer its parent was made for is replaced by what fits.
    REQUIRE(engine.set(PROCESS, "compatible_printers", {X1C, A1_MINI}) == SC_OK);
    REQUIRE(save(engine, PROCESS, "zz selected") == SC_OK);
    REQUIRE(engine.select(PRINTER, A1_MINI) == SC_OK);
    REQUIRE(engine.select(PROCESS, "zz selected") == SC_OK);
    REQUIRE(remove(engine, PROCESS, "zz selected") == SC_OK);
    CHECK(engine.selection()["process"] != STANDARD);
    CHECK(find(engine, PROCESS, engine.selection()["process"])["compatible"] == true);
}

TEST_CASE("A printer that stands alone takes its own presets along", "[user presets]")
{
    Engine engine;
    write_own_printer(engine, "Workshop");
    const json only_here = {{"compatible_printers", {"Workshop"}}};
    json       process = only_here, filament = only_here, shared = {{"compatible_printers", {"Workshop", X1C}}};
    process["inherits"] = shared["inherits"] = STANDARD;
    filament["inherits"]                     = X1C_PLA;
    write_preset(engine, PROCESS, "Workshop process", process);
    write_preset(engine, PROCESS, "Shared process", shared);
    write_preset(engine, FILAMENT, "Workshop PLA", filament);
    engine.restart();

    CHECK(find(engine, PRINTER, "Workshop")["parent"] == nullptr);
    CHECK(find(engine, PRINTER, "Workshop")["attached"] == json({{"filaments", {"Workshop PLA"}}, {"processes", {"Workshop process"}}}));
    REQUIRE(engine.select(PRINTER, "Workshop") == SC_OK);
    REQUIRE(engine.select(PROCESS, "Workshop process") == SC_OK);
    REQUIRE(engine.select(FILAMENT, "Workshop PLA") == SC_OK);

    SECTION("but not while another printer is based on it")
    {
        REQUIRE(save(engine, PRINTER, "Second workshop") == SC_OK);
        CHECK(find(engine, PRINTER, "Second workshop")["parent"] == "Workshop");
        const json before = everything(engine);
        CHECK(remove(engine, PRINTER, "Workshop") == SC_PRESET_ERROR);
        CHECK(engine.error.message().find("Second workshop") != std::string::npos);
        CHECK(check_name(engine, PRINTER, "Workshop")["problem"].is_string()); // it would be based on itself
        CHECK(differences(before, everything(engine)) == NONE);

        // The one that is based on it gets what it does not change itself.
        REQUIRE(engine.set(PRINTER, "printable_height", "150") == SC_OK);
        REQUIRE(save(engine, PRINTER, "Second workshop") == SC_OK);
        REQUIRE(engine.select(PRINTER, "Workshop") == SC_OK);
        REQUIRE(engine.set(PRINTER, "printable_height", "160") == SC_OK);
        REQUIRE(engine.set(PRINTER, "retraction_speed", {"27"}) == SC_OK);
        REQUIRE(save(engine, PRINTER, "Workshop") == SC_OK);
        CHECK(engine.selection()["printer"] == "Workshop");
        REQUIRE(engine.select(PRINTER, "Second workshop") == SC_OK);
        CHECK(engine.settings(PRINTER)["values"]["printable_height"] == "150");
        CHECK(engine.settings(PRINTER)["values"]["retraction_speed"] == json({"27"}));
        return;
    }
    SECTION("while another printer is in use")
    {
        REQUIRE(engine.select(PRINTER, A1_MINI) == SC_OK);
        const json before = engine.selection();
        REQUIRE(remove(engine, PRINTER, "Workshop") == SC_OK);
        CHECK(engine.selection() == before);
    }
    SECTION("and the next printer is selected")
    {
        REQUIRE(engine.select(PRINTER, X1C) == SC_OK);
        REQUIRE(engine.select(PRINTER, "Workshop") == SC_OK);
        REQUIRE(engine.select(PROCESS, "Workshop process") == SC_OK);
        REQUIRE(remove(engine, PRINTER, "Workshop") == SC_OK);
        CHECK(engine.selection()["printer"] == X1C);
        CHECK(find(engine, PROCESS, engine.selection()["process"])["compatible"] == true);
        slice_cube(engine);
    }
    SECTION("and no printer is selected when there is no other")
    {
        REQUIRE(remove(engine, PRINTER, "Workshop") == SC_OK);
        char *out = nullptr;
        CHECK(sc_selection_json(engine.handle, &out, engine.error.out()) == SC_PRESET_ERROR);
        REQUIRE(engine.select(PRINTER, X1C) == SC_OK);
        slice_cube(engine);
    }
    for (int run = 0; run < 2; ++run) {
        CHECK(find(engine, PRINTER, "Workshop").is_null());
        CHECK(find(engine, PROCESS, "Workshop process").is_null());
        CHECK(find(engine, FILAMENT, "Workshop PLA").is_null());
        CHECK_FALSE(find(engine, PROCESS, "Shared process").is_null());
        engine.restart();
    }
}

TEST_CASE("No filament slot keeps a preset that was deleted with its printer", "[user presets]")
{
    Engine engine;
    write_own_printer(engine, "Workshop");
    for (const char *name : {"Another PLA", "Workshop PLA"})
        write_preset(engine, FILAMENT, name, {{"compatible_printers", {"Workshop"}}, {"inherits", X1C_PLA}});
    engine.restart();
    const bool has_other = GENERATE(true, false);
    CAPTURE(has_other);
    if (has_other)
        REQUIRE(engine.select(PRINTER, X1C) == SC_OK);
    REQUIRE(engine.select(PRINTER, "Workshop") == SC_OK);
    REQUIRE(engine.select(FILAMENT, "Workshop PLA", 0) == SC_OK);
    REQUIRE(engine.select(FILAMENT, "Another PLA", 1) == SC_OK);
    REQUIRE(engine.select(FILAMENT, "Workshop PLA", 2) == SC_OK);

    REQUIRE(remove(engine, PRINTER, "Workshop") == SC_OK);
    if (!has_other)
        REQUIRE(engine.select(PRINTER, X1C) == SC_OK);
    const json filaments = engine.selection()["filaments"];
    CHECK(filaments.size() == (has_other ? 3 : 1)); // without a printer it is like the first launch
    for (const json &name : filaments) {
        CAPTURE(name);
        CHECK(find(engine, FILAMENT, name)["compatible"] == true);
    }
    slice_cube(engine);
}

static fs::path save_project(Engine &engine)
{
    Project        project(engine, {model("20mm_cube.obj")});
    const fs::path path = engine.folder.path / "project.3mf";
    REQUIRE(sc_project_export_3mf(project.handle, path.c_str(), nullptr, engine.error.out()) == SC_OK);
    return path;
}

TEST_CASE("Projects with a person's presets", "[user presets][3mf]")
{
    Engine engine;
    REQUIRE(engine.select(FILAMENT, X1C_PETG, 1) == SC_OK);
    REQUIRE(engine.set(PROCESS, "wall_loops", "5") == SC_OK);
    REQUIRE(engine.set(FILAMENT, "filament_cost", {"11"}) == SC_OK);
    REQUIRE(engine.set(FILAMENT, "filament_cost", {"12"}, 1) == SC_OK);
    REQUIRE(engine.set(PRINTER, "printable_height", "200") == SC_OK);
    REQUIRE(save(engine, PROCESS, "Strong") == SC_OK);
    REQUIRE(save(engine, FILAMENT, "My PLA", 0) == SC_OK);
    REQUIRE(save(engine, FILAMENT, "My PETG", 1) == SC_OK);
    REQUIRE(save(engine, PRINTER, "Low") == SC_OK);
    REQUIRE(engine.set(PROCESS, "top_shell_layers", "8") == SC_OK); // changed, but not saved
    REQUIRE(engine.set(FILAMENT, "filament_density", {"1.3"}, 1) == SC_OK);
    const json     before = everything(engine);
    const fs::path file   = save_project(engine);
    const auto     apply  = [&] {
        return engine.json([&](char **out, sc_error *e) { return sc_file_settings_apply(engine.handle, file.c_str(), out, e); });
    };

    const json saved = saved_settings(file);
    CHECK(saved["print_settings_id"] == "Strong");
    CHECK(saved["inherits_group"] == json({STANDARD, X1C_PLA, X1C_PETG, X1C}));
    CHECK(saved["different_settings_to_system"][0] == "top_shell_layers;wall_loops");
    CHECK(saved["different_settings_to_system"][3] == "printable_height");

    SECTION("on the same device")
    {
        REQUIRE(engine.select(PRINTER, A1_MINI) == SC_OK);
        const json about = engine.json([&](char **out, sc_error *e) { return sc_file_settings_json(engine.handle, file.c_str(), out, e); });
        CHECK(about["printer"] == "Low");
        CHECK(about["vendor"] == "BBL");
        CHECK(about["installed"] == true);
        const json report = apply();
        CHECK(report["printer"] == json({{"name", "Low"}, {"preset", "Low"}}));
        CHECK(report["warnings"].empty());
        CHECK(differences(before, everything(engine)) == NONE);
    }
    SECTION("on another device")
    {
        REQUIRE(remove(engine, PRINTER, "Low") == SC_OK);
        REQUIRE(remove(engine, PROCESS, "Strong") == SC_OK);
        REQUIRE(remove(engine, FILAMENT, "My PLA") == SC_OK);
        REQUIRE(remove(engine, FILAMENT, "My PETG") == SC_OK);
        const json report = apply();
        CHECK(report["printer"] == json({{"name", "Low"}, {"preset", X1C}}));
        CHECK(report["process"] == json({{"name", "Strong"}, {"preset", STANDARD}}));
        CHECK(report["filaments"][1] == json({{"name", "My PETG"}, {"preset", X1C_PETG}}));
        CHECK(report["warnings"].empty());
        const json after = everything(engine);
        for (const char *kind : {"printer", "process"})
            CHECK(differences(before[kind]["values"], after[kind]["values"]) == NONE);
        for (size_t slot : {0, 1})
            CHECK(differences(before["filaments"][slot]["values"], after["filaments"][slot]["values"]) == NONE);
        CHECK(after["process"]["changed"].size() == 2);
        CHECK(after["filaments"][1]["changed"].size() == 2);
    }
    SECTION("where the preset is another one")
    {
        REQUIRE(engine.set(PROCESS, "wall_loops", "7") == SC_OK);
        REQUIRE(engine.set(PROCESS, "bottom_shell_layers", "6") == SC_OK);
        REQUIRE(save(engine, PROCESS, "Strong") == SC_OK);
        apply();
        CHECK(engine.selection()["process"] == "Strong");
        CHECK(differences(before["process"]["values"], engine.settings(PROCESS)["values"]) == NONE); // as in the project
        CHECK(engine.settings(PROCESS)["changed"].size() == 2); // wall_loops and bottom_shell_layers
    }
}

TEST_CASE("Saved presets hold no secrets", "[user presets]")
{
    const std::vector<std::pair<const char *, const char *>> SECRETS = {
        {"print_host", "192.0.2.7"}, {"print_host_webui", "http://192.0.2.8"}, {"printhost_apikey", "TOPSECRET-KEY"},
        {"printhost_cafile", "/Users/somebody/ca.pem"}, {"printhost_user", "somebody"}, {"printhost_password", "TOPSECRET-PASSWORD"},
        {"printhost_port", "TOPSECRET-PORT"}, {"flashforge_serial_number", "TOPSECRET-SERIAL"}};
    Engine engine;
    json   settings = {{"printable_height", "200"}};
    for (const auto &[key, value] : SECRETS)
        settings[key] = value;
    const bool stands_alone = GENERATE(false, true);
    CAPTURE(stands_alone);
    if (stands_alone) {
        write_own_printer(engine, "Foreign");
        json all = json::parse(read_file(user_folder(engine, PRINTER) / "base" / "Foreign.json"));
        all.update(settings);
        write_preset(engine, PRINTER, "Foreign", all, "base");
    } else {
        settings["inherits"] = X1C;
        write_preset(engine, PRINTER, "Foreign", settings);
    }
    engine.restart();
    REQUIRE(engine.select(PRINTER, "Foreign") == SC_OK);

    REQUIRE(save(engine, PRINTER, "Copy") == SC_OK);
    REQUIRE(save(engine, PRINTER, "Copy of the copy") == SC_OK);
    for (const auto &[key, value] : SECRETS)
        CHECK(engine.set(PRINTER, key, value) == SC_INVALID_ARGUMENT); // so they cannot come from changed settings either
    REQUIRE(engine.select(PRINTER, "Foreign") == SC_OK);
    REQUIRE(save(engine, PRINTER, "Foreign") == SC_OK);
    REQUIRE(save(engine, PROCESS, "Process") == SC_OK);
    size_t files = 0;
    for (const fs::directory_entry &entry : fs::recursive_directory_iterator(engine.folder.path / "data" / "user"))
        if (fs::is_regular_file(entry.path())) {
            const std::string text = read_file(entry.path());
            ++files;
            CAPTURE(entry.path().string());
            for (const auto &[key, value] : SECRETS)
                CHECK(text.find(value) == std::string::npos);
        }
    CHECK(files == 8); // a .json and an .info for each
    CHECK(engine.settings(PRINTER)["values"]["printable_height"] == "200");
}

// While it lives, no file can become larger. Writing then fails like on a full disk.
struct FullDisk
{
    FullDisk()
    {
        std::signal(SIGXFSZ, SIG_IGN);
        ::getrlimit(RLIMIT_FSIZE, &before);
        rlimit small   = before;
        small.rlim_cur = 64;
        ::setrlimit(RLIMIT_FSIZE, &small);
    }
    ~FullDisk() { ::setrlimit(RLIMIT_FSIZE, &before); }
    rlimit before;
};

TEST_CASE("A failed write changes nothing", "[user presets]")
{
    Engine engine;
    REQUIRE(engine.select(FILAMENT, X1C_PETG, 1) == SC_OK);
    REQUIRE(engine.set(PROCESS, "wall_loops", "5") == SC_OK);
    REQUIRE(save(engine, PROCESS, "Strong") == SC_OK);
    REQUIRE(save(engine, PROCESS, "Other") == SC_OK);
    REQUIRE(engine.set(PROCESS, "wall_loops", "6") == SC_OK);
    const json     before = everything(engine);
    const fs::path folder = user_folder(engine, PROCESS);

    SECTION("no space")
    {
        for (const char *name : {"Other", "New", "Strong"}) {
            const FullDisk full;
            CHECK(save(engine, PROCESS, name, 0, true) == SC_FILE_ERROR);
        }
    }
    SECTION("the folder is read-only")
    {
        fs::permissions(folder, fs::owner_read | fs::owner_exe);
        for (const char *name : {"Other", "New", "Strong"})
            CHECK(save(engine, PROCESS, name, 0, true) == SC_FILE_ERROR);
        CHECK(engine.error.message() == "The preset could not be saved: Permission denied");
        CHECK(remove(engine, PROCESS, "Strong") == SC_FILE_ERROR);
        CHECK(remove(engine, PROCESS, "Other") == SC_FILE_ERROR);
        fs::permissions(folder, fs::owner_all);
    }
    SECTION("there is no folder for temporary files")
    {
        fs::remove_all(engine.folder.path / "temp");
        std::ofstream((engine.folder.path / "temp").string()) << "a file";
        CHECK(save(engine, PROCESS, "Other") == SC_FILE_ERROR);
        CHECK(remove(engine, PROCESS, "Other") == SC_FILE_ERROR);
        fs::remove(engine.folder.path / "temp");
        fs::create_directories(engine.folder.path / "temp");
    }
    CHECK(differences(before, everything(engine)) == NONE);
    CHECK(find(engine, PROCESS, "New").is_null());
    CHECK_FALSE(left_something(engine));

    SECTION("but a missing folder is made again")
    {
        fs::remove_all(folder);
        REQUIRE(save(engine, PROCESS, "Other") == SC_OK);
        engine.restart();
        CHECK_FALSE(find(engine, PROCESS, "Other").is_null());
    }
}

TEST_CASE("Damaged and foreign files in the user folder do no harm", "[user presets]")
{
    Engine engine;
    REQUIRE(engine.set(PROCESS, "wall_loops", "5") == SC_OK);
    REQUIRE(save(engine, PROCESS, "Strong") == SC_OK);
    const std::string good = read_file(file_of(engine, PROCESS, "Strong"));

    const std::map<std::string, std::string> files = {
        {"Empty", ""},
        {"Cut off", good.substr(0, good.size() / 2)},
        {"Text", "This is not JSON."},
        {"Bytes", std::string("\x00\xff\xfe\x01", 4)},
        {"List", "[1, 2, 3]"},
        {"Null", "null"},
        {"Number", "7"},
        {"Nothing", "{}"},
        {"Object", R"({"version": "2.5.5.0", "inherits": "0.20mm Standard @BBL X1C", "wall_loops": {"a": 1}})"},
        {"Numbers", R"({"version": "2.5.5.0", "inherits": "0.20mm Standard @BBL X1C", "wall_loops": 5})"},
        {"Words", R"({"version": "2.5.5.0", "inherits": "0.20mm Standard @BBL X1C", "wall_loops": "many"})"},
        {"Version", R"({"version": 2, "inherits": "0.20mm Standard @BBL X1C"})"},
        {"No version", R"({"inherits": "0.20mm Standard @BBL X1C"})"},
        {"Strange parent", R"({"version": "2.5.5.0", "inherits": ["a", "b"]})"},
        {"Orphan", R"({"version": "2.5.5.0", "inherits": "Nobody's preset", "wall_loops": "5"})"},
        {"Own parent", R"({"version": "2.5.5.0", "inherits": "Own parent", "wall_loops": "5"})"},
        {STANDARD, R"({"version": "2.5.5.0", "inherits": "", "wall_loops": "9"})"}, // as one of the system
    };
    for (const sc_preset_kind kind : {PRINTER, FILAMENT, PROCESS}) {
        for (const auto &[name, text] : files)
            std::ofstream(file_of(engine, kind, name).string(), std::ios::binary) << text;
        fs::create_directories(file_of(engine, kind, "A folder"));
        std::ofstream((user_folder(engine, kind) / "Strong.info").string()) << "no = sense\n\x01\x02";
        std::ofstream((user_folder(engine, kind) / "notes.txt").string()) << "Buy more PLA.";
    }

    engine.restart();
    REQUIRE(engine.select(PRINTER, X1C) == SC_OK);
    CHECK(engine.settings(PROCESS)["values"]["wall_loops"] == "2"); // of the system
    REQUIRE(engine.select(PROCESS, "Strong") == SC_OK);
    CHECK(engine.settings(PROCESS)["values"]["wall_loops"] == "5");
    for (const char *name : {"Empty", "Cut off", "Text", "Bytes", "List", "Null", "Number", "No version", "Orphan", "Own parent", "A folder"}) {
        CAPTURE(name);
        CHECK(find(engine, PROCESS, name).is_null());
        CHECK(check_name(engine, PROCESS, name)["problem"].is_string()); // what may be repaired is not overwritten
        CHECK(save(engine, PROCESS, name, 0, true) == SC_VALIDATION_ERROR);
        if (files.count(name))
            CHECK(read_file(file_of(engine, PROCESS, name)) == files.at(name));
    }
    slice_cube(engine);
}
