#include "mesh.hpp"
#include "parts.hpp"

#include <libslic3r/CutUtils.hpp>
#include <libslic3r/Geometry.hpp>

#include <catch2/generators/catch_generators.hpp>

using Catch::Approx;
using nlohmann::json;

static sc_cut horizontal(double z)
{
    sc_cut cut = {};
    cut.point[2] = z;
    cut.normal[2] = 1;
    cut.upper = cut.lower = SC_CUT_KEEP;
    return cut;
}

static sc_cut inclined(const Slic3r::Vec3d &point, const Slic3r::Vec3d &normal)
{
    sc_cut cut = horizontal(0);
    for (int axis = 0; axis < 3; ++axis) {
        cut.point[axis]  = point[axis];
        cut.normal[axis] = normal[axis];
    }
    return cut;
}

static json cut(Project &project, uint64_t id, const sc_cut &options)
{
    return project.engine.json([&](char **out, sc_error *error) { return sc_project_cut(project.handle, id, &options, out, error); });
}

static json check(Project &project, uint64_t id, const sc_cut &options)
{
    return project.engine.json([&](char **out, sc_error *error) { return sc_project_cut_check_json(project.handle, id, &options, out, error); });
}

static sc_connector pin(double x, double y, sc_connector_type type = SC_CONNECTOR_PLUG, sc_connector_shape shape = SC_CONNECTOR_CIRCLE)
{
    sc_connector connector       = {};
    connector.position[0]        = x;
    connector.position[1]        = y;
    connector.position[2]        = 10;
    connector.type               = type;
    connector.shape              = shape;
    connector.diameter           = 6;
    connector.depth              = 4;
    connector.diameter_tolerance = 0.4;
    connector.depth_tolerance    = 0.5;
    return connector;
}

static uint64_t first_id(Project &project) { return project.objects().at(0)["id"]; }

static const Slic3r::ModelObject &object(Project &project, const json &id) { return core::find_object(*project.handle, id); }

static indexed_triangle_set half_space_part(const indexed_triangle_set &mesh, const sc_cut &options, double side)
{
    indexed_triangle_set part;
    const Slic3r::Vec3d  normal(options.normal[0], options.normal[1], options.normal[2]), point(options.point[0], options.point[1], options.point[2]);
    for (const stl_vertex &vertex : mesh.vertices)
        if (side * normal.dot(vertex.cast<double>() - point) > 1e-3)
            part.vertices.push_back(vertex);
    return part;
}

static Box extent(const indexed_triangle_set &mesh)
{
    Box box{{1e9, 1e9, 1e9}, {-1e9, -1e9, -1e9}};
    for (const stl_vertex &vertex : mesh.vertices)
        for (int axis = 0; axis < 3; ++axis) {
            box.min[axis] = std::min(box.min[axis], double(vertex[axis]));
            box.max[axis] = std::max(box.max[axis], double(vertex[axis]));
        }
    return box;
}

static void check_box(const Box &box, const std::array<double, 3> &min, const std::array<double, 3> &max, double margin = 1e-3)
{
    for (int axis = 0; axis < 3; ++axis) {
        CAPTURE(axis);
        CHECK(box.min[axis] == Approx(min[axis]).margin(margin));
        CHECK(box.max[axis] == Approx(max[axis]).margin(margin));
    }
}

static size_t open_edges(const indexed_triangle_set &mesh) { return Slic3r::its_num_open_edges(mesh); }

// The engine's filament for the plate, in cubic millimetres.
static double printed_volume(Project &project)
{
    Slice slice(project);
    INFO(project.engine.error.message());
    REQUIRE(slice.wait() == SC_OK);
    const json summary = slice.summary();
    double     length  = 0;
    for (const json &filament : summary["filaments"])
        length += filament["length"].get<double>();
    return length * M_PI * 1.75 * 1.75 / 4;
}

// --- Halves ----------------------------------------------------------------------------------------------------------

TEST_CASE("A plane cuts an object into two", "[cut]")
{
    Engine  engine;
    Project project(engine, {model("20mm_cube.obj"), model("A.obj")});
    REQUIRE(project.place({{100, 90, 0}, {0, 0, 30}, {1, 2, 1.5}}) == SC_OK); // 30 mm high
    const json                 before = project.objects();
    const indexed_triangle_set mesh   = mesh_of(project, before[0]["id"]);

    const json result = cut(project, before[0]["id"], horizontal(10));
    const json after  = project.objects();
    REQUIRE(after.size() == 3);
    CHECK(after[0] == before[1]);
    CHECK(after[1]["id"] == result["upper"]);
    CHECK(after[2]["id"] == result["lower"]);
    CHECK(result["dowels"].empty());
    CHECK(result["open"].empty());
    const indexed_triangle_set upper = mesh_of(project, result["upper"]), lower = mesh_of(project, result["lower"]);
    for (const indexed_triangle_set &half : {upper, lower})
        CHECK(open_edges(half) == 0);
    CHECK(volume_of(upper) == Approx(20 * 40 * 20).epsilon(1e-4));
    CHECK(volume_of(lower) == Approx(20 * 40 * 10).epsilon(1e-4));

    // Both are on the plate, in the same place as before.
    const Box whole = extent(mesh);
    check_box(extent(upper), {whole.min[0], whole.min[1], 0}, {whole.max[0], whole.max[1], 20});
    check_box(extent(lower), {whole.min[0], whole.min[1], 0}, {whole.max[0], whole.max[1], 10});
    for (size_t i : {1, 2}) {
        CHECK(after[i]["name"] == before[0]["name"]);
        CHECK(after[i]["rotation"] == json({0, 0, 0})); // is in the shape now
        CHECK(after[i]["scale"] == json({1, 1, 1}));
        CHECK(after[i]["position"][2] == 0);
    }
}

TEST_CASE("Any plane cuts", "[cut]")
{
    Engine engine;
    for (const Slic3r::Vec3d &normal : {Slic3r::Vec3d(1, 2, 3), Slic3r::Vec3d(-2, 1, -0.5), Slic3r::Vec3d(0, 0, -1), Slic3r::Vec3d(1, 0, 0), Slic3r::Vec3d(0, -7, 0)}) {
        CAPTURE(normal.transpose());
        Project project(engine, {model("cube_with_hole.obj")});
        REQUIRE(project.place({{128, 128, 0}, {20, 30, 40}, {1, 1.5, 1}}) == SC_OK);
        const uint64_t             id   = first_id(project);
        const indexed_triangle_set mesh = mesh_of(project, id);
        const Box                  box  = extent(mesh);
        const sc_cut options = inclined({128, 128, (box.min[2] + box.max[2]) / 2 + 1}, normal);

        const json result = cut(project, id, options);
        REQUIRE_FALSE(result.is_null());
        const indexed_triangle_set upper = mesh_of(project, result["upper"]), lower = mesh_of(project, result["lower"]);
        CHECK(open_edges(upper) == 0);
        CHECK(open_edges(lower) == 0);
        CHECK(volume_of(upper) > 100);
        CHECK(volume_of(lower) > 100);
        CHECK(volume_of(upper) + volume_of(lower) == Approx(volume_of(mesh)).epsilon(1e-3));
        // Every corner of the whole is in the half on its side.
        for (const bool is_upper : {true, false}) {
            const indexed_triangle_set &half = is_upper ? upper : lower;
            const Box expected = extent(half_space_part(mesh, options, is_upper ? 1 : -1)), found = extent(half);
            for (int axis = 0; axis < 2; ++axis) {
                CHECK(found.min[axis] <= expected.min[axis] + 1e-3);
                CHECK(found.max[axis] >= expected.max[axis] - 1e-3);
            }
            CHECK(found.min[2] == Approx(0).margin(1e-3));
        }
    }
}

