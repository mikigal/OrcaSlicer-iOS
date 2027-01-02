// Parts of objects: shapes and files that are added, and how they are placed, changed and removed.
#include "../src/engine.hpp"
#include "extrusion.hpp"
#include "mesh.hpp"
#include "parts.hpp"

#include <libslic3r/Geometry.hpp>
#include <libslic3r/TextConfiguration.hpp>

#include <catch2/generators/catch_generators.hpp>

#include <boost/filesystem/operations.hpp>

#include <limits>
#include <set>

using Catch::Approx;
using nlohmann::json;
using Slic3r::Transform3d;
using Slic3r::Vec3d;
namespace fs = boost::filesystem;

static const std::string CUBE = model("20mm_cube.obj");

static uint64_t id_of(Project &project, size_t object = 0)
{
    return project.objects().at(object)["id"];
}

static sc_status try_shape(Project &project, sc_part_type type, sc_shape shape, const std::vector<double> &size, uint64_t &part, size_t object = 0)
{
    return sc_project_part_add_shape(project.handle, id_of(project, object), type, shape, size.empty() ? nullptr : size.data(), &part,
                                     project.engine.error.out());
}

static uint64_t add_shape(Project &project, sc_part_type type, sc_shape shape = SC_SHAPE_CUBE, const std::vector<double> &size = {}, size_t object = 0)
{
    uint64_t        part   = 0;
    const sc_status status = try_shape(project, type, shape, size, part, object);
    INFO(project.engine.error.message());
    REQUIRE(status == SC_OK);
    return part;
}

static sc_status try_file(Project &project, const std::string &path, uint64_t &part, sc_part_type type = SC_PART_MODIFIER)
{
    return sc_project_part_add_file(project.handle, id_of(project), type, path.c_str(), &part, project.engine.error.out());
}

static uint64_t add_file(Project &project, const std::string &path, sc_part_type type = SC_PART_MODIFIER)
{
    uint64_t        part   = 0;
    const sc_status status = try_file(project, path, part, type);
    INFO(project.engine.error.message());
    REQUIRE(status == SC_OK);
    return part;
}

static json part(Project &project, uint64_t id, size_t object = 0)
{
    const json parts = project.objects().at(object)["parts"];
    for (const json &item : parts)
        if (item["id"] == id)
            return item;
    FAIL("There is no part " << id);
    return {};
}

static int place_in_list(Project &project, uint64_t id, size_t object = 0)
{
    const json parts = project.objects().at(object)["parts"];
    for (size_t i = 0; i < parts.size(); ++i)
        if (parts[i]["id"] == id)
            return int(i);
    return -1;
}

static sc_placement placement(const json &item)
{
    sc_placement result;
    for (int axis = 0; axis < 3; ++axis) {
        result.position[axis] = item["position"][axis];
        result.rotation[axis] = item["rotation"][axis];
        result.scale[axis]    = item["scale"][axis];
    }
    return result;
}

static sc_status place(Project &project, uint64_t id, const sc_placement &wanted, size_t object = 0)
{
    return sc_project_part_place(project.handle, id_of(project, object), id, &wanted, project.engine.error.out());
}

static void move_to(Project &project, uint64_t id, const Vec3d &position, size_t object = 0)
{
    sc_placement wanted = placement(part(project, id, object));
    std::copy(position.data(), position.data() + 3, wanted.position);
    REQUIRE(place(project, id, wanted, object) == SC_OK);
}

static sc_status set_type(Project &project, uint64_t id, sc_part_type type)
{
    return sc_project_part_set_type(project.handle, id_of(project), id, type, project.engine.error.out());
}

static sc_status remove(Project &project, uint64_t id, size_t object = 0)
{
    return sc_project_part_remove(project.handle, id_of(project, object), id, project.engine.error.out());
}

static sc_status rename(Project &project, uint64_t id, const std::string &name)
{
    return sc_project_rename(project.handle, id_of(project), id, name.c_str(), project.engine.error.out());
}

// As it stands on the plate.
static indexed_triangle_set mesh_of_part(Project &project, uint64_t id, size_t object = 0)
{
    sc_mesh mesh = {};
    REQUIRE(sc_project_part_mesh(project.handle, id_of(project, object), id, &mesh, project.engine.error.out()) == SC_OK);
    indexed_triangle_set its;
    for (size_t i = 0; i < mesh.vertex_count; ++i)
        its.vertices.emplace_back(mesh.positions[3 * i], mesh.positions[3 * i + 1], mesh.positions[3 * i + 2]);
    for (size_t i = 0; i < mesh.index_count; i += 3)
        its.indices.emplace_back(int(mesh.indices[i]), int(mesh.indices[i + 1]), int(mesh.indices[i + 2]));
    sc_mesh_clear(&mesh);
    return its;
}

static Transform3d matrix_of(const json &item)
{
    const std::vector<double> numbers = item["matrix"];
    Transform3d               matrix;
    std::copy(numbers.begin(), numbers.end(), matrix.data());
    return matrix;
}

static void check_numbers(const json &numbers, const Vec3d &expected, double margin = 1e-6)
{
    INFO(numbers << " should be " << expected.transpose());
    for (int axis = 0; axis < 3; ++axis)
        CHECK(numbers[axis].get<double>() == Approx(expected[axis]).margin(margin));
}

// The size in the JSON is that of the mesh on the plate.
static void check_described(Project &project, uint64_t id, size_t object = 0)
{
    const json                  item = part(project, id, object);
    const Slic3r::BoundingBoxf3 box  = Slic3r::bounding_box(mesh_of_part(project, id, object));
    check_numbers(item["size"], box.size(), 1e-3);
}

// Everything about an object but its parts.
static json without_parts(json object)
{
    object.erase("parts");
    return object;
}

static void add_filaments(Engine &engine, int count)
{
    for (int slot = 1; slot < count; ++slot)
        REQUIRE(engine.select(SC_PRESET_FILAMENT, X1C_PLA, slot) == SC_OK);
}

static fs::path save(Project &project)
{
    const fs::path path = project.engine.folder.path / "project.3mf";
    REQUIRE(sc_project_export_3mf(project.handle, path.c_str(), nullptr, project.engine.error.out()) == SC_OK);
    return path;
}

static void take_over(Project &project, uint32_t what = SC_FILE_SETTINGS | SC_FILE_PAINTING | SC_FILE_PLACES)
{
    for (const json &object : project.objects())
        CHECK(project.engine.json([&](char **out, sc_error *e) { return sc_project_object_take_over(project.handle, object["id"], what, out, e); })["warnings"].empty());
}

static constexpr sc_part_type TYPES[]      = {SC_PART_PRINTED, SC_PART_NEGATIVE, SC_PART_MODIFIER, SC_PART_SUPPORT_BLOCKER, SC_PART_SUPPORT_ENFORCER};
static constexpr const char  *TYPE_NAMES[] = {"part", "negative", "modifier", "supportBlocker", "supportEnforcer"};

// --- Shapes ----------------------------------------------------------------------------------------------------------

