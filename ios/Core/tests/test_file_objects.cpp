// What 3MF projects say about their objects: plates, settings, filaments, painting and places.
#include "../src/engine.hpp"
#include "../src/export_3mf.hpp"
#include "parts.hpp"
#include "support.hpp"

#include <libslic3r/Format/bbs_3mf.hpp>

#include <catch2/catch_approx.hpp>
#include <catch2/catch_test_macros.hpp>
#include <catch2/generators/catch_generators.hpp>

#include <boost/algorithm/string/replace.hpp>
#include <boost/filesystem/operations.hpp>

#include <algorithm>
#include <fstream>

using Catch::Approx;
using nlohmann::json;
using Slic3r::Vec2d;
using Slic3r::Vec3d;
namespace fs = boost::filesystem;

static constexpr const char *A1_MINI = "Bambu Lab A1 mini 0.4 nozzle";
static constexpr uint32_t    ALL     = SC_FILE_SETTINGS | SC_FILE_PAINTING | SC_FILE_PLACES;

static const std::string CUBE = model("20mm_cube.obj");

static json plates_of(Engine &engine, const fs::path &file)
{
    return engine.json([&](char **out, sc_error *e) { return sc_file_plates_json(file.c_str(), out, e); });
}

static json apply_settings(Engine &engine, const fs::path &file)
{
    return engine.json([&](char **out, sc_error *e) { return sc_file_settings_apply(engine.handle, file.c_str(), out, e); });
}

// The warnings.
static json take_over(Project &project, uint32_t what = ALL)
{
    json warnings = json::array();
    for (const json &object : project.objects()) {
        const json report = project.engine.json(
            [&](char **out, sc_error *e) { return sc_project_object_take_over(project.handle, object["id"], what, out, e); });
        for (const json &warning : report["warnings"])
            warnings.push_back(warning);
    }
    return warnings;
}

static fs::path save(Project &project, const std::string &name = "project.3mf")
{
    const fs::path  path   = project.engine.folder.path / name;
    const sc_status status = sc_project_export_3mf(project.handle, path.c_str(), nullptr, project.engine.error.out());
    INFO(project.engine.error.message());
    REQUIRE(status == SC_OK);
    return path;
}

// A project as the desktop app writes it, with these copies on each plate: the object and its instance.
static fs::path save_plates(Project &project, const std::vector<std::vector<std::pair<int, int>>> &plates)
{
    Slic3r::DynamicPrintConfig     config = core::file_config(*project.engine.handle);
    std::vector<Slic3r::PlateData> data(plates.size());
    Slic3r::StoreParams            params;
    for (size_t i = 0; i < plates.size(); ++i) {
        data[i].plate_index           = int(i);
        data[i].plate_name            = i == 1 ? "Lids & more" : "";
        data[i].objects_and_instances = plates[i];
        params.plate_data_list.push_back(&data[i]);
    }
    const fs::path path = project.engine.folder.path / "plates.3mf";
    params.path         = path.string();
    params.model        = &project.handle->model;
    params.config       = &config;
    params.strategy     = Slic3r::SaveStrategy::SplitModel | Slic3r::SaveStrategy::ShareMesh | Slic3r::SaveStrategy::Zip64 |
                      Slic3r::SaveStrategy::Silence | Slic3r::SaveStrategy::SkipAuxiliary;
    REQUIRE(Slic3r::store_bbs_3mf(params));
    return path;
}

static void add_filaments(Engine &engine, int count)
{
    for (int slot = 1; slot < count; ++slot)
        REQUIRE(engine.select(SC_PRESET_FILAMENT, X1C_PLA, slot) == SC_OK);
}

static void stand(Project &project, size_t object, double x, double y)
{
    REQUIRE(project.place({{x, y, 0}, {0, 0, 0}, {1, 1, 1}}, object) == SC_OK);
}

static void check_position(const json &object, double x, double y, double z = 0)
{
    INFO(object["name"] << " stands at " << object["position"]);
    CHECK(object["position"][0].get<double>() == Approx(x).margin(1e-3));
    CHECK(object["position"][1].get<double>() == Approx(y).margin(1e-3));
    CHECK(object["position"][2].get<double>() == Approx(z).margin(1e-3));
}

// --- Plates ----------------------------------------------------------------------------------------------------------

static constexpr double PITCH = 256 * 1.2; // between the plates of an X1 Carbon

