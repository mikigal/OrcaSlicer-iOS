#include "parts.hpp"

#include <libslic3r/Model.hpp>

#include <catch2/catch_approx.hpp>
#include <catch2/catch_test_macros.hpp>

#include <cmath>
#include <limits>
#include <set>

using Catch::Approx;
using nlohmann::json;
using Slic3r::Vec3f;

static std::string cube() { return std::string(FIXTURES_DIR) + "/Models/cube-20mm.stl"; }

struct Mesh
{
    sc_mesh raw = {};
    ~Mesh() { sc_mesh_clear(&raw); }

    size_t triangles() const { return raw.index_count / 3; }
    Vec3f  corner(size_t triangle, int corner) const
    {
        const float *p = raw.positions + 3 * raw.indices[3 * triangle + corner];
        return {p[0], p[1], p[2]};
    }
    Vec3f normal(size_t triangle) const
    {
        return (corner(triangle, 1) - corner(triangle, 0)).cross(corner(triangle, 2) - corner(triangle, 0));
    }
    double area() const
    {
        double sum = 0;
        for (size_t i = 0; i < triangles(); ++i)
            sum += normal(i).norm() / 2;
        return sum;
    }
};

// A painting of the first object.
struct Painting
{
    Painting(Project &project, sc_paint_kind kind) : project(project), object(project.objects()[0]["id"])
    {
        REQUIRE(sc_painting_open(project.handle, object, kind, &handle, error.out()) == SC_OK);
    }
    ~Painting() { sc_painting_destroy(handle); }

    // What a person touches who looks from `eye` in this direction.
    sc_surface_hit touch(Vec3f eye, Vec3f direction)
    {
        Mesh mesh;
        REQUIRE(sc_project_object_mesh(project.handle, object, &mesh.raw, error.out()) == SC_OK);
        sc_surface_hit hit     = {std::numeric_limits<uint32_t>::max(), {}};
        float        nearest = std::numeric_limits<float>::max();
        for (size_t i = 0; i < mesh.triangles(); ++i) {
            const Vec3f a = mesh.corner(i, 0), ab = mesh.corner(i, 1) - a, ac = mesh.corner(i, 2) - a, p = direction.cross(ac);
            const float d = ab.dot(p);
            if (std::abs(d) < 1e-9f)
                continue;
            const Vec3f t = eye - a, q = t.cross(ab);
            const float u = t.dot(p) / d, v = direction.dot(q) / d, distance = ac.dot(q) / d;
            if (u < -1e-5f || v < -1e-5f || u + v > 1.00001f || distance <= 0 || distance >= nearest)
                continue;
            nearest         = distance;
            const Vec3f at  = eye + distance * direction;
            hit             = {uint32_t(i), {at.x(), at.y(), at.z()}};
        }
        REQUIRE(hit.triangle != std::numeric_limits<uint32_t>::max());
        return hit;
    }
    // From above, relative to the middle of the plate.
    sc_surface_hit from_above(float x, float y) { return touch({128 + x, 128 + y, 500}, {0, 0, -1}); }

    sc_status stroke(const sc_brush &brush, const std::vector<sc_surface_hit> &hits)
    {
        return sc_painting_stroke(handle, &brush, hits.data(), hits.size(), error.out());
    }
    double area(int value)
    {
        Mesh mesh;
        REQUIRE(sc_painting_mesh(handle, value, &mesh.raw, error.out()) == SC_OK);
        return mesh.area();
    }
    bool apply()
    {
        bool changed = false;
        REQUIRE(sc_painting_apply(handle, &changed, error.out()) == SC_OK);
        return changed;
    }

    Project     &project;
    uint64_t     object;
    sc_painting *handle = nullptr;
    ErrorInfo    error;
};

static sc_brush brush(sc_brush_shape shape, int value)
{
    sc_brush brush = {};
    brush.shape    = shape;
    brush.value    = value;
    brush.radius   = 3;
    brush.height   = 4;
    brush.angle    = 30;
    brush.camera[0] = brush.camera[1] = 128;
    brush.camera[2]                   = 500;
    return brush;
}

