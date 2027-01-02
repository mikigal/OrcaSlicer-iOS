// Texts on objects.
#include "emboss.hpp"
#include "font_builder.hpp"

#include <libslic3r/Emboss.hpp>

#include <catch2/generators/catch_generators.hpp>

#include <boost/filesystem/operations.hpp>

#include <chrono>
#include <random>

using Catch::Approx;
using nlohmann::json;
using Slic3r::Vec3d;
namespace fs = boost::filesystem;

// --- Fonts -----------------------------------------------------------------------------------------------------------

TEST_CASE("A font says what it is and what it lacks", "[text]")
{
    Engine engine;
    Font   font(engine, NANUM);
    json   info = font.json();
    CHECK(info["family"] == "NanumGothic");
    CHECK(info["style"] == "Regular");
    CHECK(info["weight"] == 400);
    CHECK(info["italic"] == false);
    CHECK(info["variable"] == false);
    CHECK(info["unitsPerEm"] == 1000);
    CHECK(info["fonts"].size() == 1);
    CHECK(info["missing"].empty());
    CHECK(Font(engine, NANUM_BOLD).json()["weight"] >= 600);
    CHECK(font.json("Zaół 한글\n\t!")["missing"].empty());
    CHECK(font.json("aż😀b😀→ć")["missing"] == json({"ż", "😀", "ć"}));
    char *out = nullptr;
    CHECK(sc_font_json(font.handle, "\xff", &out, engine.error.out()) == SC_VALIDATION_ERROR);
    CHECK(out == nullptr);
}

TEST_CASE("What is no font is refused", "[text][errors]")
{
    Engine     engine;
    TempFolder folder;
    sc_font   *font = nullptr;
    const auto open = [&](const std::string &path, int32_t number = 0) { return sc_font_open(path.c_str(), number, &font, engine.error.out()); };
    CHECK(open((folder.path / "none.ttf").string()) == SC_FILE_ERROR);
    CHECK(open(folder.path.string()) == SC_FILE_ERROR);
    CHECK(open(CUBE) == SC_UNSUPPORTED);
    CHECK(open(NANUM, 1) == SC_INVALID_ARGUMENT);
    CHECK(open(NANUM, -1) == SC_INVALID_ARGUMENT);
    CHECK(sc_font_open(nullptr, 0, &font, engine.error.out()) == SC_INVALID_ARGUMENT);
    CHECK(font == nullptr);
    const std::string file = (folder.path / "broken.ttf").string(), whole = read_file(NANUM);
    fs::ofstream(file, std::ios::binary) << whole.substr(0, whole.size() / 2);
    CHECK(open(file) == SC_FILE_ERROR);
    CHECK(engine.error.message() == "This font is damaged.");
    CHECK(font == nullptr);
    sc_font_destroy(nullptr);
}

// --- Adding ----------------------------------------------------------------------------------------------------------

TEST_CASE("A text is raised, cut in or a modifier", "[text]")
{
    Engine  engine;
    Project project(engine, {CUBE});
    Font    font(engine, NANUM);
    Shape   shape(font, "Hi");
    shape.emboss.depth = 2;
    const uint64_t object = object_id(project);
    Target         target{object, 0, SC_PART_PRINTED, ON_TOP};

    SECTION("raised")
    {
        const uint64_t id  = emboss(project, &shape, target);
        const auto     box = box_of(part_mesh(project, object, id));
        CHECK(box.min.z() == Approx(20 - 0.015).margin(1e-4));
        CHECK(box.max.z() == Approx(22 - 0.015).margin(1e-4));
        CHECK(box.center().x() == Approx(128).margin(0.5));
        CHECK(box.center().y() == Approx(128).margin(1));
        CHECK(box.size().y() > 5); // letters are lower than the line
        CHECK(box.size().y() < 10);
        const json part = part_json(project, id);
        CHECK(part["name"] == "Hi");
        CHECK(part["type"] == "part");
        CHECK(part["emboss"] == "text");
        CHECK(part["filament"].is_null());
        CHECK(part["changed"].empty());
        CHECK(project.objects()[0]["parts"][0]["emboss"].is_null());
        // It is really printed.
        const double size = volume_of(part_mesh(project, object, id));
        const double real = print(project).volume(OBJECT, {{100, 100, 20.01}, {160, 160, 30}});
        CHECK(real > 0.8 * size);
        CHECK(real < 1.3 * size); // these lines are as thin as a line of plastic
    }
    SECTION("cut in")
    {
        target.type           = SC_PART_NEGATIVE;
        const Printed  before = print(project);
        const uint64_t id     = emboss(project, &shape, target);
        const auto     box    = box_of(part_mesh(project, object, id));
        CHECK(box.min.z() == Approx(18 + 0.015).margin(1e-4));
        CHECK(box.max.z() == Approx(20 + 0.015).margin(1e-4));
        CHECK(part_json(project, id)["type"] == "negative");
        // A piece of the "H" on the left.
        const double left = box.min.x();
        const Box  hole = {{left + 0.1, 128.5, 18.3}, {left + 0.7, 130, 21}}, below = {{left + 0.1, 128.5, 17}, {left + 0.7, 130, 18.1}};
        const Printed after = print(project);
        CHECK(before.volume(OBJECT, hole) > 0.5);
        CHECK(after.volume(OBJECT, hole) < 0.1 * before.volume(OBJECT, hole));
        CHECK(after.volume(OBJECT, below) > 0.5);
    }
    SECTION("modifier")
    {
        target.type       = SC_PART_MODIFIER;
        const uint64_t id = emboss(project, &shape, target);
        CHECK(part_json(project, id)["type"] == "modifier");
        CHECK(box_of(part_mesh(project, object, id)).max.z() == Approx(20 + 0.015).margin(1e-4));
    }
    SECTION("not for supports")
    {
        target.type = GENERATE(SC_PART_SUPPORT_BLOCKER, SC_PART_SUPPORT_ENFORCER);
        CHECK(try_emboss(project, &shape, target) == SC_UNSUPPORTED);
        CHECK(project.objects()[0]["parts"].size() == 1);
    }
}

TEST_CASE("A text stands upright on a side, turned and away from it as asked", "[text]")
{
    Engine  engine;
    Project project(engine, {CUBE});
    Font    font(engine, NANUM);
    Shape   shape(font, "Long word");
    const uint64_t   object = object_id(project);
    sc_surface_place place  = IN_FRONT;

    const uint64_t flat = emboss(project, &shape, {object, 0, SC_PART_PRINTED, place});
    const auto     box  = box_of(part_mesh(project, object, flat));
    CHECK(box.size().x() > box.size().z());
    CHECK(box.max.y() == Approx(118 + 0.015).margin(1e-4));
    CHECK(box.min.y() == Approx(117 + 0.015).margin(1e-4));

    place.angle           = 90;
    place.distance        = 3;
    place.normal[1]       = -7; // of any length
    const uint64_t turned = emboss(project, &shape, {object, 0, SC_PART_PRINTED, place});
    const auto     other  = box_of(part_mesh(project, object, turned));
    CHECK(other.size().z() == Approx(box.size().x()).margin(1e-3));
    CHECK(other.max.y() == Approx(box.max.y() - 3).margin(1e-4));
    // Counterclockwise for someone in front of it: the "L" that was on the left is now below. It is the widest at its foot.
    const json place_json = describe(project, object, turned)["place"];
    CHECK(place_json["angle"] == Approx(90).margin(1e-3));
    CHECK(place_json["distance"] == Approx(3).margin(1e-3));
    CHECK(place_json["point"][1] == Approx(118).margin(1e-3));
    CHECK(place_json["normal"][1] == Approx(-1).margin(1e-6));

    Shape          letter(font, "L....");
    const uint64_t dots = emboss(project, &letter, {object, 0, SC_PART_PRINTED, place});
    double         low = 0, high = 0;
    const auto     its    = part_mesh(project, object, dots);
    const auto     middle = box_of(its).center().z();
    for (const auto &vertex : its.vertices) { // the "L" reaches far from the line, to the left of someone who reads upwards
        double &reach = vertex.z() < middle ? low : high;
        reach         = std::max(reach, 128. + 10 - vertex.x());
    }
    CHECK(low > high + 2);
}