TEST_CASE("Shapes have the size and the place of the desktop app", "[modifiers]")
{
    Engine     engine;
    Project    project(engine, {CUBE}); // from 118 to 138
    const json before = project.objects()[0];
    struct Expected
    {
        sc_shape            shape;
        const char         *name;
        std::vector<double> numbers; // of its size
        Vec3d               box;
        double              volume;
    };
    const double   side = 25.6, r = side / 2, tube = side / 8, ring = side / 2; // a tenth of the plate
    const Expected expected[] = {
        {SC_SHAPE_CUBE, "Generic-Cube", {side, side, side}, {side, side, side}, side * side * side},
        {SC_SHAPE_CYLINDER, "Generic-Cylinder", {side, side}, {side, side, side}, M_PI * r * r * side},
        {SC_SHAPE_SPHERE, "Generic-Sphere", {side}, {side, side, side}, 4. / 3. * M_PI * r * r * r},
        {SC_SHAPE_CONE, "Generic-Cone", {side, side}, {side, side, side}, M_PI * r * r * side / 3.},
        {SC_SHAPE_DISC, "Generic-Disc", {side, 0.2}, {side, side, 0.2}, M_PI * r * r * 0.2},
        {SC_SHAPE_TORUS, "Generic-Torus", {0.75 * side, 0.25 * side}, {1.25 * side, 1.25 * side, 0.25 * side}, 2 * M_PI * M_PI * ring * tube * tube},
        {SC_SHAPE_SLAB, "Generic-Slab", {}, {30, 30, 10}, 9000},
    };
    for (const Expected &item : expected) {
        INFO(item.name);
        double size[3] = {-1, -1, -1};
        REQUIRE(sc_project_shape_size(project.handle, item.shape, size, engine.error.out()) == SC_OK);
        for (size_t i = 0; i < 3; ++i)
            CHECK(size[i] == Approx(i < item.numbers.size() ? item.numbers[i] : 0.));

        const uint64_t id    = add_shape(project, SC_PART_MODIFIER, item.shape);
        const json     added = part(project, id);
        CHECK(added["name"] == item.name);
        CHECK(added["type"] == "modifier");
        CHECK(added["filament"] == nullptr);
        CHECK(added["changed"].empty());
        check_numbers(added["size"], item.box, 0.01);
        check_numbers(added["rotation"], {0, 0, 0});
        check_numbers(added["scale"], {1, 1, 1});
        if (item.shape == SC_SHAPE_SLAB)
            check_numbers(added["position"], {128, 128, 5});
        else // from the right corner of the front side
            check_numbers(added["position"], Vec3d(138, 118, 0) + item.box / 2, 0.01);
        CHECK(volume_of(mesh_of_part(project, id)) == Approx(item.volume).epsilon(0.002));

        CHECK(without_parts(project.objects()[0]) == without_parts(before));
        REQUIRE(remove(project, id) == SC_OK);
        CHECK(project.objects()[0] == before);
    }
}

TEST_CASE("Shapes of any size and type", "[modifiers]")
{
    Engine     engine;
    Project    project(engine, {CUBE});
    const json before = project.objects()[0];
    for (int i = 0; i < 5; ++i) {
        INFO(TYPE_NAMES[i]);
        const uint64_t id = add_shape(project, TYPES[i], SC_SHAPE_CUBE, {3, 4, 5});
        CHECK(part(project, id)["type"] == TYPE_NAMES[i]);
        check_numbers(part(project, id)["size"], {3, 4, 5});
        check_numbers(part(project, id)["position"], {i == 0 ? 139.5 : 142.5, 120, 2.5}); // beside the printed parts
        CHECK(id != before["id"]);
        CHECK(id != before["parts"][0]["id"]);
    }
    // Printed parts come first, then in the order of the types.
    std::vector<std::string> types;
    const json               parts = project.objects()[0]["parts"];
    for (const json &item : parts)
        types.push_back(item["type"]);
    CHECK(types == std::vector<std::string>{"part", "part", "negative", "modifier", "supportBlocker", "supportEnforcer"});
    // The object is now as large as its printed parts.
    check_numbers(project.objects()[0]["size"], {23, 20, 20});
    CHECK(project.objects()[0]["triangles"] == 24);
    CHECK(project.objects()[0]["matrix"] == before["matrix"]);

    const auto box = [&](sc_shape shape, const std::vector<double> &size) { return part(project, add_shape(project, SC_PART_MODIFIER, shape, size))["size"]; };
    check_numbers(box(SC_SHAPE_CYLINDER, {6, 9}), {6, 6, 9}, 0.005);
    check_numbers(box(SC_SHAPE_SPHERE, {7}), {7, 7, 7}, 0.01);
    check_numbers(box(SC_SHAPE_CONE, {6, 9}), {6, 6, 9}, 0.005);
    check_numbers(box(SC_SHAPE_DISC, {6, 1}), {6, 6, 1}, 0.005);
    check_numbers(box(SC_SHAPE_TORUS, {10, 3}), {16, 16, 3}, 0.005);
}

TEST_CASE("Shapes stand upright beside an object that is turned, scaled and sunk", "[modifiers]")
{
    Engine  engine;
    Project project(engine, {CUBE});
    REQUIRE(project.place({{100, 90, -3}, {20, 35, 50}, {1, 1.3, 0.8}}) == SC_OK);
    const json     before = project.objects()[0];
    const Box      box    = project.box();
    const uint64_t cube = add_shape(project, SC_PART_MODIFIER, SC_SHAPE_CUBE, {4, 6, 8}), slab = add_shape(project, SC_PART_MODIFIER, SC_SHAPE_SLAB);
    CHECK(without_parts(project.objects()[0]) == without_parts(before));
    const json added = part(project, cube), layer = part(project, slab);
    check_numbers(added["size"], {4, 6, 8}, 1e-4);
    check_numbers(added["position"], {box.max[0] + 2, box.min[1] + 3, box.min[2] + 4}, 1e-4);
    check_numbers(added["rotation"], {0, 0, 0});
    check_numbers(added["scale"], {1, 1, 1});
    const double height = box.max[2] - box.min[2];
    check_numbers(layer["size"], {1.5 * (box.max[0] - box.min[0]), 1.5 * (box.max[1] - box.min[1]), height / 2}, 1e-4);
    CHECK(layer["position"][2].get<double>() == Approx(box.min[2] + height / 4));
    for (const uint64_t id : {cube, slab})
        check_described(project, id);
}

TEST_CASE("Shapes that cannot be added", "[modifiers][errors]")
{
    Engine     engine;
    Project    project(engine, {CUBE});
    const json before = project.objects();
    uint64_t   part   = 77;
    const double inf = std::numeric_limits<double>::infinity();
    for (const double bad : {0., -5., double(NAN), inf, 10001., 0.0009}) {
        INFO(bad);
        CHECK(try_shape(project, SC_PART_MODIFIER, SC_SHAPE_CUBE, {5, bad, 5}, part) == SC_INVALID_ARGUMENT);
        CHECK(try_shape(project, SC_PART_MODIFIER, SC_SHAPE_TORUS, {5, bad}, part) == SC_INVALID_ARGUMENT);
    }
    CHECK(try_shape(project, sc_part_type(5), SC_SHAPE_CUBE, {}, part) == SC_INVALID_ARGUMENT);
    CHECK(try_shape(project, SC_PART_MODIFIER, sc_shape(7), {}, part) == SC_INVALID_ARGUMENT);
    sc_error *error = engine.error.out();
    CHECK(sc_project_part_add_shape(project.handle, 999999, SC_PART_MODIFIER, SC_SHAPE_CUBE, nullptr, &part, error) == SC_INVALID_ARGUMENT);
    CHECK(sc_project_part_add_shape(nullptr, id_of(project), SC_PART_MODIFIER, SC_SHAPE_CUBE, nullptr, &part, nullptr) == SC_INVALID_ARGUMENT);
    CHECK(sc_project_part_add_shape(project.handle, id_of(project), SC_PART_MODIFIER, SC_SHAPE_CUBE, nullptr, nullptr, nullptr) == SC_INVALID_ARGUMENT);
    double size[3] = {1, 2, 3};
    CHECK(sc_project_shape_size(project.handle, sc_shape(-1), size, nullptr) == SC_INVALID_ARGUMENT);
    CHECK(sc_project_shape_size(project.handle, SC_SHAPE_CUBE, nullptr, nullptr) == SC_INVALID_ARGUMENT);
    CHECK(size[0] == 1);
    CHECK(part == 77);
    CHECK(project.objects() == before);

    // The largest and the smallest.
    check_numbers(::part(project, add_shape(project, SC_PART_MODIFIER, SC_SHAPE_CYLINDER, {10000, 0.001}))["size"], {10000, 10000, 0.001}, 0.5);
    check_numbers(::part(project, add_shape(project, SC_PART_MODIFIER, SC_SHAPE_CUBE, {0.001, 0.001, 0.001}))["size"], {0.001, 0.001, 0.001}, 1e-5);
}