TEST_CASE("Brushes paint the surface they touch", "[painting]")
{
    Engine       engine;
    Project      project(engine, {cube()}); // 2400 mm² around, 400 on each side
    Painting     painting(project, SC_PAINT_SUPPORTS);
    const double circle = M_PI * 9;

    CHECK(painting.area(0) == Approx(2400));
    CHECK(painting.area(1) == 0);

    SECTION("a sphere")
    {
        REQUIRE(painting.stroke(brush(SC_BRUSH_SPHERE, 1), {painting.from_above(0, 0)}) == SC_OK);
        CHECK(painting.area(1) == Approx(circle).epsilon(0.03));
        CHECK(painting.area(0) == Approx(2400 - circle).epsilon(0.001));
        CHECK(painting.area(2) == 0);
    }
    SECTION("a sphere paints around an edge, and a circle only what a person sees")
    {
        const sc_surface_hit edge = painting.from_above(9.5f, 0);
        REQUIRE(painting.stroke(brush(SC_BRUSH_CIRCLE, 2), {edge}) == SC_OK);
        const double seen = painting.area(2);
        CHECK(seen < circle * 0.65);
        REQUIRE(painting.stroke(brush(SC_BRUSH_SPHERE, 2), {edge}) == SC_OK);
        CHECK(painting.area(2) > seen + 10);
    }
    SECTION("a line between points that follow each other")
    {
        const std::vector<sc_surface_hit> hits = {painting.from_above(-5, 0), painting.from_above(5, 0)};
        REQUIRE(painting.stroke(brush(SC_BRUSH_CIRCLE, 1), {hits[0]}) == SC_OK);
        REQUIRE(painting.stroke(brush(SC_BRUSH_CIRCLE, 1), {hits[1]}) == SC_OK);
        CHECK(painting.area(1) == Approx(2 * circle).epsilon(0.03));
        REQUIRE(painting.stroke(brush(SC_BRUSH_CIRCLE, 1), hits) == SC_OK);
        CHECK(painting.area(1) == Approx(circle + 10 * 6).epsilon(0.03));
    }
    SECTION("the same point twice, as from a finger that rests")
    {
        const sc_surface_hit hit = painting.from_above(0, 0);
        REQUIRE(painting.stroke(brush(SC_BRUSH_SPHERE, 1), {hit, hit, hit}) == SC_OK);
        CHECK(painting.area(1) == Approx(circle).epsilon(0.03));
    }
    SECTION("one triangle")
    {
        REQUIRE(painting.stroke(brush(SC_BRUSH_TRIANGLE, 1), {painting.from_above(1, 3)}) == SC_OK);
        CHECK(painting.area(1) == Approx(200));
    }
    SECTION("up to sharp edges, or everywhere")
    {
        REQUIRE(painting.stroke(brush(SC_BRUSH_FILL, 1), {painting.from_above(1, 3)}) == SC_OK);
        CHECK(painting.area(1) == Approx(400));
        sc_brush all = brush(SC_BRUSH_FILL, 1);
        all.angle    = 180;
        REQUIRE(painting.stroke(all, {painting.from_above(1, 3)}) == SC_OK);
        CHECK(painting.area(1) == Approx(2400));
    }
    SECTION("a band around the object")
    {
        const sc_surface_hit side = painting.touch({500, 128, 8}, {-1, 0, 0});
        REQUIRE(painting.stroke(brush(SC_BRUSH_HEIGHT, 1), {side}) == SC_OK);
        CHECK(painting.area(1) == Approx(4 * 20 * 4).epsilon(0.03));
    }
    SECTION("painting is taken away with 0, and all at once")
    {
        REQUIRE(painting.stroke(brush(SC_BRUSH_FILL, 1), {painting.from_above(0, 0)}) == SC_OK);
        REQUIRE(painting.stroke(brush(SC_BRUSH_CIRCLE, 0), {painting.from_above(0, 0)}) == SC_OK);
        CHECK(painting.area(1) == Approx(400 - circle).epsilon(0.01));
        REQUIRE(sc_painting_clear(painting.handle, painting.error.out()) == SC_OK);
        CHECK(painting.area(1) == 0);
        CHECK(painting.area(0) == Approx(2400));
    }
    SECTION("only what hangs over")
    {
        sc_brush overhangs  = brush(SC_BRUSH_HEIGHT, 1);
        overhangs.height    = 100;
        overhangs.overhangs = 45;
        sc_surface_hit low    = painting.touch({500, 128, 0.01f}, {-1, 0, 0});
        low.point[2]        = -1;
        REQUIRE(painting.stroke(overhangs, {low}) == SC_OK);
        CHECK(painting.area(1) == Approx(400)); // the bottom
    }
}