TEST_CASE("Halves are kept, turned and thrown away", "[cut]")
{
    Engine                engine;
    const Slic3r::Vec3d   normal = Slic3r::Vec3d(1, 0, 1).normalized();
    const auto            run    = [&](sc_cut_half upper, sc_cut_half lower) {
        auto project = std::make_unique<Project>(engine, std::vector<std::string>{model("20mm_cube.obj")}); // from 118 to 138
        sc_cut options = inclined({128, 128, 15}, normal);
        options.upper  = upper;
        options.lower  = lower;
        const json result = cut(*project, first_id(*project), options);
        return std::make_pair(std::move(project), result);
    };
    const double upper_volume = 20 * (15 * 15) / 2., lower_volume = 8000 - upper_volume;

    SECTION("one half")
    {
        auto [project, result] = run(SC_CUT_KEEP, SC_CUT_DISCARD);
        CHECK(result["lower"].is_null());
        REQUIRE(project->objects().size() == 1);
        CHECK(volume_of(mesh_of(*project, result["upper"])) == Approx(upper_volume).epsilon(1e-4));
        check_box(project->box(), {123, 118, 0}, {138, 138, 15});
    }
    SECTION("on the cut")
    {
        auto [project, result] = run(SC_CUT_ON_CUT, SC_CUT_ON_CUT);
        REQUIRE(project->objects().size() == 2);
        for (const char *name : {"upper", "lower"}) {
            CAPTURE(name);
            const indexed_triangle_set half = mesh_of(*project, result[name]);
            CHECK(volume_of(half) == Approx(name[0] == 'u' ? upper_volume : lower_volume).epsilon(1e-4));
            // The cut is 20 x 15 * sqrt(2) and lies on the plate now.
            indexed_triangle_set bottom;
            for (const stl_vertex &vertex : half.vertices)
                if (vertex.z() < 1e-3)
                    bottom.vertices.push_back(vertex);
            REQUIRE(bottom.vertices.size() >= 4);
            const Box face = extent(bottom);
            CHECK(face.max[0] - face.min[0] == Approx(15 * std::sqrt(2)).margin(1e-3));
            CHECK(face.max[1] - face.min[1] == Approx(20).margin(1e-3));
        }
        // They stay around the same points.
        CHECK(project->placement(0).position[0] == Approx((123 + 138) / 2.).margin(1e-3));
        CHECK(project->placement(0).position[1] == Approx(128).margin(1e-3));
        CHECK(project->placement(1).position[0] == Approx(128).margin(1e-3));
    }
    SECTION("upside down")
    {
        auto [project, result] = run(SC_CUT_FLIP, SC_CUT_FLIP);
        check_box(project->box(0), {123, 118, 0}, {138, 138, 15});
        check_box(project->box(1), {118, 118, 0}, {138, 138, 20});
        // What was the top of the upper half is its bottom now.
        double lowest_width = 0;
        for (const stl_vertex &vertex : mesh_of(*project, result["upper"]).vertices)
            if (vertex.z() < 1e-3)
                lowest_width = std::max(lowest_width, 138. - vertex.x());
        CHECK(lowest_width == Approx(15).margin(1e-3));
    }
}

// The core turns halves itself, so that they stay where they are.
TEST_CASE("Halves are turned as the engine does it", "[cut]")
{
    using namespace Slic3r;
    Engine engine;
    for (const sc_cut_half how : {SC_CUT_ON_CUT, SC_CUT_FLIP})
        for (const Vec3d &normal : {Vec3d(1, 2, 3), Vec3d(-1, 0.5, -0.3), Vec3d(0, 0, -1)}) {
            CAPTURE(how, normal.transpose());
            Project project(engine, {model("A.obj")});
            REQUIRE(project.place({{100, 90, 0}, {10, 20, 30}, {1, 2, 1}}) == SC_OK);
            ModelObject &whole = *project.handle->model.objects.front();
            ModelInstance &second = *whole.add_instance(*whole.instances.front());
            second.set_transformation(Geometry::Transformation(
                Transform3d(Geometry::translation_transform(Vec3d(200, 200, 0)) * Eigen::AngleAxisd(1., Vec3d::UnitZ()) *
                            Geometry::translation_transform(-whole.instances.front()->get_offset()) * whole.instances.front()->get_matrix())));
            const Vec3d        middle = whole.instance_bounding_box(0).center();
            sc_cut             options = inclined(middle, normal);
            options.upper = options.lower = how;
            const Transform3d matrix = Geometry::translation_transform(middle - whole.instances.front()->get_offset()) *
                                       Transform3d(Eigen::Quaterniond::FromTwoVectors(Vec3d::UnitZ(), normal));
            Cut reference(&whole, 0, matrix,
                          ModelObjectCutAttribute::KeepUpper | ModelObjectCutAttribute::KeepLower |
                              (how == SC_CUT_FLIP ? ModelObjectCutAttribute::FlipUpper : ModelObjectCutAttribute::PlaceOnCutUpper) |
                              (how == SC_CUT_FLIP ? ModelObjectCutAttribute::FlipLower : ModelObjectCutAttribute::PlaceOnCutLower));
            const ModelObjectPtrs expected = reference.perform_with_plane();
            REQUIRE(expected.size() == 2);
            const json result = cut(project, first_id(project), options);
            for (int i : {0, 1}) {
                const ModelObject &half = object(project, result[i == 0 ? "upper" : "lower"]);
                REQUIRE(half.instances.size() == 2);
                for (int instance : {0, 1}) {
                    CAPTURE(i, instance);
                    const Matrix3d wanted = expected[i]->instances[instance]->get_matrix().linear(),
                                   found  = half.instances[instance]->get_matrix().linear();
                    if (normal.z() > -0.99 || how == SC_CUT_FLIP)
                        CHECK((wanted - found).norm() < 1e-4);
                    else // straight down; then there are many ways to turn it over
                        CHECK((wanted.row(2) - found.row(2)).norm() < 1e-4);
                }
            }
        }
}

TEST_CASE("A plane that misses or only touches an object", "[cut]")
{
    Engine     engine;
    Project    project(engine, {model("20mm_cube.obj")});
    const json before = project.objects();
    for (const double z : {-5., 0., 0.005, 19.995, 20., 25.}) {
        CAPTURE(z);
        CHECK(cut(project, before[0]["id"], horizontal(z)).is_null());
        sc_cut parts   = horizontal(z);
        parts.as_parts = true;
        CHECK(cut(project, before[0]["id"], parts).is_null());
        CHECK(check(project, before[0]["id"], horizontal(z))["hits"] == false);
    }
    CHECK(project.objects() == before);
    CHECK(check(project, before[0]["id"], horizontal(0.02))["hits"] == true);
    CHECK(check(project, before[0]["id"], inclined({138, 138, 20}, {1, 1, 1}))["hits"] == false); // the corner
    CHECK(check(project, before[0]["id"], inclined({137, 138, 20}, {1, 1, 1}))["hits"] == true);
    CHECK(project.objects() == before);
}

