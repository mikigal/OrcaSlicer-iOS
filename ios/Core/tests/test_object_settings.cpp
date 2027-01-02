// Settings and filaments of single objects and parts.
#include "../src/engine.hpp"
#include "parts.hpp"
#include "support.hpp"

#include <catch2/catch_approx.hpp>
#include <catch2/catch_test_macros.hpp>
#include <catch2/generators/catch_generators.hpp>

#include <boost/filesystem/path.hpp>

#include <algorithm>
#include <set>
#include <sstream>

using Catch::Approx;
using nlohmann::json;
using Slic3r::Vec3d;
namespace fs = boost::filesystem;

static constexpr const char *H2D = "Bambu Lab H2D 0.4 nozzle";

static const std::string CUBE = model("20mm_cube.obj");

// A cube with a part beside it, a modifier in its upper half, and the types that are not printed.
static void add_parts(Project &project)
{
    ModelObject &cube = model_of(project);
    add_box(cube, ModelVolumeType::MODEL_PART, {20, 20, 20}, {20, 0, 0}).name = "second half";
    add_box(cube, ModelVolumeType::PARAMETER_MODIFIER, {30, 30, 10}, {0, 0, 5});
    add_box(cube, ModelVolumeType::NEGATIVE_VOLUME, {4, 4, 4});
    add_box(cube, ModelVolumeType::SUPPORT_BLOCKER, {5, 5, 5});
    add_box(cube, ModelVolumeType::SUPPORT_ENFORCER, {5, 5, 5});
    cube.sort_volumes(true);
}

static constexpr int SECOND = 1, NEGATIVE = 2, MODIFIER = 3; // in the list of parts

static void add_filaments(Engine &engine, int count)
{
    for (int slot = 1; slot < count; ++slot)
        REQUIRE(engine.select(SC_PRESET_FILAMENT, X1C_PLA, slot) == SC_OK);
}

static json filaments(Project &project, size_t object = 0)
{
    const json description = project.objects().at(object);
    json       slots       = {description["filament"]};
    for (const json &part : description["parts"])
        if (part["type"] == "part" || part["type"] == "modifier")
            slots.push_back(part["filament"]);
    return slots;
}

TEST_CASE("The parts of an object", "[objects]")
{
    Engine  engine;
    Project project(engine, {CUBE, model("pyramid.obj")});
    add_parts(project);

    const json objects = project.objects(), cube = objects[0], pyramid = objects[1];
    CHECK(pyramid["filament"] == 0);
    CHECK(pyramid["changed"] == json::array());
    CHECK(pyramid["painted"] == json::array());
    CHECK(pyramid["layerRanges"] == json::array());
    CHECK(pyramid["file"] == json::array()); // an OBJ has nothing to take over
    REQUIRE(pyramid["parts"].size() == 1);
    CHECK(pyramid["parts"][0]["name"] == "pyramid.obj");
    CHECK(pyramid["parts"][0]["triangles"] == pyramid["triangles"]);

    std::vector<std::string> types;
    std::set<uint64_t>       ids;
    for (const json &part : cube["parts"]) {
        types.push_back(part["type"]);
        ids.insert(part["id"].get<uint64_t>());
        CHECK(part["triangles"] == 12);
        CHECK(part["filament"] == nullptr);
        CHECK(part["changed"] == json::array());
    }
    CHECK(types == std::vector<std::string>{"part", "part", "negative", "modifier", "supportBlocker", "supportEnforcer"});
    CHECK(ids.size() == 6);
    CHECK(cube["parts"][SECOND]["name"] == "second half");

    SECTION("have meshes that stand where the object does")
    {
        REQUIRE(project.place({{100, 50, 0}, {0, 0, 90}, {1, 1, 1}}) == SC_OK);
        const Box all  = project.box();
        sc_mesh   mesh = {};
        REQUIRE(sc_project_part_mesh(project.handle, cube["id"], cube["parts"][SECOND]["id"], &mesh, engine.error.out()) == SC_OK);
        CHECK(mesh.index_count == 36);
        float low = 1000, high = -1000;
        for (size_t i = 0; i < mesh.vertex_count; ++i) {
            low  = std::min(low, mesh.positions[3 * i + 1]);
            high = std::max(high, mesh.positions[3 * i + 1]);
        }
        sc_mesh_clear(&mesh);
        CHECK(high == Approx(all.max[1])); // the object is turned, so this half is at the back
        CHECK(low == Approx((all.min[1] + all.max[1]) / 2));
        CHECK(sc_project_part_mesh(project.handle, pyramid["id"], cube["parts"][0]["id"], &mesh, engine.error.out()) == SC_INVALID_ARGUMENT);
    }
}

