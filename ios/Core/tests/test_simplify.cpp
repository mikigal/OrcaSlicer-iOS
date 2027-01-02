#include "parts.hpp"

#include <libslic3r/TriangleMesh.hpp>

#include <catch2/catch_approx.hpp>
#include <catch2/catch_test_macros.hpp>

#include <boost/filesystem/operations.hpp>

#include <cmath>
#include <limits>
#include <tuple>

using Catch::Approx;
using nlohmann::json;
using Slic3r::Vec3f;

// A ball with a radius of 10 mm.
struct Ball
{
    Ball() : path((folder.path / "ball.stl").string())
    {
        const indexed_triangle_set its = Slic3r::its_make_sphere(10., PI / 90.);
        triangles                      = its.indices.size();
        REQUIRE(triangles > 10000);
        REQUIRE(Slic3r::its_write_stl_binary(path.c_str(), "ball", its));
    }
    TempFolder  folder;
    std::string path;
    size_t      triangles;
};

static indexed_triangle_set mesh_of(Project &project, size_t index = 0)
{
    sc_mesh raw = {};
    ErrorInfo error;
    REQUIRE(sc_project_object_mesh(project.handle, project.objects()[index]["id"], &raw, error.out()) == SC_OK);
    indexed_triangle_set its;
    for (size_t i = 0; i < raw.vertex_count; ++i)
        its.vertices.emplace_back(raw.positions[3 * i], raw.positions[3 * i + 1], raw.positions[3 * i + 2]);
    for (size_t i = 0; i < raw.index_count; i += 3)
        its.indices.emplace_back(raw.indices[i], raw.indices[i + 1], raw.indices[i + 2]);
    sc_mesh_clear(&raw);
    Slic3r::its_merge_vertices(its);
    return its;
}

static size_t simplify(Project &project, double max_error, double keep, size_t index = 0)
{
    size_t count = 0;
    INFO(project.engine.error.message());
    REQUIRE(sc_project_simplify(project.handle, project.objects()[index]["id"], max_error, keep, &count, project.engine.error.out()) == SC_OK);
    CHECK(project.objects()[index]["triangles"] == count);
    return count;
}

TEST_CASE("Simplifying keeps a share of the triangles and the looks", "[simplify]")
{
    Ball       ball;
    Engine     engine;
    Project    project(engine, {ball.path, model("20mm_cube.obj")});
    const json before = project.objects();

    const size_t count = simplify(project, 0, 0.25);
    CHECK(count <= ball.triangles / 4);
    CHECK(count > ball.triangles / 5);

    const json after = project.objects();
    CHECK(after[1] == before[1]);
    for (const char *key : {"id", "name", "instances", "rotation", "scale"})
        CHECK(after[0][key] == before[0][key]);
    for (int axis = 0; axis < 3; ++axis) {
        CHECK(after[0]["position"][axis].get<double>() == Approx(before[0]["position"][axis].get<double>()).margin(0.02));
        CHECK(after[0]["size"][axis].get<double>() == Approx(20).margin(0.05));
    }
    CHECK(after[0]["position"][2] == 0);

    const indexed_triangle_set its = mesh_of(project);
    CHECK(Slic3r::its_num_open_edges(its) == 0);
    CHECK(Slic3r::its_volume(its) == Approx(4. / 3. * PI * 1000).epsilon(0.01));
}

TEST_CASE("Simplifying stops at the largest error", "[simplify]")
{
    Ball   ball;
    Engine engine;
    size_t last = ball.triangles;
    for (const double max_error : {0.001, 0.01, 0.1, 0.5, 1.}) {
        INFO(max_error);
        Project      project(engine, {ball.path});
        const size_t count = simplify(project, max_error, 0);
        CHECK(count < last);
        last = count;
        const json  position = project.objects()[0]["position"];
        const Vec3f centre(position[0], position[1], 10);
        for (const Vec3f &vertex : mesh_of(project).vertices)
            REQUIRE(std::abs((vertex - centre).norm() - 10) < 1.1 * std::sqrt(max_error));
    }

    // Whichever comes first.
    Project few(engine, {ball.path}), many(engine, {ball.path});
    CHECK(simplify(few, 0.001, 0.01) > ball.triangles / 50);
    CHECK(simplify(many, 1, 0.9) > ball.triangles * 8 / 10);
}

TEST_CASE("Simplifying counts in the object's own coordinates and keeps its place", "[simplify]")
{
    Ball         ball;
    Engine       engine;
    Project      as_it_is(engine, {ball.path}), placed(engine, {ball.path});
    sc_placement placement = placed.placement();
    placement.position[0]  = 60;
    placement.position[2]  = -30; // sunk into the plate
    placement.rotation[1]  = 40;
    for (double &scale : placement.scale)
        scale = 5;
    REQUIRE(placed.place(placement) == SC_OK);

    CHECK(simplify(placed, 0.1, 0) == simplify(as_it_is, 0.1, 0));
    const sc_placement after = placed.placement();
    CHECK(after.position[0] == Approx(60).margin(0.5));
    CHECK(after.position[2] == Approx(-30));
    CHECK(after.rotation[1] == Approx(40));
    CHECK(after.scale[1] == Approx(5));
}

