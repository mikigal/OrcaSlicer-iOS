// Ranges of layers with a height, settings and a filament of their own.
#include "../src/engine.hpp"
#include "extrusion.hpp"
#include "parts.hpp"

#include <catch2/catch_approx.hpp>
#include <catch2/catch_test_macros.hpp>
#include <catch2/generators/catch_generators.hpp>

#include <boost/filesystem/operations.hpp>

#include <limits>
#include <optional>
#include <regex>
#include <set>

using Catch::Approx;
using nlohmann::json;
using Slic3r::Vec3d;
namespace fs = boost::filesystem;

static const std::string CUBE = model("20mm_cube.obj");

static uint64_t id_of(Project &project, size_t object = 0)
{
    return project.objects().at(object)["id"];
}

static sc_status try_range(Project &project, double from, double to, uint64_t &range)
{
    return sc_project_layer_range_add(project.handle, id_of(project), from, to, &range, project.engine.error.out());
}

static uint64_t add_range(Project &project, double from, double to)
{
    uint64_t        range  = 0;
    const sc_status status = try_range(project, from, to, range);
    INFO(project.engine.error.message());
    REQUIRE(status == SC_OK);
    CHECK(range != 0);
    return range;
}

static uint64_t add_after(Project &project, uint64_t range)
{
    uint64_t added = 99;
    REQUIRE(sc_project_layer_range_add_after(project.handle, id_of(project), range, &added, project.engine.error.out()) == SC_OK);
    return added;
}

static sc_status move(Project &project, uint64_t range, double from, double to)
{
    return sc_project_layer_range_move(project.handle, id_of(project), range, from, to, project.engine.error.out());
}

static sc_status remove(Project &project, uint64_t range)
{
    return sc_project_layer_range_remove(project.handle, id_of(project), range, project.engine.error.out());
}

static json ranges(Project &project, size_t object = 0)
{
    return project.objects().at(object)["layerRanges"];
}

// [from, to, id] of each.
static json limits(Project &project)
{
    json all = json::array();
    for (const json &range : ranges(project))
        all.push_back({range["from"], range["to"], range["id"]});
    return all;
}

static sc_status set(Project &project, uint64_t range, const std::string &key, const json &value)
{
    return sc_project_setting_set(project.handle, id_of(project), range, key.c_str(), value.dump().c_str(), project.engine.error.out());
}

static sc_status reset(Project &project, uint64_t range, const char *key = nullptr)
{
    return sc_project_setting_reset(project.handle, id_of(project), range, key, project.engine.error.out());
}

static json settings(Project &project, uint64_t range)
{
    return project.engine.json([&](char **out, sc_error *e) { return sc_project_settings_json(project.handle, id_of(project), range, out, e); });
}

static sc_status filament(Project &project, uint64_t range, int32_t slot)
{
    return sc_project_filament_set(project.handle, id_of(project), range, slot, project.engine.error.out());
}

static void add_filaments(Engine &engine, int count)
{
    for (int slot = 1; slot < count; ++slot)
        REQUIRE(engine.select(SC_PRESET_FILAMENT, X1C_PLA, slot) == SC_OK);
}

// --- Limits ----------------------------------------------------------------------------------------------------------

TEST_CASE("Ranges of layers are added, moved and removed", "[layer ranges]")
{
    Engine     engine;
    Project    project(engine, {CUBE});
    const json before = project.objects();
    CHECK(ranges(project).empty());
    const uint64_t high = add_range(project, 10, 15), low = add_range(project, 0, 2);
    CHECK(ranges(project) == json::parse(R"([{"from": 0.0, "to": 2.0, "filament": null, "changed": ["layer_height"], "id": )" + std::to_string(low) + R"(},
                                             {"from": 10.0, "to": 15.0, "filament": null, "changed": ["layer_height"], "id": )" + std::to_string(high) + "}]"));
    for (const uint64_t id : {high, low}) { // no other thing has this ID
        CHECK(id != before[0]["id"]);
        CHECK(id != before[0]["parts"][0]["id"]);
    }
    CHECK(high != low);

    REQUIRE(set(project, high, "wall_loops", "5") == SC_OK);
    REQUIRE(move(project, high, 1, 3.5) == SC_OK); // over the other one
    CHECK(limits(project) == json({{0., 2., low}, {1., 3.5, high}}));
    CHECK(settings(project, high)["values"]["wall_loops"] == "5");
    CHECK(settings(project, low)["values"]["wall_loops"] == "2");
    REQUIRE(move(project, low, 4, 100) == SC_OK); // in front of it, and above the object
    CHECK(limits(project) == json({{1., 3.5, high}, {4., 100., low}}));
    REQUIRE(move(project, low, 4, 100) == SC_OK); // where it is
    CHECK(limits(project) == json({{1., 3.5, high}, {4., 100., low}}));

    REQUIRE(remove(project, high) == SC_OK);
    CHECK(limits(project) == json({{4., 100., low}}));
    CHECK(remove(project, high) == SC_INVALID_ARGUMENT);
    REQUIRE(remove(project, low) == SC_OK);
    CHECK(project.objects() == before);
    CHECK(add_range(project, 0, 2) > high); // never the ID of one that is gone
}