TEST_CASE("Settings of an object replace those of the process", "[objects]")
{
    Engine   engine;
    Project  project(engine, {CUBE, model("pyramid.obj")});
    Settings cube(project, 0), pyramid(project, 1);
    REQUIRE(engine.set(SC_PRESET_PROCESS, "wall_loops", "3") == SC_OK);

    REQUIRE(cube.set("wall_loops", "5") == SC_OK);
    REQUIRE(cube.set("layer_height", "0.28") == SC_OK);
    CHECK(cube.json()["changed"] == json({{"layer_height", "0.2"}, {"wall_loops", "3"}}));
    CHECK(cube.value("wall_loops") == "5");
    CHECK(project.objects()[0]["changed"] == json({"layer_height", "wall_loops"}));
    CHECK(pyramid.json()["changed"].empty());
    CHECK(pyramid.value("wall_loops") == "3");
    CHECK(engine.settings(SC_PRESET_PROCESS)["values"]["wall_loops"] == "3");

    SECTION("and the others follow the process")
    {
        REQUIRE(engine.set(SC_PRESET_PROCESS, "wall_loops", "4") == SC_OK);
        REQUIRE(engine.set(SC_PRESET_PROCESS, "top_shell_layers", "7") == SC_OK);
        CHECK(pyramid.value("wall_loops") == "4");
        CHECK(cube.value("wall_loops") == "5");
        CHECK(cube.value("top_shell_layers") == "7");
        CHECK(cube.json()["changed"]["wall_loops"] == "4");
    }
    SECTION("also when both have the same value")
    {
        REQUIRE(cube.set("wall_loops", "3") == SC_OK);
        CHECK(cube.json()["changed"]["wall_loops"] == "3");
        REQUIRE(engine.set(SC_PRESET_PROCESS, "wall_loops", "4") == SC_OK);
        CHECK(cube.value("wall_loops") == "3");
    }
    SECTION("until they are reset")
    {
        REQUIRE(cube.filament(0) == SC_OK);
        REQUIRE(cube.reset("wall_loops") == SC_OK);
        REQUIRE(cube.reset("wall_loops") == SC_OK); // nothing to do
        CHECK(cube.value("wall_loops") == "3");
        CHECK(cube.json()["changed"] == json({{"layer_height", "0.2"}}));
        REQUIRE(cube.reset() == SC_OK);
        CHECK(cube.json()["changed"].empty());
        CHECK(cube.reset("nozzle_diameter") == SC_INVALID_ARGUMENT);
    }
}

// The G-code of the layers. What the printer does before them follows the values of the process, as in the desktop app.
static std::string layers_of(Project &project)
{
    Slice slice(project);
    REQUIRE(slice.wait() == SC_OK);
    std::istringstream gcode(slice.gcode());
    std::string        layers;
    for (std::string line; std::getline(gcode, line);)
        if ((!layers.empty() || line == "; CHANGE_LAYER") && line.rfind("M73", 0) != 0) // the time that is left
            layers += line + "\n";
    REQUIRE(!layers.empty());
    return layers;
}

