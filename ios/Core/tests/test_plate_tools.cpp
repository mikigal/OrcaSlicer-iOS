#include "support.hpp"

#include <catch2/catch_approx.hpp>
#include <catch2/catch_test_macros.hpp>

#include <algorithm>
#include <cmath>
#include <limits>

using Catch::Approx;
using nlohmann::json;

static sc_status orient(Project &project, const std::vector<uint64_t> &ids = {})
{
    return sc_project_orient(project.handle, ids.data(), ids.size(), project.engine.error.out());
}

// The IDs of the objects for which there is no room. Fails the test when arranging fails.
static std::vector<uint64_t> arrange(Project &project, const std::vector<uint64_t> &ids = {}, sc_arrange_options options = {})
{
    return project.engine
        .json([&](char **out, sc_error *error) { return sc_project_arrange(project.handle, ids.data(), ids.size(), &options, out, error); })
        .at("outside");
}

static std::vector<uint64_t> ids(Project &project)
{
    std::vector<uint64_t> all;
    for (const json &object : project.objects())
        all.push_back(object["id"]);
    return all;
}

// How far an object reaches on the plate, along directions one degree apart.
struct Outline
{
    std::array<double, 180> min, max;
};

static Outline outline_of(const std::vector<std::array<double, 2>> &points)
{
    Outline outline;
    for (int degree = 0; degree < 180; ++degree) {
        double &min = outline.min[degree] = 1e9, &max = outline.max[degree] = -1e9;
        for (const auto &[x, y] : points) {
            const double along = x * std::cos(degree * M_PI / 180) + y * std::sin(degree * M_PI / 180);
            min                = std::min(min, along);
            max                = std::max(max, along);
        }
    }
    return outline;
}

static std::vector<Outline> outlines(Project &project)
{
    std::vector<Outline> all;
    for (const json &object : project.objects()) {
        sc_mesh mesh = {};
        REQUIRE(sc_project_object_mesh(project.handle, object["id"], &mesh, project.engine.error.out()) == SC_OK);
        std::vector<std::array<double, 2>> points;
        for (size_t i = 0; i < mesh.vertex_count; ++i)
            points.push_back({mesh.positions[3 * i], mesh.positions[3 * i + 1]});
        sc_mesh_clear(&mesh);
        all.push_back(outline_of(points));
    }
    return all;
}

// The distance between the hulls of two objects; below 0 when they overlap.
static double gap(const Outline &a, const Outline &b)
{
    double largest = -1e9;
    for (size_t i = 0; i < a.min.size(); ++i)
        largest = std::max({largest, a.min[i] - b.max[i], b.min[i] - a.max[i]});
    return largest;
}

static double smallest_gap(Project &project)
{
    const std::vector<Outline> all      = outlines(project);
    double                     smallest = 1e9;
    for (size_t i = 0; i < all.size(); ++i)
        for (size_t j = i + 1; j < all.size(); ++j)
            smallest = std::min(smallest, gap(all[i], all[j]));
    return smallest;
}

static bool on_plate(const Box &box, double size = 256)
{
    return box.min[0] >= 0 && box.min[1] >= 0 && box.max[0] <= size && box.max[1] <= size;
}

static std::vector<std::string> copies(const std::string &file, size_t count)
{
    return std::vector<std::string>(count, file);
}

static const std::string PLATE = std::string(FIXTURES_DIR) + "/Models/plate-40x30x4mm.obj";
static const std::string TOWER = std::string(FIXTURES_DIR) + "/Models/tower-20x20x200mm.stl";

// --- Orienting -------------------------------------------------------------------------------------------------------

TEST_CASE("Orienting lays a flat object down", "[orient]")
{
    Engine  engine;
    Project project(engine, {PLATE});
    REQUIRE(project.place({{60, 90, -3}, {70, 25, 40}, {1, 2, 0.5}}) == SC_OK);
    REQUIRE(orient(project) == SC_OK);

    const Box box = project.box();
    CHECK(box.min[2] == Approx(0).margin(1e-4));
    CHECK(box.max[2] == Approx(2).margin(1e-3));
    const sc_placement placement = project.placement();
    CHECK(placement.position[0] == Approx(60).margin(1e-6));
    CHECK(placement.position[1] == Approx(90).margin(1e-6));
    CHECK(placement.position[2] == 0);
    CHECK(placement.scale[0] == Approx(1).margin(1e-6));
    CHECK(placement.scale[1] == Approx(2).margin(1e-6));
    CHECK(placement.scale[2] == Approx(0.5).margin(1e-6));

    // It is best as it lies now.
    const json oriented = project.objects();
    REQUIRE(orient(project) == SC_OK);
    for (int i = 0; i < 16; ++i)
        CHECK(project.objects()[0]["matrix"][i].get<double>() == Approx(oriented[0]["matrix"][i].get<double>()).margin(1e-5));
}

