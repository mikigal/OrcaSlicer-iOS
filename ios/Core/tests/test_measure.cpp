#include "parts.hpp"

#include <libslic3r/TriangleMesh.hpp>

#include <catch2/catch_approx.hpp>
#include <catch2/catch_test_macros.hpp>

#include <boost/filesystem/operations.hpp>

#include <cmath>
#include <limits>

using Catch::Approx;
using nlohmann::json;
using Slic3r::Vec3d;
using Slic3r::Vec3f;

// Measures in a project whose first object is a cylinder with a radius of 10 and a height of 5 mm, and whose second is a cube of 20 mm.
struct Measuring
{
    Measuring() : project(engine)
    {
        const std::string cylinder = (folder.path / "cylinder.stl").string();
        REQUIRE(Slic3r::its_write_stl_binary(cylinder.c_str(), "cylinder", Slic3r::its_make_cylinder(10, 5)));
        REQUIRE(project.add(cylinder) == SC_OK);
        REQUIRE(project.add(model("20mm_cube.obj")) == SC_OK);
        REQUIRE(sc_measuring_open(project.handle, &handle, engine.error.out()) == SC_OK);
    }
    ~Measuring() { sc_measuring_destroy(handle); }

    // The place on the object that is nearest to this point.
    sc_surface_hit hit(size_t object, const Vec3d &point)
    {
        sc_mesh mesh = {};
        REQUIRE(sc_project_object_mesh(project.handle, project.objects()[object]["id"], &mesh, engine.error.out()) == SC_OK);
        sc_surface_hit best = {0, {}};
        double         least = std::numeric_limits<double>::max();
        for (size_t i = 0; i < mesh.index_count; i += 3) {
            Vec3f c[3];
            for (int k = 0; k < 3; ++k)
                c[k] = Eigen::Map<const Vec3f>(mesh.positions + 3 * mesh.indices[i + k]);
            // Good enough: the nearest of many points on the triangle.
            constexpr int N = 40;
            for (int a = 0; a <= N; ++a)
                for (int b = 0; a + b <= N; ++b) {
                    const Vec3f  p        = (c[0] * a + c[1] * b + c[2] * (N - a - b)) / N;
                    const double distance = (p.cast<double>() - point).norm();
                    if (distance < least - 1e-6) {
                        least = distance;
                        best  = {uint32_t(i / 3), {p.x(), p.y(), p.z()}};
                    }
                }
        }
        sc_mesh_clear(&mesh);
        return best;
    }
    json call(const std::function<sc_status(char **, sc_error *)> &function) { return engine.json(function); }
    json find(size_t object, const Vec3d &point, double distance = 0.5)
    {
        const sc_surface_hit touched = hit(object, point);
        const uint64_t       id      = project.objects()[object]["id"];
        return call([&](char **out, sc_error *error) { return sc_measuring_find_json(handle, id, &touched, distance, out, error); });
    }
    json point(const Vec3d &point)
    {
        return call([&](char **out, sc_error *error) { return sc_measuring_point_json(handle, point.data(), out, error); });
    }
    json measure(const json &a, const json &b)
    {
        return call([&](char **out, sc_error *error) { return sc_measuring_result_json(handle, a["id"], b["id"], out, error); });
    }
    double distance(const json &a, const json &b) { return measure(a, b)["distance"]["value"]; }

    TempFolder    folder;
    Engine        engine;
    Project       project;
    sc_measuring *handle = nullptr;
};

static Vec3d vec(const json &point) { return Vec3d(point[0], point[1], point[2]); }

static bool near(const json &point, const Vec3d &expected) { return (vec(point) - expected).norm() < 1e-3; }

// The corner of the cube where x, y and z are largest is at 138, 138, 20.
TEST_CASE("Measuring finds corners, edges, circles and flat surfaces", "[measure]")
{
    Measuring m;
    const json corner = m.find(1, {137.9, 138, 20}), edge = m.find(1, {128, 137.8, 20}), side = m.find(1, {128, 130, 20});
    CHECK(corner["type"] == "point");
    CHECK(near(corner["point"], {138, 138, 20}));
    CHECK(edge["type"] == "edge");
    CHECK((near(edge["from"], {138, 138, 20}) || near(edge["to"], {138, 138, 20})));
    CHECK((near(edge["from"], {118, 138, 20}) || near(edge["to"], {118, 138, 20})));
    CHECK(edge["center"].is_null());
    CHECK(side["type"] == "plane");
    CHECK(near(side["normal"], {0, 0, 1}));
    CHECK(vec(side["point"]).z() == Approx(20));

    const json circle = m.find(0, {137.8, 128, 5});
    CHECK(circle["type"] == "circle");
    CHECK(near(circle["center"], {128, 128, 5}));
    CHECK(circle["radius"].get<double>() == Approx(10).margin(0.001));
    CHECK(std::abs(circle["normal"][2].get<double>()) == Approx(1));

    // The distance a person can be off.
    CHECK(m.find(1, {128, 136, 20})["type"] == "plane");
    CHECK(m.find(1, {128, 136, 20}, 3)["type"] == "edge");
    CHECK(m.find(1, {138, 138, 20}, 0)["type"] == "plane");
}