// --- Files -----------------------------------------------------------------------------------------------------------

TEST_CASE("A part from a file stands to the object as the files were drawn", "[modifiers]")
{
    Engine  engine;
    Project project(engine, {write_obj(engine.folder, "body.obj", box(100, 50, 5, 20, 20, 20))});
    const std::string path = write_obj(engine.folder, "insert.obj", box(105, 55, 20, 4, 4, 8)); // at 5, 5, 15 of the body
    SECTION("upright")
    {
        const json     before = project.objects()[0];
        const uint64_t id     = add_file(project, path);
        CHECK(part(project, id)["name"] == "insert.obj");
        CHECK(part(project, id)["type"] == "modifier");
        CHECK(part(project, id)["filament"] == nullptr);
        check_numbers(part(project, id)["position"], {125, 125, 19}, 1e-5);
        check_numbers(part(project, id)["size"], {4, 4, 8}, 1e-5);
        CHECK(without_parts(project.objects()[0]) == without_parts(before));
    }
    SECTION("turned and scaled")
    {
        REQUIRE(project.place({{70, 80, 0}, {0, 0, 90}, {2, 2, 2}}) == SC_OK);
        const uint64_t id = add_file(project, path);
        // From the middle of the body it was -3, -3, 9.
        check_numbers(part(project, id)["position"], {70 + 6, 80 - 6, 20 + 18}, 1e-5);
        check_numbers(part(project, id)["rotation"], {0, 0, 90}, 1e-5);
        check_numbers(part(project, id)["scale"], {2, 2, 2});
    }
    SECTION("also when the first part has moved in the object")
    {
        const uint64_t cube = add_shape(project, SC_PART_PRINTED, SC_SHAPE_CUBE, {5, 5, 5});
        move_to(project, cube, {150, 128, 2.5});
        move_to(project, project.objects()[0]["parts"][0]["id"], {128, 138, 10});
        check_numbers(part(project, add_file(project, path))["position"], {125, 135, 19}, 1e-5);
    }
    SECTION("beside an object that does not know its file")
    {
        Project pieces(engine, {write_obj(engine.folder, "two.obj", merged({box(0, 0, 0, 20, 20, 20), box(50, 0, 0, 10, 10, 10)}))});
        engine.json([&](char **out, sc_error *e) { return sc_project_split_to_objects(pieces.handle, id_of(pieces), out, e); });
        const Box box = pieces.box();
        check_numbers(part(pieces, add_file(pieces, path))["position"], {box.max[0] + 2, box.min[1] + 2, 4}, 1e-5);
    }
}

TEST_CASE("Every type of file can be a part", "[modifiers]")
{
    Engine engine;
    for (const char *file : {"test_stl/ASCII/20mmbox-LF.stl", "test_3mf/shared_mesh_components.3mf", "utf8_part_names.step", "A.obj"}) {
        INFO(file);
        Project alone(engine, {model(file)}), project(engine, {CUBE});
        size_t  triangles = 0;
        double  volume    = 0;
        for (const json &object : alone.objects()) {
            triangles += object["triangles"].get<size_t>();
            volume += volume_of(mesh_of(alone, object["id"]));
        }
        const uint64_t id = add_file(project, model(file), SC_PART_NEGATIVE); // all objects are one part
        CHECK(part(project, id)["triangles"] == triangles);
        CHECK(part(project, id)["type"] == "negative");
        CHECK(volume_of(mesh_of_part(project, id)) == Approx(volume));
        check_described(project, id);
    }
}

TEST_CASE("A part from a project", "[modifiers]")
{
    Engine engine;
    Project project(engine, {CUBE});
    SECTION("with one part keeps the coordinates of its first file")
    {
        fs::path path;
        {
            Project saved(engine, {write_obj(engine.folder, "insert.obj", box(5, 5, 15, 4, 4, 8))});
            REQUIRE(saved.place({{30, 40, 0}, {0, 0, 0}, {1, 1, 1}}) == SC_OK);
            path = save(saved);
        }
        Project body(engine, {write_obj(engine.folder, "body.obj", box(0, 0, 0, 20, 20, 20))});
        check_numbers(part(body, add_file(body, path.string()))["position"], {125, 125, 19}, 1e-4);
    }
    SECTION("with several stands beside the object")
    {
        fs::path path;
        {
            Project saved(engine, {CUBE, model("A.obj")});
            add_shape(saved, SC_PART_MODIFIER);
            REQUIRE(Settings(saved).set("wall_loops", "7") == SC_OK);
            path = save(saved);
        }
        const json added = part(project, add_file(project, path.string(), SC_PART_PRINTED));
        CHECK(added["triangles"] == 12 + Project(engine, {model("A.obj")}).objects()[0]["triangles"].get<size_t>());
        CHECK(added["changed"].empty());
        check_numbers(added["position"], Vec3d(138, 118, 0) + Vec3d(added["size"][0], added["size"][1], added["size"][2]) / 2, 1e-4);
    }
}

TEST_CASE("Files that cannot be a part", "[modifiers][errors]")
{
    Engine     engine;
    Project    project(engine, {CUBE});
    const json before = project.objects();
    uint64_t   part   = 77;
    CHECK(try_file(project, model("no-such-file.stl"), part) == SC_FILE_ERROR);
    CHECK(try_file(project, model("wipe_tower_temperature_trace_main.txt"), part) == SC_UNSUPPORTED);
    CHECK(try_file(project, std::string(FIXTURES_DIR) + "/Models/damaged.stl", part) == SC_FILE_ERROR);
    const std::string far = write_obj(engine.folder, "far.obj", box(2e7f, 0, 0, 20, 20, 20));
    CHECK(try_file(project, far, part) == SC_FILE_ERROR);
    CHECK(try_file(project, CUBE, part, sc_part_type(-1)) == SC_INVALID_ARGUMENT);
    CHECK(sc_project_part_add_file(project.handle, 999999, SC_PART_MODIFIER, CUBE.c_str(), &part, engine.error.out()) == SC_INVALID_ARGUMENT);
    CHECK(sc_project_part_add_file(project.handle, id_of(project), SC_PART_MODIFIER, nullptr, &part, engine.error.out()) == SC_INVALID_ARGUMENT);
    CHECK(part == 77);
    CHECK(project.objects() == before);
}

// --- Placing ---------------------------------------------------------------------------------------------------------