TEST_CASE("The section that a cut would have", "[cut]")
{
    Engine  engine;
    Project project(engine, {model("cube_with_hole.obj")});
    const uint64_t id = first_id(project);
    const auto area = [](const json &line) { // above 0 when it goes round counterclockwise
        double sum = 0;
        for (size_t i = 0; i < line.size(); ++i) {
            const json &from = line[i], &to = line[(i + 1) % line.size()];
            sum += from[0].get<double>() * to[1].get<double>() - to[0].get<double>() * from[1].get<double>();
        }
        return sum / 2;
    };
    const json lines = check(project, id, horizontal(6))["section"];
    REQUIRE(lines.size() == 2);
    const json result = cut(project, id, horizontal(6));
    CHECK(area(lines[0]) > 0);
    CHECK(area(lines[1]) < 0); // the hole
    CHECK((area(lines[0]) + area(lines[1])) * 6 == Approx(volume_of(mesh_of(project, result["lower"]))).epsilon(1e-3));
    for (const json &line : lines)
        for (const json &point : line)
            CHECK(point[2].get<double>() == Approx(6));

    // A standing plane.
    Project cube(engine, {model("20mm_cube.obj")});
    const json standing = check(cube, first_id(cube), inclined({128, 0, 0}, {-3, 0, 0}))["section"];
    REQUIRE(standing.size() == 1);
    for (const json &point : standing[0]) {
        CHECK(point[0].get<double>() == Approx(128));
        CHECK(std::abs(point[1].get<double>() - 128) == Approx(10));
        CHECK(std::abs(point[2].get<double>() - 10) == Approx(10));
    }
    for (const double z : {20., 30.}) // the first only touches it
        CHECK(check(cube, first_id(cube), horizontal(z))["section"].empty());
}

TEST_CASE("A cut through a level face and through corners is clean", "[cut]")
{
    Engine engine;
    // Two steps of 10 mm; the upper one begins where the plane is.
    indexed_triangle_set steps;
    steps.vertices = {{0, 0, 0}, {20, 0, 0}, {20, 0, 10}, {10, 0, 10}, {10, 0, 20}, {0, 0, 20}, {0, 20, 0}, {20, 20, 0}, {20, 20, 10}, {10, 20, 10}, {10, 20, 20}, {0, 20, 20}};
    steps.indices  = {{0, 1, 2}, {0, 2, 3}, {0, 3, 5}, {3, 4, 5}, {7, 6, 8}, {8, 6, 9}, {9, 6, 11}, {9, 11, 10}};
    for (int i = 0; i < 6; ++i) {
        const int next = (i + 1) % 6;
        steps.indices.emplace_back(next, i, i + 6);
        steps.indices.emplace_back(next, i + 6, next + 6);
    }
    REQUIRE(open_edges(steps) == 0);
    REQUIRE(volume_of(steps) == Approx(6000));
    Project    project(engine, {write_obj(engine.folder, "steps.obj", steps)});
    const json result = cut(project, first_id(project), horizontal(10));
    REQUIRE_FALSE(result.is_null());
    CHECK(volume_of(mesh_of(project, result["upper"])) == Approx(2000).epsilon(1e-4));
    CHECK(volume_of(mesh_of(project, result["lower"])) == Approx(4000).epsilon(1e-4));
    CHECK(result["open"].empty());

    Project    cube(engine, {model("20mm_cube.obj")}); // along a diagonal
    const json halves = cut(cube, first_id(cube), inclined({128, 128, 10}, {1, 0, 1}));
    REQUIRE_FALSE(halves.is_null());
    CHECK(halves["open"].empty());
    for (const char *name : {"upper", "lower"})
        CHECK(volume_of(mesh_of(cube, halves[name])) == Approx(4000).epsilon(1e-4));
}

TEST_CASE("Two pieces in one part that touch the plane at the same corners", "[cut]")
{
    Engine engine;
    // A base of 10 mm, and a tower that goes into it. The base has a corner where the cut goes through an edge of the tower.
    indexed_triangle_set base = box(0, 0, 0, 20, 20, 10);
    base.vertices.emplace_back(5.f, 5.f, 10.f);
    const int middle = int(base.vertices.size()) - 1;
    std::vector<stl_triangle_vertex_indices> triangles;
    for (const stl_triangle_vertex_indices &triangle : base.indices) {
        const bool top = base.vertices[triangle[0]].z() > 9 && base.vertices[triangle[1]].z() > 9 && base.vertices[triangle[2]].z() > 9;
        if (!top)
            triangles.push_back(triangle);
    }
    std::vector<int> corners; // of the top, counterclockwise
    for (const Slic3r::Vec2f &corner : {Slic3r::Vec2f(0, 0), Slic3r::Vec2f(20, 0), Slic3r::Vec2f(20, 20), Slic3r::Vec2f(0, 20)})
        for (int i = 0; i < middle; ++i)
            if (base.vertices[i] == Slic3r::Vec3f(corner.x(), corner.y(), 10))
                corners.push_back(i);
    REQUIRE(corners.size() == 4);
    for (int i = 0; i < 4; ++i)
        triangles.emplace_back(corners[i], corners[(i + 1) % 4], middle);
    base.indices = triangles;
    REQUIRE(open_edges(base) == 0);
    Project    project(engine, {write_obj(engine.folder, "tower.obj", merged({base, box(5, 5, 5, 10, 10, 20)}))});
    const json result = cut(project, first_id(project), horizontal(10));
    REQUIRE_FALSE(result.is_null());
    CHECK(volume_of(mesh_of(project, result["upper"])) == Approx(10 * 10 * 15).epsilon(1e-4));
    CHECK(volume_of(mesh_of(project, result["lower"])) == Approx(20 * 20 * 10 + 10 * 10 * 5).epsilon(1e-4)); // both pieces
    CHECK(result["open"].empty());
}

TEST_CASE("Cutting a sunk object", "[cut]")
{
    Engine  engine;
    Project project(engine, {model("20mm_cube.obj")});
    REQUIRE(project.place({{128, 128, -5}, {0, 0, 0}, {1, 1, 1}}) == SC_OK);
    SECTION("above the plate")
    {
        const json result = cut(project, first_id(project), horizontal(5));
        CHECK(project.placement(0).position[2] == 0);
        CHECK(project.placement(1).position[2] == Approx(-5)); // stays sunk
    }
    SECTION("at the plate")
    {
        const json result = cut(project, first_id(project), horizontal(0));
        check_box(project.box(0), {118, 118, 0}, {138, 138, 15});
        check_box(project.box(1), {118, 118, 0}, {138, 138, 5}); // would be below the plate as a whole
    }
}

// --- Parts -----------------------------------------------------------------------------------------------------------