TEST_CASE("Limits that a range cannot have", "[layer ranges][errors]")
{
    Engine         engine;
    Project        project(engine, {CUBE, CUBE});
    const uint64_t first = add_range(project, 0, 2), second = add_range(project, 2, 4), object = id_of(project);
    const json     before = project.objects();
    const double   inf    = std::numeric_limits<double>::infinity();
    uint64_t       range  = 77;
    // The X1 Carbon prints layers from 0.08 mm.
    for (const auto &[from, to] : std::vector<std::pair<double, double>>{{NAN, 1}, {0, NAN}, {0, inf}, {-inf, 1}, {-0.1, 1}, {3, 3}, {3, 2}, {3, 3.07}, {2, 4}, {0, 1e9}}) {
        INFO(from << " to " << to);
        CHECK(try_range(project, from, to, range) == SC_INVALID_ARGUMENT);
        CHECK(move(project, first, from, to) == SC_INVALID_ARGUMENT);
    }
    CHECK(sc_project_layer_range_add(project.handle, 999999, 0, 2, &range, engine.error.out()) == SC_INVALID_ARGUMENT);
    CHECK(sc_project_layer_range_add(project.handle, object, 6, 7, nullptr, engine.error.out()) == SC_INVALID_ARGUMENT);
    CHECK(sc_project_layer_range_add_after(project.handle, object, 999999, &range, engine.error.out()) == SC_INVALID_ARGUMENT);
    CHECK(sc_project_layer_range_add_after(project.handle, object, object, &range, engine.error.out()) == SC_INVALID_ARGUMENT);
    CHECK(sc_project_layer_range_add_after(project.handle, object, second, nullptr, engine.error.out()) == SC_INVALID_ARGUMENT);
    CHECK(move(project, before[0]["parts"][0]["id"], 6, 7) == SC_INVALID_ARGUMENT);
    CHECK(sc_project_layer_range_move(project.handle, id_of(project, 1), first, 6, 7, engine.error.out()) == SC_INVALID_ARGUMENT); // of the other object
    CHECK(sc_project_layer_range_remove(project.handle, id_of(project, 1), first, engine.error.out()) == SC_INVALID_ARGUMENT);
    CHECK(sc_project_part_remove(project.handle, object, first, engine.error.out()) == SC_INVALID_ARGUMENT); // no part
    CHECK(range == 77);
    CHECK(project.objects() == before);
    add_range(project, 3, 3.08);

    REQUIRE(engine.set(SC_PRESET_PRINTER, "min_layer_height", {"0.2"}) == SC_OK);
    CHECK(try_range(project, 5, 5.19, range) == SC_INVALID_ARGUMENT);
    add_range(project, 5, 5.2);
}