TEST_CASE("Orienting avoids overhangs", "[orient]")
{
    Engine  engine;
    Project project(engine, {model("pyramid.obj")});
    REQUIRE(project.place({{128, 128, 0}, {180, 0, 0}, {1, 1, 0.25}}) == SC_OK); // on its tip
    REQUIRE(project.objects()[0]["matrix"][10] < 0);
    REQUIRE(orient(project) == SC_OK);
    CHECK(project.objects()[0]["matrix"][10].get<double>() == Approx(0.25).margin(1e-4)); // the tip is up again
    const Box box = project.box();
    CHECK(box.max[0] - box.min[0] == Approx(20).margin(0.01));
    CHECK(box.max[1] - box.min[1] == Approx(20).margin(0.01));
    CHECK(box.min[2] == Approx(0).margin(1e-4));
    CHECK(box.max[2] == Approx(10).margin(0.01));
}

TEST_CASE("Only the named objects are oriented", "[orient]")
{
    Engine  engine;
    Project project(engine, {PLATE, PLATE});
    for (size_t i : {0, 1})
        REQUIRE(project.place({{60. + 100 * double(i), 90, 0}, {90, 0, 0}, {1, 1, 1}}, i) == SC_OK);
    const json before = project.objects();

    CHECK(orient(project, {before[0]["id"], 987654}) == SC_INVALID_ARGUMENT);
    CHECK(project.objects() == before);

    const uint64_t second = before[1]["id"];
    REQUIRE(orient(project, {second, second}) == SC_OK);
    CHECK(project.objects()[0] == before[0]);
    CHECK(project.objects()[1]["size"][2].get<double>() == Approx(4).margin(1e-3));
    CHECK(before[1]["size"][2].get<double>() == Approx(30).margin(1e-3));
}

TEST_CASE("Both tools leave an empty project alone", "[orient][arrange]")
{
    Engine  engine;
    Project project(engine);
    CHECK(orient(project) == SC_OK);
    CHECK(arrange(project).empty());
}

// --- Arranging -------------------------------------------------------------------------------------------------------

TEST_CASE("Arranging spreads the objects around the middle", "[arrange]")
{
    Engine  engine;
    Project project(engine, {model("20mm_cube.obj"), model("A.obj"), PLATE, model("pyramid.obj")});
    REQUIRE(project.place({{128, 128, -1}, {10, 20, 30}, {1, 1.5, 1}}, 2) == SC_OK);
    const json before = project.objects();
    CHECK(smallest_gap(project) < 0);

    CHECK(arrange(project).empty());
    CHECK(smallest_gap(project) > 1);
    double min[2] = {1e9, 1e9}, max[2] = {-1e9, -1e9};
    for (size_t i = 0; i < before.size(); ++i) {
        const Box box = project.box(i);
        CHECK(on_plate(box));
        for (int axis = 0; axis < 2; ++axis) {
            min[axis] = std::min(min[axis], box.min[axis]);
            max[axis] = std::max(max[axis], box.max[axis]);
        }
    }
    for (int axis = 0; axis < 2; ++axis) {
        CHECK(max[axis] - min[axis] < 140);
        CHECK((max[axis] + min[axis]) / 2 == Approx(128).margin(25));
    }
    // Nothing but the place on the plate changes, not even by rounding.
    const json after = project.objects();
    for (size_t i = 0; i < before.size(); ++i) {
        for (const char *key : {"rotation", "scale", "size"})
            CHECK(after[i][key] == before[i][key]);
        CHECK(after[i]["position"][2] == before[i]["position"][2]);
        for (int value = 0; value < 12; ++value)
            CHECK(after[i]["matrix"][value] == before[i]["matrix"][value]);
    }
}