TEST_CASE("A brush keeps its size on an object that is scaled and turned", "[painting]")
{
    Engine       engine;
    Project      project(engine, {cube()});
    sc_placement placement = project.placement();
    placement.scale[0]     = 3;
    placement.rotation[2]  = 30;
    REQUIRE(project.place(placement) == SC_OK);

    Painting painting(project, SC_PAINT_SEAM);
    REQUIRE(painting.stroke(brush(SC_BRUSH_CIRCLE, 1), {painting.from_above(0, 0)}) == SC_OK);
    CHECK(painting.area(1) == Approx(M_PI * 9).epsilon(0.03));

    // The object can be placed while it is painted.
    placement.position[0] += 20;
    REQUIRE(project.place(placement) == SC_OK);
    REQUIRE(painting.stroke(brush(SC_BRUSH_CIRCLE, 1), {painting.from_above(20, 0)}) == SC_OK);
    CHECK(painting.area(1) == Approx(M_PI * 9).epsilon(0.03));
}

TEST_CASE("Painting reaches the project when it is applied", "[painting]")
{
    Engine  engine;
    Project project(engine, {cube()});
    CHECK(project.objects()[0]["painted"] == json::array());
    {
        Painting painting(project, SC_PAINT_SEAM);
        CHECK_FALSE(painting.apply());
        REQUIRE(painting.stroke(brush(SC_BRUSH_SPHERE, 2), {painting.from_above(0, 0)}) == SC_OK);
        CHECK(project.objects()[0]["painted"] == json::array());
        CHECK(painting.apply());
        CHECK_FALSE(painting.apply());
    }
    CHECK(project.objects()[0]["painted"] == json::array({"seam"}));
    CHECK(Painting(project, SC_PAINT_SUPPORTS).area(2) == 0);

    Painting again(project, SC_PAINT_SEAM);
    CHECK(again.area(2) == Approx(M_PI * 9).epsilon(0.03));

    SECTION("and is saved with it")
    {
        const std::string file = (engine.folder.path / "painted.3mf").string();
        REQUIRE(sc_project_export_3mf(project.handle, file.c_str(), nullptr, engine.error.out()) == SC_OK);
        const Slic3r::Model saved = Slic3r::Model::read_from_file(file, nullptr, nullptr, Slic3r::LoadStrategy::LoadModel);
        const auto         &part  = *saved.objects.at(0)->volumes.at(0);
        CHECK(part.seam_facets.has_facets(part, Slic3r::EnforcerBlockerType::BLOCKER));
        CHECK(part.supported_facets.empty());
    }
    SECTION("and can be taken away again")
    {
        REQUIRE(sc_painting_clear(again.handle, again.error.out()) == SC_OK);
        CHECK(again.apply());
        CHECK(project.objects()[0]["painted"] == json::array());
    }
}

// The length of filament on lines of this kind, per layer height.
static double printed(const std::string &gcode, const std::string &type)
{
    double length = 0;
    bool   counts = false;
    size_t start  = 0;
    while (start < gcode.size()) {
        const size_t      end  = std::min(gcode.find('\n', start), gcode.size());
        const std::string line = gcode.substr(start, end - start);
        start                  = end + 1;
        if (line.rfind("; FEATURE: ", 0) == 0)
            counts = line.substr(11) == type;
        else if (const size_t e = line.find(" E"); counts && line.rfind("G1 ", 0) == 0 && e != std::string::npos)
            length += std::max(0., std::atof(line.c_str() + e + 2));
    }
    return length;
}

static std::string sliced(Project &project)
{
    Slice           slice(project);
    const sc_status status = slice.wait();
    INFO(project.engine.error.message());
    REQUIRE(status == SC_OK);
    return slice.gcode();
}

TEST_CASE("Painted supports are printed", "[painting][slow]")
{
    Engine engine;
    REQUIRE(engine.set(SC_PRESET_PROCESS, "enable_support", "1") == SC_OK);
    REQUIRE(engine.set(SC_PRESET_PROCESS, "support_type", "normal(manual)") == SC_OK);
    Project project(engine, {model("bridge.obj")});
    CHECK(printed(sliced(project), "Support") == 0);

    Painting           painting(project, SC_PAINT_SUPPORTS);
    const sc_surface_hit below = painting.touch({128, 128, 0.1f}, {0, 0, 1}); // the underside of the bridge
    REQUIRE(painting.stroke(brush(SC_BRUSH_FILL, 1), {below}) == SC_OK);
    REQUIRE(painting.apply());
    const double wanted = printed(sliced(project), "Support");
    CHECK(wanted > 10);

    REQUIRE(engine.set(SC_PRESET_PROCESS, "support_type", "normal(auto)") == SC_OK);
    REQUIRE(painting.stroke(brush(SC_BRUSH_FILL, 2), {below}) == SC_OK);
    REQUIRE(painting.apply());
    CHECK(printed(sliced(project), "Support") == 0);
}