TEST_CASE("A range is added after another one", "[layer ranges]")
{
    Engine         engine;
    Project        project(engine, {CUBE});
    const uint64_t first = add_range(project, 0, 2);
    SECTION("the last one")
    {
        const uint64_t second = add_after(project, first), third = add_after(project, second);
        CHECK(limits(project) == json({{0., 2., first}, {2., 4., second}, {4., 6., third}}));
        CHECK(ranges(project)[2]["changed"] == json({"layer_height"}));
    }
    SECTION("in front of a gap")
    {
        const uint64_t last = add_range(project, 7, 9), middle = add_after(project, first);
        CHECK(limits(project) == json({{0., 2., first}, {2., 7., middle}, {7., 9., last}}));
    }
    SECTION("in front of another one, which keeps its settings and its upper half")
    {
        const uint64_t last = add_range(project, 2, 8);
        REQUIRE(set(project, last, "wall_loops", "5") == SC_OK);
        const uint64_t middle = add_after(project, first);
        CHECK(limits(project) == json({{0., 2., first}, {2., 5., middle}, {5., 8., last}}));
        CHECK(settings(project, last)["values"]["wall_loops"] == "5");
        CHECK(settings(project, middle)["values"]["wall_loops"] == "2");
    }
    SECTION("without room")
    {
        uint64_t next = 0;
        SECTION("in the gap") { next = add_range(project, 2.05, 9); }
        SECTION("in the next one") { next = add_range(project, 2, 2.15); }
        SECTION("because the next one begins earlier") { next = add_range(project, 1, 9); }
        SECTION("because there is one in the upper half")
        {
            next = add_range(project, 2, 8);
            add_range(project, 5, 8);
        }
        const json before = project.objects();
        CHECK(next != 0);
        CHECK(add_after(project, first) == 0);
        CHECK(project.objects() == before);
    }
    SECTION("with just enough room")
    {
        add_range(project, 2.08, 2.24);
        CHECK(add_after(project, add_after(project, first)) != 0);
        CHECK(ranges(project).size() == 4);
    }
}

// --- Settings --------------------------------------------------------------------------------------------------------

TEST_CASE("Settings of a range", "[layer ranges]")
{
    Engine  engine;
    Project project(engine, {CUBE});
    REQUIRE(sc_project_setting_set(project.handle, id_of(project), 0, "wall_loops", "\"4\"", engine.error.out()) == SC_OK);
    const uint64_t range = add_range(project, 5, 10);

    // Those of a part, and the height of the layers.
    const json of_part = settings(project, project.objects()[0]["parts"][0]["id"])["values"], values = settings(project, range)["values"];
    CHECK(values.size() == of_part.size() + 1);
    CHECK(values["layer_height"] == "0.2");
    CHECK(values["wall_loops"] == "4"); // of the object
    CHECK_FALSE(values.contains("enable_support"));
    CHECK(set(project, range, "enable_support", "1") == SC_INVALID_ARGUMENT);
    CHECK(engine.error.message().find("range") != std::string::npos);
    CHECK(settings(project, range)["changed"] == json({{"layer_height", "0.2"}}));
    CHECK(settings(project, range)["variants"] == settings(project, 0)["variants"]);

    REQUIRE(set(project, range, "wall_loops", "6") == SC_OK);
    REQUIRE(set(project, range, "layer_height", "0.12") == SC_OK);
    CHECK(set(project, range, "wall_loops", "many") == SC_VALIDATION_ERROR);
    CHECK(settings(project, range)["changed"] == json({{"layer_height", "0.2"}, {"wall_loops", "4"}}));
    CHECK(settings(project, range)["values"]["layer_height"] == "0.12");
    CHECK(ranges(project)[0]["changed"] == json({"layer_height", "wall_loops"}));
    CHECK(settings(project, 0)["values"]["wall_loops"] == "4");

    // The height goes back to that of the object, and stays when that changes.
    REQUIRE(reset(project, range, "layer_height") == SC_OK);
    CHECK(settings(project, range)["values"]["layer_height"] == "0.2");
    CHECK(settings(project, range)["values"]["wall_loops"] == "6");
    CHECK(ranges(project)[0]["changed"] == json({"layer_height", "wall_loops"}));
    REQUIRE(sc_project_setting_set(project.handle, id_of(project), 0, "layer_height", "\"0.16\"", engine.error.out()) == SC_OK);
    CHECK(settings(project, range)["values"]["layer_height"] == "0.2");
    CHECK(settings(project, range)["changed"]["layer_height"] == "0.16");
    CHECK(settings(project, add_range(project, 12, 13))["values"]["layer_height"] == "0.16");
    REQUIRE(reset(project, range) == SC_OK);
    CHECK(settings(project, range)["values"]["layer_height"] == "0.16");
    CHECK(settings(project, range)["values"]["wall_loops"] == "4");
    CHECK(ranges(project)[0]["changed"] == json({"layer_height"}));
    CHECK(reset(project, range, "enable_support") == SC_INVALID_ARGUMENT);

    // The rules are those for the values of the range.
    const auto rules = [&](uint64_t id) {
        return engine.json([&](char **out, sc_error *e) { return sc_project_setting_rules_json(project.handle, id_of(project), id, out, e); });
    };
    const json before = rules(range);
    for (const json &rule : before)
        CHECK(values.contains(rule["key"]));
    REQUIRE(set(project, range, "sparse_infill_density", "0%") == SC_OK);
    CHECK(rules(range) != before);
}