TEST_CASE("Letters change as asked", "[text]")
{
    Engine         engine;
    Project        project(engine, {CUBE});
    Font           font(engine, NANUM);
    Shape          shape(font, "HIH");
    const uint64_t object = object_id(project);
    const auto     make   = [&] {
        indexed_triangle_set its;
        const sc_status      status = try_preview(project, &shape, {object, 0, SC_PART_PRINTED, ON_TOP}, its);
        INFO(engine.error.message());
        REQUIRE(status == SC_OK);
        return its;
    };
    const auto   plain  = make();
    const Vec3d  size   = box_of(plain).size();
    const double volume = volume_of(plain);
    CHECK(project.objects()[0]["parts"].size() == 1); // a preview changes nothing

    SECTION("size")
    {
        shape.text.size = 20;
        CHECK(box_of(make()).size().y() == Approx(2 * size.y()).epsilon(0.01));
        CHECK(box_of(make()).size().z() == Approx(1).margin(1e-4));
    }
    SECTION("depth")
    {
        shape.emboss.depth = 0.5;
        CHECK(box_of(make()).size().z() == Approx(0.5).margin(1e-4));
        CHECK(volume_of(make()) == Approx(volume / 2).epsilon(0.01));
    }
    SECTION("boldness")
    {
        shape.text.boldness = 200; // 0.2 mm outwards, as units of 1/1024 mm
        const auto bold     = make();
        CHECK(box_of(bold).size().y() == Approx(size.y() + 2 * 200 / 1024.).margin(0.05));
        CHECK(volume_of(bold) > 1.1 * volume);
        shape.text.boldness = -100;
        CHECK(volume_of(make()) < 0.95 * volume);
    }
    SECTION("slant")
    {
        shape.text.slant = 0.5;
        const auto slanted = make();
        CHECK(box_of(slanted).size().x() == Approx(size.x() + 0.5 * size.y()).margin(0.2));
        CHECK(box_of(slanted).size().y() == Approx(size.y()).margin(1e-3));
        CHECK(volume_of(slanted) == Approx(volume).epsilon(0.01));
    }
    SECTION("space between letters")
    {
        shape.text.letter_gap = 1024; // as wide as the line is high, nearly
        const double wider    = box_of(make()).size().x() - size.x();
        CHECK(wider > 2 * 7);
        CHECK(wider < 2 * 12);
    }
    SECTION("space between lines")
    {
        shape.words    = "HI\nHI";
        shape.text.text = shape.words.c_str();
        const double two = box_of(make()).size().y();
        CHECK(two > 2 * size.y());
        shape.text.line_gap = 1024;
        CHECK(box_of(make()).size().y() > two + 7);
    }
    SECTION("alignment")
    {
        shape.text.align = SC_TEXT_LEFT; // the left side is at the point
        CHECK(box_of(make()).min.x() == Approx(128).margin(1.5));
        shape.text.align = SC_TEXT_RIGHT;
        CHECK(box_of(make()).max.x() == Approx(128).margin(1.5));
        shape.text.anchor = SC_TEXT_TOP;
        CHECK(box_of(make()).max.y() < 128 + 0.5);
        shape.text.anchor = SC_TEXT_BOTTOM;
        CHECK(box_of(make()).min.y() > 128 - 0.5);
        shape.words      = "HHHH\nI";
        shape.text.text  = shape.words.c_str();
        shape.text.align = SC_TEXT_LEFT;
        const auto left  = make();
        double     right = 0; // of the lower line
        for (const auto &vertex : left.vertices)
            if (vertex.y() < box_of(left).min.y() + 5)
                right = std::max(right, double(vertex.x()));
        CHECK(right < 128 + 5);
    }
}

TEST_CASE("A text is an object of its own", "[text]")
{
    Engine  engine;
    Project project(engine);
    Font    font(engine, NANUM_BOLD);
    Shape   shape(font, "Name\ntag");
    shape.emboss.depth = 3;
    uint64_t object = 0, part = 0;
    REQUIRE(try_emboss(project, &shape, {}, &part, &object) == SC_OK);
    const json item = project.objects().at(0);
    CHECK(item["id"] == object);
    CHECK(item["name"] == "Name tag");
    CHECK(item["parts"][0]["id"] == part);
    CHECK(item["parts"][0]["type"] == "part");
    const auto box = box_of(mesh_of(project, object));
    CHECK(box.min.z() == Approx(0).margin(1e-4));
    CHECK(box.max.z() == Approx(3).margin(1e-4));
    CHECK(box.center().x() == Approx(128).margin(1e-3));
    CHECK(box.center().y() == Approx(128).margin(1e-3));
    CHECK(print(project).volume(OBJECT) == Approx(volume_of(mesh_of(project, object))).epsilon(0.1));

    indexed_triangle_set its;
    REQUIRE(try_preview(project, &shape, {}, its) == SC_OK);
    CHECK(difference(its, mesh_of(project, object)) < 2e-3);

    // It can be changed like any other, but there is nothing to follow.
    shape.words     = "Other";
    shape.text.text = shape.words.c_str();
    REQUIRE(try_emboss(project, &shape, {object, part}) == SC_OK);
    CHECK(project.objects()[0]["name"] == "Other");
    CHECK(project.objects()[0]["parts"][0]["id"] == part);
    CHECK(box_of(mesh_of(project, object)).min.z() == Approx(0).margin(1e-4));
    // Something has to be printed.
    uint64_t modifier = 0;
    REQUIRE(sc_project_part_add_shape(project.handle, object, SC_PART_MODIFIER, SC_SHAPE_CUBE, std::vector<double>{5, 5, 5}.data(), &modifier, engine.error.out()) == SC_OK);
    for (sc_part_type type : {SC_PART_NEGATIVE, SC_PART_MODIFIER}) {
        CHECK(try_emboss(project, &shape, {object, part, type}) == SC_INVALID_ARGUMENT);
        CHECK(try_emboss(project, nullptr, {object, part, type}) == SC_INVALID_ARGUMENT);
    }
    CHECK(part_json(project, part)["type"] == "part");
    REQUIRE(sc_project_part_remove(project.handle, object, modifier, engine.error.out()) == SC_OK);
    const std::string alone     = "There is no other printed part whose surface this could follow.";
    shape.emboss.follow_surface = true;
    CHECK(try_emboss(project, &shape, {object, part}) == SC_VALIDATION_ERROR);
    CHECK(engine.error.message() == alone);
    CHECK(try_emboss(project, &shape, {}) == SC_VALIDATION_ERROR);
    CHECK(engine.error.message() == alone);
    shape.emboss.follow_surface = false;
    shape.text.per_letter       = true;
    CHECK(try_emboss(project, &shape, {object, part}) == SC_VALIDATION_ERROR);
    CHECK(engine.error.message() == alone);
    CHECK(project.objects().size() == 1);
}

// --- Surfaces --------------------------------------------------------------------------------------------------------

// A cylinder that stands in the middle of the plate.
static std::string cylinder(const TempFolder &folder, double radius = 15, double height = 30)
{
    return write_obj(folder, "cylinder.obj", Slic3r::its_make_cylinder(radius, height, M_PI / 180));
}

static double radius_of(const stl_vertex &vertex) { return std::hypot(vertex.x() - 128, vertex.y() - 128); }

static std::pair<double, double> radii(const indexed_triangle_set &its)
{
    std::pair<double, double> result = {1e9, 0};
    for (const stl_vertex &vertex : its.vertices)
        result = {std::min(result.first, radius_of(vertex)), std::max(result.second, radius_of(vertex))};
    return result;
}