TEST_CASE("A part is placed on the plate", "[modifiers]")
{
    Engine  engine;
    Project project(engine, {CUBE});
    const bool tilted = GENERATE(false, true);
    if (tilted)
        REQUIRE(project.place({{100, 90, -3}, {20, 35, 50}, {1.5, 1.5, 1.5}}) == SC_OK);
    const json     before = project.objects()[0];
    const uint64_t id     = add_shape(project, SC_PART_MODIFIER, SC_SHAPE_CUBE, {4, 6, 8});
    const json     start  = part(project, id);

    const sc_placement wanted = {{90, 100, 12}, {10, -20, 30}, {1, 2, 0.5}};
    const auto         mesh   = mesh_of_part(project, id);
    REQUIRE(place(project, id, wanted) == SC_OK);
    const json placed = part(project, id);
    check_numbers(placed["position"], {90, 100, 12});
    check_numbers(placed["rotation"], {10, -20, 30});
    check_numbers(placed["scale"], {1, 2, 0.5});
    check_described(project, id);
    CHECK(without_parts(project.objects()[0]) == without_parts(before)); // the object does not move

    // A mesh that was read before is drawn with the matrices.
    indexed_triangle_set drawn = mesh;
    its_transform(drawn, matrix_of(placed) * matrix_of(start).inverse());
    CHECK(difference(drawn, mesh_of_part(project, id)) < 0.002);

    // The same as if the shape was turned around its own middle and then moved.
    indexed_triangle_set expected = Slic3r::its_make_cube(4, 6, 8);
    Transform3d          matrix   = Slic3r::Geometry::translation_transform({90, 100, 12}) *
                         Slic3r::Geometry::rotation_transform(Vec3d(10, -20, 30) * M_PI / 180.) * Slic3r::Geometry::scale_transform(Vec3d(1, 2, 0.5)) *
                         Slic3r::Geometry::translation_transform({-2, -3, -4});
    its_transform(expected, matrix);
    CHECK(difference(expected, mesh_of_part(project, id)) < 0.002);

    // Reading and writing changes nothing, and moving leaves the shape alone.
    const json before_same = project.objects();
    REQUIRE(place(project, id, placement(placed)) == SC_OK);
    CHECK(project.objects() == before_same);
    const Slic3r::Matrix3d shape = model_of(project).volumes.back()->get_matrix().linear();
    move_to(project, id, {10, 20, -30});
    CHECK(model_of(project).volumes.back()->get_matrix().linear() == shape);
    check_numbers(part(project, id)["position"], {10, 20, -30});

    // It goes along with the object.
    sc_placement shifted = project.placement();
    shifted.position[0] += 15;
    REQUIRE(project.place(shifted) == SC_OK);
    check_numbers(part(project, id)["position"], {25, 20, -30});
}

TEST_CASE("Placing parts checks what it gets", "[modifiers][errors]")
{
    Engine         engine;
    Project        project(engine, {CUBE});
    const uint64_t id     = add_shape(project, SC_PART_MODIFIER);
    const json     before = project.objects();
    const auto     refused = [&](const std::function<void(sc_placement &)> &change) {
        sc_placement wanted = placement(part(project, id));
        change(wanted);
        return place(project, id, wanted) == SC_INVALID_ARGUMENT;
    };
    CHECK(refused([](sc_placement &p) { p.position[2] = NAN; }));
    CHECK(refused([](sc_placement &p) { p.rotation[1] = INFINITY; }));
    CHECK(refused([](sc_placement &p) { p.scale[0] = 0; }));
    CHECK(refused([](sc_placement &p) { p.scale[0] = -1; }));
    CHECK(refused([](sc_placement &p) { p.position[0] = 2e7; }));
    CHECK(refused([](sc_placement &p) { p.scale[2] = 1e9; }));
    const sc_placement fine = placement(part(project, id));
    CHECK(place(project, 999999, fine) == SC_INVALID_ARGUMENT);
    CHECK(sc_project_part_place(project.handle, 999999, id, &fine, engine.error.out()) == SC_INVALID_ARGUMENT);
    CHECK(sc_project_part_place(project.handle, id_of(project), id, nullptr, engine.error.out()) == SC_INVALID_ARGUMENT);
    CHECK(project.objects() == before);
}

TEST_CASE("An object does not float when its printed parts change", "[modifiers]")
{
    Engine         engine;
    Project        project(engine, {CUBE});
    const uint64_t cube = project.objects()[0]["parts"][0]["id"], tower = add_shape(project, SC_PART_PRINTED, SC_SHAPE_CUBE, {5, 5, 50});
    const uint64_t modifier = add_shape(project, SC_PART_MODIFIER, SC_SHAPE_CUBE, {5, 5, 5});
    ModelObject   &object   = model_of(project);
    object.add_instance(*object.instances.front())->set_offset(object.instances.front()->get_offset() + Vec3d(50, 0, 0));
    move_to(project, modifier, {128, 128, 100}); // helpers can be anywhere
    CHECK(project.placement().position[2] == 0);

    SECTION("by moving the lowest part up")
    {
        move_to(project, tower, {200, 128, 35}); // the cube is still on the plate
        check_numbers(part(project, tower)["position"], {200, 128, 35});
        move_to(project, cube, {128, 128, 25}); // now everything is at least 10 above it
        CHECK(project.placement().position[2] == 0);
        check_numbers(part(project, tower)["position"], {200, 128, 25});
        check_numbers(part(project, cube)["position"], {128, 128, 15});
        check_numbers(part(project, modifier)["position"], {128, 128, 90});
        check_numbers(project.objects()[0]["size"], {84.5, 20, 50}, 1e-4);
        for (size_t i = 0; i < 2; ++i) // also the copies
            CHECK(model_of(project).get_instance_min_z(i) == Approx(0).margin(1e-5));
    }
    SECTION("by removing it, or making it something else")
    {
        move_to(project, cube, {128, 128, 40});
        CHECK(project.placement().position[2] == 0);
        if (GENERATE(true, false))
            REQUIRE(remove(project, tower) == SC_OK);
        else
            REQUIRE(set_type(project, tower, SC_PART_MODIFIER) == SC_OK);
        CHECK(project.placement().position[2] == 0);
        check_numbers(part(project, cube)["position"], {128, 128, 10});
        check_numbers(part(project, modifier)["position"], {128, 128, 70});
    }
    SECTION("but it can be sunk")
    {
        move_to(project, tower, {200, 128, 15});
        check_numbers(project.objects()[0]["position"], {(118 + 202.5) / 2, 128, -10}, 1e-4); // the middle of both, where they are now
        check_numbers(part(project, cube)["position"], {128, 128, 10}); // the rest stays
        // As the header says, this lifts it.
        sc_placement up = project.placement();
        up.position[2]  = 0;
        REQUIRE(project.place(up) == SC_OK);
        check_numbers(part(project, cube)["position"], {128, 128, 20});
        check_numbers(part(project, modifier)["position"], {128, 128, 110});
    }
    SECTION("unless the desktop app allowed it")
    {
        model_of(project).auto_drop = false;
        move_to(project, tower, {200, 128, 35});
        move_to(project, cube, {128, 128, 25});
        check_numbers(project.objects()[0]["position"], {(118 + 202.5) / 2, 128, 10}, 1e-4);
    }
}

// --- Changing --------------------------------------------------------------------------------------------------------