TEST_CASE("Layers are as high as the nozzle can print them", "[layer ranges][errors]")
{
    Engine         engine;
    Project        project(engine, {CUBE});
    const uint64_t range = add_range(project, 5, 10);
    for (const char *good : {"0.08", "0.28"})
        CHECK(set(project, range, "layer_height", good) == SC_OK);
    for (const char *bad : {"0", "0.07", "0.29", "5", "thick"}) {
        INFO(bad);
        CHECK(set(project, range, "layer_height", bad) == SC_VALIDATION_ERROR);
        CHECK(std::string(engine.error.raw.setting_key) == "layer_height");
    }
    CHECK(set(project, range, "layer_height", "0.3") == SC_VALIDATION_ERROR);
    CHECK(engine.error.message().find("0.08 to 0.28 mm") != std::string::npos);
    CHECK(settings(project, range)["values"]["layer_height"] == "0.28");

    REQUIRE(engine.set(SC_PRESET_PRINTER, "max_layer_height", {"0"}) == SC_OK); // three quarters of the nozzle
    CHECK(set(project, range, "layer_height", "0.3") == SC_OK);
    CHECK(set(project, range, "layer_height", "0.31") == SC_VALIDATION_ERROR);
    // An object can have any height, as the process.
    CHECK(sc_project_setting_set(project.handle, id_of(project), 0, "layer_height", "\"0\"", engine.error.out()) == SC_OK);
    // But the engine would never reach the end of such a range.
    REQUIRE(reset(project, range) == SC_OK);
    CHECK(settings(project, range)["values"]["layer_height"] == "0.08");
    CHECK(settings(project, add_range(project, 12, 13))["values"]["layer_height"] == "0.08");
}

TEST_CASE("Filaments of ranges", "[layer ranges]")
{
    Engine engine;
    add_filaments(engine, 4);
    Project        project(engine, {CUBE});
    const uint64_t first = add_range(project, 0, 5), second = add_range(project, 5, 10);
    const auto     slots = [&] { return json({ranges(project)[0]["filament"], ranges(project)[1]["filament"]}); };
    REQUIRE(filament(project, first, 2) == SC_OK);
    REQUIRE(filament(project, second, 3) == SC_OK);
    CHECK(slots() == json({2, 3}));
    REQUIRE(filament(project, 0, 1) == SC_OK); // the object does not change them
    CHECK(slots() == json({2, 3}));
    REQUIRE(reset(project, first) == SC_OK);
    CHECK(slots() == json({2, 3}));
    CHECK(filament(project, first, 4) == SC_INVALID_ARGUMENT);
    CHECK(filament(project, first, -2) == SC_INVALID_ARGUMENT);

    SECTION("follow the object again")
    {
        REQUIRE(filament(project, first, -1) == SC_OK);
        CHECK(slots() == json({nullptr, 3}));
        CHECK(model_of(project).layer_config_ranges.begin()->second.has("extruder")); // or the desktop app does not show the range
    }
    SECTION("follow removed slots, also from before")
    {
        Snapshot before(project);
        REQUIRE(sc_filament_remove(engine.handle, 2, engine.error.out()) == SC_OK);
        CHECK(slots() == json({nullptr, 2}));
        REQUIRE(sc_filament_remove(engine.handle, 0, engine.error.out()) == SC_OK);
        const json now = project.objects();
        CHECK(slots() == json({nullptr, 1}));
        before.restore();
        CHECK(project.objects() == now);
    }
}

// --- IDs -------------------------------------------------------------------------------------------------------------