TEST_CASE("The halves stay together as parts", "[cut]")
{
    Engine  engine;
    Project project(engine, {model("cube_with_hole.obj")});
    REQUIRE(project.place({{100, 90, -1}, {10, 20, 30}, {1, 2, 1.5}}) == SC_OK);
    const json                 before = project.objects();
    const uint64_t             id     = before[0]["id"];
    const indexed_triangle_set mesh   = mesh_of(project, id);
    sc_cut                     options = inclined({100, 90, 12}, {1, 2, 4});
    options.as_parts                   = true;
    options.upper = options.lower = SC_CUT_DISCARD; // do not count

    const json result = cut(project, id, options);
    CHECK(result["upper"] == id);
    CHECK(result["lower"] == id);
    CHECK(result["open"].empty());
    const json after = project.objects();
    REQUIRE(after.size() == 1);
    for (const char *key : {"id", "name"})
        CHECK(after[0][key] == before[0][key]);
    CHECK(after[0]["matrix"] == before[0]["matrix"]); // so a mesh that is on the screen stays right
    for (const char *key : {"position", "rotation", "scale", "size"})
        for (int axis = 0; axis < 3; ++axis)
            CHECK(after[0][key][axis].get<double>() == Approx(before[0][key][axis].get<double>()).margin(1e-4));
    check_box(extent(mesh_of(project, id)), extent(mesh).min, extent(mesh).max);
    CHECK(volume_of(mesh_of(project, id)) == Approx(volume_of(mesh)).epsilon(1e-3));

    const Slic3r::ModelObject &whole = object(project, id);
    REQUIRE(whole.volumes.size() == 2);
    const std::string name = before[0]["name"];
    CHECK(whole.volumes[0]->name == name + "_A");
    CHECK(whole.volumes[1]->name == name + "_B");
    for (int i : {0, 1}) { // the first is the upper one
        indexed_triangle_set half = whole.volumes[i]->mesh().its;
        its_transform(half, whole.instances.front()->get_matrix() * whole.volumes[i]->get_matrix());
        CHECK(open_edges(half) == 0);
        CHECK(half_space_part(half, options, i == 0 ? -1 : 1).vertices.empty());
    }
    Slice slice(project);
    CHECK(slice.wait() == SC_OK);
}

TEST_CASE("Modifiers, settings and instances when an object is cut", "[cut]")
{
    using namespace Slic3r;
    Engine engine;
    for (const bool as_parts : {false, true}) {
        CAPTURE(as_parts);
        Project      project(engine);
        ModelObject &whole = *project.handle->model.add_object();
        whole.name         = "thing";
        whole.config.set("wall_loops", 7);
        whole.add_volume(TriangleMesh(box(0, 0, 0, 20, 20, 20)))->config.set("top_shell_layers", 9);
        whole.add_volume(TriangleMesh(box(0, 0, 15, 5, 5, 5)), ModelVolumeType::PARAMETER_MODIFIER)->name = "modifier";
        whole.add_instance()->set_offset(Vec3d(50, 60, 0));
        whole.add_instance()->set_offset(Vec3d(150, 160, 0));
        whole.instances[1]->set_rotation(Vec3d(0, 0, M_PI / 2));
        whole.cut_id.init(); // the desktop app has cut it from another object
        const uint64_t id = whole.id().id;
        sc_cut options   = horizontal(10);
        options.as_parts = as_parts;
        const sc_connector connector = pin(60, 70);
        options.connectors           = &connector;
        options.connector_count      = as_parts ? 0 : 1;
        const json result            = cut(project, id, options);
        REQUIRE_FALSE(result.is_null());
        for (const char *name : {"upper", "lower"}) {
            const ModelObject &half = object(project, result[name]);
            CHECK(half.cut_id.id().invalid()); // and would look for the other half
            CHECK(half.config.get().opt_int("wall_loops") == 7);
            CHECK(half.volumes.front()->config.get().opt_int("top_shell_layers") == 9);
            REQUIRE(half.instances.size() == 2);
            CHECK(half.instances[1]->get_offset().x() == Approx(150));
            CHECK(half.instances[1]->get_rotation().z() == Approx(M_PI / 2));
            CHECK(half.get_instance_min_z(1) == Approx(0).margin(1e-6));
            const auto modifiers = std::count_if(half.volumes.begin(), half.volumes.end(), [](const ModelVolume *volume) { return volume->is_modifier(); });
            CHECK(modifiers == (name[0] == 'u' || as_parts ? 1 : 0)); // is only in the upper half
            CHECK(half.volumes.size() == (as_parts ? 3 : name[0] == 'u' ? 3 : 2));
            // Solid parts, then holes, then modifiers, as the desktop app keeps them.
            CHECK(std::is_sorted(half.volumes.begin(), half.volumes.end(), [](const ModelVolume *a, const ModelVolume *b) { return a->type() < b->type(); }));
        }
        // No two parts have the same ID: the engine would mix them up.
        std::set<size_t> ids;
        size_t           count = 0;
        for (const ModelObject *object : project.handle->model.objects)
            for (const ModelVolume *volume : object->volumes) {
                ids.insert(volume->id().id);
                ++count;
            }
        CHECK(ids.size() == count);
    }
}

// --- Connectors ------------------------------------------------------------------------------------------------------

static Box box_of(const Slic3r::ModelObject &object, const Slic3r::ModelVolume &volume)
{
    indexed_triangle_set mesh = volume.mesh().its;
    its_transform(mesh, object.instances.front()->get_matrix() * volume.get_matrix());
    return extent(mesh);
}

TEST_CASE("A plug joins the halves", "[cut][connectors]")
{
    Engine  engine;
    Project project(engine, {model("20mm_cube.obj")});
    REQUIRE(project.place({{128, 128, 0}, {0, 0, 90}, {1, 1, 1}}) == SC_OK);
    sc_cut             options = horizontal(10);
    const sc_connector plugs[] = {pin(124, 128), pin(132, 128)};
    options.connectors         = plugs;
    options.connector_count    = 2;
    const json result          = cut(project, first_id(project), options);
    CHECK(result["open"].empty());
    CHECK(result["dowels"].empty());

    // The pins are parts of the lower half, and the holes in the upper one are a little larger.
    const Slic3r::ModelObject &upper = object(project, result["upper"]), &lower = object(project, result["lower"]);
    REQUIRE(upper.volumes.size() == 3);
    REQUIRE(lower.volumes.size() == 3);
    for (size_t i : {1, 2}) {
        CHECK(lower.volumes[i]->is_model_part());
        CHECK(lower.volumes[i]->name == "Connector-" + std::to_string(i));
        CHECK(upper.volumes[i]->is_negative_volume());
        const double x = i == 1 ? 124 : 132;
        check_box(box_of(lower, *lower.volumes[i]), {x - 3, 125, 10}, {x + 3, 131, 14}, 2e-3);
        check_box(box_of(upper, *upper.volumes[i]), {x - 3.2, 124.8, -Slic3r::CONNECTOR_HOLE_OVERLAP}, {x + 3.2, 131.2, 4.5}, 2e-3);
    }
    CHECK(project.objects()[1]["size"][2].get<double>() == Approx(14));

    // The holes are really there when the plate is sliced. Solid, to compare volumes.
    REQUIRE(engine.set(SC_PRESET_PROCESS, "sparse_infill_density", "100%") == SC_OK);
    REQUIRE(sc_project_remove_object(project.handle, result["lower"], engine.error.out()) == SC_OK);
    const double with_holes = printed_volume(project);
    Project      plain(engine, {model("20mm_cube.obj")});
    sc_cut       upper_only = horizontal(10);
    upper_only.lower        = SC_CUT_DISCARD;
    cut(plain, first_id(plain), upper_only);
    CHECK(printed_volume(plain) - with_holes == Approx(2 * M_PI * 3.2 * 3.2 * 4.5).epsilon(0.1));
}

