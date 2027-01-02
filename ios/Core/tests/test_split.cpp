#include "mesh.hpp"
#include "parts.hpp"

#include <libslic3r/Geometry.hpp>

using Catch::Approx;
using nlohmann::json;
namespace fs = boost::filesystem;

static json split(Project &project, uint64_t id)
{
    return project.engine.json([&](char **out, sc_error *error) { return sc_project_split_to_objects(project.handle, id, out, error); });
}

static size_t split_to_parts(Project &project, uint64_t id)
{
    size_t count = 99;
    REQUIRE(sc_project_split_to_parts(project.handle, id, &count, project.engine.error.out()) == SC_OK);
    return count;
}

// A box of 20 mm, one of 10 mm beside it, and a small one above the second.
static indexed_triangle_set three_boxes()
{
    return merged({box(0, 0, 0, 20, 20, 20), box(30, 5, 0, 10, 10, 10), box(33, 8, 25, 4, 4, 4)});
}

static const Slic3r::ModelObject &only_object(Project &project)
{
    REQUIRE(project.handle->model.objects.size() == 1);
    return *project.handle->model.objects.front();
}

// A step of undo.
struct Snapshot
{
    explicit Snapshot(Project &project) { REQUIRE(sc_project_snapshot_take(project.handle, &handle, project.engine.error.out()) == SC_OK); }
    ~Snapshot() { sc_snapshot_destroy(handle); }
    sc_snapshot *handle = nullptr;
};

// --- Objects ---------------------------------------------------------------------------------------------------------

TEST_CASE("The pieces of an object become objects", "[split]")
{
    Engine  engine;
    Project project(engine, {write_obj(engine.folder, "three.obj", three_boxes()), model("20mm_cube.obj")});
    REQUIRE(project.place({{100, 90, 0}, {0, 0, 30}, {1, 2, 1.5}}) == SC_OK);
    const json                 before = project.objects();
    const indexed_triangle_set mesh   = mesh_of(project, before[0]["id"]);

    const json result = split(project, before[0]["id"]);
    const json after  = project.objects();
    REQUIRE(after.size() == 4);
    CHECK(after[0] == before[1]); // the others stay as they are
    REQUIRE(result["objects"].size() == 3);
    std::vector<indexed_triangle_set> pieces;
    for (int i = 0; i < 3; ++i) {
        const json &object = after[i + 1];
        CHECK(object["id"] == result["objects"][i]);
        CHECK(object["id"] != before[0]["id"]);
        CHECK(object["name"] == "three.obj_" + std::to_string(i + 1));
        CHECK(object["triangles"] == 12);
        for (int axis = 0; axis < 3; ++axis) {
            CHECK(object["rotation"][axis].get<double>() == Approx(axis == 2 ? 30 : 0).margin(1e-4));
            CHECK(object["scale"][axis].get<double>() == Approx(before[0]["scale"][axis].get<double>()));
        }
        CHECK(object["position"][2] == 0);
        pieces.push_back(mesh_of(project, object["id"]));
        CHECK(Slic3r::its_num_open_edges(pieces.back()) == 0);
    }
    CHECK(volume_of(pieces[0]) == Approx(8000 * 3).epsilon(1e-4));
    CHECK(volume_of(pieces[1]) == Approx(1000 * 3).epsilon(1e-4));
    CHECK(volume_of(pieces[2]) == Approx(64 * 3).epsilon(1e-4));

    // Only the one that would float has moved, straight down.
    CHECK(result["dropped"] == json::array({result["objects"][2]}));
    pieces[2] = moved(pieces[2], 0, 0, 25 * 1.5f);
    CHECK(difference(merged(pieces), mesh) < 0.002);
}

TEST_CASE("An object in one piece is not split", "[split]")
{
    Engine     engine;
    Project    project(engine, {model("20mm_cube.obj")});
    const json before = project.objects();
    CHECK(split(project, before[0]["id"]) == json({{"objects", json::array()}, {"dropped", json::array()}}));
    CHECK(split_to_parts(project, before[0]["id"]) == 0);
    CHECK(project.objects() == before);
}