TEST_CASE("An object prints with its own settings", "[objects][slicing]")
{
    Engine            engine;
    Project           project(engine, {CUBE});
    Settings          cube(project);
    const std::string usual = layers_of(project);
    REQUIRE(cube.set("layer_height", "0.28") == SC_OK);
    REQUIRE(cube.set("sparse_infill_density", "60%") == SC_OK);
    REQUIRE(cube.set("outer_wall_speed", {"60", "60"}) == SC_OK);
    const std::string changed = layers_of(project);
    CHECK((changed != usual));

    // Alone on the plate, it prints as if the process had these values.
    REQUIRE(cube.reset() == SC_OK);
    CHECK((layers_of(project) == usual));
    REQUIRE(engine.set(SC_PRESET_PROCESS, "layer_height", "0.28") == SC_OK);
    REQUIRE(engine.set(SC_PRESET_PROCESS, "sparse_infill_density", "60%") == SC_OK);
    REQUIRE(engine.set(SC_PRESET_PROCESS, "outer_wall_speed", {"60", "60"}) == SC_OK);
    CHECK((layers_of(project) == changed));
}

TEST_CASE("A modifier prints what it overlaps with its settings", "[objects][slicing]")
{
    Engine  engine;
    Project project(engine, {CUBE});
    add_box(model_of(project), ModelVolumeType::PARAMETER_MODIFIER, {30, 30, 10}, {0, 0, 5}); // the upper half
    Settings     modifier(project, 0, 1), cube(project);
    const auto   weight = [&] { return slice_summary(project)["filaments"][0]["weight"].get<double>(); };
    const double usual  = weight();
    REQUIRE(modifier.set("sparse_infill_density", "90%") == SC_OK);
    const double half = weight();
    REQUIRE(modifier.reset() == SC_OK);
    REQUIRE(cube.set("sparse_infill_density", "90%") == SC_OK);
    const double whole = weight();
    CHECK(half > usual + 0.5);
    CHECK(half - usual == Approx((whole - usual) / 2).epsilon(0.1));
}

TEST_CASE("Settings of a part replace those of its object", "[objects]")
{
    Engine  engine;
    Project project(engine, {CUBE});
    add_parts(project);
    Settings object(project), part(project, 0, 0), modifier(project, 0, MODIFIER);
    REQUIRE(object.set("wall_loops", "4") == SC_OK);
    REQUIRE(part.set("wall_loops", "6") == SC_OK);
    CHECK(part.json()["changed"] == json({{"wall_loops", "4"}}));
    CHECK(modifier.value("wall_loops") == "4");
    CHECK(modifier.json()["changed"].empty());
    REQUIRE(object.reset() == SC_OK);
    CHECK(part.value("wall_loops") == "6");
    CHECK(part.json()["changed"] == json({{"wall_loops", "2"}}));
    CHECK(project.objects()[0]["parts"][0]["changed"] == json({"wall_loops"}));

    SECTION("but not every type has settings")
    {
        for (const int type : {NEGATIVE, 4, 5}) {
            Settings other(project, 0, type);
            CHECK(other.set("wall_loops", "3") == SC_INVALID_ARGUMENT);
            CHECK(other.filament(0) == SC_INVALID_ARGUMENT);
        }
    }
}

TEST_CASE("Which settings objects and parts have", "[objects]")
{
    Engine  engine;
    Project project(engine, {CUBE});
    add_parts(project);
    const json object = Settings(project).json()["values"], part = Settings(project, 0, 0).json()["values"];
    for (const char *key : {"layer_height", "enable_support", "brim_type", "flush_into_objects", "support_filament"}) {
        INFO(key);
        CHECK(object.contains(key));
        CHECK_FALSE(part.contains(key));
    }
    for (const char *key : {"wall_loops", "sparse_infill_density", "outer_wall_speed", "ironing_type", "fuzzy_skin", "outer_wall_filament_id"}) {
        INFO(key);
        CHECK(object.contains(key));
        CHECK(part.contains(key));
    }
    // Of the whole plate, of other presets, and what a person does not see.
    for (const char *key : {"enable_prime_tower", "print_sequence", "skirt_loops", "nozzle_diameter", "filament_type", "extruder",
                            "print_extruder_id", "print_extruder_variant", "inherits"}) {
        INFO(key);
        CHECK_FALSE(object.contains(key));
        CHECK_FALSE(part.contains(key));
        CHECK(Settings(project).set(key, "1") == SC_INVALID_ARGUMENT);
        CHECK(std::string(engine.error.raw.setting_key) == key);
    }
    const json process = engine.settings(SC_PRESET_PROCESS)["values"];
    for (const auto &[key, value] : object.items())
        CHECK(process.at(key) == value);
    for (const auto &[key, value] : part.items())
        CHECK(object.at(key) == value);
}