TEST_CASE("Dowels are pins of their own", "[cut][connectors]")
{
    Engine  engine;
    Project project(engine, {model("20mm_cube.obj")});
    sc_cut             options = horizontal(10);
    const sc_connector dowels[] = {pin(124, 128, SC_CONNECTOR_DOWEL, SC_CONNECTOR_HEXAGON), pin(132, 128, SC_CONNECTOR_DOWEL)};
    options.connectors          = dowels;
    options.connector_count     = 2;
    const json result           = cut(project, first_id(project), options);
    REQUIRE(result["dowels"].size() == 2);
    CHECK(project.objects().size() == 4);
    for (size_t i : {0, 1}) {
        const json dowel = project.objects()[2 + i];
        CHECK(dowel["id"] == result["dowels"][i]);
        CHECK(dowel["size"][2].get<double>() == Approx(8)); // 4 mm into each half
        CHECK(project.placement(2 + i).position[2] == 0);
        CHECK(open_edges(mesh_of(project, dowel["id"])) == 0);
    }
    for (const char *name : {"upper", "lower"}) {
        const Slic3r::ModelObject &half = object(project, result[name]);
        REQUIRE(half.volumes.size() == 3);
        for (size_t i : {1, 2}) {
            CHECK(half.volumes[i]->is_negative_volume());
            const Box hole = box_of(half, *half.volumes[i]);
            CHECK(hole.max[2] - hole.min[2] == Approx(4 + 0.25 + Slic3r::CONNECTOR_HOLE_OVERLAP).margin(2e-3));
        }
    }
    engine.json([&](char **out, sc_error *error) { return sc_project_arrange(project.handle, nullptr, 0, nullptr, out, error); });
    CHECK(printed_volume(project) > 0);
}

TEST_CASE("All kinds of connectors in an inclined cut", "[cut][connectors]")
{
    Engine engine;
    for (int kind = 0; kind < 24; ++kind) {
        const auto type    = sc_connector_type(kind % 3);
        const auto shape   = sc_connector_shape(kind / 3 % 4);
        const bool tapered = kind >= 12;
        CAPTURE(type, shape, tapered);
        Project project(engine, {model("20mm_cube.obj")});
        REQUIRE(project.place({{100, 90, 0}, {0, 0, 30}, {2, 1.5, 1}}) == SC_OK);
        sc_cut       options   = inclined({100, 90, 10}, {1, 1, 3});
        sc_connector connector = pin(103, 92, type, shape); // its height does not matter: it is put on the plane
        connector.depth        = type == SC_CONNECTOR_SNAP ? 6 : 4;
        connector.angle        = 25;
        connector.tapered      = tapered;
        options.connectors     = &connector;
        options.connector_count = 1;

        const json checked = check(project, first_id(project), options);
        CHECK(checked["connectors"][0]["problem"].is_null());
        const json &outline = checked["connectors"][0]["outline"];
        CHECK(outline.size() == (type == SC_CONNECTOR_SNAP || shape == SC_CONNECTOR_CIRCLE ? 60 : shape == SC_CONNECTOR_HEXAGON ? 6 : shape == SC_CONNECTOR_SQUARE ? 4 : 3));
        const Slic3r::Vec3d normal = Slic3r::Vec3d(1, 1, 3).normalized(), point(100, 90, 10);

        const json result = cut(project, first_id(project), options);
        REQUIRE_FALSE(result.is_null());
        CHECK(result["open"].empty());
        CHECK(result["dowels"].size() == (type == SC_CONNECTOR_DOWEL ? 1 : 0));
        if (type == SC_CONNECTOR_DOWEL)
            continue;
        // The corners of the pin are where the check said, on the plane.
        const Slic3r::ModelObject &lower = object(project, result["lower"]);
        REQUIRE(lower.volumes.size() == 2);
        indexed_triangle_set mesh = lower.volumes[1]->mesh().its;
        its_transform(mesh, lower.instances.front()->get_matrix() * lower.volumes[1]->get_matrix());
        CHECK(open_edges(mesh) == 0);
        double highest = 0;
        for (const stl_vertex &vertex : mesh.vertices) {
            const double height = normal.dot(vertex.cast<double>() - point);
            CHECK(height > -2e-3);
            highest = std::max(highest, height);
        }
        CHECK(highest == Approx(connector.depth).margin(2e-3));
        for (const json &corner : outline) {
            const Slic3r::Vec3d expected(corner[0], corner[1], corner[2]);
            CHECK(normal.dot(expected - point) == Approx(0).margin(1e-6));
            double nearest = 1e9;
            for (const stl_vertex &vertex : mesh.vertices)
                nearest = std::min(nearest, (vertex.cast<double>() - expected).norm());
            if (type == SC_CONNECTOR_PLUG)
                CHECK(nearest < 3e-3);
        }
    }
}

TEST_CASE("Halves with connectors can be sliced, saved and cut again", "[cut][connectors]")
{
    Engine  engine;
    Project project(engine, {model("20mm_cube.obj")});
    REQUIRE(project.place({{128, 128, 0}, {0, 0, 0}, {2, 2, 1}}) == SC_OK);
    sc_connector connectors[] = {pin(118, 118), pin(138, 118, SC_CONNECTOR_DOWEL, SC_CONNECTOR_SQUARE), pin(128, 138, SC_CONNECTOR_SNAP)};
    connectors[0].tapered     = true;
    connectors[2].depth       = 8;
    sc_cut options            = horizontal(10);
    options.upper             = SC_CUT_ON_CUT;
    options.connectors        = connectors;
    options.connector_count   = 3;
    const json result         = cut(project, first_id(project), options);
    REQUIRE(project.objects().size() == 3);

    // Another connector cannot sit in the hole of this one.
    sc_cut             above   = horizontal(2);
    const sc_connector taken[] = {pin(118, 118), pin(128, 118)};
    above.connectors           = taken;
    above.connector_count      = 2;
    const json checked         = check(project, result["upper"], above);
    CHECK(checked["section"].size() == 4);
    CHECK(checked["connectors"][0]["problem"] == "outside");
    CHECK(checked["connectors"][1]["problem"] == nullptr);

    engine.json([&](char **out, sc_error *error) { return sc_project_arrange(project.handle, nullptr, 0, nullptr, out, error); });
    CHECK(printed_volume(project) > 0);
    const std::string file = (engine.folder.path / "saved.3mf").string();
    REQUIRE(sc_project_export_3mf(project.handle, file.c_str(), nullptr, engine.error.out()) == SC_OK);
    Project opened(engine, {file});
    REQUIRE(opened.objects().size() == 3);
    for (size_t i = 0; i < 3; ++i) {
        REQUIRE(opened.place(project.placement(i), i) == SC_OK);
        const Slic3r::ModelObject &before = *project.handle->model.objects[i], &after = *opened.handle->model.objects[i];
        CHECK(after.name == before.name);
        REQUIRE(after.volumes.size() == before.volumes.size());
        for (size_t part = 0; part < after.volumes.size(); ++part) {
            CHECK(after.volumes[part]->type() == before.volumes[part]->type());
            check_box(box_of(after, *after.volumes[part]), box_of(before, *before.volumes[part]).min, box_of(before, *before.volumes[part]).max, 5e-3);
        }
    }

    const json again = cut(project, result["lower"], horizontal(5));
    REQUIRE_FALSE(again.is_null());
    CHECK(again["open"].empty());
    CHECK(object(project, again["upper"]).volumes.size() == 4); // with the two pins and the hole
    CHECK(object(project, again["lower"]).volumes.size() == 1);
}