TEST_CASE("Pieces of a sunk object stay sunk", "[split]")
{
    Engine  engine;
    Project project(engine, {write_obj(engine.folder, "sunk.obj", merged({box(0, 0, 0, 20, 20, 20), box(30, 0, 1, 10, 10, 10), box(50, 0, 0, 10, 10, 3)}))});
    REQUIRE(project.place({{128, 128, -4}, {0, 0, 0}, {1, 1, 1}}) == SC_OK);
    const json result = split(project, project.objects()[0]["id"]);
    REQUIRE(result["objects"].size() == 3);
    CHECK(result["dropped"].empty());
    CHECK(project.placement(0).position[2] == Approx(-4));
    CHECK(project.placement(1).position[2] == Approx(-3));
    CHECK(project.placement(2).position[2] == 0); // was below the plate as a whole
}

TEST_CASE("Parts, modifiers and instances when an object is split into objects", "[split]")
{
    using namespace Slic3r;
    Engine       engine;
    Project      project(engine);
    ModelObject &object = *project.handle->model.add_object();
    object.name         = "assembly";
    ModelVolume *first  = object.add_volume(TriangleMesh(box(0, 0, 0, 20, 20, 20)));
    ModelVolume *second = object.add_volume(TriangleMesh(merged({box(30, 0, 0, 10, 10, 10), box(50, 0, 0, 10, 10, 10)})));
    object.add_volume(TriangleMesh(box(0, 0, 0, 5, 5, 5)), ModelVolumeType::PARAMETER_MODIFIER);
    first->name = "body";
    first->config.set("wall_loops", 7);
    object.config.set("top_shell_layers", 9);
    second->set_rotation(Vec3d(0, 0, M_PI / 2));
    object.add_instance()->set_offset(Vec3d(50, 60, 0));
    object.add_instance()->set_offset(Vec3d(150, 160, 0));
    object.instances[1]->set_rotation(Vec3d(0, 0, M_PI));
    const indexed_triangle_set mesh   = mesh_of(project, object.id().id);
    const BoundingBoxf3        second_copy = object.instance_bounding_box(1);

    const json result = split(project, object.id().id);
    REQUIRE(result["objects"].size() == 2); // parts are not split any further
    CHECK(project.objects()[0]["name"] == "body");
    CHECK(project.objects()[1]["name"] == "assembly_2"); // has no name
    CHECK(project.objects()[0]["instances"] == 2);
    CHECK(difference(merged({mesh_of(project, result["objects"][0]), mesh_of(project, result["objects"][1])}), mesh) < 0.002);
    const ModelObject &body = *project.handle->model.objects[0], &other = *project.handle->model.objects[1];
    CHECK(body.config.get().opt_int("wall_loops") == 7);
    CHECK(body.config.has("top_shell_layers"));
    CHECK_FALSE(other.config.has("wall_loops"));
    BoundingBoxf3 copies = body.instance_bounding_box(1);
    copies.merge(other.instance_bounding_box(1));
    for (int axis = 0; axis < 3; ++axis) {
        CHECK(copies.min[axis] == Approx(second_copy.min[axis]).margin(1e-3));
        CHECK(copies.max[axis] == Approx(second_copy.max[axis]).margin(1e-3));
    }
}

// That function also marks outer faces, which takes hours for large models, so the core does without it.
TEST_CASE("Objects are split as the engine does it", "[split]")
{
    Engine engine;
    for (const std::string file : {write_obj(engine.folder, "three.obj", three_boxes()), model("two_hollow_squares.obj"), model("test_3mf/shared_mesh_components.3mf")}) {
        CAPTURE(file);
        Project project(engine, {file});
        REQUIRE(project.place({{100, 90, 0}, {20, 30, 40}, {1, 2, 1.5}}) == SC_OK);
        const uint64_t          id = project.objects()[0]["id"];
        Slic3r::Model           reference = project.handle->model;
        Slic3r::ModelObjectPtrs expected;
        reference.objects.front()->split(&expected, false);

        const json result = split(project, id);
        if (expected.size() == 1) {
            CHECK(result["objects"].empty());
            continue;
        }
        REQUIRE(result["objects"].size() == expected.size());
        for (size_t i = 0; i < expected.size(); ++i) {
            const Slic3r::ModelObject &piece = core::find_object(*project.handle, result["objects"][i]);
            if (!expected[i]->volumes.front()->name.empty() || file.find("3mf") == std::string::npos)
                CHECK(piece.name == expected[i]->name);
            core::put_on_plate(*expected[i]);
            indexed_triangle_set wanted = expected[i]->raw_indexed_triangle_set();
            its_transform(wanted, expected[i]->instances.front()->get_matrix());
            CHECK(difference(mesh_of(project, result["objects"][i]), wanted) < 0.002);
        }
    }
}