TEST_CASE("Ranges keep their IDs", "[layer ranges][snapshot]")
{
    Engine         engine;
    Project        project(engine, {CUBE, CUBE});
    const uint64_t first = add_range(project, 0, 2), second = add_range(project, 4, 6);
    uint64_t       other = 0, same = 0;
    REQUIRE(sc_project_layer_range_add(project.handle, id_of(project, 1), 7, 9, &other, engine.error.out()) == SC_OK);
    REQUIRE(sc_project_layer_range_add(project.handle, id_of(project, 1), 4, 6, &same, engine.error.out()) == SC_OK);
    CHECK(std::set<uint64_t>{first, second, other, same}.size() == 4); // also for the same limits
    const json before = project.objects();
    CHECK(before[1]["layerRanges"][0]["id"] == same);
    CHECK(before[1]["layerRanges"][1]["id"] == other);
    Snapshot       undo(project);
    CHECK(project.objects() == before); // also when they are read again

    SECTION("after undo and redo")
    {
        REQUIRE(move(project, first, 1, 3) == SC_OK);
        REQUIRE(remove(project, second) == SC_OK);
        add_range(project, 4, 6);
        const json after = project.objects();
        Snapshot   redo(project);
        undo.restore();
        CHECK(project.objects() == before);
        REQUIRE(set(project, second, "wall_loops", "3") == SC_OK);
        redo.restore();
        CHECK(project.objects() == after);
        CHECK(set(project, second, "wall_loops", "3") == SC_INVALID_ARGUMENT);
    }
    SECTION("when a model changes from behind") // as when it comes from a file
    {
        Project other(engine, {CUBE});
        model_of(other).layer_config_ranges[{3., 5.}].set_key_value("layer_height", new Slic3r::ConfigOptionFloat(0.1));
        Snapshot   unread(other);
        const json read = other.objects();
        REQUIRE(sc_project_remove_object(other.handle, id_of(other), engine.error.out()) == SC_OK);
        unread.restore();
        CHECK(other.objects() == read);
    }
    SECTION("when other objects come and go")
    {
        REQUIRE(sc_project_remove_object(project.handle, id_of(project, 1), engine.error.out()) == SC_OK);
        REQUIRE(project.add(CUBE) == SC_OK);
        CHECK(ranges(project) == before[0]["layerRanges"]);
    }
    SECTION("when the object is split into parts or cut into parts")
    {
        sc_cut cut = {};
        for (int axis = 0; axis < 3; ++axis)
            cut.point[axis] = axis < 2 ? 128 : 10;
        cut.normal[2] = 1;
        cut.as_parts  = true;
        engine.json([&](char **out, sc_error *e) { return sc_project_cut(project.handle, id_of(project), &cut, out, e); });
        CHECK(project.objects()[0]["parts"].size() == 2);
        CHECK(ranges(project) == before[0]["layerRanges"]);
    }
    SECTION("but the halves of an object have new ones")
    {
        sc_cut cut = {};
        for (int axis = 0; axis < 3; ++axis)
            cut.point[axis] = axis < 2 ? 128 : 10;
        cut.normal[2] = 1;
        cut.upper = cut.lower = SC_CUT_KEEP;
        engine.json([&](char **out, sc_error *e) { return sc_project_cut(project.handle, id_of(project), &cut, out, e); });
        std::set<uint64_t> ids;
        for (size_t i = 1; i < 3; ++i) {
            REQUIRE(ranges(project, i).size() == 2);
            const json list = ranges(project, i);
            for (const json &range : list) {
                CHECK(range["id"] > second);
                ids.insert(range["id"].get<uint64_t>());
            }
        }
        CHECK(ids.size() == 4);
    }
}