TEST_CASE("Values an object cannot have", "[objects]")
{
    Engine   engine;
    Project  project(engine, {CUBE});
    Settings cube(project);
    REQUIRE(cube.set("wall_loops", "4") == SC_OK);
    CHECK(cube.set("wall_loops", "many") == SC_VALIDATION_ERROR);
    CHECK(std::string(engine.error.raw.setting_key) == "wall_loops");
    CHECK(cube.set("wall_loops", "-1") == SC_VALIDATION_ERROR);
    CHECK(cube.set("sparse_infill_pattern", "no such pattern") == SC_VALIDATION_ERROR);
    CHECK(cube.set("wall_loops", {"4"}) == SC_INVALID_ARGUMENT);
    CHECK(cube.set("outer_wall_speed", "60") == SC_INVALID_ARGUMENT);
    CHECK(cube.set("outer_wall_speed", {"60", "60", "60"}) == SC_INVALID_ARGUMENT);
    CHECK(cube.set("outer_wall_speed", {"60", "fast"}) == SC_VALIDATION_ERROR);
    CHECK(cube.json()["changed"] == json({{"wall_loops", "2"}}));
    CHECK(cube.value("wall_loops") == "4");

    char *text = nullptr;
    CHECK(sc_project_settings_json(project.handle, 12345, 0, &text, engine.error.out()) == SC_INVALID_ARGUMENT);
    CHECK(sc_project_settings_json(project.handle, cube.object_id(), 12345, &text, engine.error.out()) == SC_INVALID_ARGUMENT);
    CHECK(text == nullptr);
}

TEST_CASE("Layers of an object without height", "[objects][slicing]")
{
    Engine engine;
    add_filaments(engine, 2);
    Project project(engine, {CUBE});
    REQUIRE(engine.set(SC_PRESET_PROCESS, "sparse_infill_filament_id", "2") == SC_OK); // with a prime tower
    REQUIRE(Settings(project).set("layer_height", "0") == SC_OK); // as for the process
    Slice slice(project);
    REQUIRE(slice.started == SC_OK);
    CHECK(slice.wait() == SC_VALIDATION_ERROR);
    CHECK(std::string(engine.error.raw.setting_key) == "layer_height");
    CHECK(sc_project_export_3mf(project.handle, (engine.folder.path / "project.3mf").c_str(), nullptr, engine.error.out()) == SC_OK);
}

TEST_CASE("Values for some nozzles only", "[objects]")
{
    Engine   engine(H2D);
    Project  project(engine, {CUBE});
    Settings cube(project);
    const json usual = cube.value("outer_wall_speed");
    REQUIRE(usual.size() > 1);
    CHECK(cube.json()["variants"].size() == usual.size());

    json own(std::vector<std::string>(usual.size(), "nil"));
    own[1] = "77";
    REQUIRE(cube.set("outer_wall_speed", own) == SC_OK);
    json expected = usual;
    expected[1]   = "77";
    CHECK(cube.value("outer_wall_speed") == expected);
    CHECK(cube.json()["changed"]["outer_wall_speed"] == usual);

    // The others follow the process.
    json faster(std::vector<std::string>(usual.size(), "99"));
    REQUIRE(engine.set(SC_PRESET_PROCESS, "outer_wall_speed", faster) == SC_OK);
    faster[1] = "77";
    CHECK(cube.value("outer_wall_speed") == faster);

    REQUIRE(cube.set("outer_wall_speed", json(std::vector<std::string>(usual.size(), "nil"))) == SC_OK);
    CHECK(cube.json()["changed"].empty());

    // A printer with other nozzles.
    REQUIRE(cube.set("outer_wall_speed", own) == SC_OK);
    REQUIRE(engine.select(SC_PRESET_PRINTER, X1C) == SC_OK);
    const json process = engine.settings(SC_PRESET_PROCESS)["values"]["outer_wall_speed"];
    REQUIRE(process.size() < usual.size());
    CHECK(cube.value("outer_wall_speed").size() == process.size());
    CHECK(cube.value("outer_wall_speed")[0] == process[0]);
    CHECK(slice_summary(project)["layers"] == 100);
}