TEST_CASE("A large model is split at once", "[split]")
{
    Engine  engine;
    Project project(engine, {write_obj(engine.folder, "house.obj", merged({box(0, 0, 0, 20000, 20000, 9000), box(30000, 0, 0, 9000, 9000, 3000)}))});
    REQUIRE(project.place({{128, 128, 0}, {0, 0, 0}, {0.005, 0.005, 0.005}}) == SC_OK);
    CHECK(split(project, project.objects()[0]["id"])["objects"].size() == 2); // the engine's own function needs hours for this
    CHECK(project.objects()[0]["size"][0].get<double>() == Approx(100));
}

// --- Parts -----------------------------------------------------------------------------------------------------------

TEST_CASE("The pieces of an object become parts", "[split]")
{
    Engine  engine;
    Project project(engine, {write_obj(engine.folder, "three.obj", three_boxes())});
    REQUIRE(project.place({{100, 90, -1}, {10, 20, 30}, {1, 2, 1.5}}) == SC_OK);
    const json                 before = project.objects();
    const uint64_t             id     = before[0]["id"];
    const indexed_triangle_set mesh   = mesh_of(project, id);

    CHECK(split_to_parts(project, id) == 3);
    const json after = project.objects();
    REQUIRE(after.size() == 1);
    for (const char *key : {"id", "name", "instances", "triangles"})
        CHECK(after[0][key] == before[0][key]);
    for (const char *key : {"position", "rotation", "scale", "size"})
        for (int axis = 0; axis < 3; ++axis)
            CHECK(after[0][key][axis].get<double>() == Approx(before[0][key][axis].get<double>()).margin(1e-4));
    CHECK(difference(mesh_of(project, id), mesh) < 0.002);
    const Slic3r::ModelObject &object = only_object(project);
    REQUIRE(object.volumes.size() == 3);
    for (size_t i = 0; i < 3; ++i) {
        CHECK(object.volumes[i]->name == "three.obj_" + std::to_string(i + 1));
        CHECK(Slic3r::its_num_open_edges(object.volumes[i]->mesh().its) == 0);
    }

    CHECK(split_to_parts(project, id) == 0); // nothing is left to split
    CHECK(project.objects() == after);

    const json result = split(project, id); // the parts become objects
    CHECK(result["objects"].size() == 3);
}

// The engine's own function forgets that a part can be rotated and scaled inside its object.
TEST_CASE("The pieces of a rotated part stay in their places", "[split]")
{
    using namespace Slic3r;
    Engine       engine;
    Project      project(engine);
    ModelObject &object = *project.handle->model.add_object();
    ModelVolume *part   = object.add_volume(TriangleMesh(three_boxes()));
    object.add_volume(TriangleMesh(box(-30, 0, 0, 10, 10, 10)));
    part->set_rotation(Vec3d(0.3, 0.2, 1));
    part->set_scaling_factor(Vec3d(1, 0.5, 2));
    part->set_mirror(Vec3d(-1, 1, 1));
    object.add_instance()->set_offset(Vec3d(128, 128, 30));
    const indexed_triangle_set mesh = mesh_of(project, object.id().id);

    CHECK(split_to_parts(project, object.id().id) == 4);
    CHECK(difference(mesh_of(project, only_object(project).id().id), mesh) < 0.002);
    for (const ModelVolume *volume : only_object(project).volumes)
        CHECK(volume_of(volume->mesh().its) > 0);
}

// --- Damaged models --------------------------------------------------------------------------------------------------