TEST_CASE("Connectors that cannot be there", "[cut][connectors]")
{
    Engine     engine;
    Project    project(engine, {model("20mm_cube.obj")});
    const json before = project.objects();
    const uint64_t id = before[0]["id"];
    sc_connector connectors[] = {pin(122, 122), pin(128, 128), pin(129, 130), pin(139, 128), pin(137, 128), pin(122, 134)};
    connectors[0].depth = 11;
    sc_cut options          = horizontal(10);
    options.connectors      = connectors;
    options.connector_count = 6;
    const json        checked = check(project, id, options);
    std::vector<json> problems;
    for (const json &connector : checked["connectors"])
        problems.push_back(connector["problem"]);
    CHECK(problems == std::vector<json>{"too_deep", "overlap", "overlap", "outside", "outside", nullptr});

    char *out = nullptr;
    CHECK(sc_project_cut(project.handle, id, &options, &out, engine.error.out()) == SC_INVALID_ARGUMENT);
    CHECK(engine.error.message().find("Connector 1") != std::string::npos);
    options.connectors      = connectors + 5;
    options.connector_count = 1;
    for (const auto &[upper, lower, as_parts] : {std::tuple(SC_CUT_DISCARD, SC_CUT_KEEP, false), std::tuple(SC_CUT_KEEP, SC_CUT_KEEP, true)}) {
        sc_cut wrong = options;
        wrong.upper  = upper;
        wrong.lower  = lower;
        wrong.as_parts = as_parts;
        CHECK(sc_project_cut(project.handle, id, &wrong, &out, engine.error.out()) == SC_INVALID_ARGUMENT);
    }
    for (int wrong = 0; wrong < 6; ++wrong) {
        CAPTURE(wrong);
        sc_connector bad = connectors[5];
        if (wrong == 0) bad.diameter = 0;
        if (wrong == 1) bad.depth = NAN;
        if (wrong == 2) bad.diameter_tolerance = -1;
        if (wrong == 3) bad.type = sc_connector_type(9);
        if (wrong == 4) bad.shape = sc_connector_shape(9);
        if (wrong == 5) bad.position[1] = INFINITY;
        options.connectors = &bad;
        CHECK(sc_project_cut(project.handle, id, &options, &out, engine.error.out()) == SC_INVALID_ARGUMENT);
        CHECK(sc_project_cut_check_json(project.handle, id, &options, &out, engine.error.out()) == SC_INVALID_ARGUMENT);
    }
    CHECK(out == nullptr);
    CHECK(project.objects() == before);
}

// --- Grooves ---------------------------------------------------------------------------------------------------------

static sc_groove dovetail()
{
    sc_groove groove       = {};
    groove.depth           = 4;
    groove.width           = 12;
    groove.flap_angle      = 60;
    groove.depth_tolerance = 0.2;
    groove.width_tolerance = 0.3;
    groove.count           = 1;
    groove.gap             = 5;
    return groove;
}

// How far the section of the lower half is away from the middle at y: half of the width of a single groove there.
static double half_width(const json &section, double y)
{
    double nearest = 1e9;
    for (const json &line : section)
        for (size_t i = 0; i < line.size(); ++i) {
            const json  &from = line[i], &to = line[(i + 1) % line.size()];
            const double a = from[1].get<double>() - y, b = to[1].get<double>() - y;
            if (a * b < 0)
                nearest = std::min(nearest, std::abs(from[0].get<double>() + (to[0].get<double>() - from[0].get<double>()) * a / (a - b) - 128));
        }
    return nearest;
}

TEST_CASE("A tongue and a groove", "[cut][groove]")
{
    Engine  engine;
    Project project(engine, {model("20mm_cube.obj")});
    REQUIRE(project.place({{128, 128, 0}, {0, 0, 0}, {2, 2, 1}}) == SC_OK); // 40 x 40 x 20
    const uint64_t id      = first_id(project);
    sc_groove      groove  = dovetail();
    sc_cut         options = inclined({128, 128, 10}, {0, 0, 1});
    options.groove         = &groove;
    const double flare     = std::tan(M_PI / 6); // for each millimetre of depth, on each side
    const auto   tongue    = [&](double width, double depth) { return (width + depth * flare) * depth * 40; };

    SECTION("one")
    {
        CHECK(check(project, id, options)["groove_fits"] == true);
        const json result = cut(project, id, options);
        REQUIRE_FALSE(result.is_null());
        CHECK(result["open"].empty());
        const indexed_triangle_set upper = mesh_of(project, result["upper"]), lower = mesh_of(project, result["lower"]);
        CHECK(open_edges(upper) == 0);
        CHECK(open_edges(lower) == 0);
        CHECK(volume_of(upper) == Approx(40 * 40 * 8 + tongue(11.7, 3.8)).epsilon(1e-3));
        CHECK(volume_of(lower) == Approx(40 * 40 * 12 - tongue(12, 4)).epsilon(1e-3));
        check_box(extent(upper), {108, 108, 0}, {148, 148, 11.8});
        check_box(extent(lower), {108, 108, 0}, {148, 148, 12});
        CHECK(object(project, result["upper"]).volumes.size() == 1);
        CHECK(project.objects()[0]["name"].get<std::string>().find("_A") != std::string::npos);
        // The groove gets wider on its way down.
        for (const double z : {8.5, 11.5})
            CHECK(half_width(check(project, result["lower"], horizontal(z))["section"], 128) == Approx(6 + (12 - z) * flare).margin(1e-3));

        engine.json([&](char **out, sc_error *error) { return sc_project_arrange(project.handle, nullptr, 0, nullptr, out, error); });
        CHECK(printed_volume(project) > 0);
    }
    SECTION("several")
    {
        groove.count = 2;
        groove.width = 6;
        const json result = cut(project, id, options);
        REQUIRE_FALSE(result.is_null());
        CHECK(result["open"].empty());
        CHECK(volume_of(mesh_of(project, result["upper"])) == Approx(40 * 40 * 8 + 2 * tongue(5.7, 3.8)).epsilon(1e-3));
        CHECK(volume_of(mesh_of(project, result["lower"])) == Approx(40 * 40 * 12 - 2 * tongue(6, 4)).epsilon(1e-3));
        // Half of the gap is on each side of the middle.
        CHECK(half_width(check(project, result["lower"], horizontal(8.001))["section"], 128) == Approx(2.5).margin(5e-3));
    }
    SECTION("turned")
    {
        groove.direction  = 90;
        options.upper     = SC_CUT_ON_CUT;
        const json result = cut(project, id, options);
        for (int axis = 0; axis < 3; ++axis) // only the groove is turned, and the cut is level already
            CHECK(project.objects()[0]["rotation"][axis].get<double>() == Approx(0).margin(1e-3));
        const json checked = check(project, result["lower"], horizontal(10));
        CHECK(half_width(checked["section"], 128) > 1e6); // it runs along x now
        CHECK(half_width(checked["section"], 120) == Approx(20).margin(1e-3));
    }
    SECTION("tapered")
    {
        groove.taper_angle = 5;
        const json result  = cut(project, id, options);
        CHECK(result["open"].empty());
        const json   checked = check(project, result["lower"], horizontal(10));
        const double middle  = half_width(checked["section"], 128);
        CHECK(half_width(checked["section"], 118) == Approx(middle + 10 * std::tan(M_PI / 36)).margin(1e-3));
        CHECK(half_width(checked["section"], 138) == Approx(middle - 10 * std::tan(M_PI / 36)).margin(1e-3));
    }
}