TEST_CASE("The type of a part changes", "[modifiers]")
{
    Engine engine;
    add_filaments(engine, 2);
    Project        project(engine, {CUBE});
    const uint64_t cube = project.objects()[0]["parts"][0]["id"], id = add_shape(project, SC_PART_MODIFIER, SC_SHAPE_CUBE, {5, 5, 5});
    const json     start = part(project, id);
    Settings       own(project, 0, place_in_list(project, id));
    REQUIRE(own.set("wall_loops", "5") == SC_OK);
    REQUIRE(own.filament(1) == SC_OK);
    for (int i = 0; i < 5; ++i) {
        INFO(TYPE_NAMES[i]);
        REQUIRE(set_type(project, id, TYPES[i]) == SC_OK);
        const json now = part(project, id);
        CHECK(now["type"] == TYPE_NAMES[i]);
        CHECK(now["position"] == start["position"]);
        const bool has_settings = TYPES[i] == SC_PART_PRINTED || TYPES[i] == SC_PART_MODIFIER; // they come back
        CHECK(now["changed"] == (has_settings ? json({"wall_loops"}) : json::array()));
        CHECK(now["filament"] == (has_settings ? json(1) : json()));
        check_numbers(project.objects()[0]["size"], {TYPES[i] == SC_PART_PRINTED ? 25. : 20., 20, 20}, 1e-4);
        CHECK(project.objects()[0]["parts"][0]["type"] == "part");
    }

    CHECK(set_type(project, cube, SC_PART_MODIFIER) == SC_INVALID_ARGUMENT);
    CHECK(engine.error.message().find("last printed part") != std::string::npos);
    REQUIRE(set_type(project, cube, SC_PART_PRINTED) == SC_OK); // it is one
    CHECK(set_type(project, id, sc_part_type(9)) == SC_INVALID_ARGUMENT);
    CHECK(set_type(project, 999999, SC_PART_MODIFIER) == SC_INVALID_ARGUMENT);
    CHECK(part(project, cube)["type"] == "part");

    // Another part can take over, and is the first one then.
    REQUIRE(set_type(project, id, SC_PART_PRINTED) == SC_OK);
    REQUIRE(set_type(project, cube, SC_PART_NEGATIVE) == SC_OK);
    CHECK(project.objects()[0]["parts"][0]["id"] == id);
    check_numbers(project.objects()[0]["size"], {5, 5, 5}, 1e-4);
}

TEST_CASE("A text does not place supports", "[modifiers][errors]")
{
    Engine         engine;
    Project        project(engine, {CUBE});
    const uint64_t id                                = add_shape(project, SC_PART_MODIFIER);
    model_of(project).volumes.back()->text_configuration = Slic3r::TextConfiguration{};
    CHECK(set_type(project, id, SC_PART_SUPPORT_BLOCKER) == SC_UNSUPPORTED);
    CHECK(set_type(project, id, SC_PART_SUPPORT_ENFORCER) == SC_UNSUPPORTED);
    CHECK(part(project, id)["type"] == "modifier");
    CHECK(set_type(project, id, SC_PART_NEGATIVE) == SC_OK);
}

TEST_CASE("Parts are removed", "[modifiers]")
{
    Engine engine;
    add_filaments(engine, 3);
    Project project(engine, {CUBE});
    REQUIRE(project.place({{100, 90, -3}, {20, 35, 50}, {1, 1.3, 0.8}}) == SC_OK);
    REQUIRE(Settings(project).set("wall_loops", "3") == SC_OK);
    REQUIRE(Settings(project).set("sparse_infill_density", "30%") == SC_OK);
    const json     before = project.objects()[0];
    const uint64_t cube   = before["parts"][0]["id"];
    CHECK(remove(project, cube) == SC_INVALID_ARGUMENT);
    CHECK(engine.error.message().find("last printed part") != std::string::npos);
    CHECK(remove(project, 999999) == SC_INVALID_ARGUMENT);
    CHECK(project.objects()[0] == before);

    SECTION("the object is as before")
    {
        const uint64_t id = add_shape(project, GENERATE(SC_PART_PRINTED, SC_PART_MODIFIER));
        CHECK(remove(project, id) == SC_OK);
        CHECK(project.objects()[0] == before); // also the ID of its part
    }
    SECTION("the settings of the last one go to the object")
    {
        const uint64_t id = add_shape(project, SC_PART_PRINTED);
        Settings       own(project, 0, place_in_list(project, cube)), other(project, 0, place_in_list(project, id));
        REQUIRE(own.set("wall_loops", "5") == SC_OK);
        REQUIRE(own.filament(2) == SC_OK);
        REQUIRE(other.set("wall_loops", "8") == SC_OK);
        REQUIRE(other.filament(1) == SC_OK);
        REQUIRE(remove(project, id) == SC_OK);
        const json after = project.objects()[0];
        CHECK(after["filament"] == 2);
        CHECK(after["parts"][0]["filament"] == nullptr);
        CHECK(after["parts"][0]["changed"].empty());
        CHECK(after["matrix"] == before["matrix"]);
        CHECK(Settings(project).value("wall_loops") == "5");
        CHECK(Settings(project).value("sparse_infill_density") == "30%");
    }
    SECTION("a part without settings changes none of the object")
    {
        REQUIRE(Settings(project).filament(1) == SC_OK);
        const uint64_t id = add_shape(project, SC_PART_MODIFIER);
        model_of(project).volumes.front()->config.set("extruder", 0); // the engine's other way to follow the object
        REQUIRE(remove(project, id) == SC_OK);
        CHECK(project.objects()[0]["filament"] == 1);
        CHECK(Settings(project).value("wall_loops") == "3");
    }
    SECTION("others stay")
    {
        const uint64_t first = add_shape(project, SC_PART_MODIFIER), second = add_shape(project, SC_PART_MODIFIER, SC_SHAPE_SPHERE);
        REQUIRE(Settings(project, 0, place_in_list(project, second)).set("wall_loops", "6") == SC_OK);
        REQUIRE(Settings(project, 0, place_in_list(project, cube)).set("wall_loops", "4") == SC_OK);
        const json kept = part(project, second);
        REQUIRE(remove(project, first) == SC_OK);
        CHECK(part(project, second) == kept);
        CHECK(part(project, cube)["changed"] == json({"wall_loops"})); // of the part, as long as there are two
        CHECK(remove(project, first) == SC_INVALID_ARGUMENT);
    }
}

TEST_CASE("Objects and parts are renamed", "[modifiers]")
{
    Engine         engine;
    Project        project(engine, {CUBE});
    const uint64_t cube = project.objects()[0]["parts"][0]["id"];
    REQUIRE(rename(project, 0, "  Żółty klocek 1  ") == SC_OK);
    CHECK(project.objects()[0]["name"] == "Żółty klocek 1");
    CHECK(part(project, cube)["name"] == "Żółty klocek 1");
    REQUIRE(rename(project, cube, "Block") == SC_OK);
    CHECK(project.objects()[0]["name"] == "Block");

    const uint64_t id = add_shape(project, SC_PART_MODIFIER);
    REQUIRE(rename(project, id, "Strong") == SC_OK);
    REQUIRE(rename(project, cube, "Body") == SC_OK);
    REQUIRE(rename(project, 0, "All") == SC_OK);
    CHECK(project.objects()[0]["name"] == "All");
    CHECK(part(project, cube)["name"] == "Body");
    CHECK(part(project, id)["name"] == "Strong");

    for (const char *bad : {"", "   ", "a/b", "a\\b", "a<b", "a>b", "a:b", "a|b", "a?b", "a*b", "a\"b", "a\nM104 S300", "a\x7f"}) {
        INFO(bad);
        CHECK(rename(project, id, bad) == SC_VALIDATION_ERROR);
        CHECK(rename(project, 0, bad) == SC_VALIDATION_ERROR);
    }
    CHECK(rename(project, 999999, "Name") == SC_INVALID_ARGUMENT);
    CHECK(sc_project_rename(project.handle, 999999, 0, "Name", engine.error.out()) == SC_INVALID_ARGUMENT);
    CHECK(sc_project_rename(project.handle, id_of(project), 0, nullptr, engine.error.out()) == SC_INVALID_ARGUMENT);
    CHECK(project.objects()[0]["name"] == "All");
    CHECK(part(project, id)["name"] == "Strong");
}

// --- Slicing ---------------------------------------------------------------------------------------------------------

// The cube stands from 118 to 138. This is its right half, without the walls in the middle.
static const Box RIGHT = {{130, 117, -1}, {139, 139, 21}}, LEFT = {{117, 117, -1}, {126, 139, 21}};