TEST_CASE("Splitting open and broken models", "[split]")
{
    Engine engine;

    // Two boxes, one without its top.
    indexed_triangle_set open = box(30, 0, 0, 10, 10, 10);
    open.indices.erase(std::remove_if(open.indices.begin(), open.indices.end(),
                                      [&](const auto &triangle) {
                                          return open.vertices[triangle[0]].z() > 9 && open.vertices[triangle[1]].z() > 9 && open.vertices[triangle[2]].z() > 9;
                                      }),
                       open.indices.end());
    REQUIRE(open.indices.size() == 10);
    Project half_open(engine, {write_obj(engine.folder, "open.obj", merged({box(0, 0, 0, 20, 20, 20), open}))});
    CHECK(split(half_open, half_open.objects()[0]["id"])["objects"].size() == 2);

    // Six loose sides enclose nothing, each for itself.
    indexed_triangle_set sides;
    for (const stl_triangle_vertex_indices &triangle : box(0, 0, 0, 20, 20, 20).indices) {
        const indexed_triangle_set whole = box(0, 0, 0, 20, 20, 20);
        for (int corner = 0; corner < 3; ++corner)
            sides.vertices.push_back(whole.vertices[triangle[corner]]);
        const int last = int(sides.vertices.size());
        sides.indices.emplace_back(last - 3, last - 2, last - 1);
    }
    Project    loose(engine, {write_obj(engine.folder, "loose.obj", sides)});
    const json before = loose.objects();
    CHECK(split(loose, before[0]["id"])["objects"].empty());
    CHECK(split_to_parts(loose, before[0]["id"]) == 0);
    CHECK(loose.objects() == before);

    // A loose triangle beside a box is no object.
    indexed_triangle_set dust;
    dust.vertices = {{50, 0, 0}, {51, 0, 0}, {50, 1, 0}};
    dust.indices  = {{0, 1, 2}};
    Project dusty(engine, {write_obj(engine.folder, "dust.obj", merged({box(0, 0, 0, 20, 20, 20), box(30, 0, 0, 10, 10, 10), dust}))});
    CHECK(split(dusty, dusty.objects()[0]["id"])["objects"].size() == 2);
}

TEST_CASE("Wrong arguments when splitting", "[split]")
{
    Engine     engine;
    Project    project(engine, {write_obj(engine.folder, "three.obj", three_boxes())});
    const json before = project.objects();
    char      *json   = nullptr;
    size_t     count  = 7;
    CHECK(sc_project_split_to_objects(project.handle, 987654, &json, engine.error.out()) == SC_INVALID_ARGUMENT);
    CHECK(sc_project_split_to_parts(project.handle, 987654, &count, engine.error.out()) == SC_INVALID_ARGUMENT);
    CHECK(sc_project_split_to_objects(project.handle, before[0]["id"], nullptr, engine.error.out()) == SC_INVALID_ARGUMENT);
    CHECK(sc_project_split_to_parts(project.handle, before[0]["id"], nullptr, engine.error.out()) == SC_INVALID_ARGUMENT);
    CHECK(json == nullptr);
    CHECK(count == 7);
    CHECK(project.objects() == before);
}

// --- What becomes of the pieces --------------------------------------------------------------------------------------

TEST_CASE("Pieces can be sliced and saved", "[split]")
{
    Engine  engine;
    Project project(engine, {write_obj(engine.folder, "three.obj", three_boxes())});
    SECTION("as parts")
    {
        REQUIRE(split_to_parts(project, project.objects()[0]["id"]) == 3);
    }
    SECTION("as objects")
    {
        REQUIRE(split(project, project.objects()[0]["id"])["objects"].size() == 3);
        engine.json([&](char **out, sc_error *error) { return sc_project_arrange(project.handle, nullptr, 0, nullptr, out, error); });
    }
    Slice slice(project);
    INFO(engine.error.message());
    REQUIRE(slice.wait() == SC_OK);

    // Opened again, they are in the same order, with the same shapes.
    const std::string file = (engine.folder.path / "saved.3mf").string();
    REQUIRE(sc_project_export_3mf(project.handle, file.c_str(), nullptr, engine.error.out()) == SC_OK);
    Project opened(engine, {file});
    REQUIRE(opened.objects().size() == project.objects().size());
    for (size_t i = 0; i < project.objects().size(); ++i) {
        REQUIRE(opened.place(project.placement(i), i) == SC_OK);
        CHECK(opened.objects()[i]["name"] == project.objects()[i]["name"]);
        CHECK(opened.handle->model.objects[i]->volumes.size() == project.handle->model.objects[i]->volumes.size());
        CHECK(difference(mesh_of(opened, opened.objects()[i]["id"]), mesh_of(project, project.objects()[i]["id"])) < 0.002);
    }
}

// --- Snapshots -------------------------------------------------------------------------------------------------------