TEST_CASE("Grooves in any plane", "[cut][groove]")
{
    Engine engine;
    for (const Slic3r::Vec3d &normal : {Slic3r::Vec3d(1, 2, 3), Slic3r::Vec3d(-2, 1, -0.5), Slic3r::Vec3d(0, 0, -1), Slic3r::Vec3d(0, 1, 0)})
        for (const double flap_angle : {40., 90., 110.}) {
            CAPTURE(normal.transpose(), flap_angle);
            Project project(engine, {model("20mm_cube.obj")});
            REQUIRE(project.place({{128, 128, 0}, {0, 0, 30}, {2, 2, 2}}) == SC_OK);
            const indexed_triangle_set mesh = mesh_of(project, first_id(project));
            sc_groove groove = dovetail();
            groove.flap_angle = flap_angle;
            groove.direction  = 20;
            sc_cut options    = inclined({128, 128, 20}, normal);
            options.groove    = &groove;
            options.upper = options.lower = SC_CUT_ON_CUT;
            const json result = cut(project, first_id(project), options);
            REQUIRE_FALSE(result.is_null());
            CHECK(result["open"].empty());
            const double both = volume_of(mesh_of(project, result["upper"])) + volume_of(mesh_of(project, result["lower"]));
            CHECK(both < volume_of(mesh));
            CHECK(both > 0.98 * volume_of(mesh)); // only the gaps between tongue and groove are missing
        }
}

TEST_CASE("Grooves that do not fit", "[cut][groove]")
{
    Engine     engine;
    Project    project(engine, {model("20mm_cube.obj"), model("A.obj")});
    const json before = project.objects();
    char      *out    = nullptr;
    const auto refused = [&](const sc_cut &options) {
        return sc_project_cut(project.handle, before[0]["id"], &options, &out, engine.error.out()) == SC_INVALID_ARGUMENT;
    };
    const auto change = [&](const std::function<void(sc_groove &)> &make) {
        sc_groove groove = dovetail();
        make(groove);
        sc_cut options = inclined({128, 128, 10}, {0, 0, 1});
        options.groove = &groove;
        return std::make_pair(check(project, before[0]["id"], options)["groove_fits"].get<bool>(), refused(options));
    };
    using Pair = std::pair<bool, bool>;
    CHECK(change([](sc_groove &groove) { groove.width = 16; }) == Pair(false, true)); // 20.6 mm at its end
    CHECK(change([](sc_groove &groove) { groove.depth = 21; groove.flap_angle = 90; }) == Pair(false, true));
    CHECK(change([](sc_groove &groove) { groove.count = 2; }) == Pair(false, true));

    // Wider than the object where its point is. It gets narrower along y.
    sc_groove tapered   = dovetail();
    tapered.width       = 22;
    tapered.flap_angle  = 90;
    tapered.taper_angle = 15;
    sc_cut beside       = inclined({128, 138, 10}, {0, 0, 1});
    beside.groove       = &tapered;
    CHECK(check(project, before[0]["id"], beside)["groove_fits"] == false);
    beside.point[1] = 118;
    CHECK(check(project, before[0]["id"], beside)["groove_fits"] == true);

    for (int wrong = 0; wrong < 12; ++wrong) {
        CAPTURE(wrong);
        sc_groove groove = dovetail();
        sc_cut    options = inclined({128, 128, 10}, {0, 0, 1});
        options.groove    = &groove;
        const sc_connector connector = pin(128, 128);
        if (wrong == 0) groove.depth = 0;
        if (wrong == 1) groove.width = NAN;
        if (wrong == 2) groove.flap_angle = 20;
        if (wrong == 3) groove.flap_angle = 130;
        if (wrong == 4) groove.taper_angle = 16;
        if (wrong == 5) groove.direction = INFINITY;
        if (wrong == 6) groove.depth_tolerance = 4;
        if (wrong == 7) groove.width_tolerance = 12;
        if (wrong == 8) groove.count = 0;
        if (wrong == 9) { groove.flap_angle = 120; groove.width = 4; } // nothing would be left at its end
        if (wrong == 10) options.as_parts = true;
        if (wrong == 11) { options.connectors = &connector; options.connector_count = 1; }
        CHECK(refused(options));
    }
    CHECK(out == nullptr);
    CHECK(project.objects() == before);
    CHECK_FALSE(cut(project, before[0]["id"], beside).is_null());
}

TEST_CASE("Random cuts", "[cut][groove]")
{
    Engine engine;
    std::srand(3);
    const auto random = [](double least, double most) { return least + (most - least) * (std::rand() % 10000) / 10000.; };
    int        grooves = 0;
    for (const char *name : {"20mm_cube.obj", "cube_with_hole.obj", "A.obj"})
        for (int round = 0; round < 12; ++round) {
            CAPTURE(name, round);
            Project project(engine, {model(name), model(name)});
            for (size_t i : {0, 1})
                REQUIRE(project.place({{128, 128, 0}, {10. * round, 20. * round, 30. * round}, {3, 3, 3}}, i) == SC_OK);
            const uint64_t id = project.objects()[0]["id"], same = project.objects()[1]["id"];
            const double   whole = volume_of(mesh_of(project, id)), height = project.box().max[2];
            sc_cut         options = inclined({128, 128, height / 2}, {random(-1, 1), random(-1, 1), random(-1, 1)});
            const auto     both    = [&](const json &result) { return volume_of(mesh_of(project, result["upper"])) + volume_of(mesh_of(project, result["lower"])); };
            const json     flat    = cut(project, id, options);
            REQUIRE_FALSE(flat.is_null());
            CHECK(flat["open"].empty());
            CHECK(both(flat) == Approx(whole).epsilon(2e-3));

            sc_groove groove   = dovetail();
            groove.depth       = random(1, 6);
            groove.width       = random(8, 12);
            groove.flap_angle  = random(45, 110);
            groove.taper_angle = round % 3 == 0 ? random(0, 15) : 0;
            groove.direction   = random(0, 360);
            options.groove     = &groove;
            if (!check(project, same, options)["groove_fits"])
                continue;
            ++grooves;
            const json result = cut(project, same, options);
            CHECK(both(result) < whole);
            CHECK(both(result) > 0.95 * whole);
        }
    CHECK(grooves > 20);
}

// --- Damaged models and wrong arguments ------------------------------------------------------------------------------

TEST_CASE("Cutting open and broken models", "[cut]")
{
    Engine               engine;
    indexed_triangle_set open = box(0, 0, 0, 20, 20, 20);
    open.indices.erase(std::remove_if(open.indices.begin(), open.indices.end(),
                                      [&](const auto &triangle) {
                                          return open.vertices[triangle[0]].z() > 9 && open.vertices[triangle[1]].z() > 9 && open.vertices[triangle[2]].z() > 9;
                                      }),
                       open.indices.end());
    Project    project(engine, {write_obj(engine.folder, "open.obj", open)});
    const json result = cut(project, first_id(project), horizontal(10));
    REQUIRE_FALSE(result.is_null());
    CHECK(result["open"] == json::array({result["upper"]})); // still has no top
    CHECK(volume_of(mesh_of(project, result["lower"])) == Approx(4000).epsilon(1e-4));

    // A wall that is missing is cut too, and the core says that something is wrong.
    indexed_triangle_set wall = box(0, 0, 0, 20, 20, 20);
    wall.indices.erase(std::remove_if(wall.indices.begin(), wall.indices.end(),
                                      [&](const auto &triangle) {
                                          return wall.vertices[triangle[0]].x() > 9 && wall.vertices[triangle[1]].x() > 9 && wall.vertices[triangle[2]].x() > 9;
                                      }),
                       wall.indices.end());
    Project    walls(engine, {write_obj(engine.folder, "wall.obj", wall)});
    const json halves = cut(walls, first_id(walls), horizontal(10));
    REQUIRE_FALSE(halves.is_null());
    CHECK(halves["open"].size() == 2);

    // Triangles that do not hang together, some of them without an area, and a flat sheet.
    indexed_triangle_set dust;
    std::srand(7);
    const auto random = [] { return float(std::rand() % 2000) / 100; };
    for (int i = 0; i < 300; ++i) {
        const int first = int(dust.vertices.size());
        for (int corner = 0; corner < 3; ++corner)
            dust.vertices.emplace_back(random(), random(), i % 7 == 0 ? 10.f : random());
        if (i % 5 == 0)
            dust.vertices.back() = dust.vertices[first];
        dust.indices.emplace_back(first, first + 1, first + 2);
    }
    for (const Slic3r::Vec3d &normal : {Slic3r::Vec3d(0, 0, 1), Slic3r::Vec3d(1, 1, 1), Slic3r::Vec3d(1, 0, 0)})
        for (const bool as_parts : {false, true}) {
            Project loose(engine, {write_obj(engine.folder, "dust.obj", dust)});
            sc_cut  options  = inclined({128, 128, 10}, normal);
            options.as_parts = as_parts;
            const json parts = cut(loose, first_id(loose), options);
            CHECK((parts.is_null() || !parts["open"].empty()));
            CHECK_FALSE(loose.objects().empty());
        }
}