TEST_CASE("Simplifying takes painting away, unless nothing was simplified", "[simplify][painting]")
{
    Ball      ball;
    Engine    engine;
    Project   project(engine, {ball.path, std::string(FIXTURES_DIR) + "/Models/cube-20mm.stl"});
    ErrorInfo error;
    for (size_t index : {0, 1}) {
        const uint64_t id = project.objects()[index]["id"];
        sc_mesh        mesh = {};
        REQUIRE(sc_project_object_mesh(project.handle, id, &mesh, error.out()) == SC_OK);
        sc_surface_hit hit = {0, {}};
        for (int corner = 0; corner < 3; ++corner)
            for (int axis = 0; axis < 3; ++axis)
                hit.point[axis] += mesh.positions[3 * mesh.indices[corner] + axis] / 3;
        sc_mesh_clear(&mesh);

        sc_painting *painting = nullptr;
        sc_brush     brush    = {};
        brush.shape           = SC_BRUSH_TRIANGLE;
        brush.value           = 1;
        REQUIRE(sc_painting_open(project.handle, id, SC_PAINT_SEAM, &painting, error.out()) == SC_OK);
        REQUIRE(sc_painting_stroke(painting, &brush, &hit, 1, error.out()) == SC_OK);
        REQUIRE(sc_painting_apply(painting, nullptr, error.out()) == SC_OK);
        REQUIRE(project.objects()[index]["painted"] == json({"seam"}));

        const size_t before = project.objects()[index]["triangles"], count = simplify(project, 0.001, 0, index);
        const bool   is_cube = index == 1;
        CHECK((count == before) == is_cube);
        CHECK(project.objects()[index]["painted"] == (is_cube ? json({"seam"}) : json::array()));
        CHECK(sc_painting_apply(painting, nullptr, error.out()) == (is_cube ? SC_OK : SC_INVALID_ARGUMENT));
        sc_painting_destroy(painting);
    }
}

TEST_CASE("Simplifying keeps parts and their settings", "[simplify]")
{
    Ball    ball;
    Engine  engine;
    Project project(engine, {ball.path});
    add_box(model_of(project), ModelVolumeType::MODEL_PART, {4, 4, 4}, {20, 0, 0});
    add_box(model_of(project), ModelVolumeType::PARAMETER_MODIFIER, {30, 30, 5});
    REQUIRE(Settings(project, 0, 2).set("sparse_infill_density", "60%") == SC_OK);
    REQUIRE(Settings(project).set("wall_loops", "4") == SC_OK);
    const json before = project.objects()[0];

    const size_t count = simplify(project, 0, 0.5);
    json         after = project.objects()[0];
    CHECK(after["parts"][0]["triangles"].get<size_t>() + after["parts"][1]["triangles"].get<size_t>() == count);
    CHECK(after["parts"][2] == before["parts"][2]);
    for (size_t part : {0, 1}) {
        CHECK(after["parts"][part]["triangles"] <= before["parts"][part]["triangles"].get<size_t>() / 2);
        after["parts"][part]["triangles"] = before["parts"][part]["triangles"];
    }
    CHECK(after["parts"] == before["parts"]);
    CHECK(after["changed"] == before["changed"]);
    CHECK(after["position"][2] == 0);
    CHECK(slice_summary(project)["filaments"].size() == 1);
}

TEST_CASE("Simplifying checks its limits", "[simplify]")
{
    Ball           ball;
    Engine         engine;
    Project        project(engine, {ball.path});
    const json     before = project.objects();
    const uint64_t id     = before[0]["id"];
    const double   nan = std::numeric_limits<double>::quiet_NaN(), infinity = std::numeric_limits<double>::infinity();
    for (const auto &[max_error, keep] : {std::pair(0., 0.), {-1., 0.5}, {nan, 0.5}, {infinity, 0.5}, {0.1, -0.1}, {0.1, 1.1}, {0.1, nan}})
        CHECK(sc_project_simplify(project.handle, id, max_error, keep, nullptr, engine.error.out()) == SC_INVALID_ARGUMENT);
    CHECK(sc_project_simplify(project.handle, id + 1000, 0, 0.5, nullptr, engine.error.out()) == SC_INVALID_ARGUMENT);
    CHECK(sc_project_simplify(nullptr, id, 0, 0.5, nullptr, engine.error.out()) == SC_INVALID_ARGUMENT);
    CHECK(project.objects() == before);

    CHECK(simplify(project, 0, 1) == ball.triangles);
    CHECK(project.objects() == before);
    // However little is asked for, something is left.
    CHECK(simplify(project, 0, 1e-12) >= 4);
    CHECK(sc_project_simplify(project.handle, id, 1e30, 0, nullptr, engine.error.out()) == SC_OK);
    CHECK(project.objects()[0]["triangles"] >= 4);
}