TEST_CASE("A new object gets a free place", "[arrange]")
{
    Engine  engine;
    Project project(engine, {model("20mm_cube.obj"), PLATE});
    REQUIRE(project.place({{128, 128, 0}, {0, 0, 0}, {3, 3, 1}}, 0) == SC_OK);
    REQUIRE(project.place({{200, 128, 0}, {0, 0, 15}, {1, 1, 1}}, 1) == SC_OK);
    REQUIRE(project.add(PLATE) == SC_OK);
    const json before = project.objects();
    CHECK(arrange(project, {before[2]["id"]}).empty());
    const json after = project.objects();
    CHECK(after[0] == before[0]);
    CHECK(after[1] == before[1]);
    CHECK(after[2] != before[2]);
    CHECK(gap(outlines(project)[2], outlines(project)[0]) > 1);
    CHECK(gap(outlines(project)[2], outlines(project)[1]) > 1);
    CHECK(on_plate(project.box(2)));
}

TEST_CASE("The spacing between objects", "[arrange]")
{
    Engine  engine;
    Project project(engine, copies(model("20mm_cube.obj"), 5));
    CHECK(arrange(project, {}, {25, false}).empty());
    CHECK(smallest_gap(project) >= 25 - 1e-3);
    CHECK(smallest_gap(project) < 30);

    const json before = project.objects();
    for (const double wrong : {-1., std::numeric_limits<double>::infinity(), std::numeric_limits<double>::quiet_NaN()}) {
        const sc_arrange_options options = {wrong, false};
        char                    *out     = nullptr;
        CHECK(sc_project_arrange(project.handle, nullptr, 0, &options, &out, engine.error.out()) == SC_INVALID_ARGUMENT);
        CHECK(out == nullptr);
    }
    const uint64_t unknown[] = {before[0]["id"], 987654};
    char          *out       = nullptr;
    CHECK(sc_project_arrange(project.handle, unknown, 2, nullptr, &out, engine.error.out()) == SC_INVALID_ARGUMENT);
    CHECK(project.objects() == before);

    REQUIRE(sc_project_arrange(project.handle, nullptr, 0, nullptr, &out, engine.error.out()) == SC_OK); // the defaults
    sc_string_free(out);
    CHECK(smallest_gap(project) > 1);
    CHECK(smallest_gap(project) < 10);
}

TEST_CASE("Objects are only turned when that is allowed", "[arrange]")
{
    Engine  engine;
    Project project(engine, {model("20mm_cube.obj")});
    REQUIRE(project.place({{128, 128, 0}, {0, 0, 0}, {14.5, 0.5, 0.5}}) == SC_OK); // 290 mm long: only fits from corner to corner
    const json     before = project.objects();
    const uint64_t id     = before[0]["id"];
    CHECK(arrange(project) == std::vector<uint64_t>{id});
    CHECK(project.objects() == before); // larger than the plate, so it stays

    CHECK(arrange(project, {}, {0, true}).empty());
    CHECK(on_plate(project.box()));
    CHECK(std::abs(std::sin(2 * project.placement().rotation[2] * M_PI / 180)) > 0.7);
    CHECK(project.placement().scale[0] == Approx(14.5).margin(1e-6));
}

TEST_CASE("Long objects lie along y on printers that move the plate", "[arrange]")
{
    Engine  engine("Bambu Lab A1 mini 0.4 nozzle");
    Project project(engine, {model("20mm_cube.obj")});
    REQUIRE(project.place({{90, 90, 0}, {0, 0, 0}, {5, 1, 1}}) == SC_OK);
    for (int round = 0; round < 2; ++round) { // once more changes nothing
        CHECK(arrange(project).empty());
        const json size = project.objects()[0]["size"];
        CHECK(size[0].get<double>() == Approx(20).margin(1e-3));
        CHECK(size[1].get<double>() == Approx(100).margin(1e-3));
        CHECK(on_plate(project.box(), 180));
    }
}

TEST_CASE("Objects for which there is no room stand beside the plate", "[arrange][slicing]")
{
    Engine  engine;
    Project project(engine, copies(model("20mm_cube.obj"), 5));
    for (size_t i = 0; i < 5; ++i)
        REQUIRE(project.place({{128, 128, 0}, {0, 0, 0}, {5, 5, 0.1}}, i) == SC_OK);
    REQUIRE(project.add(TOWER) == SC_OK);
    REQUIRE(project.place({{30, 40, 0}, {0, 0, 0}, {0.1, 0.1, 1.5}}, 5) == SC_OK); // higher than the printer can reach

    const std::vector<uint64_t> outside = arrange(project), all = ids(project);
    REQUIRE(outside.size() == 2);
    CHECK(std::find(outside.begin(), outside.end(), all[5]) != outside.end());
    for (size_t i = 0; i < all.size(); ++i) {
        INFO("object " << i);
        const bool listed = std::find(outside.begin(), outside.end(), all[i]) != outside.end();
        CHECK(on_plate(project.box(i)) == !listed);
        if (listed)
            CHECK(project.box(i).min[0] > 256);
    }
    CHECK(smallest_gap(project) > 0);

    Slice           slice(project);
    const sc_status status = slice.wait();
    INFO(engine.error.message());
    REQUIRE(status == SC_OK);
    CHECK(slice.summary()["layers"] == 10);
    CHECK_FALSE(slice.summary()["warnings"].empty());

    // With room again, it comes back.
    REQUIRE(sc_project_remove_object(project.handle, all[5], engine.error.out()) == SC_OK);
    REQUIRE(sc_project_remove_object(project.handle, all[0], engine.error.out()) == SC_OK);
    CHECK(arrange(project).empty());
    for (size_t i = 0; i < 4; ++i)
        CHECK(on_plate(project.box(i)));
}

