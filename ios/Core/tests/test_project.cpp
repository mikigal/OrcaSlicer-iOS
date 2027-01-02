#include "support.hpp"

#include <catch2/catch_approx.hpp>
#include <catch2/catch_test_macros.hpp>

#include <boost/filesystem/operations.hpp>

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdlib>
#include <fstream>
#include <limits>

using Catch::Approx;
using nlohmann::json;
namespace fs = boost::filesystem;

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
    const Box box = project.box();
    CHECK(box.min[0] == Approx(118));
    CHECK(box.max[0] == Approx(138));
    CHECK(box.min[1] == Approx(118));
    CHECK(box.max[1] == Approx(138));
    CHECK(box.min[2] == Approx(0).margin(1e-5));
    CHECK(box.max[2] == Approx(20));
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

// A tetrahedron, or for "3mf" a project, with this text as one of its numbers.
static void write_damaged(const fs::path &file, const std::string &type, const std::string &bad)
{
    const std::array<std::array<std::string, 3>, 4> corners{{{"0", "0", "0"}, {"10", "0", "0"}, {"0", bad, "0"}, {"0", "0", "10"}}};
    const std::array<std::array<int, 3>, 4>         triangles{{{0, 2, 1}, {0, 1, 3}, {1, 2, 3}, {2, 0, 3}}};
    std::ofstream                                   out;
    if (type.find("3mf") == std::string::npos)
        out.open(file.string(), std::ios::binary);
    if (type == "obj") {
        for (const auto &corner : corners)
            out << "v " << corner[0] << ' ' << corner[1] << ' ' << corner[2] << '\n';
        for (const auto &triangle : triangles)
            out << "f " << triangle[0] + 1 << ' ' << triangle[1] + 1 << ' ' << triangle[2] + 1 << '\n';
    } else if (type == "ASCII stl") {
        out << "solid bad\n";
        for (const auto &triangle : triangles) {
            out << "facet normal 0 0 1\nouter loop\n";
            for (const int corner : triangle)
                out << "vertex " << corners[corner][0] << ' ' << corners[corner][1] << ' ' << corners[corner][2] << '\n';
            out << "endloop\nendfacet\n";
        }
        out << "endsolid bad\n";
    } else if (type == "binary stl") {
        const auto     write = [&out](const auto &value) { out.write(reinterpret_cast<const char *>(&value), sizeof(value)); };
        const uint32_t count = triangles.size();
        out << std::string(80, ' ');
        write(count);
        for (const auto &triangle : triangles) {
            write(std::array<float, 3>{0, 0, 1});
            for (const int corner : triangle)
                for (const std::string &number : corners[corner])
                    write(float(std::strtod(number.c_str(), nullptr)));
            write(uint16_t(0));
        }
    } else {
        fs::copy_file(model("test_3mf/shared_mesh_components.3mf"), file, fs::copy_options::overwrite_existing);
        std::string       text  = read_zip_entry(file, "3D/3dmodel.model");
        const std::string first = type == "3mf" ? "<vertex x=\"" : "transform=\"";
        const size_t      start = text.find(first) + first.size();
        REQUIRE(start >= first.size());
        text.replace(start, text.find_first_of(" \"", start) - start, bad);
        write_zip_entry(file, "3D/3dmodel.model", text);
    }
}