TEST_CASE("A text follows the surface", "[text][surface]")
{
    Engine     engine;
    TempFolder folder;
    Project    project(engine, {cylinder(folder)});
    Font       font(engine, NANUM);
    Shape      shape(font, "Bend it");
    shape.text.size             = 6;
    shape.emboss.follow_surface = true;
    const uint64_t   object     = object_id(project);
    sc_surface_place place      = {{128, 113, 15}, {0, -1, 0}, 0, 5}; // the distance is not used
    Target           target{object, 0, SC_PART_PRINTED, place};

    const uint64_t id = emboss(project, &shape, target);
    auto [inner, outer] = radii(part_mesh(project, object, id));
    CHECK(inner == Approx(15 - 0.015).margin(0.03));
    CHECK(outer < 16 + 0.01); // 1 mm in front of the surface, all in one direction
    CHECK(outer > 15.9);
    CHECK(describe(project, object, id)["followSurface"] == true);
    CHECK(describe(project, object, id)["place"]["distance"] == 0);

    // Around the corner, where it does not touch a flat one.
    target.part = id;
    target.type = SC_PART_NEGATIVE;
    REQUIRE(try_emboss(project, &shape, target) == SC_OK);
    std::tie(inner, outer) = radii(part_mesh(project, object, id));
    CHECK(outer == Approx(15 + 0.015).margin(0.03));
    CHECK(inner > 14 - 0.01);

    SECTION("a flat one does not")
    {
        shape.emboss.follow_surface = false;
        REQUIRE(try_emboss(project, &shape, target) == SC_OK);
        const auto box = box_of(part_mesh(project, object, id));
        CHECK(box.size().y() == Approx(1).margin(1e-3));
    }
    SECTION("one that stood away from it is on it then")
    {
        shape.emboss.follow_surface = false;
        target.place->distance      = 3;
        REQUIRE(try_emboss(project, &shape, target) == SC_OK);
        CHECK(describe(project, object, id)["place"]["distance"] == Approx(3).margin(1e-3));
        shape.emboss.follow_surface = true;
        REQUIRE(try_emboss(project, &shape, {object, id}) == SC_OK);
        CHECK(volume_of(project, id).get_offset().y() == Approx(-15).margin(1e-3));
        CHECK(describe(project, object, id)["place"]["point"][1] == Approx(113).margin(1e-3));
    }
    SECTION("there has to be one")
    {
        const indexed_triangle_set before = part_mesh(project, object, id);
        target.place->point[2]            = 60;
        CHECK(try_emboss(project, &shape, target) == SC_VALIDATION_ERROR);
        CHECK(engine.error.message().find("no surface") != std::string::npos);
        CHECK(difference(before, part_mesh(project, object, id)) == 0);
    }
    SECTION("it is printed")
    {
        target.type = SC_PART_PRINTED;
        REQUIRE(try_emboss(project, &shape, target) == SC_OK);
        const Printed printed = print(project);
        double        outside = 0;
        for (const Line &line : printed.lines)
            if (OBJECT.count(line.role) && std::hypot(line.x - 128, line.y - 128) > 15.1)
                outside += line.volume();
        CHECK(outside > 0.4 * volume_of(part_mesh(project, object, id)));
    }
}

TEST_CASE("Each letter is turned around a bend", "[text][surface]")
{
    Engine     engine;
    TempFolder folder;
    Project    project(engine, {cylinder(folder)});
    Font       font(engine, NANUM);
    Shape      shape(font, "ooooooooo\nxx");
    shape.text.size       = 6;
    shape.text.per_letter = true;
    const uint64_t   object = object_id(project);
    sc_surface_place place  = {{128, 113, 15}, {0, -1, 0}, 0, 0};
    Target           target{object, 0, SC_PART_PRINTED, place};
    const uint64_t   id = emboss(project, &shape, target);
    auto             its = part_mesh(project, object, id);
    auto [inner, outer] = radii(its);
    CHECK(inner > 14.8); // flat letters are a little inside in their middle
    CHECK(outer < 16.4);
    CHECK(box_of(its).max.y() > 118); // and go further round than a flat text reaches
    CHECK(box_of(its).size().x() < 32.5);
    CHECK(describe(project, object, id)["text"]["perLetter"] == true);

    SECTION("with a distance")
    {
        target.part            = id;
        target.place->distance = 2;
        REQUIRE(try_emboss(project, &shape, target) == SC_OK);
        std::tie(inner, outer) = radii(part_mesh(project, object, id));
        CHECK(inner > 16.8);
        CHECK(outer < 18.5);
        CHECK(describe(project, object, id)["place"]["distance"] == Approx(2).margin(0.01));
        // It stays there when only the words change.
        target.place.reset();
        shape.words     = "oooooxxxx";
        shape.text.text = shape.words.c_str();
        REQUIRE(try_emboss(project, &shape, target) == SC_OK);
        CHECK(radii(part_mesh(project, object, id)).first > 16.8);
        CHECK(radii(part_mesh(project, object, id)).second < 18.5);
    }
    SECTION("and follows the surface")
    {
        target.part                 = id;
        shape.emboss.follow_surface = true;
        REQUIRE(try_emboss(project, &shape, target) == SC_OK);
        std::tie(inner, outer) = radii(part_mesh(project, object, id));
        CHECK(inner == Approx(15 - 0.015).margin(0.03));
        CHECK(outer < 16.01);
        CHECK(box_of(part_mesh(project, object, id)).max.y() > 118);
    }
    SECTION("where there is a surface")
    {
        target.part             = id;
        target.place->point[2]  = 80;
        target.place->normal[1] = -1;
        CHECK(try_emboss(project, &shape, target) == SC_VALIDATION_ERROR);
        target.place = {{128, 113, 29.9}, {0, -1, 0}, 0, 0}; // above the end, where the line is out of the object
        CHECK(try_emboss(project, &shape, target) == SC_OK);
    }
}

TEST_CASE("A text follows objects of several parts that are turned", "[text][surface]")
{
    Engine  engine;
    Project project(engine, {CUBE});
    Font    font(engine, NANUM);
    Shape   shape(font, "WWW");
    shape.text.size             = 7;
    shape.emboss.follow_surface = true;
    const uint64_t object = object_id(project);
    // A part that is turned, scaled and moved, right of the cube, with the same top.
    uint64_t other = 0;
    REQUIRE(sc_project_part_add_shape(project.handle, object, SC_PART_PRINTED, SC_SHAPE_CUBE, std::vector<double>{10, 10, 10}.data(), &other, engine.error.out()) == SC_OK);
    const sc_placement placement = {{143, 128, 15}, {0, 90, 0}, {1, 2, 1}};
    REQUIRE(sc_project_part_place(project.handle, object, other, &placement, engine.error.out()) == SC_OK);
    REQUIRE(box_of(part_mesh(project, object, other)).max.z() == Approx(20).margin(1e-3));
    // The cube itself is turned as well, which cannot be seen.
    const uint64_t     cube   = project.objects()[0]["parts"][0]["id"];
    const sc_placement turned = {{128, 128, 10}, {0, 0, GENERATE(0., 90.)}, {1, 1, 1}};
    REQUIRE(sc_project_part_place(project.handle, object, cube, &turned, engine.error.out()) == SC_OK);
    // A modifier has no surface, although this one is nearer.
    uint64_t           modifier = 0;
    const sc_placement above    = {{138, 128, 15.5}, {0, 0, 0}, {1, 1, 1}};
    REQUIRE(sc_project_part_add_shape(project.handle, object, SC_PART_MODIFIER, SC_SHAPE_CUBE, std::vector<double>{40, 30, 10}.data(), &modifier, engine.error.out()) == SC_OK);
    REQUIRE(sc_project_part_place(project.handle, object, modifier, &above, engine.error.out()) == SC_OK);

    const uint64_t id  = emboss(project, &shape, {object, 0, SC_PART_PRINTED, sc_surface_place{{138, 128, 20.4}, {0, 0, 1}, 0, 0}});
    const auto     box = box_of(part_mesh(project, object, id));
    CHECK(box.min.z() == Approx(20 - 0.015).margin(2e-3));
    CHECK(box.max.z() == Approx(21).margin(2e-3));
    CHECK(box.size().x() > 15); // over both
    CHECK(box.center().x() == Approx(138).margin(1));
}