TEST_CASE("Ranges come back from a file", "[layer ranges][3mf]")
{
    Engine engine;
    add_filaments(engine, 2);
    Project        project(engine, {CUBE});
    const uint64_t first = add_range(project, 0.1, 3.3), second = add_range(project, 7, 12);
    REQUIRE(set(project, first, "layer_height", "0.12") == SC_OK);
    REQUIRE(set(project, second, "wall_loops", "5") == SC_OK);
    REQUIRE(filament(project, second, 1) == SC_OK);
    const fs::path path = engine.folder.path / "project.3mf";
    REQUIRE(filament(project, first, 1) == SC_OK);
    REQUIRE(filament(project, first, -1) == SC_OK);
    const uint64_t third = add_range(project, 14, 16);
    REQUIRE(sc_project_export_3mf(project.handle, path.c_str(), nullptr, engine.error.out()) == SC_OK);
    REQUIRE(remove(project, third) == SC_OK);

    // The desktop app does not show a range that has no number of a filament.
    const std::string file = read_zip_entry(path, "Metadata/layer_config_ranges.xml");
    std::smatch       found;
    std::string       rest = file, numbers;
    while (std::regex_search(rest, found, std::regex("opt_key=\"extruder\">(\\d+)<"))) {
        numbers += found[1].str();
        rest = found.suffix();
    }
    CHECK(numbers == "020");

    Project    opened(engine, {path.string()});
    const auto take_over = [&] {
        return engine.json([&](char **out, sc_error *e) { return sc_project_object_take_over(opened.handle, id_of(opened), SC_FILE_SETTINGS, out, e); });
    };
    CHECK(ranges(opened).empty());
    CHECK(take_over()["warnings"].empty());
    REQUIRE(ranges(opened).size() == 3);
    REQUIRE(remove(opened, ranges(opened)[2]["id"]) == SC_OK);
    json       read = ranges(opened), written = ranges(project);
    const json ids  = {read[0]["id"], read[1]["id"]};
    for (json *list : {&read, &written})
        for (json &range : *list)
            range.erase("id");
    CHECK(read == written);
    CHECK(settings(opened, ids[0])["values"]["layer_height"] == "0.12");
    CHECK(settings(opened, ids[1])["values"]["wall_loops"] == "5");

    // Taken over again, those that did not move are the same ones.
    REQUIRE(move(opened, ids[1], 8, 12) == SC_OK);
    REQUIRE(set(opened, ids[0], "layer_height", "0.2") == SC_OK);
    take_over();
    CHECK(ranges(opened)[0]["id"] == ids[0]);
    CHECK(ranges(opened)[1]["id"] != ids[1]);
    CHECK(settings(opened, ids[0])["values"]["layer_height"] == "0.12");
}

// --- Slicing ---------------------------------------------------------------------------------------------------------

static const Box BELOW = {{100, 100, 0.5}, {150, 150, 5.01}}, WITHIN = {{100, 100, 5.3}, {150, 150, 10.01}}, ABOVE = {{100, 100, 10.3}, {150, 150, 19}};

TEST_CASE("A range changes its layers", "[layer ranges][slicing]")
{
    Engine engine;
    add_filaments(engine, 2);
    Project        project(engine, {CUBE});
    const Printed  before = print(project);
    const uint64_t range  = add_range(project, 5, 10);
    const Printed  same   = print(project);
    CHECK(same.layers == before.layers);
    CHECK(same.volume(OBJECT) == Approx(before.volume(OBJECT)).epsilon(0.02));

    SECTION("their height")
    {
        REQUIRE(set(project, range, "layer_height", "0.1") == SC_OK);
        const Printed after = print(project);
        CHECK(after.layers.size() == 25 + 50 + 50);
        CHECK(after.heights(0, 5) == std::set<int>{200});
        CHECK(after.heights(5, 10) == std::set<int>{100});
        CHECK(after.heights(10, 20) == std::set<int>{200});
    }
    SECTION("their walls")
    {
        REQUIRE(set(project, range, "wall_loops", "5") == SC_OK);
        const Printed after = print(project);
        CHECK(after.volume(WALLS, WITHIN) > 2 * before.volume(WALLS, WITHIN));
        CHECK(after.volume(WALLS, BELOW) == Approx(before.volume(WALLS, BELOW)).epsilon(0.02));
        CHECK(after.volume(WALLS, ABOVE) == Approx(before.volume(WALLS, ABOVE)).epsilon(0.02));
    }
    SECTION("their filament")
    {
        REQUIRE(filament(project, range, 1) == SC_OK);
        const Printed after = print(project);
        CHECK(after.volume(OBJECT, WITHIN, 1) > 0.95 * before.volume(OBJECT, WITHIN));
        CHECK(after.volume(OBJECT, WITHIN, 0) == 0);
        CHECK(after.volume(OBJECT, BELOW, 1) == 0);
        CHECK(after.volume(OBJECT, ABOVE, 1) == 0);
    }
    SECTION("and a modifier replaces its settings")
    {
        REQUIRE(set(project, range, "wall_loops", "5") == SC_OK);
        uint64_t part = 0;
        REQUIRE(sc_project_part_add_shape(project.handle, id_of(project), SC_PART_MODIFIER, SC_SHAPE_SLAB, nullptr, &part, engine.error.out()) == SC_OK); // up to 10
        REQUIRE(set(project, part, "wall_loops", "1") == SC_OK);
        const Printed after = print(project);
        CHECK(after.volume(WALLS, WITHIN) < 0.7 * before.volume(WALLS, WITHIN));
    }
    SECTION("but not above the object")
    {
        REQUIRE(move(project, range, 25, 30) == SC_OK);
        REQUIRE(set(project, range, "layer_height", "0.1") == SC_OK);
        CHECK(print(project).layers == before.layers);
    }
}