// Three plates, the third below the first: a cube on the first and the second, a pyramid on the second, and nothing on the last.
static fs::path three_plates(Engine &engine)
{
    Project project(engine, {CUBE, model("pyramid.obj")});
    stand(project, 0, 100, 90);
    stand(project, 1, 60 + PITCH, 200);
    ModelObject &cube = model_of(project);
    cube.add_instance(*cube.instances.front())->set_offset(cube.instances.front()->get_offset() + Vec3d(PITCH + 50, 10, 0));
    return save_plates(project, {{{0, 0}}, {{0, 1}, {1, 0}}, {}});
}

TEST_CASE("The plates of a file", "[file objects]")
{
    Engine         engine;
    const fs::path file = three_plates(engine);
    CHECK(plates_of(engine, file) == json::parse(R"([{"number": 1, "name": "", "objects": ["20mm_cube.obj"], "settings": []},
        {"number": 2, "name": "Lids & more", "objects": ["20mm_cube.obj", "pyramid.obj"], "settings": []}, {"number": 3, "name": "", "objects": [], "settings": []}])"));

    CHECK(plates_of(engine, CUBE) == json::array());
    CHECK(plates_of(engine, std::string(MODELS_DIR) + "/test_3mf/shared_mesh_components.3mf") == json::array());

    char          *text   = nullptr;
    const fs::path broken = engine.folder.path / "broken.3mf";
    std::ofstream(broken.string()) << "not a zip file";
    CHECK(sc_file_plates_json(broken.c_str(), &text, engine.error.out()) == SC_FILE_ERROR);
    CHECK(sc_file_plates_json("/no/such/file.3mf", &text, engine.error.out()) == SC_FILE_ERROR);
    write_zip_entry(file, "Metadata/model_settings.config", "<config><plate>");
    CHECK(sc_file_plates_json(file.c_str(), &text, engine.error.out()) == SC_FILE_ERROR);
    CHECK(text == nullptr);
}

TEST_CASE("Adding one plate of a file", "[file objects]")
{
    Engine         engine;
    const fs::path file = three_plates(engine);
    Project        project(engine);

    SECTION("takes only the copies that stand on it")
    {
        const int number = GENERATE(1, 2);
        INFO(number);
        REQUIRE(project.add(file.string(), number) == SC_OK);
        const json objects = project.objects();
        REQUIRE(objects.size() == size_t(number));
        CHECK(objects[0]["name"] == "20mm_cube.obj");
        CHECK(objects[0]["instances"] == 1);
        if (number == 1)
            check_position(objects[0], 128, 128); // in the middle, as any file
        else
            CHECK(objects[1]["position"][0].get<double>() - objects[0]["position"][0].get<double>() == Approx(60. - 150).margin(1e-3));

        take_over(project, SC_FILE_PLACES);
        if (number == 1) {
            check_position(project.objects()[0], 100, 90);
        } else {
            check_position(project.objects()[0], 150, 100);
            check_position(project.objects()[1], 60, 200);
        }
    }
    SECTION("everything still comes with plate 0")
    {
        REQUIRE(project.add(file.string()) == SC_OK);
        REQUIRE(project.objects().size() == 2);
        CHECK(project.objects()[0]["instances"] == 2);
        take_over(project, SC_FILE_PLACES);
        check_position(project.objects()[0], 100, 90);
        check_position(project.objects()[1], 60 + PITCH, 200);
        const json warnings = slice_summary(project)["warnings"];
        CHECK(warnings.size() == 2); // what stands beside the plate
    }
    SECTION("the plate must be there")
    {
        CHECK(project.add(file.string(), 3) == SC_FILE_ERROR); // empty
        CHECK(project.add(file.string(), 4) == SC_INVALID_ARGUMENT);
        CHECK(project.add(file.string(), -1) == SC_INVALID_ARGUMENT);
        CHECK(project.add(CUBE, 1) == SC_INVALID_ARGUMENT);
        CHECK(project.objects().empty());
    }
}

// --- Taking over -----------------------------------------------------------------------------------------------------

static constexpr int SECOND = 1, MODIFIER = 2;