// --- Changing --------------------------------------------------------------------------------------------------------

TEST_CASE("A text is changed in place", "[text]")
{
    Engine  engine;
    Project project(engine, {CUBE});
    Font    font(engine, NANUM), bold(engine, NANUM_BOLD);
    Shape   shape(font, "One");
    const uint64_t   object = object_id(project);
    sc_surface_place place  = AT_RIGHT;
    place.angle             = 30;
    place.distance          = 0.5;
    const uint64_t id       = emboss(project, &shape, {object, 0, SC_PART_PRINTED, place});
    const size_t   index    = 1;
    REQUIRE(Settings(project, 0, index).set("wall_loops", "4") == SC_OK);
    const json     before   = describe(project, object, id);
    paint(volume_of(project, id), &ModelVolume::seam_facets, {1});

    Shape other(bold, "Two words");
    other.text  = {other.words.c_str(), 7, 30, 0.25, 12, -7, SC_TEXT_LEFT, SC_TEXT_BOTTOM, false};
    other.emboss.depth = 1.5;
    REQUIRE(try_emboss(project, &other, {object, id}) == SC_OK);
    const json part = part_json(project, id), after = describe(project, object, id);
    CHECK(part["name"] == "Two words");
    CHECK(part["changed"] == json({"wall_loops"}));
    CHECK(after["text"] == json({{"text", "Two words"}, {"size", 7.}, {"boldness", 30.}, {"slant", 0.25}, {"letterGap", 12}, {"lineGap", -7}, {"align", 0}, {"anchor", 2}, {"perLetter", false}}));
    CHECK(after["font"]["family"] == "NanumGothic");
    CHECK(after["font"]["weight"] == 600); // as the file says
    CHECK(after["font"]["file"] == "NanumGothic-Bold.ttf");
    CHECK(after["font"]["number"] == 0);
    CHECK(after["drawing"].is_null());
    CHECK(after["depth"] == 1.5);
    CHECK(after["place"]["angle"] == Approx(30).margin(1e-3));
    CHECK(after["place"]["distance"] == Approx(0.5).margin(1e-3));
    for (int axis : {0, 1, 2})
        CHECK(after["place"]["point"][axis] == Approx(before["place"]["point"][axis].get<double>()).margin(1e-3));
    CHECK(volume_of(project, id).seam_facets.empty()); // it belonged to the old letters

    SECTION("what it says is what makes it")
    {
        // Everything that was read makes the same again.
        const indexed_triangle_set its = part_mesh(project, object, id);
        const json                 p   = after["place"];
        const sc_surface_place     again = {{p["point"][0], p["point"][1], p["point"][2]}, {p["normal"][0], p["normal"][1], p["normal"][2]}, p["angle"], p["distance"]};
        REQUIRE(try_emboss(project, &other, {object, id, SC_PART_PRINTED, again}) == SC_OK);
        check_same_shape(its, part_mesh(project, object, id));
    }
    SECTION("a name of its own stays")
    {
        REQUIRE(sc_project_rename(project.handle, object, id, "Label", engine.error.out()) == SC_OK);
        REQUIRE(try_emboss(project, &shape, {object, id}) == SC_OK);
        CHECK(part_json(project, id)["name"] == "Label");
        CHECK(project.objects()[0]["name"] == "20mm_cube.obj");
    }
    SECTION("into the surface")
    {
        REQUIRE(try_emboss(project, &other, {object, id, SC_PART_NEGATIVE, AT_RIGHT}) == SC_OK);
        CHECK(box_of(part_mesh(project, object, id)).max.x() == Approx(138.015).margin(1e-3));
        REQUIRE(try_emboss(project, nullptr, {object, id, SC_PART_PRINTED}) == SC_OK);
        CHECK(box_of(part_mesh(project, object, id)).min.x() == Approx(138 - 0.015).margin(1e-3));
        CHECK(part_json(project, id)["type"] == "part");
        REQUIRE(try_emboss(project, &other, {object, id, SC_PART_MODIFIER}) == SC_OK);
        CHECK(box_of(part_mesh(project, object, id)).max.x() == Approx(138.015).margin(1e-3));
    }
}

TEST_CASE("A text is moved without its font", "[text]")
{
    Engine   engine;
    Project  project(engine, {CUBE});
    uint64_t id = 0, object = object_id(project);
    {
        Font  font(engine, NANUM);
        Shape shape(font, "Move");
        id = emboss(project, &shape, {object, 0, SC_PART_PRINTED, ON_TOP});
    }
    paint(volume_of(project, id), &ModelVolume::seam_facets, {1});
    const double     size  = volume_of(part_mesh(project, object, id));
    sc_surface_place place = AT_RIGHT;
    place.angle            = -45;
    REQUIRE(try_emboss(project, nullptr, {object, id, SC_PART_PRINTED, place}) == SC_OK);
    const auto its = part_mesh(project, object, id);
    CHECK(box_of(its).min.x() == Approx(138 - 0.015).margin(1e-3));
    CHECK(volume_of(its) == Approx(size).epsilon(1e-4));
    CHECK_FALSE(volume_of(project, id).seam_facets.empty()); // these are the same triangles
    CHECK(describe(project, object, id)["place"]["angle"] == Approx(-45).margin(1e-3));
    CHECK(describe(project, object, id)["text"]["text"] == "Move");

    // Moved and turned by hand, it is still a text, at another place.
    sc_placement placement = {{138, 128, 5}, {0, 0, 0}, {1, 1, 1}};
    const json   matrix    = part_json(project, id);
    for (int axis : {0, 1, 2}) {
        placement.position[axis] = matrix["position"][axis];
        placement.rotation[axis] = matrix["rotation"][axis];
    }
    placement.position[2] -= 4;
    REQUIRE(sc_project_part_place(project.handle, object, id, &placement, engine.error.out()) == SC_OK);
    CHECK(describe(project, object, id)["place"]["point"][2] == Approx(6).margin(1e-3));
}

TEST_CASE("A text that follows the surface needs its font to move", "[text][surface]")
{
    Engine     engine;
    TempFolder folder;
    Project    project(engine, {cylinder(folder)});
    Font       font(engine, NANUM);
    Shape      shape(font, "Font");
    (GENERATE(true, false) ? shape.emboss.follow_surface : shape.text.per_letter) = true;
    const uint64_t   object = object_id(project);
    sc_surface_place place  = {{128, 113, 15}, {0, -1, 0}, 0, 0};
    const uint64_t   id     = emboss(project, &shape, {object, 0, SC_PART_PRINTED, place});
    const auto       before = part_mesh(project, object, id);
    place                   = {{113, 128, 12}, {-1, 0, 0}, 0, 0};
    CHECK(try_emboss(project, nullptr, {object, id, SC_PART_PRINTED, place}) == SC_UNSUPPORTED);
    CHECK(engine.error.message().find("font") != std::string::npos);
    CHECK(try_emboss(project, nullptr, {object, id, SC_PART_NEGATIVE}) == SC_UNSUPPORTED);
    CHECK(difference(before, part_mesh(project, object, id)) == 0);
    REQUIRE(try_emboss(project, &shape, {object, id, SC_PART_PRINTED, place}) == SC_OK);
    CHECK(box_of(part_mesh(project, object, id)).min.x() < 112.5);
    CHECK(radii(part_mesh(project, object, id)).first > 14.5);
}