TEST_CASE("A slice warns of layers that another nozzle cannot print", "[layer ranges][slicing]")
{
    Engine         engine;
    Project        project(engine, {CUBE, CUBE});
    const uint64_t range = add_range(project, 2, 10);
    REQUIRE(set(project, range, "layer_height", "0.28") == SC_OK);
    REQUIRE(sc_project_remove_object(project.handle, id_of(project, 1), engine.error.out()) == SC_OK);
    CHECK(slice_summary(project)["warnings"].empty());
    REQUIRE(engine.select(SC_PRESET_PRINTER, "Bambu Lab X1 Carbon 0.2 nozzle") == SC_OK);
    const json warnings = slice_summary(project)["warnings"];
    REQUIRE(warnings.size() == 1);
    CHECK(warnings[0]["text"] == "\"20mm_cube.obj\" has layers of 0.28 mm between 2 and 10 mm. This printer can print layers of 0.04 to 0.14 mm.");
    CHECK(warnings[0]["setting"] == "layer_height");
    CHECK(warnings[0]["blocking"] == false);
    CHECK(set(project, range, "layer_height", "0.28") == SC_VALIDATION_ERROR);
}

TEST_CASE("The lower one of two ranges counts where they overlap", "[layer ranges][slicing]")
{
    Engine         engine;
    Project        project(engine, {CUBE});
    const uint64_t low = add_range(project, 4, 10), high = add_range(project, 6, 14);
    REQUIRE(set(project, low, "layer_height", "0.1") == SC_OK);
    REQUIRE(set(project, high, "layer_height", "0.25") == SC_OK);
    const Printed printed = print(project);
    CHECK(printed.heights(0, 4) == std::set<int>{200});
    CHECK(printed.heights(4, 10) == std::set<int>{100});
    CHECK(printed.heights(10, 14) == std::set<int>{250});
    CHECK(printed.heights(14, 20) == std::set<int>{200});
}

TEST_CASE("Ranges count from the plate", "[layer ranges][slicing]")
{
    Engine         engine;
    Project        project(engine, {CUBE});
    const uint64_t range = add_range(project, 0, 4);
    REQUIRE(set(project, range, "layer_height", "0.1") == SC_OK);
    SECTION("of a sunk object")
    {
        REQUIRE(project.place({{128, 128, -6}, {0, 0, 0}, {1, 1, 1}}) == SC_OK);
        const Printed printed = print(project);
        CHECK(printed.layers.back() == Approx(14));
        CHECK(printed.heights(0.2, 4) == std::set<int>{100});
        CHECK(printed.heights(4, 14) == std::set<int>{200});
    }
    SECTION("of one that is scaled")
    {
        REQUIRE(project.place({{128, 128, 0}, {0, 0, 0}, {2, 2, 2}}) == SC_OK);
        const Printed printed = print(project);
        CHECK(printed.heights(0.2, 4) == std::set<int>{100});
        CHECK(printed.heights(4, 40) == std::set<int>{200});
    }
    SECTION("without a raft")
    {
        REQUIRE(engine.set(SC_PRESET_PROCESS, "raft_layers", "3") == SC_OK);
        Slice organic(project); // the engine's choice for a raft
        CHECK(organic.wait() == SC_VALIDATION_ERROR);
        CHECK(engine.error.message().find("Organic") != std::string::npos);
        REQUIRE(engine.set(SC_PRESET_PROCESS, "support_type", "normal(auto)") == SC_OK);
        const Printed printed = print(project);
        const double  raft    = printed.layers.back() - 20;
        CHECK(raft > 0.5);
        CHECK(printed.heights(raft + 0.2, raft + 4) == std::set<int>{100});
        CHECK(printed.heights(raft + 4, raft + 20) == std::set<int>{200});
    }
    CHECK(project.objects()[0]["layerRanges"][0]["to"] == 4);
}