// Everything the contract can take over: an object with two parts, a modifier, settings, filaments, painting and ranges of layers.
static void add_everything(Project &project)
{
    ModelObject &cube = model_of(project);
    add_box(cube, ModelVolumeType::MODEL_PART, {20, 20, 20}, {20, 0, 0}).name = "second half";
    add_box(cube, ModelVolumeType::PARAMETER_MODIFIER, {60, 30, 6}, {0, 0, 0});
    Settings object(project), second(project, 0, SECOND), modifier(project, 0, MODIFIER);
    REQUIRE(object.set("wall_loops", "4") == SC_OK);
    REQUIRE(object.set("outer_wall_speed", {"61", "61"}) == SC_OK);
    REQUIRE(second.set("sparse_infill_density", "35%") == SC_OK);
    REQUIRE(modifier.set("sparse_infill_pattern", "gyroid") == SC_OK);
    REQUIRE(object.filament(1) == SC_OK);
    REQUIRE(second.filament(2) == SC_OK);
    REQUIRE(modifier.filament(0) == SC_OK);
    paint(*cube.volumes[0], &ModelVolume::supported_facets, {int(EnforcerBlockerType::ENFORCER), int(EnforcerBlockerType::BLOCKER)});
    paint(*cube.volumes[0], &ModelVolume::seam_facets, {int(EnforcerBlockerType::ENFORCER)});
    paint(*cube.volumes[1], &ModelVolume::mmu_segmentation_facets, {1, 4});
    paint(*cube.volumes[1], &ModelVolume::fuzzy_skin_facets, {int(EnforcerBlockerType::FUZZY_SKIN)});
    auto &layers = cube.layer_config_ranges[{2., 6.}];
    layers.set_key_value("layer_height", new Slic3r::ConfigOptionFloat(0.12));
    layers.set_key_value("wall_loops", new Slic3r::ConfigOptionInt(1));
    layers.set_key_value("extruder", new Slic3r::ConfigOptionInt(3));
    REQUIRE(project.place({{90, 110, 0}, {0, 0, 30}, {1, 1, 1.2}}) == SC_OK);
}

// What the contract shows of an object, without the numbers that differ each time.
static json description(Project &project, size_t index = 0)
{
    json object = project.objects().at(index);
    object.erase("id");
    object.erase("file");
    for (json &range : object["layerRanges"])
        range.erase("id");
    const auto round = [](json &entry) { // files have fewer digits
        for (const char *key : {"position", "rotation", "scale", "size", "matrix"})
            for (json &number : entry[key])
                number = std::round(number.get<double>() * 1e4) / 1e4 + 0.;
    };
    round(object);
    for (json &part : object["parts"]) {
        part.erase("id");
        round(part);
    }
    for (int part = -1; part <= MODIFIER && part < int(object["parts"].size()); ++part)
        object["settings"].push_back(Settings(project, index, part).json());
    return object;
}

static std::vector<std::string> paintings(Project &project)
{
    std::vector<std::string> texts;
    for (const ModelVolume *part : model_of(project).volumes)
        for (const auto facets : {&ModelVolume::supported_facets, &ModelVolume::seam_facets, &ModelVolume::mmu_segmentation_facets, &ModelVolume::fuzzy_skin_facets})
            for (int i = 0; i < int(part->mesh().facets_count()); ++i)
                texts.push_back((part->*facets).get_triangle_as_string(i));
    return texts;
}