TEST_CASE("A text is made on objects that are turned, scaled and mirrored", "[text]")
{
    Engine  engine;
    Project project(engine, {CUBE});
    REQUIRE(project.place({{100, 90, 20}, {30, 40, 50}, {2, 1, 1.5}}) == SC_OK);
    if (GENERATE(false, true))
        model_of(project).instances[0]->set_mirror({-1, 1, 1});
    Font           font(engine, NANUM);
    Shape          shape(font, "LF");
    const uint64_t object = object_id(project);
    const Slic3r::Transform3d matrix = model_of(project).instances[0]->get_matrix();
    // The middle of a side.
    const Vec3d            point  = matrix * model_of(project).volumes[0]->get_matrix() * Vec3d(model_of(project).volumes[0]->mesh().bounding_box().max.x(), 0, 0);
    const Vec3d            normal = (matrix.linear().inverse().transpose() * Vec3d(1, 0, 0)).normalized();
    const sc_surface_place place  = {{point.x(), point.y(), point.z()}, {normal.x(), normal.y(), normal.z()}, 20, 0};
    const uint64_t         id     = emboss(project, &shape, {object, 0, SC_PART_PRINTED, place});

    // As large as on a cube that stands straight, and not mirrored.
    Project        plain(engine, {CUBE});
    const uint64_t other = emboss(plain, &shape, {object_id(plain), 0, SC_PART_PRINTED, ON_TOP});
    CHECK(volume_of(part_mesh(project, object, id)) == Approx(volume_of(part_mesh(plain, object_id(plain), other))).epsilon(1e-3));
    const json info = describe(project, object, id);
    CHECK(info["text"]["size"] == Approx(10).epsilon(1e-4));
    CHECK(info["depth"] == Approx(1).epsilon(1e-4));
    CHECK(info["place"]["angle"] == Approx(20).margin(1e-2));
    for (int axis : {0, 1, 2}) {
        CHECK(info["place"]["point"][axis] == Approx(place.point[axis]).margin(1e-3));
        CHECK(info["place"]["normal"][axis] == Approx(place.normal[axis]).margin(1e-5));
    }
    // Its back is on the surface everywhere.
    double lowest = 1e9;
    for (const auto &vertex : part_mesh(project, object, id).vertices)
        lowest = std::min(lowest, (vertex.cast<double>() - point).dot(normal));
    CHECK(lowest == Approx(-0.015).margin(1e-3));

    // Changing it keeps the scale of the object in mind.
    shape.text.size    = 8;
    shape.emboss.depth = 2;
    REQUIRE(try_emboss(project, &shape, {object, id}) == SC_OK);
    REQUIRE(try_emboss(plain, &shape, {object_id(plain), other}) == SC_OK);
    CHECK(volume_of(part_mesh(project, object, id)) == Approx(volume_of(part_mesh(plain, object_id(plain), other))).epsilon(1e-3));
    CHECK(describe(project, object, id)["text"]["size"] == Approx(8).epsilon(1e-4));
}

TEST_CASE("A text that was stretched stays like that", "[text]")
{
    Engine         engine;
    Project        project(engine, {CUBE});
    Font           font(engine, NANUM);
    Shape          shape(font, "LF");
    const uint64_t object = object_id(project);
    const uint64_t id     = emboss(project, &shape, {object, 0, SC_PART_PRINTED, ON_TOP});
    const Vec3d    size   = box_of(part_mesh(project, object, id)).size();
    const json     item   = part_json(project, id);
    const sc_placement wide = {{item["position"][0], item["position"][1], item["position"][2]}, {0, 0, 0}, {3, 2, 4}};
    REQUIRE(sc_project_part_place(project.handle, object, id, &wide, engine.error.out()) == SC_OK);
    CHECK(describe(project, object, id)["text"]["size"] == Approx(20));
    CHECK(describe(project, object, id)["depth"] == Approx(4));
    shape.text.size = 20;
    REQUIRE(try_emboss(project, &shape, {object, id}) == SC_OK);
    Vec3d now = box_of(part_mesh(project, object, id)).size();
    CHECK(now.x() == Approx(3 * size.x()).epsilon(0.01));
    CHECK(now.y() == Approx(2 * size.y()).epsilon(0.01));
    CHECK(now.z() == Approx(1).margin(1e-3));
    REQUIRE(try_emboss(project, &shape, {object, id, SC_PART_PRINTED, AT_RIGHT}) == SC_OK);
    now = box_of(part_mesh(project, object, id)).size();
    CHECK(now.y() == Approx(3 * size.x()).epsilon(0.01));
    CHECK(now.z() == Approx(2 * size.y()).epsilon(0.01));
    // So does a mirrored one, as the desktop app can make it.
    volume_of(project, id).set_mirror({-1, 1, 1});
    const auto is_mirrored = [&] { return volume_of(project, id).get_matrix().linear().determinant() < 0; };
    REQUIRE(is_mirrored());
    REQUIRE(try_emboss(project, &shape, {object, id, SC_PART_PRINTED, ON_TOP}) == SC_OK);
    CHECK(is_mirrored());
    REQUIRE(try_emboss(project, nullptr, {object, id, SC_PART_PRINTED, IN_FRONT}) == SC_OK);
    CHECK(is_mirrored());
    CHECK(describe(project, object, id)["text"]["size"] == Approx(20));
}

// --- Errors ----------------------------------------------------------------------------------------------------------