TEST_CASE("Rules for the settings of an object", "[objects][rules]")
{
    Engine     engine;
    Project    project(engine, {CUBE});
    Settings   cube(project);
    const auto find = [&](const json &rules, const std::string &key) {
        for (const json &rule : rules)
            if (rule["key"] == key)
                return rule;
        return json({{"key", key}, {"enabled", true}, {"visible", true}});
    };
    const auto of_process = [&] {
        return engine.json([&](char **out, sc_error *e) { return sc_setting_rules_json(engine.handle, SC_PRESET_PROCESS, 0, out, e); });
    };
    // The desktop app shows these for objects only.
    for (const char *key : {"flush_into_objects", "print_flow_ratio"}) {
        INFO(key);
        CHECK(find(of_process(), key)["visible"] == false);
        CHECK(find(cube.rules(), key)["visible"] == true);
    }
    // They follow the values of the object, and name only settings it has.
    CHECK(find(cube.rules(), "support_style") == find(of_process(), "support_style"));
    const json before = cube.rules();
    REQUIRE(cube.set("enable_support", "1") == SC_OK);
    CHECK(cube.rules() != before);
    CHECK(find(of_process(), "support_speed") == find(before, "support_speed"));
    const json values = cube.json()["values"];
    for (const json &rule : cube.rules())
        CHECK(values.contains(rule["key"]));
}

TEST_CASE("Filaments of objects and parts", "[objects]")
{
    Engine engine;
    add_filaments(engine, 3);
    Project project(engine, {CUBE});
    add_parts(project);
    Settings object(project), first(project, 0, 0), second(project, 0, SECOND), modifier(project, 0, MODIFIER);
    CHECK(filaments(project) == json({0, nullptr, nullptr, nullptr}));
    REQUIRE(second.filament(2) == SC_OK);
    REQUIRE(modifier.filament(1) == SC_OK);
    CHECK(filaments(project) == json({0, nullptr, 2, 1}));
    REQUIRE(object.filament(1) == SC_OK); // also for its parts
    CHECK(filaments(project) == json({1, nullptr, nullptr, 1}));
    REQUIRE(second.filament(0) == SC_OK);
    REQUIRE(second.filament(-1) == SC_OK);
    REQUIRE(modifier.filament(-1) == SC_OK);
    CHECK(filaments(project) == json({1, nullptr, nullptr, nullptr}));

    CHECK(object.filament(-1) == SC_INVALID_ARGUMENT);
    CHECK(object.filament(3) == SC_INVALID_ARGUMENT);
    CHECK(second.filament(3) == SC_INVALID_ARGUMENT);
    CHECK(second.filament(-2) == SC_INVALID_ARGUMENT);
    CHECK(filaments(project) == json({1, nullptr, nullptr, nullptr}));

    SECTION("the filament of the only part is that of its object")
    {
        REQUIRE(project.add(CUBE) == SC_OK);
        Settings only(project, 1, 0);
        REQUIRE(only.filament(2) == SC_OK);
        CHECK(filaments(project, 1) == json({2, nullptr}));
        REQUIRE(only.filament(-1) == SC_OK);
        CHECK(filaments(project, 1) == json({2, nullptr}));
    }
    SECTION("resetting the settings leaves the filaments")
    {
        REQUIRE(second.filament(2) == SC_OK);
        REQUIRE(second.reset() == SC_OK);
        REQUIRE(object.reset() == SC_OK);
        CHECK(filaments(project) == json({1, nullptr, 2, nullptr}));
    }
}