TEST_CASE("Models with impossible coordinates are refused", "[project]")
{
    Engine     engine;
    Project    project(engine, {model("20mm_cube.obj")});
    const json before = project.objects();
    for (const std::string type : {"obj", "ASCII stl", "binary stl", "3mf", "3mf matrix"})
        for (const std::string bad : {"nan", "inf", "-inf", "1e39", "3e38"}) { // 1e39 is too large for a float
            CAPTURE(type, bad);
            const fs::path file = engine.folder.path / ("bad." + (type == "3mf matrix" ? "3mf" : type.substr(type.size() - 3)));
            write_damaged(file, type, bad);
            CHECK(project.add(file.string()) == SC_FILE_ERROR);
            CHECK_FALSE(engine.error.message().empty());
            CHECK(project.objects() == before);
        }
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

static void check_box(const Box &box, std::array<double, 3> min, std::array<double, 3> max)
{
    for (int axis = 0; axis < 3; ++axis) {
        INFO("axis " << axis);
        CHECK(box.min[axis] == Approx(min[axis]).margin(1e-4));
        CHECK(box.max[axis] == Approx(max[axis]).margin(1e-4));
    }
}

static void check_placement(const sc_placement &is, const sc_placement &expected)
{
    for (int axis = 0; axis < 3; ++axis) {
        INFO("axis " << axis);
        CHECK(is.position[axis] == Approx(expected.position[axis]).margin(1e-6));
        CHECK(is.rotation[axis] == Approx(expected.rotation[axis]).margin(1e-6));
        CHECK(is.scale[axis] == Approx(expected.scale[axis]).margin(1e-9));
    }
}

TEST_CASE("Placing an object", "[project][placement]")
{
    Engine             engine;
    Project            project(engine, {std::string(FIXTURES_DIR) + "/Models/plate-40x30x4mm.obj"});
    const sc_placement start = project.placement();
    check_placement(start, {{128, 128, 0}, {0, 0, 0}, {1, 1, 1}});
    sc_placement wanted = start;

    SECTION("moving")
    {
        wanted.position[0] = 50;
        wanted.position[1] = 200.5;
        REQUIRE(project.place(wanted) == SC_OK);
        check_placement(project.placement(), wanted);
        check_box(project.box(), {30, 185.5, 0}, {70, 215.5, 4});
    }
    SECTION("an object does not float")
    {
        wanted.position[2] = 12;
        REQUIRE(project.place(wanted) == SC_OK);
        check_placement(project.placement(), start);
    }
    SECTION("but it can sink, and come back")
    {
        wanted.position[2] = -1.5;
        REQUIRE(project.place(wanted) == SC_OK);
        check_placement(project.placement(), wanted);
        check_box(project.box(), {108, 113, -1.5}, {148, 143, 2.5});
        REQUIRE(project.place(start) == SC_OK);
        check_box(project.box(), {108, 113, 0}, {148, 143, 4});
    }
    SECTION("rotating puts it back on the plate")
    {
        wanted.rotation[0] = 90;
        REQUIRE(project.place(wanted) == SC_OK);
        check_placement(project.placement(), wanted);
        check_box(project.box(), {108, 126, 0}, {148, 130, 30});
        CHECK(project.objects()[0]["size"][2].get<double>() == Approx(30));
    }
    SECTION("rotates around x, then y, then z")
    {
        wanted.rotation[0] = wanted.rotation[2] = 90;
        REQUIRE(project.place(wanted) == SC_OK);
        check_box(project.box(), {126, 108, 0}, {130, 148, 30});
    }
    SECTION("angles above 180 degrees")
    {
        wanted.rotation[2] = 200;
        REQUIRE(project.place(wanted) == SC_OK);
        check_placement(project.placement(), {{128, 128, 0}, {0, 0, -160}, {1, 1, 1}});
        wanted.rotation[1] = 120;
        wanted.rotation[2] = 0;
        REQUIRE(project.place(wanted) == SC_OK);
        const sc_placement turned = project.placement(); // the same pose with y below 90 degrees
        CHECK(std::abs(turned.rotation[0]) == Approx(180));
        CHECK(turned.rotation[1] == Approx(60));
        CHECK(std::abs(turned.rotation[2]) == Approx(180));
        const Box box = project.box();
        REQUIRE(project.place(turned) == SC_OK);
        check_box(project.box(), box.min, box.max);
    }
    SECTION("scales along its own axes")
    {
        wanted.scale[0]    = 2; // the 40 mm side, which then points along y
        wanted.rotation[2] = 90;
        REQUIRE(project.place(wanted) == SC_OK);
        check_placement(project.placement(), wanted);
        check_box(project.box(), {113, 88, 0}, {143, 168, 4});
    }
    SECTION("everything at once, and back")
    {
        REQUIRE(project.place({{60, 70, -0.5}, {30, -40, 50}, {0.5, 2, 3}}) == SC_OK);
        check_placement(project.placement(), {{60, 70, -0.5}, {30, -40, 50}, {0.5, 2, 3}});
        CHECK(project.box().min[2] == Approx(-0.5));
        REQUIRE(project.place(start) == SC_OK);
        check_placement(project.placement(), start);
        check_box(project.box(), {108, 113, 0}, {148, 143, 4});
    }
    SECTION("bad numbers are refused and change nothing")
    {
        for (const double scale : {0., -1., std::numeric_limits<double>::infinity()}) {
            wanted          = start;
            wanted.scale[1] = scale;
            CHECK(project.place(wanted) == SC_INVALID_ARGUMENT);
        }
        wanted             = start;
        wanted.position[0] = std::numeric_limits<double>::quiet_NaN();
        CHECK(project.place(wanted) == SC_INVALID_ARGUMENT);
        CHECK(sc_project_object_place(project.handle, 0, &start, engine.error.out()) == SC_INVALID_ARGUMENT);
        CHECK(sc_project_object_place(project.handle, project.objects()[0]["id"], nullptr, engine.error.out()) == SC_INVALID_ARGUMENT);
        check_placement(project.placement(), start);
    }
}

TEST_CASE("The matrix moves a mesh that was read earlier", "[project][placement]")
{
    Engine     engine;
    Project    project(engine, {model("extruder_idler.obj")});
    const auto corner = [&project](size_t vertex) {
        sc_mesh mesh = {};
        REQUIRE(sc_project_object_mesh(project.handle, project.objects()[0]["id"], &mesh, nullptr) == SC_OK);
        REQUIRE(vertex < mesh.vertex_count);
        const std::array<double, 3> point = {mesh.positions[vertex * 3], mesh.positions[vertex * 3 + 1], mesh.positions[vertex * 3 + 2]};
        sc_mesh_clear(&mesh);
        return point;
    };
    const auto before = corner(7);
    const json a      = project.objects()[0]["matrix"];
    REQUIRE(project.place({{90, 100, 0}, {25, 35, 45}, {1, 1.5, 2}}) == SC_OK);
    const json b = project.objects()[0]["matrix"];
    REQUIRE(a.size() == 16);
    // The matrix before only moves, so its inverse is easy.
    for (int row = 0; row < 3; ++row) {
        double value = b[12 + row];
        for (int column = 0; column < 3; ++column)
            value += b[column * 4 + row].get<double>() * (before[column] - a[12 + column].get<double>());
        CHECK(value == Approx(corner(7)[row]).margin(1e-4));
    }
}

TEST_CASE("Objects of a 3MF file keep what placing does not change", "[project][placement]")
{
    Engine engine;
    for (const char *file : {"test_3mf/shared_mesh_components.3mf", "test_3mf/Geräte/Büchse.3mf"}) {
        INFO(file);
        Project project(engine, {model(file)});
        for (size_t i = 0; i < project.objects().size(); ++i) {
            const Box          box    = project.box(i);
            const sc_placement start  = project.placement(i);
            sc_placement       wanted = start;
            wanted.position[0] += 10;
            REQUIRE(project.place(wanted, i) == SC_OK);
            check_box(project.box(i), {box.min[0] + 10, box.min[1], box.min[2]}, {box.max[0] + 10, box.max[1], box.max[2]});
            // It turns around its own centre, also when that is not its origin in the file.
            wanted.rotation[2] += 180;
            REQUIRE(project.place(wanted, i) == SC_OK);
            const Box turned = project.box(i);
            CHECK(turned.min[0] + turned.max[0] == Approx(2 * wanted.position[0]).margin(1e-3));
            CHECK(turned.min[1] + turned.max[1] == Approx(2 * wanted.position[1]).margin(1e-3));
        }
    }
}