TEST_CASE("A text that cannot be made changes nothing", "[text][errors]")
{
    Engine         engine;
    Project        project(engine, {CUBE});
    Font           font(engine, NANUM);
    const uint64_t object = object_id(project);
    const json     before = project.objects();
    const auto     check  = [&](sc_status status, const Shape *shape, const Target &target, const char *message = nullptr) {
        indexed_triangle_set its;
        CHECK(try_emboss(project, shape, target) == status);
        CHECK_FALSE(engine.error.message().empty());
        if (message != nullptr)
            CHECK(engine.error.message() == message);
        CHECK(try_preview(project, shape, target, its) == status);
        CHECK(its.indices.empty());
        CHECK(project.objects() == before);
    };
    const Target here{object, 0, SC_PART_PRINTED, ON_TOP};
    Shape        shape(font, "Text");

    SECTION("words")
    {
        for (const char *words : {"", "  \n\t", "\r"})
            check(SC_VALIDATION_ERROR, std::make_unique<Shape>(font, words).get(), here, "There are no letters in this text.");
        check(SC_VALIDATION_ERROR, std::make_unique<Shape>(font, " 😀").get(), here, "This font does not have the letters of this text.");
        for (const std::string &words : {std::string("a\x01"), std::string("a\xff"), std::string("\xed\xa0\x80"), std::string("\xef\xbf\xbf"), std::string(1001, 'a')})
            check(SC_VALIDATION_ERROR, std::make_unique<Shape>(font, words).get(), here);
    }
    SECTION("numbers")
    {
        const double none = std::nan("");
        for (const auto &[member, values] : {std::pair(&sc_text::size, std::vector<double>{0, 0.05, 1001, none}), {&sc_text::boldness, {-500001, 1e9, none}}, {&sc_text::slant, {-101, none}}})
            for (double value : values) {
                shape.text.*member = value;
                check(SC_INVALID_ARGUMENT, &shape, here);
                shape.text = {shape.words.c_str(), 10, 0, 0, 0, 0, SC_TEXT_CENTER, SC_TEXT_MIDDLE, false};
            }
        shape.text.letter_gap = 20001;
        check(SC_INVALID_ARGUMENT, &shape, here);
        shape.text.letter_gap = 0;
        shape.text.line_gap   = -20001;
        check(SC_INVALID_ARGUMENT, &shape, here);
        shape.text.line_gap = 0;
        shape.text.align    = sc_text_align(3);
        check(SC_INVALID_ARGUMENT, &shape, here);
        shape.text.align  = SC_TEXT_LEFT;
        shape.text.anchor = sc_text_anchor(-1);
        check(SC_INVALID_ARGUMENT, &shape, here);
        shape.text.anchor = SC_TEXT_TOP;
        for (double depth : {0., 0.001, 10001., -1., none}) {
            shape.emboss.depth = depth;
            check(SC_INVALID_ARGUMENT, &shape, here);
        }
    }
    SECTION("sizes")
    {
        for (const std::string &words : {std::string(1000, 'a'), "a" + std::string(999, ' '), "a" + std::string(999, '\n') }) {
            Shape many(font, words);
            many.text.letter_gap = many.text.line_gap = 20000;
            check(SC_VALIDATION_ERROR, &many, here, "The text is too large.");
        }
        Shape thin(font, "a");
        thin.text.boldness = -500;
        check(SC_VALIDATION_ERROR, &thin, here, "With this boldness nothing is left of the letters.");
        using namespace font_builder;
        TempFolder        folder;
        const std::string path = (folder.path / "font.ttf").string();
        fs::ofstream(path, std::ios::binary) << truetype({"", rectangle(0, 0, 100, 30000)}).file();
        Font  tall(engine, path);
        Shape leaning(tall, "A"); // over three kilometres
        leaning.text.slant = 100;
        check(SC_VALIDATION_ERROR, &leaning, here, "The text is too large.");
        Shape wide(font, "abcdefgh");
        wide.text.size       = 1000;
        wide.text.per_letter = true;
        check(SC_VALIDATION_ERROR, &wide, here, "The text is too large.");
    }
    SECTION("places")
    {
        for (const sc_surface_place &place : {sc_surface_place{{128, 128, 20}, {0, 0, 0}, 0, 0}, {{NAN, 0, 0}, {0, 0, 1}, 0, 0}, {{0, 0, 0}, {0, 0, 1}, INFINITY, 0},
                                              {{0, 0, 0}, {0, 0, 1}, 0, 1e12}, {{1e7, 0, 0}, {0, 0, 1}, 0, 0}})
            check(SC_INVALID_ARGUMENT, &shape, {object, 0, SC_PART_PRINTED, place});
        check(SC_INVALID_ARGUMENT, &shape, {object});
        check(SC_INVALID_ARGUMENT, &shape, {999999, 0, SC_PART_PRINTED, ON_TOP});
        check(SC_INVALID_ARGUMENT, &shape, {object, 999999});
        check(SC_INVALID_ARGUMENT, &shape, {object, 0, sc_part_type(9), ON_TOP});
        check(SC_INVALID_ARGUMENT, &shape, {object, before[0]["parts"][0]["id"]}); // is no text
        check(SC_INVALID_ARGUMENT, nullptr, {object, before[0]["parts"][0]["id"], SC_PART_PRINTED, ON_TOP});
        check(SC_INVALID_ARGUMENT, nullptr, here);
        check(SC_INVALID_ARGUMENT, nullptr, {});
    }
    SECTION("arguments")
    {
        shape.emboss.font = nullptr;
        check(SC_INVALID_ARGUMENT, &shape, here);
        shape.emboss.text = nullptr;
        check(SC_INVALID_ARGUMENT, &shape, here);
        shape.emboss = {font.handle, &shape.text, nullptr, 0, 0, 1, false};
        shape.text.text = nullptr;
        check(SC_INVALID_ARGUMENT, &shape, here);
        CHECK(sc_project_emboss(project.handle, &shape.emboss, nullptr, nullptr, nullptr, nullptr, engine.error.out()) == SC_INVALID_ARGUMENT);
        char *out = nullptr;
        CHECK(sc_project_part_emboss_json(project.handle, object, 999999, &out, engine.error.out()) == SC_INVALID_ARGUMENT);
        CHECK(describe(project, object, before[0]["parts"][0]["id"]).is_null());
    }
    SECTION("canceled")
    {
        int       calls = 0, until = GENERATE(1, 2, 4);
        struct Counter { int *calls, until; } counter{&calls, until};
        sc_cancel cancel = {&counter, [](void *context) { auto &c = *static_cast<Counter *>(context); return ++*c.calls >= c.until; }};
        Shape     longer(font, "abcdefgh");
        CHECK(try_emboss(project, &longer, here, nullptr, nullptr, &cancel) == SC_CANCELED);
        calls = 0;
        indexed_triangle_set its;
        CHECK(try_preview(project, &longer, here, its, &cancel) == SC_CANCELED);
        CHECK(calls == until);
        CHECK(project.objects() == before);
        cancel.is_canceled = [](void *) { return false; };
        CHECK(try_preview(project, &longer, here, its, &cancel) == SC_OK);
    }
}

TEST_CASE("Fonts with very complicated letters are refused at once", "[text][errors]")
{
    using namespace font_builder;
    Engine       engine;
    TempFolder   folder;
    Project      project(engine, {CUBE});
    std::mt19937 random(2);
    Corners      scribble, comb = {{0, 0}, {600, 0}};
    for (int i = 0; i < 5000; ++i)
        scribble.emplace_back(random() % 1000, random() % 1000);
    for (int i = 0; i < 300; ++i)
        comb.emplace_back(600 - 2 * i, i % 2 ? 700 : 100);
    const std::string path = (folder.path / "font.ttf").string();
    fs::ofstream(path, std::ios::binary) << truetype({"", polygon(scribble), polygon(comb)}).file();
    Font         font(engine, path);
    const auto   make = [&](const std::string &words, int gap = 0) {
        Shape shape(font, words);
        shape.text.letter_gap = gap;
        return try_emboss(project, &shape, {object_id(project), 0, SC_PART_PRINTED, ON_TOP});
    };
    const auto start = std::chrono::steady_clock::now();
    CHECK(make("A") == SC_UNSUPPORTED);
    CHECK(engine.error.message() == "A letter of this font is too complicated.");
    CHECK(make(std::string(1000, 'B')) == SC_UNSUPPORTED);
    CHECK(engine.error.message() == "The text is too long for this font, whose letters are very complicated.");
    CHECK(make(std::string(500, 'B'), -520) == SC_UNSUPPORTED); // all in the same place
    CHECK(engine.error.message() == "The shape is too complicated.");
    CHECK(std::chrono::duration<double>(std::chrono::steady_clock::now() - start).count() < 5);
    CHECK(make("B") == SC_OK);
}

// --- With everything else --------------------------------------------------------------------------------------------

TEST_CASE("A text is saved with its project", "[text][3mf]")
{
    Engine     engine;
    TempFolder folder;
    Project    project(engine, {cylinder(folder)});
    Font       font(engine, GENERATE(NANUM, SARABUN));
    Shape      shape(font, "A <b> & \"c\"\n\tżółć");
    shape.text                  = {shape.words.c_str(), 5.5, 12, 0.125, 30, -40, SC_TEXT_RIGHT, SC_TEXT_TOP, GENERATE(true, false)};
    shape.emboss.follow_surface = GENERATE(true, false);
    shape.emboss.depth          = 1.25;
    const uint64_t         object = object_id(project);
    const sc_surface_place place  = {{128, 113, 20}, {0, -1, 0}, 12, shape.emboss.follow_surface ? 0. : 0.75};
    const uint64_t         id     = emboss(project, &shape, {object, 0, SC_PART_PRINTED, place});
    REQUIRE(Settings(project, 0, 1).set("wall_loops", "4") == SC_OK);
    const json info = describe(project, object, id);
    CHECK(part_json(project, id)["name"] == "A b & c  żółć");
    const auto its = part_mesh(project, object, id);

    const std::string path = save(project, folder);
    const std::string xml  = read_zip_entry(path, "Metadata/model_settings.config");
    CHECK(xml.find("slic3rpe:text") != std::string::npos);
    CHECK(xml.find(FONTS) == std::string::npos); // no folders
    CHECK(xml.find("svg") == std::string::npos);

    Project        opened(engine, {path});
    const uint64_t new_object = object_id(opened), new_id = opened.objects()[0]["parts"][1]["id"];
    CHECK(opened.objects()[0]["parts"][1]["emboss"] == "text");
    check_same_shape(its, mesh_beside(opened, new_id, project));
    const json read = describe(opened, new_object, new_id);
    CHECK(read["text"] == info["text"]);
    CHECK(read["font"] == info["font"]);
    CHECK(read["depth"] == info["depth"]);
    CHECK(read["followSurface"] == info["followSurface"]);
    CHECK(read["place"]["angle"] == Approx(12).margin(2e-3));
    CHECK(read["place"]["distance"] == Approx(place.distance).margin(2e-3));

    // Making it again with the same values gives the same, although the mesh was moved by the file.
    REQUIRE(try_emboss(opened, &shape, {new_object, new_id}) == SC_OK);
    check_same_shape(its, mesh_beside(opened, new_id, project));
    CHECK_FALSE(volume_of(opened, new_id).emboss_shape->fix_3mf_tr.has_value());
    // And once more through a file.
    Project        again(engine, {save(opened, folder, "again.3mf")});
    const uint64_t last = again.objects()[0]["parts"][1]["id"];
    check_same_shape(its, mesh_beside(again, last, project));
    CHECK(describe(again, object_id(again), last)["text"] == info["text"]);
}