TEST_CASE("Objects of a project", "[file objects]")
{
    Engine engine;
    add_filaments(engine, 4);
    json                     expected, sliced;
    std::vector<std::string> painted;
    fs::path                 file;
    {
        Project project(engine, {CUBE});
        add_everything(project);
        expected = description(project);
        painted  = paintings(project);
        sliced   = slice_summary(project);
        file     = save(project);
    }
    REQUIRE(expected["painted"] == json({"supports", "seam", "filaments", "fuzzySkin"}));
    REQUIRE(expected["layerRanges"].size() == 1);
    REQUIRE(engine.select(SC_PRESET_PRINTER, X1C) == SC_OK);

    SECTION("only have a shape at first")
    {
        Project project(engine, {file.string()});
        const json object = project.objects()[0];
        CHECK(object["file"] == json({"settings", "painting", "places"}));
        CHECK(object["changed"].empty());
        CHECK(object["painted"].empty());
        CHECK(object["layerRanges"].empty());
        CHECK(object["filament"] == 0);
        check_position(object, 128, 128);
        REQUIRE(object["parts"].size() == 3);
        for (const json &part : object["parts"]) {
            CHECK(part["changed"].empty());
            CHECK(part["filament"] == nullptr);
        }
        CHECK(used_slots(slice_summary(project)) == std::vector<int>{0});
        CHECK(take_over(project, 0) == json::array());
        CHECK(project.objects()[0] == object);
    }
    SECTION("get everything back after the settings of the project")
    {
        while (engine.selection()["filaments"].size() > 1)
            REQUIRE(sc_filament_remove(engine.handle, 0, engine.error.out()) == SC_OK);
        Project project(engine, {file.string()});
        apply_settings(engine, file);
        CHECK(take_over(project) == json::array());
        CHECK(description(project) == expected);
        CHECK((paintings(project) == painted));
        const json again_sliced = slice_summary(project);
        CHECK(again_sliced["time"].get<double>() == Approx(sliced["time"].get<double>()).epsilon(0.001)); // files have fewer digits
        for (size_t slot = 0; slot < 4; ++slot)
            CHECK(again_sliced["filaments"][slot]["length"].get<double>() == Approx(sliced["filaments"][slot]["length"].get<double>()).epsilon(0.001));

        // And so does a copy of the copy.
        const fs::path again = save(project, "again.3mf");
        Project        copy(engine, {again.string()});
        CHECK(take_over(copy) == json::array());
        CHECK(description(copy) == expected);
        CHECK((paintings(copy) == painted));
    }
    SECTION("can get a part of it")
    {
        Project    project(engine, {file.string()});
        const json before = project.objects()[0];
        take_over(project, SC_FILE_PAINTING);
        json object = project.objects()[0];
        CHECK(object["painted"] == expected["painted"]);
        CHECK(object["changed"].empty());
        CHECK(object["position"] == before["position"]);
        take_over(project, SC_FILE_SETTINGS);
        object = project.objects()[0];
        CHECK(object["changed"] == expected["changed"]);
        CHECK(description(project)["layerRanges"] == expected["layerRanges"]);
        CHECK(object["position"] == before["position"]);
        take_over(project, SC_FILE_PLACES);
        CHECK(description(project) == expected);

        // Once more, after changes.
        REQUIRE(Settings(project).set("wall_loops", "7") == SC_OK);
        REQUIRE(Settings(project, 0, SECOND).filament(0) == SC_OK);
        stand(project, 0, 30, 30);
        take_over(project);
        CHECK(description(project) == expected);

        char *text = nullptr;
        CHECK(sc_project_object_take_over(project.handle, project.objects()[0]["id"], 8, &text, engine.error.out()) == SC_INVALID_ARGUMENT);
        CHECK(sc_project_object_take_over(project.handle, 12345, ALL, &text, engine.error.out()) == SC_INVALID_ARGUMENT);
        CHECK(text == nullptr);
    }
    SECTION("do without filaments that are missing")
    {
        while (engine.selection()["filaments"].size() > 2)
            REQUIRE(sc_filament_remove(engine.handle, 2, engine.error.out()) == SC_OK);
        Project    project(engine, {file.string()});
        const json warnings = take_over(project);
        REQUIRE(warnings.size() == 1);
        CHECK(warnings[0]["text"].get<std::string>().find("filament 4") != std::string::npos);
        const json object = project.objects()[0];
        CHECK(object["filament"] == 1);
        CHECK(object["parts"][SECOND]["filament"] == nullptr);
        CHECK(object["parts"][MODIFIER]["filament"] == 0);
        CHECK(object["layerRanges"][0]["filament"] == nullptr);
        CHECK(painted_filaments(*model_of(project).volumes[SECOND]) == std::vector<int>{1});
        // Filaments that come later do not bring the old numbers back.
        add_filaments(engine, 4);
        CHECK(project.objects()[0] == object);
        CHECK(used_slots(slice_summary(project)) == std::vector<int>{0, 1});
    }
    SECTION("stand the same way on a plate of another size")
    {
        REQUIRE(engine.select(SC_PRESET_PRINTER, A1_MINI) == SC_OK); // 180 x 180
        Project project(engine, {file.string()});
        take_over(project);
        check_position(project.objects()[0], 90 - 128 + 90, 110 - 128 + 90);
    }
    SECTION("forget their file when they are removed")
    {
        Project project(engine, {file.string()});
        REQUIRE(project.handle->files.size() == 1);
        REQUIRE(sc_project_remove_object(project.handle, project.objects()[0]["id"], engine.error.out()) == SC_OK);
        CHECK(project.handle->files.empty());
    }
    SECTION("cannot take over when they have other parts now")
    {
        Project project(engine, {file.string()});
        add_box(model_of(project), ModelVolumeType::MODEL_PART, {5, 5, 5});
        CHECK(project.objects()[0]["file"].empty());
        CHECK(take_over(project) == json::array());
        CHECK(project.objects()[0]["changed"].empty());
    }
}