TEST_CASE("Painted filaments are printed", "[painting][slow]")
{
    Engine            engine;
    const std::string pla = engine.selection()["filaments"][0];
    REQUIRE(engine.select(SC_PRESET_FILAMENT, pla.c_str(), 1) == SC_OK);
    Project project(engine, {cube()});
    {
        Painting painting(project, SC_PAINT_FILAMENTS);
        REQUIRE(painting.stroke(brush(SC_BRUSH_FILL, 2), {painting.touch({500, 128, 10}, {-1, 0, 0})}) == SC_OK);
        REQUIRE(painting.apply());

        // Filling stops where another colour begins, and a slot has to exist.
        sc_brush all = brush(SC_BRUSH_FILL, 1);
        all.angle    = 180;
        REQUIRE(painting.stroke(all, {painting.from_above(0, 0)}) == SC_OK);
        CHECK(painting.area(2) == Approx(400));
        CHECK(painting.area(1) == Approx(2000));
        CHECK(painting.stroke(brush(SC_BRUSH_FILL, 3), {painting.from_above(0, 0)}) == SC_INVALID_ARGUMENT);
    }
    Slice slice(project);
    REQUIRE(slice.wait() == SC_OK);
    std::set<int> slots;
    const json    summary = slice.summary();
    for (const json &filament : summary["filaments"])
        slots.insert(int(filament["slot"]));
    CHECK(slots == std::set<int>{0, 1});
}

TEST_CASE("Painting the parts of an object", "[painting]")
{
    Engine  engine;
    Project project(engine, {cube()});
    // What is not printed cannot be touched.
    add_box(model_of(project), ModelVolumeType::PARAMETER_MODIFIER, {30, 30, 5});
    add_box(model_of(project), ModelVolumeType::MODEL_PART, {4, 4, 8}, {18, 0, 0});
    Painting painting(project, SC_PAINT_SEAM);
    REQUIRE(painting.stroke(brush(SC_BRUSH_FILL, 1), {painting.from_above(18, 0)}) == SC_OK);
    CHECK(painting.area(1) == Approx(16));
    REQUIRE(painting.stroke(brush(SC_BRUSH_FILL, 2), {painting.from_above(0, 0)}) == SC_OK);
    CHECK(painting.area(1) == Approx(16));
    CHECK(painting.area(2) == Approx(400));
    REQUIRE(painting.apply());
    const ModelObject &object = model_of(project);
    CHECK(!object.volumes[0]->seam_facets.empty());
    CHECK(object.volumes[1]->seam_facets.empty());
    CHECK(!object.volumes[2]->seam_facets.empty());
    CHECK(Painting(project, SC_PAINT_SEAM).area(1) == Approx(16));
}

TEST_CASE("A removed filament ends its painting", "[painting]")
{
    Engine            engine;
    const std::string pla = engine.selection()["filaments"][0];
    REQUIRE(engine.select(SC_PRESET_FILAMENT, pla.c_str(), 1) == SC_OK);
    Project  project(engine, {cube()});
    Painting painting(project, SC_PAINT_FILAMENTS), seam(project, SC_PAINT_SEAM);
    const sc_brush fill = brush(SC_BRUSH_FILL, 2);
    REQUIRE(painting.stroke(fill, {painting.from_above(0, 0)}) == SC_OK);
    REQUIRE(painting.apply());
    // One more changes nothing.
    REQUIRE(engine.select(SC_PRESET_FILAMENT, pla.c_str(), 2) == SC_OK);
    CHECK(painting.stroke(fill, {painting.from_above(0, 0)}) == SC_OK);

    // The values mean other filaments now, also when there are three again.
    REQUIRE(sc_filament_remove(engine.handle, 0, engine.error.out()) == SC_OK);
    CHECK(sc_painting_apply(painting.handle, nullptr, painting.error.out()) == SC_INVALID_ARGUMENT);
    CHECK(sc_painting_apply(seam.handle, nullptr, seam.error.out()) == SC_OK);
    CHECK(Painting(project, SC_PAINT_FILAMENTS).area(1) == Approx(400));
    REQUIRE(engine.select(SC_PRESET_FILAMENT, pla.c_str(), 2) == SC_OK);
    CHECK(sc_painting_apply(painting.handle, nullptr, painting.error.out()) == SC_INVALID_ARGUMENT);
}