TEST_CASE("A text knows which font of a collection it has", "[text][3mf]")
{
    using namespace font_builder;
    Engine     engine;
    TempFolder folder;
    Project    project(engine, {CUBE});
    Tables     light = truetype({"", rectangle(0, 0, 300, 700)}), bold = truetype({"", rectangle(0, 0, 500, 700)});
    bold["name"]     = names({{1, "Test"}, {2, "Bold Italic"}});
    bold["OS/2"]     = u32(0) + u16(700) + std::string(56, 0) + u16(1) + u32(0);
    const std::string path = (folder.path / "both.ttc").string();
    fs::ofstream(path, std::ios::binary) << collection(light, bold);
    Font font(engine, path, 1);
    CHECK(font.json()["style"] == "Bold Italic");
    CHECK(font.json()["fonts"] == json({{{"family", "Test"}, {"style", "Regular"}}, {{"family", "Test"}, {"style", "Bold Italic"}}}));
    Shape          shape(font, "A");
    const uint64_t object = object_id(project), id = emboss(project, &shape, {object, 0, SC_PART_PRINTED, ON_TOP});
    const json     info = describe(project, object, id)["font"];
    CHECK(info == json({{"family", "Test"}, {"weight", 700}, {"italic", true}, {"file", "both.ttc"}, {"number", 1}}));
    const Vec3d size = box_of(part_mesh(project, object, id)).size();
    CHECK(size.x() / size.y() == Approx(5. / 7.).margin(1e-3));
    Project opened(engine, {save(project, folder)});
    CHECK(describe(opened, object_id(opened), opened.objects()[0]["parts"][1]["id"])["font"] == info);
}

TEST_CASE("A text of an opened project is moved and cut in without its font", "[text][3mf]")
{
    Engine         engine;
    TempFolder     folder;
    Project        project(engine, {CUBE});
    Font           font(engine, NANUM);
    Shape          shape(font, "gone");
    shape.text.align = SC_TEXT_LEFT; // so that the middle of the mesh is not at the origin
    emboss(project, &shape, {object_id(project), 0, SC_PART_PRINTED, IN_FRONT});
    Project        opened(engine, {save(project, folder)});
    const uint64_t object = object_id(opened), id = opened.objects()[0]["parts"][1]["id"];
    const Vec3d            middle = box_of(part_mesh(opened, object, opened.objects()[0]["parts"][0]["id"])).center();
    const sc_surface_place place  = {{middle.x() + 10, middle.y(), 10}, {1, 0, 0}, 0, 0};
    REQUIRE(try_emboss(opened, nullptr, {object, id, SC_PART_NEGATIVE, place}) == SC_OK);
    // The same as a new one there.
    const uint64_t other = emboss(project, &shape, {object_id(project), 0, SC_PART_NEGATIVE, AT_RIGHT});
    check_same_shape(mesh_beside(opened, id, project), part_mesh(project, object_id(project), other));
    CHECK(describe(opened, object, id)["place"]["point"][0] == Approx(middle.x() + 10).margin(1e-3));
    Project        again(engine, {save(opened, folder, "again.3mf")});
    const uint64_t last = again.objects()[0]["parts"][1]["id"];
    CHECK(describe(again, object_id(again), last)["place"]["point"][0] == Approx(138).margin(2e-3));
}

TEST_CASE("A project cannot make a text say something impossible", "[text][3mf][errors]")
{
    Engine     engine;
    TempFolder folder;
    Project    project(engine, {CUBE});
    Font       font(engine, NANUM);
    Shape      shape(font, "text");
    emboss(project, &shape, {object_id(project), 0, SC_PART_PRINTED, ON_TOP});
    const std::string path = save(project, folder), entry = "Metadata/model_settings.config", xml = read_zip_entry(path, entry);
    const auto        open = [&](const std::string &from, const std::string &to) {
        const size_t at = xml.find(from);
        INFO(from);
        REQUIRE(at != std::string::npos);
        write_zip_entry(path, entry, xml.substr(0, at) + to + xml.substr(at + from.size()));
        Project    opened(engine, {path});
        const json parts = opened.objects()[0]["parts"];
        REQUIRE(parts.size() == 2);
        if (parts[1]["emboss"].is_null())
            return json();
        REQUIRE(slice_summary(opened)["time"] > 0);
        save(opened, folder, "again.3mf");
        return describe(opened, object_id(opened), parts[1]["id"]);
    };
    CHECK(open("text=\"text\"", "text=\"text\"")["text"]["text"] == "text");
    CHECK(open("depth=\"1\"", "depth=\"nan\"").is_null());
    CHECK(open("depth=\"1\"", "depth=\"-3\"").is_null());
    CHECK(open("line_height=\"10\"", "line_height=\"0\"").is_null());
    CHECK(open("line_height=\"10\"", "line_height=\"inf\"").is_null());
    CHECK(open("horizontal=\"center\"", "horizontal=\"9\"")["text"]["align"] == 1);
    CHECK(open("font_descriptor=\"NanumGothic-Regular.ttf\"", "font_descriptor=\"/Users/someone/Fonts/My.ttf\"")["font"]["file"] == "My.ttf");
    CHECK(open("font_descriptor=\"NanumGothic-Regular.ttf\"", "font_descriptor=\"C:\\Fonts\\My.ttf\"")["font"]["file"] == "My.ttf");
    CHECK(open("face_name=\"NanumGothic\"", "face_name=\"B&amp;H &lt;x&gt;\"")["font"]["family"] == "BH x");
    // As the desktop app on a Mac writes it: without a file that could be found elsewhere.
    json other = open("font_descriptor=\"NanumGothic-Regular.ttf\" font_descriptor_type=\"file_name\"",
                      "font_descriptor=\"1;13;0;0;0;400;0;0;Arial\" font_descriptor_type=\"wxFontDescriptor_MacOsX\"")["font"];
    CHECK(other["file"].is_null());
    CHECK(other["number"].is_null());
    CHECK(other["family"] == "NanumGothic");
}