TEST_CASE("A project that says nothing about its objects", "[file objects]")
{
    Engine         engine;
    Project        project(engine, {CUBE});
    const fs::path file = save(project);
    Project        opened(engine, {file.string()});
    CHECK(opened.objects()[0]["file"] == json({"places"}));
    Project other(engine, {std::string(MODELS_DIR) + "/test_3mf/shared_mesh_components.3mf"});
    for (const json &object : other.objects())
        CHECK(object["file"] == json::array());
    CHECK(take_over(other) == json::array());
}

TEST_CASE("Settings of an object that name a missing filament", "[file objects]")
{
    Engine engine;
    add_filaments(engine, 3);
    Project project(engine, {CUBE});
    REQUIRE(Settings(project).set("support_filament", "3") == SC_OK);
    REQUIRE(Settings(project).set("outer_wall_filament_id", "2") == SC_OK);
    const fs::path file = save(project);
    REQUIRE(sc_filament_remove(engine.handle, 2, engine.error.out()) == SC_OK);
    Project    opened(engine, {file.string()});
    const json warnings = take_over(opened);
    REQUIRE(warnings.size() == 1);
    CHECK(warnings[0]["text"].get<std::string>().find("filament 3") != std::string::npos);
    CHECK(opened.objects()[0]["changed"] == json({"outer_wall_filament_id"}));
}

TEST_CASE("Objects that float or are sunk in their file", "[file objects]")
{
    Engine  engine;
    Project project(engine, {CUBE, CUBE});
    REQUIRE(project.place({{60, 60, -4}, {0, 0, 0}, {1, 1, 1}}, 0) == SC_OK);
    stand(project, 1, 120, 60);
    ModelObject &floating = model_of(project, 1);
    floating.auto_drop    = false;
    floating.translate_instances(Vec3d(0, 0, 7));
    const fs::path file = save(project);

    Project opened(engine, {file.string()});
    CHECK(opened.objects()[0]["position"][2] == 0);
    CHECK(opened.objects()[1]["position"][2] == 0);
    take_over(opened);
    check_position(opened.objects()[0], 60, 60, -4);
    check_position(opened.objects()[1], 120, 60, 7);

    // Moving it keeps the height, and putting it down works too.
    sc_placement placement = opened.placement(1);
    placement.position[0]  = 200;
    REQUIRE(opened.place(placement, 1) == SC_OK);
    check_position(opened.objects()[1], 200, 60, 7);
    placement.position[2] = 0;
    REQUIRE(opened.place(placement, 1) == SC_OK);
    check_position(opened.objects()[1], 200, 60, 0);
}

TEST_CASE("Objects that are switched off in their file", "[file objects][slicing]")
{
    Engine  engine;
    Project project(engine, {CUBE, model("pyramid.obj")});
    stand(project, 0, 60, 60);
    for (const size_t off : {1, 0}) {
        model_of(project, off).instances.front()->printable = false;
        const fs::path file = save(project);
        Project        opened(engine, {file.string()});
        Slice          slice(opened);
        REQUIRE(slice.started == SC_OK);
        if (off == 1) {
            REQUIRE(slice.wait() == SC_OK);
            const json warnings = slice.summary()["warnings"];
            REQUIRE(warnings.size() == 1);
            CHECK(warnings[0]["text"].get<std::string>().find("pyramid.obj") != std::string::npos);
        } else {
            CHECK(slice.wait() == SC_VALIDATION_ERROR);
        }
    }
}

// --- Damaged and foreign files ---------------------------------------------------------------------------------------

static void edit(const fs::path &file, const std::string &entry, const std::string &from, const std::string &to)
{
    std::string text = read_zip_entry(file, entry);
    INFO(text);
    REQUIRE(text.find(from) != std::string::npos);
    boost::algorithm::replace_first(text, from, to);
    write_zip_entry(file, entry, text);
}

