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

    const json plate = engine.plate();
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

TEST_CASE("Each printer is sliced with its usual kind of nozzle", "[presets]")
{
    Engine     engine;
    const auto nozzles = [&engine] { return used_setting(slice_cube(engine), "nozzle_volume_type"); };
    CHECK(nozzles() == "Standard");
    REQUIRE(engine.select(SC_PRESET_PRINTER, "Bambu Lab H2D 0.4 nozzle") == SC_OK);
    CHECK(nozzles() == "Standard,Standard");
    REQUIRE(sc_vendor_install(engine.handle, "Vivedino", engine.error.out()) == SC_OK);
    REQUIRE(engine.select(SC_PRESET_PRINTER, "Xplorer Dual Gantry 0.4 nozzle") == SC_OK);
    CHECK(nozzles() == "High Flow,High Flow");
    REQUIRE(engine.select(SC_PRESET_PRINTER, X1C) == SC_OK);
    CHECK(nozzles() == "Standard");
}

// The plate type in the printer's plate and in the G-code must be the same.
static std::string used_plate_type(Engine &engine)
{
    const std::string type = engine.plate()["type"];
    CHECK(used_setting(slice_cube(engine), "curr_bed_type") == type);
    return type;
}

TEST_CASE("Choosing the plate type", "[plate]")
{
    static constexpr const char *A1_MINI = "Bambu Lab A1 mini 0.4 nozzle";

    Engine     engine;
    const auto select = [&engine](const char *type) { return sc_plate_type_select(engine.handle, type, engine.error.out()); };
    const json plate  = engine.plate();
    CHECK(plate["type"] == "Cool Plate"); // the desktop app's default
    CHECK(plate["types"].size() == 6);
    CHECK(plate["types"][0] == json({{"type", "Cool Plate"}, {"label", "Smooth Cool Plate"}}));

    // PETG does not fit the default.
    REQUIRE(engine.select(SC_PRESET_FILAMENT, X1C_PETG) == SC_OK);
    {
        Project project(engine, {model("20mm_cube.obj")});
        Slice   slice(project);
        CHECK(slice.wait() == SC_VALIDATION_ERROR);
        CHECK(engine.error.message().find("Cool Plate") != std::string::npos);
    }
    REQUIRE(select("Textured PEI Plate") == SC_OK);
    CHECK(used_plate_type(engine) == "Textured PEI Plate");

    for (const char *wrong : {"", "Default Plate", "Smooth Cool Plate", "Glass"})
        CHECK(select(wrong) == SC_INVALID_ARGUMENT);
    CHECK(select(nullptr) == SC_INVALID_ARGUMENT);
    CHECK(engine.plate()["type"] == "Textured PEI Plate");

    // Each printer keeps its own, also when presets are installed or settings change.
    REQUIRE(engine.select(SC_PRESET_PRINTER, A1_MINI) == SC_OK);
    CHECK(used_plate_type(engine) == "High Temp Plate");
    REQUIRE(sc_vendor_install(engine.handle, "BBL", engine.error.out()) == SC_OK);
    CHECK(used_plate_type(engine) == "High Temp Plate");
    REQUIRE(engine.select(SC_PRESET_PRINTER, X1C) == SC_OK);
    REQUIRE(engine.set(SC_PRESET_PRINTER, "printable_height", "200") == SC_OK);
    REQUIRE(sc_vendor_install(engine.handle, "BBL", engine.error.out()) == SC_OK);
    CHECK(used_plate_type(engine) == "Textured PEI Plate");
}

TEST_CASE("Printers without a choice of plate type", "[plate]")
{
    Engine engine(nullptr);
    CHECK(sc_plate_type_select(engine.handle, "Cool Plate", engine.error.out()) == SC_PRESET_ERROR); // no printer
    REQUIRE(sc_vendor_install(engine.handle, "Voron", engine.error.out()) == SC_OK);
    REQUIRE(engine.select(SC_PRESET_PRINTER, "Voron 2.4 350 0.4 nozzle") == SC_OK);
    CHECK(engine.plate()["types"] == json::array());
    CHECK(used_plate_type(engine) == "High Temp Plate");
    CHECK(sc_plate_type_select(engine.handle, "Cool Plate", engine.error.out()) == SC_INVALID_ARGUMENT);

    // Two printer settings decide about it.
    REQUIRE(engine.set(SC_PRESET_PRINTER, "default_bed_type", "Engineering Plate") == SC_OK);
    CHECK(engine.plate()["type"] == "Engineering Plate");
    REQUIRE(engine.set(SC_PRESET_PRINTER, "support_multi_bed_types", "1") == SC_OK);
    CHECK(engine.plate()["types"].size() == 6);
    REQUIRE(sc_plate_type_select(engine.handle, "Cool Plate", engine.error.out()) == SC_OK);
    CHECK(used_plate_type(engine) == "Cool Plate");
    REQUIRE(engine.reset(SC_PRESET_PRINTER) == SC_OK);
    CHECK(engine.plate()["type"] == "High Temp Plate");
}