TEST_CASE("A snapshot brings every change of the objects back", "[snapshot]")
{
    Engine  engine;
    Project project(engine, {write_obj(engine.folder, "three.obj", three_boxes()), model("20mm_cube.obj")});
    REQUIRE(project.place({{100, 90, -1}, {10, 20, 30}, {1, 2, 1.5}}) == SC_OK);
    const json                 before = project.objects();
    const uint64_t             id     = before[0]["id"];
    const indexed_triangle_set mesh   = mesh_of(project, id);
    const Snapshot             first(project);

    const auto change = [&](int step) {
        switch (step) {
        case 0: REQUIRE(project.place({{50, 50, 0}, {0, 0, 0}, {1, 1, 1}}) == SC_OK); break;
        case 1: REQUIRE(sc_project_remove_object(project.handle, id, engine.error.out()) == SC_OK); break;
        case 2: REQUIRE(project.add(model("A.obj")) == SC_OK); break;
        case 3: REQUIRE(sc_project_orient(project.handle, nullptr, 0, engine.error.out()) == SC_OK); break;
        case 4: REQUIRE(split_to_parts(project, id) == 3); break;
        case 5: REQUIRE(split(project, id)["objects"].size() == 3); break;
        }
    };
    for (int step = 0; step < 6; ++step) {
        CAPTURE(step);
        change(step);
        const Snapshot             later(project);
        const json                 changed      = project.objects();
        const indexed_triangle_set changed_mesh = mesh_of(project, changed[0]["id"]);

        REQUIRE(sc_project_snapshot_restore(project.handle, first.handle, engine.error.out()) == SC_OK);
        CHECK(project.objects() == before);
        CHECK(difference(mesh_of(project, id), mesh) == 0);
        CHECK(project.handle->model.objects.front()->volumes.size() == 1);

        // and forward again
        REQUIRE(sc_project_snapshot_restore(project.handle, later.handle, engine.error.out()) == SC_OK);
        CHECK(project.objects() == changed);
        CHECK(difference(mesh_of(project, changed[0]["id"]), changed_mesh) == 0);
        REQUIRE(sc_project_snapshot_restore(project.handle, first.handle, engine.error.out()) == SC_OK);
    }

    // New objects never get the ID of one that is gone.
    REQUIRE(project.add(model("A.obj")) == SC_OK);
    for (const json &object : before)
        CHECK(project.objects()[2]["id"] > object["id"]);
}

TEST_CASE("A snapshot lives without its project", "[snapshot]")
{
    Engine                    engine;
    std::unique_ptr<Snapshot> snapshot;
    json                      before;
    {
        Project project(engine, {model("20mm_cube.obj")});
        before   = project.objects();
        snapshot = std::make_unique<Snapshot>(project);
    }
    Project other(engine, {model("A.obj")});
    REQUIRE(sc_project_snapshot_restore(other.handle, snapshot->handle, engine.error.out()) == SC_OK);
    snapshot.reset(); // the meshes are shared, so they stay
    CHECK(other.objects() == before);
    Slice slice(other);
    REQUIRE(slice.wait() == SC_OK);

    sc_snapshot *none = nullptr;
    CHECK(sc_project_snapshot_take(other.handle, nullptr, engine.error.out()) == SC_INVALID_ARGUMENT);
    CHECK(sc_project_snapshot_take(nullptr, &none, engine.error.out()) == SC_INVALID_ARGUMENT);
    CHECK(sc_project_snapshot_restore(other.handle, nullptr, engine.error.out()) == SC_INVALID_ARGUMENT);
    CHECK(none == nullptr);
    sc_snapshot_destroy(nullptr);
}

