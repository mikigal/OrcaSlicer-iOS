#include "support.hpp"

#include <catch2/catch_test_macros.hpp>

#include <boost/filesystem/operations.hpp>

#include <algorithm>

using nlohmann::json;

static json presets(Engine &engine, sc_preset_kind kind)
{
    return engine.json([&](char **out, sc_error *e) { return sc_presets_json(engine.handle, kind, out, e); });
}

static json find(const json &list, const std::string &name)
{
    const auto found = std::find_if(list.begin(), list.end(), [&](const json &item) { return item["name"] == name; });
    return found == list.end() ? json() : *found;
}

TEST_CASE("Versions", "[engine]")
{
    CHECK(sc_contract_version() == SC_CONTRACT_VERSION);
    CHECK(std::string(sc_engine_version()) == "2.5.5");
}

TEST_CASE("Wrong arguments are reported, not fatal", "[engine]")
{
    ErrorInfo error;
    CHECK(sc_engine_create(nullptr, nullptr, error.out()) == SC_INVALID_ARGUMENT);
    CHECK_FALSE(error.message().empty());
    CHECK(sc_presets_json(nullptr, SC_PRESET_PRINTER, nullptr, nullptr) == SC_INVALID_ARGUMENT);
    sc_engine_destroy(nullptr);
    sc_project_destroy(nullptr);
    sc_job_destroy(nullptr);
    sc_job_cancel(nullptr);
    sc_result_destroy(nullptr);
    sc_error_clear(nullptr);
}

TEST_CASE("A missing resources folder is a file error", "[engine]")
{
    TempFolder        folder;
    ErrorInfo         error;
    const std::string path    = folder.path.string();
    sc_engine_options options = {path.c_str(), path.c_str(), path.c_str()};
    sc_engine        *engine  = nullptr;
    CHECK(sc_engine_create(&options, &engine, error.out()) == SC_FILE_ERROR);
    CHECK(engine == nullptr);
}

TEST_CASE("Only one engine at a time", "[engine]")
{
    Engine            engine;
    const std::string path    = engine.folder.path.string();
    sc_engine_options options = {RESOURCES_DIR, path.c_str(), path.c_str()};
    sc_engine        *second  = nullptr;
    CHECK(sc_engine_create(&options, &second, engine.error.out()) == SC_BUSY);
}

TEST_CASE("Vendors", "[presets]")
{
    Engine     engine;
    const auto vendors = [&] { return engine.json([&](char **out, sc_error *e) { return sc_vendors_json(engine.handle, out, e); }); };

    json list = vendors();
    CHECK(list.size() > 50);
    const auto by_id = [&](const char *id) {
        return *std::find_if(list.begin(), list.end(), [&](const json &vendor) { return vendor["id"] == id; });
    };
    CHECK(by_id("BBL")["installed"] == true);
    CHECK_FALSE(by_id("BBL").contains("error"));
    CHECK(by_id("Prusa")["installed"] == false);

    // The selection survives installing another vendor, and installing the same one again.
    REQUIRE(engine.select(SC_PRESET_FILAMENT, X1C_PETG) == SC_OK);
    const json selection = engine.selection();
    REQUIRE(sc_vendor_install(engine.handle, "Prusa", engine.error.out()) == SC_OK);
    REQUIRE(sc_vendor_install(engine.handle, "BBL", engine.error.out()) == SC_OK);
    list = vendors();
    CHECK(by_id("Prusa")["installed"] == true);
    CHECK(engine.selection() == selection);

    CHECK(sc_vendor_install(engine.handle, "Nobody", engine.error.out()) == SC_PRESET_ERROR);
    CHECK(sc_vendor_install(engine.handle, "../BBL", engine.error.out()) == SC_PRESET_ERROR);
}

TEST_CASE("Nothing is selected before a printer is", "[presets]")
{
    Engine engine(nullptr);
    char  *text = nullptr;
    CHECK(sc_selection_json(engine.handle, &text, engine.error.out()) == SC_PRESET_ERROR);
    CHECK(sc_plate_json(engine.handle, &text, engine.error.out()) == SC_PRESET_ERROR);
    CHECK(engine.select(SC_PRESET_FILAMENT, X1C_PLA) == SC_PRESET_ERROR);
    CHECK(text == nullptr);
}

TEST_CASE("Choosing a printer brings its recommended presets", "[presets]")
{
    Engine     engine;
    const json printer = find(presets(engine, SC_PRESET_PRINTER), X1C);
    CHECK(printer["vendor"] == "BBL");
    CHECK(printer["model"] == "Bambu Lab X1 Carbon");
    CHECK(printer["nozzle"] == "0.4");
    CHECK(printer["system"] == true);
    CHECK(printer["selected"] == true);

    CHECK(engine.selection() == json({{"printer", X1C}, {"process", "0.20mm Standard @BBL X1C"}, {"filaments", {X1C_PLA}}}));

    const json plate = engine.json([&](char **out, sc_error *e) { return sc_plate_json(engine.handle, out, e); });
    CHECK(plate["shape"] == json::parse("[[0,0],[256,0],[256,256],[0,256]]"));
    CHECK(plate["exclude"].size() == 4);
    CHECK(plate["height"] == 250);
}

TEST_CASE("Presets must fit the printer", "[presets]")
{
    Engine     engine;
    const json before    = engine.selection();
    const json filaments = presets(engine, SC_PRESET_FILAMENT);
    CHECK(find(filaments, X1C_PLA)["compatible"] == true);
    CHECK(find(filaments, "Bambu PLA Basic @BBL A1M")["compatible"] == false);

    CHECK(engine.select(SC_PRESET_FILAMENT, "Bambu PLA Basic @BBL A1M") == SC_PRESET_ERROR);
    CHECK(engine.select(SC_PRESET_PROCESS, "0.20mm Standard @BBL A1M") == SC_PRESET_ERROR);
    CHECK(engine.select(SC_PRESET_FILAMENT, "No such filament") == SC_PRESET_ERROR);
    CHECK(engine.select(SC_PRESET_PRINTER, X1C, 1) == SC_INVALID_ARGUMENT);
    CHECK(engine.selection() == before);

    // Changing the printer replaces what does not fit any more.
    REQUIRE(engine.select(SC_PRESET_PRINTER, "Bambu Lab A1 mini 0.4 nozzle") == SC_OK);
    const json after = engine.selection();
    CHECK(find(presets(engine, SC_PRESET_PROCESS), after["process"])["compatible"] == true);
    CHECK(find(presets(engine, SC_PRESET_FILAMENT), after["filaments"][0])["compatible"] == true);
}

TEST_CASE("Filament slots", "[presets]")
{
    Engine engine;
    CHECK(engine.select(SC_PRESET_FILAMENT, X1C_PETG, 2) == SC_INVALID_ARGUMENT);
    REQUIRE(engine.select(SC_PRESET_FILAMENT, X1C_PETG, 1) == SC_OK);
    CHECK(engine.selection()["filaments"] == json({X1C_PLA, X1C_PETG}));
    REQUIRE(engine.select(SC_PRESET_FILAMENT, X1C_PETG, 0) == SC_OK);
    CHECK(engine.selection()["filaments"] == json({X1C_PETG, X1C_PETG}));
}