TEST_CASE("A painted seam and fuzzy skin change the walls", "[painting][slow]")
{
    Engine            engine;
    Project           project(engine, {cube()});
    const auto        walls  = [](const std::string &gcode) { return gcode.substr(0, gcode.find("; EXECUTABLE_BLOCK_END")); };
    const std::string before = walls(sliced(project));
    for (const sc_paint_kind kind : {SC_PAINT_SEAM, SC_PAINT_FUZZY_SKIN}) {
        Painting           painting(project, kind);
        const sc_surface_hit side = painting.touch({128, 500, 10}, {0, -1, 0});
        REQUIRE(painting.stroke(brush(SC_BRUSH_FILL, 1), {side}) == SC_OK);
        REQUIRE(painting.apply());
        CHECK(walls(sliced(project)) != before);
        REQUIRE(sc_painting_clear(painting.handle, painting.error.out()) == SC_OK);
        REQUIRE(painting.apply());
        CHECK(printed(sliced(project), "Outer wall") == Approx(printed(before, "Outer wall")));
    }
}

TEST_CASE("Painting refuses what it cannot do", "[painting][errors]")
{
    Engine   engine;
    Project  project(engine, {cube(), cube()});
    Painting painting(project, SC_PAINT_FUZZY_SKIN);

    sc_painting *none = nullptr;
    CHECK(sc_painting_open(project.handle, 999999, SC_PAINT_SEAM, &none, painting.error.out()) == SC_INVALID_ARGUMENT);
    CHECK(sc_painting_open(project.handle, painting.object, sc_paint_kind(4), &none, painting.error.out()) == SC_INVALID_ARGUMENT);
    CHECK(none == nullptr);

    const sc_surface_hit hit     = painting.from_above(0, 0);
    const auto         refused = [&](const std::function<void(sc_brush &, sc_surface_hit &)> &change) {
        sc_brush     with = brush(SC_BRUSH_CIRCLE, 1);
        sc_surface_hit at   = hit;
        change(with, at);
        return painting.stroke(with, {hit, at}) == SC_INVALID_ARGUMENT;
    };
    CHECK(refused([](auto &brush, auto &) { brush.value = 2; })); // there is only one kind of fuzzy skin
    CHECK(refused([](auto &brush, auto &) { brush.value = -1; }));
    CHECK(refused([](auto &brush, auto &) { brush.shape = sc_brush_shape(5); }));
    CHECK(refused([](auto &brush, auto &) { brush.radius = 0; }));
    CHECK(refused([](auto &brush, auto &) { brush.radius = NAN; }));
    CHECK(refused([](auto &brush, auto &) { brush.camera[1] = INFINITY; }));
    CHECK(refused([](auto &brush, auto &) { brush.overhangs = 91; }));
    CHECK(refused([](auto &brush, auto &) { brush.shape = SC_BRUSH_FILL, brush.angle = -1; }));
    CHECK(refused([](auto &brush, auto &) { brush.shape = SC_BRUSH_HEIGHT, brush.height = 0; }));
    CHECK(refused([](auto &, auto &hit) { hit.triangle = 12; }));
    CHECK(refused([](auto &, auto &hit) { hit.point[2] = NAN; }));
    CHECK(painting.area(1) == 0); // also not at the first point
    Mesh mesh;
    CHECK(sc_painting_mesh(painting.handle, 2, &mesh.raw, painting.error.out()) == SC_INVALID_ARGUMENT);

    REQUIRE(painting.stroke(brush(SC_BRUSH_SPHERE, 1), {}) == SC_OK); // nothing to do
    REQUIRE(sc_project_remove_object(project.handle, painting.object, painting.error.out()) == SC_OK);
    CHECK(painting.stroke(brush(SC_BRUSH_SPHERE, 1), {hit}) == SC_INVALID_ARGUMENT);
    CHECK(sc_painting_apply(painting.handle, nullptr, painting.error.out()) == SC_INVALID_ARGUMENT);
}