TEST_CASE("Filaments and painting when an object is split", "[split]")
{
    Engine engine;
    REQUIRE(engine.select(SC_PRESET_FILAMENT, X1C_PETG, 1) == SC_OK);
    REQUIRE(engine.select(SC_PRESET_FILAMENT, X1C_PLA, 2) == SC_OK);
    Project project(engine, {write_obj(engine.folder, "three.obj", three_boxes())});
    REQUIRE(Settings(project).filament(1) == SC_OK);
    REQUIRE(Settings(project).set("wall_loops", "5") == SC_OK);

    // The parts still have the filament of their object, also when that changes later.
    const uint64_t id = project.objects()[0]["id"];
    REQUIRE(split_to_parts(project, id) == 3);
    for (const json &part : project.objects()[0]["parts"])
        CHECK(part["filament"] == nullptr);
    CHECK(project.objects()[0]["filament"] == 1);

    REQUIRE(Settings(project, 0, 1).filament(2) == SC_OK);
    REQUIRE(Settings(project, 0, 1).set("wall_loops", "7") == SC_OK);
    only_object(project).volumes[2]->config.set("extruder", 0); // the engine's other way to follow the object
    paint(*only_object(project).volumes[0], &ModelVolume::supported_facets, {1});
    only_object(project).volumes[0]->config.erase("extruder");

    REQUIRE(split(project, id)["objects"].size() == 3);
    const json objects = project.objects();
    CHECK(objects[0]["filament"] == 1);
    CHECK(objects[1]["filament"] == 2);
    CHECK(objects[2]["filament"] == 1);
    CHECK(Settings(project, 0).value("wall_loops") == "5");
    CHECK(Settings(project, 1).value("wall_loops") == "7");
    CHECK(objects[0]["painted"] == json({"supports"}));
    CHECK(objects[1]["painted"].empty());
}

TEST_CASE("Objects of a snapshot follow filaments that were removed since", "[snapshot]")
{
    Engine engine;
    for (int32_t slot = 1; slot < 4; ++slot)
        REQUIRE(engine.select(SC_PRESET_FILAMENT, slot % 2 == 0 ? X1C_PLA : X1C_PETG, slot) == SC_OK);
    Project project(engine, {model("20mm_cube.obj"), model("20mm_cube.obj")});
    REQUIRE(Settings(project, 0).filament(3) == SC_OK);
    REQUIRE(Settings(project, 1).filament(1) == SC_OK);
    paint(model_of(project).volumes[0][0], &ModelVolume::mmu_segmentation_facets, {1, 2, 3, 4});
    const Snapshot before(project);

    REQUIRE(sc_filament_remove(engine.handle, 1, engine.error.out()) == SC_OK);
    REQUIRE(sc_filament_remove(engine.handle, 1, engine.error.out()) == SC_OK);
    const json now = project.objects();
    CHECK(now[0]["filament"] == 1);
    CHECK(now[1]["filament"] == 0);
    CHECK(painted_filaments(*model_of(project).volumes[0]) == std::vector<int>{1, 2});
    const Snapshot after(project);

    REQUIRE(sc_project_remove_object(project.handle, now[0]["id"], engine.error.out()) == SC_OK);
    for (const Snapshot *snapshot : {&before, &after, &before}) {
        REQUIRE(sc_project_snapshot_restore(project.handle, snapshot->handle, engine.error.out()) == SC_OK);
        CHECK(project.objects() == now);
        CHECK(painted_filaments(*model_of(project).volumes[0]) == std::vector<int>{1, 2});
    }
}

TEST_CASE("What a file says can be taken over again after undo", "[snapshot]")
{
    Engine            engine;
    const std::string path = (engine.folder.path / "saved.3mf").string();
    {
        Project project(engine, {write_obj(engine.folder, "three.obj", three_boxes())});
        REQUIRE(Settings(project).set("wall_loops", "5") == SC_OK);
        REQUIRE(sc_project_export_3mf(project.handle, path.c_str(), nullptr, engine.error.out()) == SC_OK);
    }
    Project        project(engine, {path});
    const json     start = project.objects();
    const uint64_t id    = start[0]["id"];
    REQUIRE(start[0]["file"] == json({"settings", "places"}));
    const Snapshot before(project);

    SECTION("of a removed object") { REQUIRE(sc_project_remove_object(project.handle, id, engine.error.out()) == SC_OK); }
    SECTION("of a split object") { REQUIRE(split(project, id)["objects"].size() == 3); }
    SECTION("of an object with other parts")
    {
        REQUIRE(split_to_parts(project, id) == 3);
        CHECK(project.objects()[0]["file"].empty());
    }
    REQUIRE(sc_project_snapshot_restore(project.handle, before.handle, engine.error.out()) == SC_OK);
    CHECK(project.objects() == start);
    char *warnings = nullptr;
    REQUIRE(sc_project_object_take_over(project.handle, id, SC_FILE_SETTINGS, &warnings, engine.error.out()) == SC_OK);
    sc_string_free(warnings);
    CHECK(Settings(project).value("wall_loops") == "5");
}