TEST_CASE("Measuring between two things on the plate", "[measure]")
{
    Measuring  m;
    const json top = m.find(1, {128, 130, 20}), bottom = m.find(1, {128, 130, 0}), side = m.find(1, {138, 128, 10});
    const json corner = m.find(1, {138, 138, 20}), opposite = m.find(1, {118, 118, 0}), circle = m.find(0, {137.8, 128, 5});

    const json height = m.measure(top, bottom);
    CHECK(height["distance"]["value"].get<double>() == Approx(20));
    CHECK(std::abs(vec(height["distance"]["to"]).z() - vec(height["distance"]["from"]).z()) == Approx(20));
    CHECK(height["direct"].is_null());
    CHECK(height["angle"].is_null());

    CHECK(m.distance(corner, opposite) == Approx(20 * std::sqrt(3)));
    CHECK(m.distance(corner, bottom) == Approx(20));
    CHECK(m.distance(circle, m.point({128, 128, 15})) == Approx(10).margin(0.001));
    CHECK(near(m.measure(corner, opposite)["distance"]["from"], {138, 138, 20}));
    CHECK(near(m.measure(opposite, corner)["distance"]["from"], {118, 118, 0}));
    CHECK(m.distance(corner, corner) == 0);
    // From the line of the circle to the surface 15 mm above it.
    CHECK(m.distance(circle, top) == Approx(15).margin(0.001));

    const json angle = m.measure(top, side)["angle"];
    CHECK(angle["degrees"].get<double>() == Approx(90));
    const Vec3d centre = vec(angle["center"]), from = vec(angle["from"]) - centre, to = vec(angle["to"]) - centre;
    CHECK(from.norm() > 0);
    CHECK(from.norm() == Approx(to.norm()));
    CHECK(from.dot(to) == Approx(0).margin(1e-6));
    CHECK(centre.x() == Approx(138));
    CHECK(centre.z() == Approx(20));

    // Beside the end of an edge: at a right angle to its line, and to its end.
    const json edge = m.find(1, {128, 138, 20}), beside = m.measure(m.point({141, 142, 20}), edge);
    CHECK(beside["distance"]["value"].get<double>() == Approx(4));
    CHECK(beside["direct"]["value"].get<double>() == Approx(5));
    const json next_to = m.measure(m.point({128, 142, 20}), edge);
    CHECK(next_to["distance"]["value"].get<double>() == Approx(4));
    CHECK(next_to["direct"].is_null());
    // Parallel edges have no angle.
    CHECK(m.measure(edge, m.find(1, {128, 118, 20}))["angle"].is_null());
    CHECK(m.distance(edge, m.find(1, {128, 118, 20})) == Approx(20));
}

TEST_CASE("Measuring follows how an object stands", "[measure]")
{
    Measuring    m;
    const json   before    = m.find(1, {128, 130, 20});
    sc_placement placement = m.project.placement(1);
    placement.position[0]  = 60;
    placement.scale[2]     = 2;
    REQUIRE(m.project.place(placement, 1) == SC_OK);
    const json top = m.find(1, {60, 130, 40});
    CHECK(vec(top["point"]).z() == Approx(40));
    CHECK(near(m.find(1, {70, 138, 40})["point"], {70, 138, 40}));
    CHECK(m.distance(top, m.find(1, {60, 130, 0})) == Approx(40));
    // What was found before stays where it was.
    CHECK(m.distance(top, before) == Approx(20));

    // A circle that is scaled along one axis is none any more, and 45 degrees are 45 degrees.
    placement          = m.project.placement(0);
    placement.scale[0] = 2;
    REQUIRE(m.project.place(placement, 0) == SC_OK);
    CHECK(m.find(0, {128, 137.8, 5})["type"] != "circle");
    placement             = m.project.placement(1);
    placement.rotation[0] = 45;
    REQUIRE(m.project.place(placement, 1) == SC_OK);
    const json bed  = m.find(0, {128, 128, 0}); // the cylinder's lower side
    double     least = 90;
    for (double y : {100., 160.}) {
        const json side = m.find(1, {60, y, 30}, 0), angle = m.measure(bed, side)["angle"];
        REQUIRE(angle.is_object());
        least = std::min(least, std::abs(angle["degrees"].get<double>() - 90));
    }
    CHECK(least == Approx(45).margin(0.01));
}