TEST_CASE("A modifier changes what it overlaps", "[modifiers][slicing]")
{
    Engine engine;
    add_filaments(engine, 2);
    Project        project(engine, {CUBE});
    const Printed  before = print(project);
    const uint64_t id     = add_shape(project, SC_PART_MODIFIER, SC_SHAPE_CUBE, {20, 40, 40});
    move_to(project, id, {138, 128, 10}); // from 128 on
    CHECK(print(project).volume(OBJECT) == Approx(before.volume(OBJECT)).epsilon(0.03)); // nothing of its own yet
    Settings own(project, 0, place_in_list(project, id));

    SECTION("infill and walls")
    {
        REQUIRE(own.set("sparse_infill_density", "80%") == SC_OK);
        REQUIRE(own.set("wall_loops", "4") == SC_OK);
        const Printed after = print(project);
        CHECK(after.volume(INFILL, RIGHT) > 2 * before.volume(INFILL, RIGHT));
        CHECK(after.volume(INFILL, LEFT) == Approx(before.volume(INFILL, LEFT)).epsilon(0.1));
        CHECK(after.volume(WALLS, RIGHT) > 1.5 * before.volume(WALLS, RIGHT));
        CHECK(after.volume(WALLS, LEFT) == Approx(before.volume(WALLS, LEFT)).epsilon(0.1));
    }
    SECTION("the filament")
    {
        REQUIRE(own.filament(1) == SC_OK);
        const Printed after = print(project);
        CHECK(after.volume(OBJECT, RIGHT, 1) > 0.95 * before.volume(OBJECT, RIGHT));
        CHECK(after.volume(OBJECT, RIGHT, 0) == 0);
        CHECK(after.volume(OBJECT, LEFT, 1) == 0);
        CHECK(after.volume(OBJECT, LEFT, 0) > 0.95 * before.volume(OBJECT, LEFT));
    }
}

TEST_CASE("A negative part is cut out, and a printed one is added", "[modifiers][slicing]")
{
    Engine         engine;
    Project        project(engine, {CUBE});
    const Printed  before = print(project);
    const uint64_t id     = add_shape(project, SC_PART_NEGATIVE, SC_SHAPE_CYLINDER, {10, 40});
    move_to(project, id, {128, 128, 10});
    const Box     hole  = {{125, 125, -1}, {131, 131, 21}};
    const Printed after = print(project);
    CHECK(before.volume(OBJECT, hole) > 50);
    CHECK(after.volume(OBJECT, hole) == 0);
    CHECK(after.volume(OBJECT, LEFT) > 0);

    REQUIRE(set_type(project, id, SC_PART_PRINTED) == SC_OK);
    move_to(project, id, {128, 128, 20}); // now it is a tower in the cube
    const Box     above = {{100, 100, 21}, {150, 150, 50}};
    const Printed tower = print(project);
    CHECK(before.volume(OBJECT, above) == 0);
    CHECK(tower.volume(OBJECT, above) > 200);
    CHECK(tower.layers.back() == Approx(40).margin(0.11));
}

TEST_CASE("Parts block and enforce supports", "[modifiers][slicing]")
{
    Engine engine;
    REQUIRE(engine.set(SC_PRESET_PROCESS, "enable_support", "1") == SC_OK);
    Project project(engine, {model("bridge.obj")});
    const Box box = project.box();
    SECTION("blocker")
    {
        REQUIRE(engine.set(SC_PRESET_PROCESS, "support_type", "normal(auto)") == SC_OK);
        CHECK(print(project).volume(SUPPORT) > 10);
        const uint64_t id = add_shape(project, SC_PART_SUPPORT_BLOCKER, SC_SHAPE_CUBE, {200, 200, 200});
        move_to(project, id, {128, 128, 50});
        CHECK(print(project).volume(SUPPORT) == 0);
    }
    SECTION("enforcer")
    {
        REQUIRE(engine.set(SC_PRESET_PROCESS, "support_type", "normal(manual)") == SC_OK);
        CHECK(print(project).volume(SUPPORT) == 0);
        const uint64_t id = add_shape(project, SC_PART_SUPPORT_ENFORCER, SC_SHAPE_CUBE, {200, 200, 200});
        move_to(project, id, {128, 128, 50});
        const double everywhere = print(project).volume(SUPPORT);
        CHECK(everywhere > 10);
        // Only on one side.
        const bool along_x = box.max[0] - box.min[0] > box.max[1] - box.min[1];
        move_to(project, id, along_x ? Vec3d(228, 128, 50) : Vec3d(128, 228, 50));
        const double half = print(project).volume(SUPPORT);
        CHECK(half > 0.2 * everywhere);
        CHECK(half < 0.8 * everywhere);

        REQUIRE(engine.set(SC_PRESET_PROCESS, "enable_support", "0") == SC_OK);
        CHECK(print(project).volume(SUPPORT) == 0);
    }
}

// --- Together with everything else -----------------------------------------------------------------------------------

TEST_CASE("Painting survives changes of other parts", "[modifiers][painting]")
{
    Engine         engine;
    Project        project(engine, {CUBE});
    const uint64_t cube = project.objects()[0]["parts"][0]["id"];
    paint(*model_of(project).volumes.front(), &ModelVolume::supported_facets, {1});
    sc_painting *painting = nullptr;
    REQUIRE(sc_painting_open(project.handle, id_of(project), SC_PAINT_SUPPORTS, &painting, engine.error.out()) == SC_OK);
    const auto area = [&] {
        sc_mesh mesh = {};
        REQUIRE(sc_painting_mesh(painting, 1, &mesh, engine.error.out()) == SC_OK);
        const size_t triangles = mesh.index_count / 3;
        sc_mesh_clear(&mesh);
        return triangles;
    };
    CHECK(area() == 6);
    const uint64_t id = add_shape(project, SC_PART_MODIFIER);
    CHECK(project.objects()[0]["painted"] == json({"supports"}));
    CHECK(area() == 6); // an open one goes on
    REQUIRE(set_type(project, id, SC_PART_SUPPORT_BLOCKER) == SC_OK);
    move_to(project, id, {100, 100, 100});
    CHECK(area() == 6);
    REQUIRE(remove(project, id) == SC_OK);
    CHECK(area() == 6);
    CHECK(sc_painting_apply(painting, nullptr, engine.error.out()) == SC_OK);
    CHECK(project.objects()[0]["painted"] == json({"supports"}));

    // Another printed part is another surface.
    const uint64_t printed = add_shape(project, SC_PART_PRINTED);
    CHECK(sc_painting_apply(painting, nullptr, engine.error.out()) == SC_INVALID_ARGUMENT);
    sc_painting_destroy(painting);
    CHECK(project.objects()[0]["painted"] == json({"supports"}));
    REQUIRE(set_type(project, cube, SC_PART_MODIFIER) == SC_OK);
    CHECK(project.objects()[0]["painted"].empty());
    REQUIRE(set_type(project, cube, SC_PART_PRINTED) == SC_OK); // the paint is still there
    REQUIRE(remove(project, printed) == SC_OK);
    CHECK(project.objects()[0]["painted"] == json({"supports"}));
}

TEST_CASE("Paint on a part that is not printed does nothing", "[modifiers][painting][slicing]")
{
    Engine engine;
    add_filaments(engine, 2);
    Project        project(engine, {CUBE});
    const uint64_t cube = project.objects()[0]["parts"][0]["id"];
    add_shape(project, SC_PART_PRINTED);
    paint(*model_of(project).volumes.front(), &ModelVolume::mmu_segmentation_facets, {2});
    paint(*model_of(project).volumes.front(), &ModelVolume::supported_facets, {1});
    CHECK(used_slots(slice_summary(project)) == std::vector<int>{0, 1});
    REQUIRE(set_type(project, cube, SC_PART_NEGATIVE) == SC_OK);
    CHECK(used_slots(slice_summary(project)) == std::vector<int>{0});
    REQUIRE(set_type(project, cube, SC_PART_MODIFIER) == SC_OK);
    CHECK(used_slots(slice_summary(project)) == std::vector<int>{0});
}