TEST_CASE("Settings in a file that cannot be used", "[file objects]")
{
    Engine   engine;
    fs::path file;
    {
        Project project(engine, {CUBE});
        REQUIRE(Settings(project).set("wall_loops", "4") == SC_OK);
        REQUIRE(Settings(project).set("outer_wall_speed", {"61", "61"}) == SC_OK);
        REQUIRE(Settings(project).set("sparse_infill_pattern", "gyroid") == SC_OK);
        auto &layers = model_of(project).layer_config_ranges[{2., 6.}];
        layers.set_key_value("layer_height", new Slic3r::ConfigOptionFloat(0.12));
        file = save(project);
    }
    const std::string objects = "Metadata/model_settings.config", ranges = "Metadata/layer_config_ranges.xml";
    std::string       setting; // of the warning
    json              left = {"outer_wall_speed", "sparse_infill_pattern", "wall_loops"};
    SECTION("a number out of range")
    {
        edit(file, objects, "key=\"wall_loops\" value=\"4\"", "key=\"wall_loops\" value=\"-4\"");
        setting = "wall_loops";
        left    = {"outer_wall_speed", "sparse_infill_pattern"};
    }
    SECTION("a choice this engine does not have")
    {
        edit(file, objects, "value=\"gyroid\"", "value=\"no such pattern\"");
        setting = "sparse_infill_pattern";
    }
    SECTION("a list without values")
    {
        edit(file, objects, "key=\"outer_wall_speed\" value=\"61,61\"", "key=\"outer_wall_speed\" value=\"\"");
        setting = "outer_wall_speed";
        left    = {"sparse_infill_pattern", "wall_loops"};
    }
    SECTION("a list for another printer")
    {
        edit(file, objects, "key=\"outer_wall_speed\" value=\"61,61\"", "key=\"outer_wall_speed\" value=\"nil,62,nil,nil\"");
    }
    SECTION("a setting that is not for objects")
    {
        edit(file, objects, "key=\"wall_loops\" value=\"4\"", "key=\"filament_ironing_speed\" value=\"4\"");
        setting = "filament_ironing_speed";
        left    = {"outer_wall_speed", "sparse_infill_pattern"};
    }
    SECTION("layers without a height")
    {
        const std::string height = GENERATE("0", "-1", "0.00001");
        edit(file, ranges, ">0.12<", ">" + height + "<");
        setting = "layer_height";
    }
    SECTION("layers that say nothing about their height")
    {
        edit(file, ranges, "opt_key=\"layer_height\">0.12<", "opt_key=\"wall_loops\">3<");
        setting = "layer_height";
    }
    SECTION("a filament that cannot exist")
    {
        edit(file, objects, "key=\"extruder\" value=\"1\"", "key=\"extruder\" value=\"-3\"");
    }

    Project    project(engine, {file.string()});
    const json warnings = take_over(project);
    CHECK(project.objects()[0]["filament"] == 0);
    if (setting.empty()) {
        CHECK(warnings == json::array());
    } else {
        REQUIRE(warnings.size() >= 1);
        CHECK(warnings[0]["setting"] == setting);
        CHECK(warnings[0]["text"].get<std::string>().find("20mm_cube.obj") != std::string::npos);
        CHECK(project.objects()[0]["layerRanges"].empty() == (setting == "layer_height"));
    }
    CHECK(project.objects()[0]["changed"] == left);
    CHECK(slice_summary(project)["layers"] > 90);
}

TEST_CASE("Objects of a project made for two extruders", "[file objects]")
{
    Engine            engine;
    const std::string file = std::string(RESOURCES_DIR) + "/calib/pressure_advance/auto_pa_line_dual.3mf"; // with lists like 80,nil,80,nil
    Project           project(engine, {file});
    take_over(project, SC_FILE_SETTINGS);
    bool found = false;
    for (size_t object = 0; object < project.objects().size(); ++object)
        for (int part = 0; part < int(project.objects()[object]["parts"].size()); ++part) {
            const json description = project.objects()[object]["parts"][size_t(part)];
            if (description["changed"].empty())
                continue;
            CHECK(Settings(project, object, part).value("outer_wall_speed")[0] == "80");
            found = true;
        }
    CHECK(found);
}
