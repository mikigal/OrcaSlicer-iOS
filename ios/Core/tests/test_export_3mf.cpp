#include "support.hpp"

#include <catch2/catch_approx.hpp>
#include <catch2/catch_test_macros.hpp>

#include <boost/filesystem/operations.hpp>

#include <fstream>

using Catch::Approx;
using nlohmann::json;
namespace fs = boost::filesystem;

static sc_status save(Project &project, const fs::path &path)
{
    return sc_project_export_3mf(project.handle, path.c_str(), nullptr, project.engine.error.out());
}

static json saved_settings(const fs::path &path)
{
    return json::parse(read_zip_entry(path, "Metadata/project_settings.config"));
}

TEST_CASE("A saved project holds the presets and their changes", "[3mf]")
{
    Engine engine;
    REQUIRE(engine.select(SC_PRESET_FILAMENT, X1C_PETG, 1) == SC_OK);
    REQUIRE(engine.set(SC_PRESET_PROCESS, "wall_loops", "5") == SC_OK);
    REQUIRE(engine.set(SC_PRESET_FILAMENT, "nozzle_temperature", {"241", "241"}, 1) == SC_OK); // not the edited filament
    REQUIRE(sc_plate_type_select(engine.handle, "Textured PEI Plate", engine.error.out()) == SC_OK);
    Project         project(engine, {model("20mm_cube.obj")});
    const fs::path  path   = engine.folder.path / "cube.3mf";
    const sc_status status = save(project, path);
    INFO(engine.error.message());
    REQUIRE(status == SC_OK);

    const json settings = saved_settings(path);
    CHECK(settings["printer_settings_id"] == X1C);
    CHECK(settings["print_settings_id"] == "0.20mm Standard @BBL X1C");
    CHECK(settings["filament_settings_id"] == json({X1C_PLA, X1C_PETG}));
    CHECK(settings["curr_bed_type"] == "Textured PEI Plate");
    CHECK(settings["wall_loops"] == "5");
    CHECK(settings["nozzle_temperature"].dump().find("241") != std::string::npos);
    // The desktop app marks these as changed: process, each filament, printer.
    CHECK(settings["different_settings_to_system"] == json({"wall_loops", "", "nozzle_temperature", ""}));
    for (const char *secret : {"print_host", "printhost_apikey", "printhost_user", "printhost_password"})
        CHECK_FALSE(settings.contains(secret));
    const std::string objects = read_zip_entry(path, "Metadata/model_settings.config");
    CHECK(objects.find("value=\"20mm_cube.obj\"") != std::string::npos);
    CHECK(objects.find(MODELS_DIR) == std::string::npos); // where the model came from is nobody's business

    // Saving leaves the engine as it was.
    CHECK(engine.settings(SC_PRESET_FILAMENT, 1)["changed"].size() == 1);
    CHECK(engine.settings(SC_PRESET_PROCESS)["changed"].size() == 1);
}

TEST_CASE("A saved project holds the objects as they stand", "[3mf]")
{
    Engine             engine;
    Project            project(engine, {model("extruder_idler.obj"), model("pyramid.obj")});
    const sc_placement tilted = {{70, 150, -2}, {20, 35, 50}, {1, 1.3, 0.8}};
    REQUIRE(project.place(tilted) == SC_OK);
    const fs::path path = engine.folder.path / "Zażółć & co.3mf";
    REQUIRE(save(project, path) == SC_OK);

    Project    opened(engine, {path.string()});
    const json before = project.objects(), after = opened.objects();
    REQUIRE(after.size() == 2);
    for (size_t i = 0; i < 2; ++i) {
        CHECK(after[i]["name"] == before[i]["name"]);
        CHECK(after[i]["triangles"] == before[i]["triangles"]);
        for (int axis = 0; axis < 3; ++axis) {
            CHECK(after[i]["rotation"][axis].get<double>() == Approx(before[i]["rotation"][axis].get<double>()).margin(1e-5));
            CHECK(after[i]["scale"][axis].get<double>() == Approx(before[i]["scale"][axis].get<double>()));
        }
    }
    // Reading puts the group in the middle, but the objects keep their distance.
    for (int axis = 0; axis < 2; ++axis)
        CHECK(after[1]["position"][axis].get<double>() - after[0]["position"][axis].get<double>() ==
              Approx(before[1]["position"][axis].get<double>() - before[0]["position"][axis].get<double>()).margin(1e-4));
}

TEST_CASE("Saving over an older file, and where it is not possible", "[3mf]")
{
    Engine         engine;
    Project        project(engine, {model("20mm_cube.obj")});
    const fs::path folder = engine.folder.path / "saved", path = folder / "cube.3mf";
    fs::create_directories(folder);
    std::ofstream(path.string()) << "older file";

    SECTION("the folder is missing")
    {
        CHECK(save(project, engine.folder.path / "no-such-folder" / "cube.3mf") == SC_FILE_ERROR);
    }
    SECTION("the folder is read-only")
    {
        fs::permissions(folder, fs::owner_read | fs::owner_exe);
        CHECK(save(project, path) == SC_FILE_ERROR);
        fs::permissions(folder, fs::owner_all);
        CHECK(read_file(path) == "older file");
    }
    SECTION("it replaces the file and leaves nothing else")
    {
        REQUIRE(save(project, path) == SC_OK);
        CHECK(saved_settings(path)["printer_settings_id"] == X1C);
    }
    CHECK(std::distance(fs::directory_iterator(folder), fs::directory_iterator()) == 1);
}

TEST_CASE("Saving needs a printer", "[3mf]")
{
    Engine  engine(nullptr);
    Project project(engine);
    CHECK(save(project, engine.folder.path / "empty.3mf") == SC_PRESET_ERROR);
}

TEST_CASE("Saving while a slice runs changes neither", "[3mf]")
{
    Engine     engine;
    Project    project(engine, {model("20mm_cube.obj")});
    const auto toolpaths = [&project](bool save_meanwhile) {
        Slice slice(project);
        REQUIRE(slice.started == SC_OK);
        if (save_meanwhile)
            REQUIRE(save(project, project.engine.folder.path / "cube.3mf") == SC_OK);
        REQUIRE(slice.wait() == SC_OK);
        const std::string gcode = slice.gcode();
        return gcode.substr(gcode.find("; HEADER_BLOCK_END")); // the header has the time of slicing
    };
    const std::string expected = toolpaths(false);
    CHECK((toolpaths(true) == expected));
}