TEST_CASE("A full plate can be sliced as it is arranged", "[arrange][slicing]")
{
    Engine                   engine;
    std::vector<std::string> files = copies(model("20mm_cube.obj"), 64);
    const Outline            tower = outline_of({{165, 215}, {180, 215}, {180, 230}, {165, 230}}); // at least this large
    const auto               slices = [&](Project &project) {
        Slice           slice(project);
        const sc_status status = slice.wait();
        INFO(engine.error.message());
        REQUIRE(status == SC_OK);
        return slice.summary()["warnings"];
    };
    const auto prepare = [&](Project &project, double height) {
        for (size_t i = 0; i < files.size(); ++i)
            REQUIRE(project.place({{128, 128, 0}, {0, 0, 0}, {1.2, 1.2, height}}, i) == SC_OK);
    };

    SECTION("the corner the printer cannot use stays free")
    {
        Project project(engine, files);
        prepare(project, 0.05);
        arrange(project);
        for (const Outline &outline : outlines(project))
            CHECK(gap(outline, outline_of({{0, 0}, {18, 0}, {18, 28}, {0, 28}})) > 0);
        slices(project);
    }
    SECTION("so does the prime tower")
    {
        REQUIRE(engine.select(SC_PRESET_FILAMENT, X1C_PLA, 1) == SC_OK);
        REQUIRE(engine.set(SC_PRESET_PROCESS, "sparse_infill_filament_id", "2") == SC_OK);
        Project project(engine, files);
        prepare(project, 0.1);
        arrange(project);
        for (const Outline &outline : outlines(project))
            CHECK(gap(outline, tower) > 0);
        CHECK(slices(project).empty());
    }
    SECTION("but not when the plate prints no tower")
    {
        REQUIRE(engine.select(SC_PRESET_FILAMENT, X1C_PLA, 1) == SC_OK);
        Project project(engine, files);
        prepare(project, 0.1);
        arrange(project);
        const std::vector<Outline> all = outlines(project);
        CHECK(std::any_of(all.begin(), all.end(), [&](const Outline &outline) { return gap(outline, tower) < 0; }));
    }
    SECTION("a low tower needs room for the toolhead")
    {
        REQUIRE(engine.select(SC_PRESET_FILAMENT, X1C_PLA, 1) == SC_OK);
        REQUIRE(engine.set(SC_PRESET_PROCESS, "sparse_infill_filament_id", "2") == SC_OK);
        REQUIRE(engine.set(SC_PRESET_PROCESS, "wipe_tower_no_sparse_layers", "1") == SC_OK);
        files.resize(6);
        Project project(engine, files);
        prepare(project, 0.5);
        CHECK(arrange(project).empty());
        slices(project);
    }
}

TEST_CASE("Printing object by object needs room for the toolhead", "[arrange][slicing]")
{
    Engine  engine;
    REQUIRE(engine.set(SC_PRESET_PROCESS, "print_sequence", "by object") == SC_OK);
    Project project(engine, copies(model("20mm_cube.obj"), 3));
    REQUIRE(project.place({{98, 128, 0}, {0, 0, 0}, {1, 1, 1}}, 0) == SC_OK);
    REQUIRE(project.place({{158, 128, 0}, {0, 0, 0}, {1, 1, 1}}, 2) == SC_OK);
    {
        Slice slice(project);
        CHECK(slice.wait() == SC_VALIDATION_ERROR); // 10 mm apart
    }
    CHECK(arrange(project).empty());
    CHECK(smallest_gap(project) > 30);
    Slice           slice(project);
    const sc_status status = slice.wait();
    INFO(engine.error.message());
    CHECK(status == SC_OK);
}