TEST_CASE("Slices use the filaments of objects and parts", "[objects][slicing]")
{
    Engine engine;
    add_filaments(engine, 4);
    Project project(engine, {CUBE, CUBE});
    REQUIRE(project.place({{80, 120, 0}, {0, 0, 0}, {1, 1, 1}}, 0) == SC_OK);
    REQUIRE(project.place({{150, 120, 0}, {0, 0, 0}, {1, 1, 1}}, 1) == SC_OK);
    Settings first(project, 0), second(project, 1);
    const json alone = slice_summary(project);
    CHECK(used_slots(alone) == std::vector<int>{0});

    REQUIRE(first.filament(3) == SC_OK);
    REQUIRE(second.filament(3) == SC_OK);
    CHECK(used_slots(slice_summary(project)) == std::vector<int>{3});

    REQUIRE(second.filament(2) == SC_OK);
    const json two = slice_summary(project);
    CHECK(used_slots(two) == std::vector<int>{2, 3});
    CHECK(two["warnings"] == json::array()); // the prime tower is there, and has found its place
    CHECK(two["time"] > alone["time"]);

    add_parts(project);
    REQUIRE(Settings(project, 0, SECOND).filament(0) == SC_OK);
    REQUIRE(Settings(project, 0, MODIFIER).filament(1) == SC_OK);
    CHECK(used_slots(slice_summary(project)) == std::vector<int>{0, 1, 2, 3});
}

TEST_CASE("The prime tower has room for the filaments of all objects", "[objects][slicing][tower]")
{
    Engine            engine("Bambu Lab A1 mini 0.2 nozzle");
    const std::string filament = engine.selection()["filaments"][0];
    for (int32_t slot = 1; slot < 4; ++slot)
        REQUIRE(engine.select(SC_PRESET_FILAMENT, filament.c_str(), slot) == SC_OK);
    Project    project(engine, {CUBE, CUBE, CUBE, CUBE});
    const auto tower = [&] {
        const fs::path path = engine.folder.path / "project.3mf";
        REQUIRE(sc_project_export_3mf(project.handle, path.c_str(), nullptr, engine.error.out()) == SC_OK);
        const json settings = saved_settings(path);
        return json({settings["wipe_tower_x"], settings["wipe_tower_y"]});
    };
    for (size_t i = 0; i < 4; ++i)
        REQUIRE(project.place({{30 + 30. * double(i), 30, 0}, {0, 0, 0}, {1, 1, 1}}, i) == SC_OK);
    const json usual = tower(); // none is printed
    for (size_t i = 1; i < 4; ++i)
        REQUIRE(Settings(project, i).filament(int32_t(i)) == SC_OK);
    CHECK(tower() != usual); // it would reach over the edge there
    const json summary = slice_summary(project);
    CHECK(used_slots(summary) == std::vector<int>{0, 1, 2, 3});
    CHECK(summary["warnings"] == json::array());

    // Arranging keeps clear of it.
    const json arranged = engine.json([&](char **out, sc_error *e) { return sc_project_arrange(project.handle, nullptr, 0, nullptr, out, e); });
    CHECK(arranged["outside"] == json::array());
    CHECK(slice_summary(project)["warnings"] == json::array());
}

// The values of a setting that names a filament.
static std::vector<json> named(Engine &engine, Settings object, const std::string &key)
{
    return {engine.settings(SC_PRESET_PROCESS)["values"][key], object.value(key)};
}