TEST_CASE("Every change of the parts can be undone", "[modifiers][snapshot]")
{
    Engine         engine;
    Project        project(engine, {CUBE});
    const uint64_t cube = project.objects()[0]["parts"][0]["id"], id = add_shape(project, SC_PART_PRINTED, SC_SHAPE_CUBE, {5, 5, 50});
    move_to(project, cube, {128, 128, 15});
    const json before = project.objects();
    Snapshot   first(project);
    for (int step = 0; step < 6; ++step) {
        CAPTURE(step);
        switch (step) {
        case 0: add_shape(project, SC_PART_MODIFIER); break;
        case 1: add_file(project, CUBE); break;
        case 2: move_to(project, id, {100, 100, 90}); break; // the object goes down
        case 3: REQUIRE(set_type(project, id, SC_PART_MODIFIER) == SC_OK); break;
        case 4: REQUIRE(remove(project, id) == SC_OK); break;
        case 5: REQUIRE(rename(project, 0, "Other") == SC_OK); break;
        }
        const json changed = project.objects();
        CHECK(changed != before);
        Snapshot later(project);
        first.restore();
        CHECK(project.objects() == before);
        later.restore();
        CHECK(project.objects() == changed);
        first.restore();
    }
}

TEST_CASE("Parts come back from a file", "[modifiers][3mf]")
{
    Engine engine;
    add_filaments(engine, 3);
    Project project(engine, {CUBE, model("pyramid.obj")});
    REQUIRE(project.place({{70, 150, -2}, {20, 35, 50}, {1, 1.3, 0.8}}) == SC_OK);
    REQUIRE(project.place({{170, 60, 0}, {0, 0, 0}, {1, 1, 1}}, 1) == SC_OK);
    for (const sc_part_type type : TYPES) {
        const uint64_t id = add_shape(project, type, SC_SHAPE_CYLINDER, {6, 8});
        move_to(project, id, {70 + double(type), 150, 9});
        REQUIRE(place(project, id, {{70 + double(type), 150, 9}, {10, 20, 30}, {1, 1, 2}}) == SC_OK);
    }
    const uint64_t printed = project.objects()[0]["parts"][1]["id"], modifier = project.objects()[0]["parts"][3]["id"];
    REQUIRE(Settings(project, 0, 3).set("wall_loops", "5") == SC_OK);
    REQUIRE(Settings(project, 0, 3).filament(2) == SC_OK);
    REQUIRE(Settings(project, 0, 1).filament(1) == SC_OK);
    REQUIRE(rename(project, modifier, "Strong & more") == SC_OK);
    add_file(project, model("A.obj"), SC_PART_NEGATIVE);
    const Printed before = print(project);

    Project opened(engine, {save(project).string()});
    take_over(opened);
    const json written = project.objects(), read = opened.objects();
    REQUIRE(read.size() == 2);
    REQUIRE(read[0]["parts"].size() == written[0]["parts"].size());
    for (size_t i = 0; i < written[0]["parts"].size(); ++i) {
        const json &a = written[0]["parts"][i], &b = read[0]["parts"][i];
        INFO(a);
        for (const char *key : {"name", "type", "triangles", "filament", "changed"})
            CHECK(a[key] == b[key]);
        for (const char *key : {"size", "position", "rotation", "scale"})
            check_numbers(b[key], Vec3d(a[key][0], a[key][1], a[key][2]), 2e-3);
    }
    CHECK(part(opened, read[0]["parts"][1]["id"])["filament"] == part(project, printed)["filament"]);
    CHECK(read_zip_entry(save(project), "Metadata/model_settings.config").find(engine.folder.path.string()) == std::string::npos);
    const Printed after = print(opened);
    CHECK(after.volume(OBJECT) == Approx(before.volume(OBJECT)).epsilon(0.001));
    CHECK(after.volume(OBJECT, {{-1e9, -1e9, -1e9}, {1e9, 1e9, 1e9}}, 2) == Approx(before.volume(OBJECT, {{-1e9, -1e9, -1e9}, {1e9, 1e9, 1e9}}, 2)).epsilon(0.001));
}

TEST_CASE("The only part that is left comes back from a file", "[modifiers][3mf]")
{
    Engine  engine;
    Project project(engine, {CUBE});
    // Its place in the object is not the middle any more.
    const uint64_t cube = project.objects()[0]["parts"][0]["id"], id = add_shape(project, SC_PART_PRINTED, SC_SHAPE_CUBE, {5, 5, 5});
    move_to(project, id, {100, 90, 2.5});
    REQUIRE(Settings(project, 0, place_in_list(project, id)).set("wall_loops", "5") == SC_OK);
    REQUIRE(remove(project, cube) == SC_OK);
    check_numbers(project.objects()[0]["position"], {100, 90, 0});
    REQUIRE(project.place({{60, 70, 0}, {0, 0, 45}, {2, 2, 2}}) == SC_OK); // turns around its own middle
    check_numbers(part(project, id)["position"], {60, 70, 5});

    Project opened(engine, {save(project).string()});
    take_over(opened);
    check_numbers(opened.objects()[0]["position"], {60, 70, 0}, 1e-3);
    check_numbers(opened.objects()[0]["size"], {std::sqrt(200.), std::sqrt(200.), 10}, 1e-3);
    CHECK(Settings(opened).value("wall_loops") == "5");
    CHECK(print(opened).volume(OBJECT) == Approx(print(project).volume(OBJECT)).epsilon(0.001));
}

TEST_CASE("What a file says does not fit other parts", "[modifiers][file objects]")
{
    Engine   engine;
    fs::path path;
    {
        Project saved(engine, {CUBE});
        REQUIRE(Settings(saved).set("wall_loops", "5") == SC_OK);
        path = save(saved);
    }
    Project    project(engine, {path.string()});
    const json all = json({"settings", "places"});
    REQUIRE(project.objects()[0]["file"] == all);
    Snapshot before(project);
    SECTION("after adding one, also when it is removed again")
    {
        const uint64_t id = add_shape(project, SC_PART_MODIFIER);
        CHECK(project.objects()[0]["file"].empty());
        REQUIRE(remove(project, id) == SC_OK);
        CHECK(project.objects()[0]["file"].empty());
    }
    SECTION("but moving and renaming them is fine")
    {
        move_to(project, project.objects()[0]["parts"][0]["id"], {100, 100, 10});
        REQUIRE(rename(project, 0, "Other") == SC_OK);
        CHECK(project.objects()[0]["file"] == all);
    }
    before.restore();
    CHECK(project.objects()[0]["file"] == all);
}

