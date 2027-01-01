#include "support.hpp"

#include <catch2/catch_approx.hpp>
#include <catch2/catch_test_macros.hpp>

#include <algorithm>
#include <fstream>
#include <limits>

using Catch::Approx;
using nlohmann::json;

TEST_CASE("Models are put in the middle of the plate", "[project]")
{
    Engine     engine;
    Project    project(engine, {model("20mm_cube.obj")});
    const json object = project.objects().at(0);
    CHECK(object["name"] == "20mm_cube.obj"); // the desktop app keeps the extension too
    CHECK(object["triangles"] == 12);
    CHECK(object["instances"] == 1);
    for (const json &side : object["size"])
        CHECK(side.get<double>() == Approx(20));

    sc_mesh mesh = {};
    REQUIRE(sc_project_object_mesh(project.handle, object["id"], &mesh, engine.error.out()) == SC_OK);
    REQUIRE(mesh.index_count == 36);
    CHECK(*std::max_element(mesh.indices, mesh.indices + mesh.index_count) < mesh.vertex_count);
    float min[3], max[3];
    std::fill_n(min, 3, std::numeric_limits<float>::max());
    std::fill_n(max, 3, std::numeric_limits<float>::lowest());
    for (size_t i = 0; i < mesh.vertex_count * 3; ++i) {
        min[i % 3] = std::min(min[i % 3], mesh.positions[i]);
        max[i % 3] = std::max(max[i % 3], mesh.positions[i]);
    }
    CHECK(min[0] == Approx(118));
    CHECK(max[0] == Approx(138));
    CHECK(min[1] == Approx(118));
    CHECK(max[1] == Approx(138));
    CHECK(min[2] == Approx(0).margin(1e-5));
    CHECK(max[2] == Approx(20));
    sc_mesh_clear(&mesh);
    CHECK(mesh.positions == nullptr);
}

TEST_CASE("File types", "[project]")
{
    Engine engine;
    for (const char *file : {"test_stl/ASCII/20mmbox-LF.stl", "test_3mf/shared_mesh_components.3mf", "utf8_part_names.step", "A.obj"}) {
        INFO(file);
        Project         project(engine);
        const sc_status status = project.add(model(file));
        INFO(engine.error.message());
        REQUIRE(status == SC_OK);
        CHECK(project.objects().size() >= 1);
        CHECK(project.objects()[0]["triangles"] > 0);
    }
}

TEST_CASE("Files that cannot be used", "[project]")
{
    Engine  engine;
    Project project(engine);
    CHECK(project.add(model("no-such-file.stl")) == SC_FILE_ERROR);
    CHECK(project.add(model("wipe_tower_temperature_trace_main.txt")) == SC_UNSUPPORTED);
    CHECK(project.add(std::string(FIXTURES_DIR) + "/Models/damaged.stl") == SC_FILE_ERROR);

    const std::string fake = (engine.folder.path / "fake.3mf").string();
    std::ofstream(fake) << "not a zip file";
    CHECK(project.add(fake) == SC_FILE_ERROR);
    CHECK(project.objects().empty());
}

TEST_CASE("Removing objects", "[project]")
{
    Engine     engine;
    Project    project(engine, {model("20mm_cube.obj"), model("pyramid.obj")});
    const json objects = project.objects();
    REQUIRE(objects.size() == 2);
    const uint64_t first = objects[0]["id"];
    REQUIRE(sc_project_remove_object(project.handle, first, engine.error.out()) == SC_OK);
    REQUIRE(project.objects().size() == 1);
    CHECK(project.objects()[0]["id"] == objects[1]["id"]);
    CHECK(sc_project_remove_object(project.handle, first, engine.error.out()) == SC_INVALID_ARGUMENT);
}