TEST_CASE("The surface that is measured", "[measure]")
{
    Measuring m;
    for (const auto &[found, area] : {std::pair(m.find(1, {128, 130, 20}), 400.), {m.find(0, {128, 128, 5}), 100 * PI}, {m.find(1, {138, 138, 20}), 0.}}) {
        sc_mesh mesh = {};
        REQUIRE(sc_measuring_surface(m.handle, found["id"], &mesh, m.engine.error.out()) == SC_OK);
        double sum = 0;
        for (size_t i = 0; i < mesh.index_count; i += 3) {
            const auto corner = [&](int k) { return Vec3f(Eigen::Map<const Vec3f>(mesh.positions + 3 * mesh.indices[i + k])); };
            sum += (corner(1) - corner(0)).cross(corner(2) - corner(0)).norm() / 2;
            CHECK(corner(0).z() == Approx(vec(found["point"]).z()));
        }
        CHECK(sum == Approx(area).epsilon(0.001));
        sc_mesh_clear(&mesh);
    }
}

TEST_CASE("Everything that is found can be measured", "[measure]")
{
    Measuring         m;
    std::vector<json> found;
    for (const Vec3d &point : {Vec3d(138, 138, 20), {128, 138, 20}, {138, 128, 20}, {138, 138, 10}, {128, 128, 20}, {128, 128, 0}, {138, 128, 10}})
        found.push_back(m.find(1, point));
    for (const Vec3d &point : {Vec3d(138, 128, 5), {138, 128, 0}, {128, 128, 5}, {128, 128, 0}, {138, 128, 2.5}})
        found.push_back(m.find(0, point));
    found.push_back(m.point({0, 0, 0}));
    for (const json &a : found)
        for (const json &b : found) {
            INFO(a << b);
            const json result = m.measure(a, b);
            CHECK((result["distance"].is_object() || result["angle"].is_object()));
            CHECK((result["distance"].is_object() || result["direct"].is_null()));
            CHECK(result.dump().find("[null") == std::string::npos); // a number that is not finite
        }
}

TEST_CASE("Measuring checks what it gets", "[measure]")
{
    Measuring            m;
    const uint64_t       id    = m.project.objects()[1]["id"];
    const float          nan   = std::numeric_limits<float>::quiet_NaN();
    const sc_surface_hit good  = {0, {128, 128, 0}}, no_triangle = {12, {128, 128, 0}}, no_point = {0, {nan, 128, 0}};
    char                *out   = nullptr;
    sc_error            *error = m.engine.error.out();
    CHECK(sc_measuring_find_json(m.handle, id, &no_triangle, 1, &out, error) == SC_INVALID_ARGUMENT);
    CHECK(sc_measuring_find_json(m.handle, id, &no_point, 1, &out, error) == SC_INVALID_ARGUMENT);
    CHECK(sc_measuring_find_json(m.handle, id, &good, -1, &out, error) == SC_INVALID_ARGUMENT);
    CHECK(sc_measuring_find_json(m.handle, id, &good, nan, &out, error) == SC_INVALID_ARGUMENT);
    CHECK(sc_measuring_find_json(m.handle, id + 1000, &good, 1, &out, error) == SC_INVALID_ARGUMENT);
    const double nowhere[3] = {0, 0, std::numeric_limits<double>::infinity()};
    CHECK(sc_measuring_point_json(m.handle, nowhere, &out, error) == SC_INVALID_ARGUMENT);
    const uint64_t known = m.point({1, 2, 3})["id"];
    CHECK(sc_measuring_result_json(m.handle, known, known + 1, &out, error) == SC_INVALID_ARGUMENT);
    CHECK(sc_measuring_result_json(m.handle, 0, known, &out, error) == SC_INVALID_ARGUMENT);
    sc_mesh mesh = {};
    CHECK(sc_measuring_surface(m.handle, known + 1, &mesh, error) == SC_INVALID_ARGUMENT);
    CHECK(out == nullptr);
}

TEST_CASE("Measuring between the parts of an object", "[measure]")
{
    Measuring m;
    // The cube of 20 mm stands at 128, 128. What is not printed cannot be touched.
    add_box(model_of(m.project, 1), ModelVolumeType::PARAMETER_MODIFIER, {30, 30, 5});
    add_box(model_of(m.project, 1), ModelVolumeType::MODEL_PART, {4, 4, 8}, {18, 0, 0});
    const json top = m.find(1, {128, 129, 20}), small = m.find(1, {146, 128.5, 14}), side = m.find(1, {144, 128.5, 10});
    REQUIRE(small["type"] == "plane");
    CHECK(small["point"][2].get<double>() == Approx(14));
    CHECK(m.distance(top, small) == Approx(6));
    CHECK(m.distance(m.find(1, {138, 128.5, 10}), side) == Approx(6));
    sc_mesh surface = {};
    REQUIRE(sc_measuring_surface(m.handle, small["id"], &surface, m.engine.error.out()) == SC_OK);
    CHECK(surface.index_count == 6);
    for (size_t i = 0; i < surface.vertex_count; ++i)
        CHECK(std::abs(surface.positions[3 * i] - 146) < 2.01);
    sc_mesh_clear(&surface);
}