TEST_CASE("Objects with helpers are split, cut and simplified", "[modifiers][split][cut]")
{
    Engine         engine;
    Project        project(engine, {CUBE});
    const uint64_t object = id_of(project), cube = project.objects()[0]["parts"][0]["id"];
    SECTION("the printed parts become objects, and modifiers are lost")
    {
        add_shape(project, SC_PART_MODIFIER);
        move_to(project, add_shape(project, SC_PART_PRINTED, SC_SHAPE_SPHERE, {10}), {170, 128, 5});
        const json pieces = engine.json([&](char **out, sc_error *e) { return sc_project_split_to_objects(project.handle, object, out, e); });
        REQUIRE(pieces["objects"].size() == 2);
        CHECK(project.objects()[1]["name"] == "Generic-Sphere");
        check_numbers(project.objects()[1]["position"], {170, 128, 0}, 1e-3);
    }
    SECTION("a modifier goes into both halves")
    {
        const uint64_t id = add_shape(project, SC_PART_MODIFIER, SC_SHAPE_CUBE, {5, 5, 20});
        move_to(project, id, {128, 128, 10});
        REQUIRE(Settings(project, 0, 1).set("wall_loops", "6") == SC_OK);
        sc_cut cut    = {};
        cut.point[0] = cut.point[1] = 128;
        cut.point[2]                = 8;
        cut.normal[2]               = 1;
        cut.upper = cut.lower = SC_CUT_KEEP;
        engine.json([&](char **out, sc_error *e) { return sc_project_cut(project.handle, object, &cut, out, e); });
        REQUIRE(project.objects().size() == 2);
        for (size_t i = 0; i < 2; ++i) {
            const json half = project.objects()[i];
            REQUIRE(half["parts"].size() == 2);
            CHECK(half["parts"][1]["changed"] == json({"wall_loops"}));
            // It can be changed and removed there, too.
            REQUIRE(remove(project, half["parts"][1]["id"], i) == SC_OK);
            move_to(project, add_shape(project, SC_PART_NEGATIVE, SC_SHAPE_CUBE, {2, 2, 2}, i), {128, 128, 1}, i);
        }
    }
    SECTION("simplifying leaves helpers alone")
    {
        const uint64_t sphere = add_shape(project, SC_PART_PRINTED, SC_SHAPE_SPHERE, {20}), helper = add_shape(project, SC_PART_MODIFIER, SC_SHAPE_SPHERE, {20});
        const json     before = part(project, helper);
        size_t         count  = 0;
        REQUIRE(sc_project_simplify(project.handle, object, 0.01, 0, &count, engine.error.out()) == SC_OK);
        CHECK(part(project, helper) == before);
        CHECK(part(project, sphere)["triangles"] < before["triangles"]);
        check_described(project, sphere);
        CHECK(part(project, cube)["triangles"] == 12);
    }
    SECTION("the desktop app's marks of a cut are gone")
    {
        model_of(project).cut_id.init();
        model_of(project).cut_id.set_check_sum(2);
        REQUIRE(model_of(project).is_cut());
        add_shape(project, SC_PART_MODIFIER);
        CHECK_FALSE(model_of(project).is_cut());
    }
}

TEST_CASE("Helpers do not count when the plate is filled", "[modifiers][arrange][orient]")
{
    Engine  engine;
    Project project(engine, {CUBE, CUBE});
    move_to(project, add_shape(project, SC_PART_MODIFIER, SC_SHAPE_CUBE, {300, 300, 300}), {128, 128, 0});
    const json arranged = engine.json([&](char **out, sc_error *e) { return sc_project_arrange(project.handle, nullptr, 0, nullptr, out, e); });
    CHECK(arranged["outside"].empty());
    const json objects = project.objects();
    CHECK(std::hypot(objects[0]["position"][0].get<double>() - objects[1]["position"][0].get<double>(),
                     objects[0]["position"][1].get<double>() - objects[1]["position"][1].get<double>()) < 60);
    REQUIRE(sc_project_orient(project.handle, nullptr, 0, engine.error.out()) == SC_OK);
    CHECK(project.objects()[0]["position"][2] == 0);
    Slice slice(project);
    REQUIRE(slice.wait() == SC_OK);
    CHECK(slice.summary()["warnings"].empty());
}

TEST_CASE("Filaments of added parts follow removed slots", "[modifiers]")
{
    Engine engine;
    add_filaments(engine, 3);
    Project        project(engine, {CUBE});
    const uint64_t id = add_shape(project, SC_PART_MODIFIER), follows = add_shape(project, SC_PART_PRINTED);
    move_to(project, id, {128, 128, 10});
    REQUIRE(Settings(project, 0, place_in_list(project, id)).filament(2) == SC_OK);
    REQUIRE(Settings(project).filament(1) == SC_OK);
    REQUIRE(sc_filament_remove(engine.handle, 0, engine.error.out()) == SC_OK);
    CHECK(project.objects()[0]["filament"] == 0);
    CHECK(part(project, id)["filament"] == 1);
    CHECK(part(project, follows)["filament"] == nullptr);
    CHECK(used_slots(slice_summary(project)) == std::vector<int>{0, 1});
}

TEST_CASE("An added part can be measured", "[modifiers][measure]")
{
    Engine         engine;
    Project        project(engine, {CUBE});
    sc_measuring  *measuring = nullptr;
    REQUIRE(sc_measuring_open(project.handle, &measuring, engine.error.out()) == SC_OK);
    const auto find = [&](const Vec3d &point, uint32_t triangle) {
        const sc_surface_hit hit = {triangle, {float(point.x()), float(point.y()), float(point.z())}};
        return engine.json([&](char **out, sc_error *e) { return sc_measuring_find_json(measuring, id_of(project), &hit, 0, out, e); });
    };
    // The triangle under a point, in the mesh as it is now.
    const auto triangle_at = [&](double x, double y, double z) {
        const indexed_triangle_set mesh = mesh_of(project, id_of(project));
        for (size_t i = 0; i < mesh.indices.size(); ++i) {
            const auto   &t = mesh.indices[i];
            const Vec3d   a = mesh.vertices[t[0]].cast<double>(), b = mesh.vertices[t[1]].cast<double>(), c = mesh.vertices[t[2]].cast<double>();
            const Vec3d   p(x, y, z), n = (b - a).cross(c - a);
            if (std::abs(n.normalized().dot(p - a)) < 1e-3 && n.dot((b - a).cross(p - a)) >= 0 && n.dot((c - b).cross(p - b)) >= 0 && n.dot((a - c).cross(p - c)) >= 0)
                return uint32_t(i);
        }
        FAIL("nothing there");
        return 0u;
    };
    const json top = find({128, 129, 20}, triangle_at(128, 129, 20));
    CHECK(top["point"][2].get<double>() == Approx(20));
    const uint64_t id = add_shape(project, SC_PART_PRINTED, SC_SHAPE_CUBE, {5, 5, 8});
    add_shape(project, SC_PART_MODIFIER);
    const json small = find({140, 121, 8}, triangle_at(140, 121, 8));
    CHECK(small["point"][2].get<double>() == Approx(8));
    move_to(project, id, {140.5, 120.5, 14});
    CHECK(find({140, 121, 18}, triangle_at(140, 121, 18))["point"][2].get<double>() == Approx(18));
    sc_measuring_destroy(measuring);
}

TEST_CASE("The file for a printer has the filament of a modifier", "[modifiers][sliced 3mf]")
{
    Engine engine;
    add_filaments(engine, 3);
    Project        project(engine, {CUBE});
    const uint64_t id = add_shape(project, SC_PART_MODIFIER);
    move_to(project, id, {138, 128, 10});
    REQUIRE(Settings(project, 0, place_in_list(project, id)).filament(2) == SC_OK);
    Slice slice(project);
    REQUIRE(slice.wait() == SC_OK);
    const fs::path path = engine.folder.path / "plate.gcode.3mf";
    REQUIRE(sc_result_export_3mf(slice.result, path.c_str(), engine.error.out()) == SC_OK);
    const std::string info = read_zip_entry(path, "Metadata/slice_info.config");
    CHECK(info.find("<filament id=\"1\"") != std::string::npos);
    CHECK(info.find("<filament id=\"2\"") == std::string::npos);
    CHECK(info.find("<filament id=\"3\"") != std::string::npos);
}