TEST_CASE("Texts go along with undo, splitting and simplifying", "[text]")
{
    Engine         engine;
    Project        project(engine, {CUBE});
    Font           font(engine, NANUM);
    Shape          shape(font, "abc");
    const uint64_t object = object_id(project);
    const uint64_t id     = emboss(project, &shape, {object, 0, SC_PART_PRINTED, ON_TOP});
    const json     info   = describe(project, object, id);

    SECTION("undo")
    {
        Snapshot snapshot(project);
        shape.words     = "other";
        shape.text.text = shape.words.c_str();
        REQUIRE(try_emboss(project, &shape, {object, id}) == SC_OK);
        snapshot.restore();
        CHECK(describe(project, object, id) == info);
        CHECK(part_json(project, id)["name"] == "abc");
    }
    SECTION("splitting into parts")
    {
        size_t count = 0;
        REQUIRE(sc_project_split_to_parts(project.handle, object, &count, engine.error.out()) == SC_OK);
        CHECK(count == 4);
        const json parts = project.objects()[0]["parts"];
        for (const json &part : parts)
            CHECK(part["emboss"].is_null());
    }
    SECTION("splitting into objects")
    {
        project.engine.json([&](char **out, sc_error *e) { return sc_project_split_to_objects(project.handle, object, out, e); });
        const json objects = project.objects();
        REQUIRE(objects.size() == 2);
        for (const json &item : objects)
            for (const json &part : item["parts"])
                CHECK(part["emboss"].is_null());
    }
    SECTION("simplifying")
    {
        size_t triangles = 0;
        REQUIRE(sc_project_simplify(project.handle, object, 0.05, 0, &triangles, engine.error.out()) == SC_OK);
        CHECK(describe(project, object, id)["text"] == info["text"]);
    }
    SECTION("it is the same object with more parts")
    {
        CHECK(project.objects()[0]["name"] == "20mm_cube.obj");
        REQUIRE(sc_project_part_remove(project.handle, object, id, engine.error.out()) == SC_OK);
        CHECK(project.objects()[0]["parts"].size() == 1);
    }
}

TEST_CASE("Cutting an object makes its raised texts ordinary parts", "[text][cut]")
{
    Engine         engine;
    Project        project(engine, {CUBE});
    Font           font(engine, NANUM);
    Shape          shape(font, "abc");
    const uint64_t object = object_id(project);
    emboss(project, &shape, {object, 0, SC_PART_PRINTED, ON_TOP});
    emboss(project, &shape, {object, 0, SC_PART_MODIFIER, ON_TOP});
    sc_cut options = {};
    options.point[0] = options.point[1] = 128;
    options.point[2]  = 10;
    options.normal[2] = 1;
    options.upper = options.lower = SC_CUT_KEEP;
    const json result = engine.json([&](char **out, sc_error *e) { return sc_project_cut(project.handle, object, &options, out, e); });
    const json objects = project.objects();
    for (const json &item : objects) {
        if (item["id"] != result["upper"])
            continue;
        REQUIRE(item["parts"].size() == 3);
        CHECK(item["parts"][1]["type"] == "part");
        CHECK(item["parts"][1]["emboss"].is_null());
        CHECK(item["parts"][2]["type"] == "modifier"); // stays whole, and a text
        CHECK(item["parts"][2]["emboss"] == "text");
        const uint64_t id  = item["parts"][2]["id"];
        const auto     top = box_of(part_mesh(project, item["id"], id)).max.z();
        shape.emboss.depth = 2;
        REQUIRE(try_emboss(project, &shape, {item["id"], id, SC_PART_MODIFIER}) == SC_OK);
        const auto box = box_of(part_mesh(project, item["id"], id));
        CHECK(box.max.z() == Approx(top).margin(1e-3));
        CHECK(box.size().z() == Approx(2).margin(1e-3));
    }
}

TEST_CASE("A text takes over what its file says", "[text][3mf]")
{
    Engine engine;
    REQUIRE(engine.select(SC_PRESET_FILAMENT, X1C_PLA, 1) == SC_OK);
    REQUIRE(engine.select(SC_PRESET_FILAMENT, X1C_PLA, 2) == SC_OK);
    TempFolder folder;
    Project    project(engine, {CUBE});
    Font       font(engine, NANUM);
    Shape      shape(font, "abc");
    emboss(project, &shape, {object_id(project), 0, SC_PART_PRINTED, ON_TOP});
    REQUIRE(Settings(project, 0, 1).filament(2) == SC_OK);
    REQUIRE(Settings(project, 0, 1).set("wall_loops", "5") == SC_OK);
    Project        opened(engine, {save(project, folder)});
    const uint64_t object = object_id(opened), id = opened.objects()[0]["parts"][1]["id"];
    CHECK(part_json(opened, id)["filament"].is_null());
    engine.json([&](char **out, sc_error *e) { return sc_project_object_take_over(opened.handle, object, SC_FILE_SETTINGS | SC_FILE_PLACES, out, e); });
    CHECK(part_json(opened, id)["filament"] == 2);
    CHECK(part_json(opened, id)["changed"] == json({"wall_loops"}));
    CHECK(describe(opened, object, id)["text"]["text"] == "abc");
    CHECK(describe(opened, object, id)["place"]["point"][2] == Approx(20).margin(2e-3));

    // A changed text keeps them, but there is nothing more to take over.
    REQUIRE(try_emboss(opened, &shape, {object, id}) == SC_OK);
    CHECK(part_json(opened, id)["filament"] == 2);
    CHECK(part_json(opened, id)["changed"] == json({"wall_loops"}));
    CHECK(opened.objects()[0]["file"].empty());
    // Its filament moves up with the others, and is the first one when it is gone.
    REQUIRE(sc_filament_remove(engine.handle, 1, engine.error.out()) == SC_OK);
    CHECK(part_json(opened, id)["filament"] == 1);
    REQUIRE(sc_filament_remove(engine.handle, 1, engine.error.out()) == SC_OK);
    CHECK(part_json(opened, id)["filament"] == 0);
    CHECK(describe(opened, object, id)["text"]["text"] == "abc");
}

TEST_CASE("A text that was lifted in the desktop app stays as it is", "[text]")
{
    // There, a flat text that is changed again after it was lifted is twice as far away. See create_mesh() and "from_surface".
    Engine         engine;
    Project        project(engine, {CUBE});
    Font           font(engine, NANUM);
    Shape          shape(font, "abc");
    const uint64_t object = object_id(project);
    const uint64_t id     = emboss(project, &shape, {object, 0, SC_PART_PRINTED, ON_TOP});
    ModelVolume   &part   = volume_of(project, id);
    Slic3r::TriangleMesh mesh = part.mesh();
    mesh.translate(0, 0, 3);
    part.set_mesh(std::move(mesh));
    shape.words        = "other";
    shape.text.text    = shape.words.c_str();
    shape.emboss.depth = 2;
    REQUIRE(try_emboss(project, &shape, {object, id}) == SC_OK);
    CHECK(box_of(part_mesh(project, object, id)).min.z() == Approx(23 - 0.015).margin(1e-3));
    REQUIRE(try_emboss(project, &shape, {object, id, SC_PART_PRINTED, ON_TOP}) == SC_OK);
    CHECK(box_of(part_mesh(project, object, id)).min.z() == Approx(20 - 0.015).margin(1e-3));
}

TEST_CASE("A text prints with its own filament", "[text]")
{
    Engine engine;
    REQUIRE(engine.select(SC_PRESET_FILAMENT, X1C_PLA, 1) == SC_OK);
    Project        project(engine, {CUBE});
    Font           font(engine, NANUM);
    Shape          shape(font, "II");
    const uint64_t object = object_id(project), id = emboss(project, &shape, {object, 0, SC_PART_PRINTED, ON_TOP});
    REQUIRE(Settings(project, 0, 1).filament(1) == SC_OK);
    shape.words     = "HH";
    shape.text.text = shape.words.c_str();
    REQUIRE(try_emboss(project, &shape, {object, id}) == SC_OK);
    CHECK(part_json(project, id)["filament"] == 1);
    const Printed printed = print(project);
    const Box     above   = {{100, 100, 20.05}, {160, 160, 30}};
    CHECK(printed.volume(OBJECT, above, 1) > 5);
    CHECK(printed.volume(OBJECT, above, 0) == 0);
}