TEST_CASE("Wrong arguments when cutting", "[cut]")
{
    Engine         engine;
    Project        project(engine, {model("20mm_cube.obj")});
    const json     before = project.objects();
    const uint64_t id     = before[0]["id"];
    char          *out    = nullptr;
    const auto     status = [&](const sc_cut &options, uint64_t object) { return sc_project_cut(project.handle, object, &options, &out, engine.error.out()); };
    CHECK(status(horizontal(10), 987654) == SC_INVALID_ARGUMENT);
    CHECK(status(inclined({0, 0, 10}, {0, 0, 0}), id) == SC_INVALID_ARGUMENT);
    CHECK(status(inclined({0, 0, NAN}, {0, 0, 1}), id) == SC_INVALID_ARGUMENT);
    CHECK(status(inclined({0, 0, 10}, {0, INFINITY, 1}), id) == SC_INVALID_ARGUMENT);
    sc_cut nothing = horizontal(10);
    nothing.upper = nothing.lower = SC_CUT_DISCARD;
    CHECK(status(nothing, id) == SC_INVALID_ARGUMENT);
    CHECK(sc_project_cut(project.handle, id, nullptr, &out, engine.error.out()) == SC_INVALID_ARGUMENT);
    sc_cut no_list          = horizontal(10);
    no_list.connector_count = 1;
    CHECK(status(no_list, id) == SC_INVALID_ARGUMENT);
    sc_cut unknown = horizontal(10);
    unknown.upper  = sc_cut_half(9);
    CHECK(status(unknown, id) == SC_INVALID_ARGUMENT);
    CHECK(out == nullptr);
    CHECK(project.objects() == before);
}

// Two boxes of 20 mm as parts, side by side, and a modifier in the lower half of the second one.
static uint64_t add_parts(Project &project)
{
    Slic3r::ModelObject &object = model_of(project);
    add_box(object, ModelVolumeType::MODEL_PART, {20, 20, 20}, {25, 0, 0});
    add_box(object, ModelVolumeType::PARAMETER_MODIFIER, {8, 8, 8}, {25, 0, -5});
    return first_id(project);
}

TEST_CASE("The halves of an object keep its settings and those of its parts", "[cut]")
{
    Engine engine;
    REQUIRE(engine.select(SC_PRESET_FILAMENT, X1C_PETG, 1) == SC_OK);
    REQUIRE(engine.select(SC_PRESET_FILAMENT, X1C_PLA, 2) == SC_OK);
    Project        project(engine, {model("20mm_cube.obj")});
    const uint64_t id = add_parts(project);
    REQUIRE(Settings(project).filament(1) == SC_OK);
    REQUIRE(Settings(project).set("wall_loops", "5") == SC_OK);
    REQUIRE(Settings(project, 0, 1).filament(2) == SC_OK);
    REQUIRE(Settings(project, 0, 1).set("wall_loops", "7") == SC_OK);
    REQUIRE(Settings(project, 0, 2).set("wall_loops", "9") == SC_OK);
    Slic3r::ModelConfig range;
    range.set("layer_height", 0.12);
    range.set("extruder", 0);
    model_of(project).layer_config_ranges[{0., 4.}] = range;
    paint(*model_of(project).volumes[0], &ModelVolume::supported_facets, {1});
    const json before = project.objects();

    const auto check_parts = [&](size_t object, const std::vector<std::string> &names, bool has_modifier) {
        const json parts = project.objects()[object]["parts"];
        REQUIRE(parts.size() == names.size() + (has_modifier ? 1 : 0));
        for (size_t i = 0; i < names.size(); ++i) {
            const bool second = i >= names.size() / 2;
            CHECK(parts[i]["name"] == names[i]);
            CHECK(parts[i]["filament"] == (second ? json(2) : json()));
            CHECK(Settings(project, object, int(i)).value("wall_loops") == (second ? "7" : "5"));
        }
        if (has_modifier) {
            CHECK(parts.back()["type"] == "modifier");
            CHECK(Settings(project, object, int(names.size())).value("wall_loops") == "9");
        }
        CHECK(project.objects()[object]["filament"] == 1);
        CHECK(project.objects()[object]["painted"].empty());
        json ranges = project.objects()[object].at("layerRanges"), old_ranges = before[0].at("layerRanges");
        for (json *list : {&ranges, &old_ranges})
            for (json &range : *list)
                range.erase("id"); // test_layer_ranges.cpp checks it
        CHECK(ranges == old_ranges);
        CHECK(Settings(project, object).value("wall_loops") == "5");
        for (const json &part : parts)
            for (const json &old : before[0]["parts"])
                CHECK(part["id"] != old["id"]);
    };
    const std::string first = before[0]["parts"][0]["name"];

    SECTION("as objects")
    {
        REQUIRE(cut(project, id, horizontal(12))["upper"] != nullptr);
        REQUIRE(project.objects().size() == 2);
        check_parts(0, {first, "box"}, false);
        check_parts(1, {first, "box"}, true);
    }
    SECTION("as parts")
    {
        sc_cut options   = horizontal(12);
        options.as_parts = true;
        REQUIRE(cut(project, id, options)["upper"] == id);
        check_parts(0, {first + "_A", first + "_B", "box_A", "box_B"}, true);
    }
}

TEST_CASE("The halves of a groove keep the settings of a single part", "[cut]")
{
    Engine         engine;
    Project        project(engine, {model("20mm_cube.obj")});
    const bool     several = GENERATE(false, true);
    const uint64_t id      = several ? add_parts(project) : first_id(project);
    REQUIRE(Settings(project).set("wall_loops", "5") == SC_OK);
    REQUIRE(Settings(project, 0, 0).set("wall_loops", "7") == SC_OK);

    const sc_groove groove  = {4, 6, 60, 0, 0, 0.1, 0.1, 1, 10};
    sc_cut          options = horizontal(10);
    const Box       box     = extent(mesh_of(project, id));
    options.point[0]        = 0.5 * (box.min[0] + box.max[0]) - (several ? 12.5 : 0.);
    options.point[1]        = 0.5 * (box.min[1] + box.max[1]);
    options.groove          = &groove;
    REQUIRE(cut(project, id, options)["upper"] != nullptr);
    REQUIRE(project.objects().size() == 2);
    for (size_t half : {0, 1}) {
        CHECK(Settings(project, half).value("wall_loops") == "5");
        CHECK(Settings(project, half, 0).value("wall_loops") == (several ? "5" : "7"));
        CHECK(project.objects()[half]["parts"][0]["filament"] == nullptr);
    }
}