TEST_CASE("Removing a filament slot", "[objects]")
{
    Engine engine;
    add_filaments(engine, 4);
    Project project(engine, {CUBE, CUBE});
    Project other(engine, {CUBE});
    add_parts(project);
    Settings object(project), second(project, 0, SECOND), modifier(project, 0, MODIFIER);

    SECTION("moves the later ones up")
    {
        REQUIRE(object.filament(1) == SC_OK);
        REQUIRE(second.filament(3) == SC_OK);
        REQUIRE(modifier.filament(2) == SC_OK);
        REQUIRE(Settings(project, 1).filament(0) == SC_OK);
        REQUIRE(Settings(other).filament(2) == SC_OK);
        REQUIRE(sc_filament_remove(engine.handle, 1, engine.error.out()) == SC_OK);
        CHECK(filaments(project) == json({0, nullptr, 2, 1})); // the first instead of the one that is gone
        CHECK(filaments(project, 1) == json({0, nullptr}));
        CHECK(filaments(other) == json({1, nullptr}));
        REQUIRE(sc_filament_remove(engine.handle, 2, engine.error.out()) == SC_OK);
        CHECK(filaments(project) == json({0, nullptr, 0, 1}));
    }
    SECTION("changes the settings that name one")
    {
        const std::string key = GENERATE("support_filament", "outer_wall_filament_id", "sparse_infill_filament_id");
        INFO(key);
        REQUIRE(engine.set(SC_PRESET_PROCESS, key, "2") == SC_OK);
        REQUIRE(object.set(key, "4") == SC_OK);
        REQUIRE(sc_filament_remove(engine.handle, 2, engine.error.out()) == SC_OK);
        CHECK(named(engine, object, key) == std::vector<json>{"2", "3"});
        REQUIRE(sc_filament_remove(engine.handle, 2, engine.error.out()) == SC_OK);
        CHECK(named(engine, object, key) == std::vector<json>{"2", "2"}); // as the process
        CHECK(object.json()["changed"].empty());
        REQUIRE(sc_filament_remove(engine.handle, 1, engine.error.out()) == SC_OK);
        CHECK(named(engine, object, key) == std::vector<json>{"0", "0"});
        CHECK(engine.settings(SC_PRESET_PROCESS)["changed"].empty());
    }
    SECTION("changes what is painted")
    {
        ModelVolume &part = *model_of(project).volumes[0];
        paint(part, &ModelVolume::mmu_segmentation_facets, {2, 3, 4});
        CHECK(project.objects()[0]["painted"] == json({"filaments"}));
        REQUIRE(sc_filament_remove(engine.handle, 2, engine.error.out()) == SC_OK);
        CHECK(painted_filaments(part) == std::vector<int>{2, 3});
        REQUIRE(sc_filament_remove(engine.handle, 0, engine.error.out()) == SC_OK);
        CHECK(painted_filaments(part) == std::vector<int>{1, 2});
        REQUIRE(sc_filament_remove(engine.handle, 1, engine.error.out()) == SC_OK);
        CHECK(painted_filaments(part) == std::vector<int>{1});
        CHECK(used_slots(slice_summary(project)) == std::vector<int>{0});
    }
    SECTION("changes ranges of layers")
    {
        auto &layers = model_of(project).layer_config_ranges;
        layers[{0., 5.}].set_key_value("layer_height", new Slic3r::ConfigOptionFloat(0.1));
        layers[{0., 5.}].set_key_value("extruder", new Slic3r::ConfigOptionInt(3));
        layers[{5., 9.}] = layers[{0., 5.}];
        layers[{5., 9.}].set_key_value("extruder", new Slic3r::ConfigOptionInt(4));
        REQUIRE(sc_filament_remove(engine.handle, 2, engine.error.out()) == SC_OK);
        json ranges = project.objects()[0]["layerRanges"];
        REQUIRE(ranges.size() == 2);
        ranges[0].erase("id");
        CHECK(ranges[0] == json({{"from", 0.}, {"to", 5.}, {"filament", nullptr}, {"changed", {"layer_height"}}}));
        CHECK(ranges[1]["filament"] == 2);
    }
}

TEST_CASE("Fewer slots than before", "[objects]")
{
    Engine engine;
    add_filaments(engine, 2);
    Project project(engine, {CUBE});
    REQUIRE(Settings(project).filament(1) == SC_OK);
    REQUIRE(Settings(project).set("support_filament", "2") == SC_OK);
    // Whatever makes slots go away, nothing may name one that does not exist.
    engine.handle->presets.update_num_filaments(1);
    REQUIRE(engine.select(SC_PRESET_PRINTER, H2D) == SC_OK);
    REQUIRE(engine.selection()["filaments"].size() == 1);
    CHECK(filaments(project) == json({0, nullptr}));
    CHECK(Settings(project).value("support_filament") == "0");
}
