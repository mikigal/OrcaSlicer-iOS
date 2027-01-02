// SVG drawings on objects.
#include "emboss.hpp"

#include "../src/emboss.hpp"

#include <catch2/generators/catch_generators.hpp>

#include <boost/filesystem/operations.hpp>

#include <chrono>
#include <random>

using Catch::Approx;
using nlohmann::json;
using Slic3r::Vec3d;
namespace fs = boost::filesystem;

static std::string svg(const std::string &body, const std::string &size = "width=\"40mm\" height=\"40mm\" viewBox=\"0 0 40 40\"")
{
    return "<?xml version=\"1.0\"?>\n<!-- made by hand -->\n<svg xmlns=\"http://www.w3.org/2000/svg\" " + size + ">" + body + "</svg>\n";
}

// 30 x 10 mm, with a hole of 5 x 5 mm on its left.
static const std::string PLATE = svg("<path fill-rule=\"evenodd\" d=\"M0 0H30V10H0Z M2 2H7V7H2Z\"/>");

static std::map<std::string, int> warnings(Engine &engine, const std::string &body)
{
    Drawing                    drawing(engine, svg(body));
    std::map<std::string, int> kinds;
    const json                 info = drawing.json();
    for (const json &warning : info["warnings"]) {
        kinds[warning["kind"]] = warning["count"];
        CHECK(warning["text"].get<std::string>().size() > 10);
    }
    return kinds;
}

// --- Files -----------------------------------------------------------------------------------------------------------

TEST_CASE("A drawing says how large it is", "[svg]")
{
    Engine  engine;
    Drawing plate(engine, PLATE, "My logo");
    CHECK(plate.json()["name"] == "My logo");
    CHECK(plate.json()["width"] == Approx(30).margin(1e-3));
    CHECK(plate.json()["height"] == Approx(10).margin(1e-3));
    CHECK(plate.json()["warnings"].empty());
    // 96 pixels are an inch.
    Drawing pixels(engine, "<svg width=\"960\" height=\"96\"><rect x=\"96\" width=\"192\" height=\"96\"/></svg>");
    CHECK(pixels.json()["width"] == Approx(50.8).margin(1e-3));
    CHECK(pixels.json()["height"] == Approx(25.4).margin(1e-3));
    // What is in quotes and comments does not end anything, and comments are not drawn.
    Drawing named(engine, "<?xml version=\"1.0\"?><!DOCTYPE svg [<!ENTITY a \"<rect width='90' height='90'/>\">]>" +
                              svg("<!-- > <rect width=\"35\" height=\"35\"/> --><rect id=\"a>b\" width=\"20\" height=\"5\"/><g id='\">'/>"));
    CHECK(named.json()["width"] == Approx(20).margin(1e-3));
    CHECK(named.json()["height"] == Approx(5).margin(1e-3));
    Drawing line(engine, svg("<path d=\"M10 10H30\" stroke=\"red\" stroke-width=\"2\" fill=\"none\"/>"));
    CHECK(line.json()["width"] == Approx(20).margin(1e-2));
    CHECK(line.json()["height"] == Approx(2).margin(1e-2));
}

TEST_CASE("A drawing says what cannot be used", "[svg]")
{
    Engine            engine;
    const std::string box = "<rect width=\"10\" height=\"10\"/>";
    using Kinds           = std::map<std::string, int>;
    CHECK(warnings(engine, box) == Kinds{});
    CHECK(warnings(engine, box + "<text x=\"1\" y=\"5\">Hello</text><text>again</text>") == Kinds{{"text", 2}});
    CHECK(warnings(engine, box + "<image href=\"a.png\" width=\"5\" height=\"5\"/>") == Kinds{{"image", 1}});
    CHECK(warnings(engine, "<defs><circle id=\"a\" r=\"2\"/></defs>" + box + "<use href=\"#a\"/>") == Kinds{{"reference", 1}});
    CHECK(warnings(engine, box + "<rect width=\"5\" height=\"5\" display=\"none\"/>") == Kinds{{"hidden", 1}});
    CHECK(warnings(engine, box + "<rect width=\"5\" height=\"5\" opacity=\"0.5\"/>") == Kinds{{"opacity", 1}});
    CHECK(warnings(engine, box + "<path d=\"M0 0H5\" stroke=\"red\" stroke-width=\"0.0005\"/>") == Kinds{{"thin", 1}});
    CHECK(warnings(engine, box + "<path d=\"M0 20H5V25\"/>") == Kinds{{"open", 1}});
    CHECK(warnings(engine, box + "<path d=\"M0 20H5\" stroke=\"red\"/>") == Kinds{}); // has nothing to fill
    CHECK(warnings(engine, "<defs><linearGradient id=\"g\"><stop offset=\"0\" stop-color=\"red\"/><stop offset=\"1\" stop-color=\"blue\"/></linearGradient></defs>"
                           "<rect width=\"10\" height=\"10\" fill=\"url(#g)\"/>") == Kinds{{"gradient", 1}});
    CHECK(warnings(engine, "<clipPath id=\"c\"><rect width=\"3\" height=\"3\"/></clipPath>" + box).count("clip") == 1);
    CHECK(warnings(engine, "<style>.a{fill:none}</style>" + box) == Kinds{{"style", 1}});
}

TEST_CASE("What is no drawing, or a damaged one, is refused", "[svg][errors]")
{
    Engine     engine;
    const auto status = [&](const std::string &text) {
        Drawing drawing(engine, text);
        CHECK((drawing.status == SC_OK) == (drawing.handle != nullptr));
        CHECK((drawing.status == SC_OK) == drawing.message.empty());
        return drawing.status;
    };
    CHECK(status("") == SC_FILE_ERROR);
    CHECK(status("hello") == SC_FILE_ERROR);
    CHECK(status("<html><body/></html>") == SC_FILE_ERROR);
    CHECK(status(std::string("<svg>\0</svg>", 12)) == SC_FILE_ERROR);
    CHECK(status("</svg>") == SC_FILE_ERROR);
    CHECK(status(read_file(NANUM).substr(0, 10000)) == SC_FILE_ERROR);
    for (size_t size : {20, 60, 110, 150, 185})
        CHECK(status(PLATE.substr(0, size)) == SC_FILE_ERROR);
    CHECK(status(PLATE.substr(0, PLATE.find("</svg>"))) == SC_FILE_ERROR);
    CHECK(status(svg("")) == SC_UNSUPPORTED);
    CHECK(status(svg("<text>only this</text>")) == SC_UNSUPPORTED);
    CHECK(engine.error.message().find("Text in the drawing is left out") != std::string::npos);
    CHECK(status(svg("<path d=\"M0 0L1e30 0L1e30 1e30Z\"/>")) == SC_FILE_ERROR);
    CHECK(status(svg("<path d=\"M0 0Lnan 0L5 inf\"/>")) != SC_OK);
    CHECK(status(svg("<rect width=\"10\" height=\"10\" transform=\"scale(1e20)\"/>")) == SC_FILE_ERROR);
    CHECK(status(svg("<path d=\"M0 0H30\" stroke=\"red\" stroke-width=\"1e9\"/>")) == SC_FILE_ERROR);
    sc_drawing *drawing = nullptr;
    CHECK(sc_drawing_open("/nowhere/a.svg", &drawing, engine.error.out()) == SC_FILE_ERROR);
    CHECK(sc_drawing_open(engine.folder.path.string().c_str(), &drawing, engine.error.out()) == SC_FILE_ERROR);
    CHECK(sc_drawing_open(nullptr, &drawing, engine.error.out()) == SC_INVALID_ARGUMENT);
    CHECK(drawing == nullptr);
}

TEST_CASE("Drawings that would take forever are refused at once", "[svg][errors]")
{
    Engine       engine;
    std::mt19937 random(1);
    const auto   number = [&](double most) { return std::to_string(std::uniform_real_distribution<double>(0, most)(random)); };
    const auto   check  = [&](const char *name, const std::string &text) {
        INFO(name);
        const auto start = std::chrono::steady_clock::now();
        Drawing    drawing(engine, text);
        CHECK(drawing.status == SC_UNSUPPORTED);
        CHECK(drawing.message == "This drawing is too complicated.");
        CHECK(std::chrono::duration<double>(std::chrono::steady_clock::now() - start).count() < 5);
    };
    const auto repeat = [](const std::string &text, int count) {
        std::string all;
        for (int i = 0; i < count; ++i)
            all += text;
        return all;
    };
    std::string scribble = "M0 0";
    for (int i = 0; i < 20000; ++i)
        scribble += "L" + number(40) + " " + number(40);
    check("crossings", svg("<path d=\"" + scribble + "\"/>"));
    check("crossings of a line", svg("<path fill=\"none\" stroke=\"red\" d=\"" + scribble + "\"/>"));
    std::string small = "M0 0";
    for (int i = 0; i < 20000; ++i)
        small += "L" + number(0.5) + " " + number(0.5);
    check("a line much wider than long", svg("<path fill=\"none\" stroke=\"red\" stroke-width=\"30\" stroke-linejoin=\"round\" d=\"" + small + "\"/>"));
    std::string ends, corners;
    for (int i = 0; i < 1200; ++i) {
        ends += "M0 " + std::to_string(60 * i) + "h1";
        corners += "M0 " + std::to_string(60 * i) + "h5v5z";
    }
    check("round ends", svg("<path fill=\"none\" stroke=\"red\" stroke-width=\"30\" stroke-linecap=\"round\" d=\"" + ends + "\"/>"));
    check("round corners", svg("<path fill=\"none\" stroke=\"red\" stroke-width=\"30\" stroke-linejoin=\"round\" d=\"" + corners + "\"/>"));
    check("dashes", svg("<path fill=\"none\" stroke=\"red\" stroke-dasharray=\"0.0002\" d=\"M0 0H4000\"/>"));
    const std::string box = "<rect width=\"10\" height=\"10\"/>";
    check("dashes of nothing", svg(box + "<path fill=\"none\" stroke=\"red\" stroke-dasharray=\"0.00001 0.00001\" d=\"M0 0H40\"/>"));
    check("elements", svg(box + repeat("<g/>", 250000)));
    check("shapes on each other", svg(repeat("<circle cx=\"20\" cy=\"20\" r=\"15\"/><circle cx=\"21\" cy=\"20\" r=\"15\"/>", 20000)));
    check("gradients", svg(box + "<defs>" + repeat("<linearGradient id=\"a\"/>", 5000) + "</defs>" + repeat("<rect width=\"1\" height=\"1\" fill=\"url(#b)\"/>", 5000)));
    std::string rings = "M0 0";
    for (int i = 0; i < 5000; ++i) {
        const std::string low = std::to_string(i * 0.003), high = std::to_string(40 - i * 0.003), size = std::to_string(40 - i * 0.006);
        rings += i % 2 ? "M" + low + " " + low + "h" + size + "v" + size + "h-" + size + "z" : "M" + low + " " + low + "v" + size + "h" + size + "v-" + size + "z";
    }
    check("one in the other", svg("<path d=\"" + rings + "\"/>"));
    Drawing large(engine, svg("<rect width=\"10\" height=\"10\"/>") + std::string(17 << 20, ' '));
    CHECK(large.status == SC_UNSUPPORTED);
    CHECK(large.message == "This drawing is too large.");
}

TEST_CASE("The effort of cleaning up is known before", "[svg][errors]")
{
    using Slic3r::Point;
    const auto bars = [](int count, coord_t height) {
        Slic3r::Polygons result;
        for (int i = 0; i < count; ++i)
            result.push_back({Point(1000 * i, 0), Point(1000 * i + 500, 0), Point(1000 * i + 500, height), Point(1000 * i, height)});
        return result;
    };
    // A narrow band that goes up in steps.
    const auto band = [](int steps) {
        Slic3r::Polygon result;
        for (int i = 0; i < steps; ++i)
            result.points.emplace_back(-1000 - i % 2, 10 * i);
        for (int i = steps; i-- > 0;)
            result.points.emplace_back(-500 - i % 2, 10 * i + 5);
        return result;
    };
    std::mt19937 random(5);
    const auto   scribble = [&](int count) {
        Slic3r::Polygon result;
        for (int i = 0; i < count; ++i)
            result.points.emplace_back(coord_t(random() % 1000000), coord_t(random() % 1000000));
        return result;
    };
    const auto is_fine = [](const Slic3r::Polygons &outlines) {
        try {
            core::check_effort(outlines, "Too much.");
            return true;
        } catch (const core::Error &error) {
            CHECK(error.status == SC_UNSUPPORTED);
            CHECK(std::string(error.what()) == "Too much.");
            return false;
        }
    };
    CHECK(is_fine({}));
    CHECK(is_fine(bars(1900, 1000))); // beside each other
    CHECK_FALSE(is_fine(bars(2100, 1000)));
    CHECK(is_fine({band(490000)})); // many lines
    CHECK_FALSE(is_fine({band(510000)}));
    Slic3r::Polygons both = bars(1500, 100000);
    both.push_back(band(2500)); // many lines beside many heights
    CHECK(is_fine(both));
    both.back() = band(5000);
    CHECK_FALSE(is_fine(both));
    CHECK(is_fine({scribble(300)})); // crossings
    CHECK_FALSE(is_fine({scribble(800)}));
}

TEST_CASE("Damaged drawings never crash", "[svg][errors]")
{
    Engine            engine;
    std::mt19937      random(7);
    const std::string whole = svg("<defs><linearGradient id=\"g\" x1=\"0\" gradientTransform=\"rotate(3)\"><stop offset=\"0\" stop-color=\"#123\"/></linearGradient></defs>"
                                  "<g transform=\"matrix(1 0.2 -0.1 1 3 4) scale(0.9)\"><path fill=\"url(#g)\" stroke=\"rgb(1,2,3)\" stroke-width=\"0.3\" stroke-dasharray=\"2,1 1\" "
                                  "stroke-linejoin=\"round\" stroke-linecap=\"round\" d=\"M1 2c3-4 5 6 7 8s1 1 2 2q3 3 4 1t2 2a3 4 10 1 0 5 5zM20 20h5v5l-2 3z\"/>"
                                  "<ellipse cx=\"5\" cy=\"5\" rx=\"3\" ry=\"2\"/><polygon points=\"1,1 2,3 4,0\"/></g>");
    Drawing good(engine, whole);
    INFO(good.message);
    REQUIRE(good.status == SC_OK);
    int opened = 0, refused = 0;
    for (int i = 0; i < 3000; ++i) {
        std::string text = whole;
        for (int change = 0; change < 1 + i % 4; ++change) {
            const size_t at = random() % text.size();
            switch (random() % 4) {
            case 0: text[at] = char(random() % 256); break;
            case 1: text.erase(at, random() % 20); break;
            case 2: text.insert(at, text.substr(random() % text.size(), random() % 30)); break;
            default: text[at] = "0123456789.-eE\"'<>/ "[random() % 20];
            }
        }
        Drawing drawing(engine, text);
        drawing.status == SC_OK ? ++opened : ++refused;
        if (drawing.status != SC_OK)
            CHECK((drawing.status == SC_FILE_ERROR || drawing.status == SC_UNSUPPORTED));
    }
    CHECK(opened > 100);
    CHECK(refused > 100);
}

// --- On objects ------------------------------------------------------------------------------------------------------

TEST_CASE("A drawing has the size that was asked for", "[svg]")
{
    Engine         engine;
    Project        project(engine, {CUBE});
    Drawing        drawing(engine, PLATE, "Plate");
    Shape          shape(drawing, 15, 5, 1);
    const uint64_t object = object_id(project);
    const uint64_t id     = emboss(project, &shape, {object, 0, SC_PART_PRINTED, ON_TOP});
    auto           its    = part_mesh(project, object, id);
    Vec3d          size   = box_of(its).size();
    CHECK(size.x() == Approx(15).margin(1e-3));
    CHECK(size.y() == Approx(5).margin(1e-3));
    CHECK(size.z() == Approx(1).margin(1e-3));
    CHECK(box_of(its).center().x() == Approx(128).margin(1e-3)); // placed by its middle
    CHECK(volume_of(its) == Approx(15 * 5 - 2.5 * 2.5).epsilon(1e-3)); // with its hole
    CHECK(part_json(project, id)["name"] == "Plate");
    CHECK(part_json(project, id)["emboss"] == "drawing");
    // It is not upside down: the hole is at the top on the left.
    double left = 0;
    for (const auto &vertex : its.vertices)
        if (vertex.y() > 128 + 1.49 && vertex.y() < 128 + 1.51)
            left = vertex.x();
    CHECK(left < 125.1);
    CHECK(left != 0);

    // With other proportions, in place.
    shape.emboss.width  = 8;
    shape.emboss.height = 12;
    shape.emboss.depth  = 2;
    REQUIRE(try_emboss(project, &shape, {object, id}) == SC_OK);
    size = box_of(part_mesh(project, object, id)).size();
    CHECK(size.x() == Approx(8).margin(1e-3));
    CHECK(size.y() == Approx(12).margin(1e-3));
    CHECK(size.z() == Approx(2).margin(1e-3));
    const json info = describe(project, object, id);
    CHECK(info["text"].is_null());
    CHECK(info["font"].is_null());
    CHECK(info["drawing"] == json({{"name", "Plate"}, {"width", 8.}, {"height", 12.}}));
    CHECK(info["depth"] == 2.);
    CHECK(info["place"]["point"][2] == Approx(20).margin(1e-3));
}

TEST_CASE("Curves of a drawing stay smooth when it is enlarged", "[svg]")
{
    Engine         engine;
    Project        project(engine, {CUBE});
    Drawing        drawing(engine, svg("<circle cx=\"2\" cy=\"2\" r=\"1\"/>"));
    Shape          shape(drawing, 100, 100, 1);
    const uint64_t object = object_id(project);
    const double   size   = volume_of(part_mesh(project, object, emboss(project, &shape, {object, 0, SC_PART_PRINTED, ON_TOP})));
    CHECK(size == Approx(M_PI * 50 * 50).epsilon(2e-3));
}

TEST_CASE("A drawing is cut in, printed and an object of its own", "[svg]")
{
    Engine  engine;
    Project project(engine, {CUBE});
    Drawing drawing(engine, PLATE);
    Shape   shape(drawing, 15, 5, 2);
    const uint64_t object = object_id(project);
    const Box      above  = {{100, 100, 20.05}, {160, 160, 30}}, inside = {{125.5, 126, 18.3}, {135, 130, 30}};
    SECTION("raised")
    {
        emboss(project, &shape, {object, 0, SC_PART_PRINTED, ON_TOP});
        CHECK(print(project).volume(OBJECT, above) == Approx(2 * (15 * 5 - 2.5 * 2.5)).epsilon(0.1));
    }
    SECTION("cut in")
    {
        emboss(project, &shape, {object, 0, SC_PART_NEGATIVE, ON_TOP});
        CHECK(print(project).volume(OBJECT, inside) < 1);
    }
    SECTION("alone")
    {
        uint64_t part = 0, alone = 0;
        REQUIRE(try_emboss(project, &shape, {}, &part, &alone) == SC_OK);
        const auto box = box_of(mesh_of(project, alone));
        CHECK(box.size().x() == Approx(15).margin(1e-3));
        CHECK(box.min.z() == Approx(0).margin(1e-4));
        CHECK(box.center().y() == Approx(128).margin(1e-3));
        CHECK(project.objects()[1]["name"] == "drawing");
        CHECK(describe(project, alone, part)["drawing"]["width"] == Approx(15).margin(1e-3));
    }
    SECTION("nothing that is out of range")
    {
        for (const auto &[width, height] : {std::pair(0., 5.), {5., 0.001}, {10001., 5.}, {5., std::nan("")}, {-5., 5.}}) {
            shape.emboss.width  = width;
            shape.emboss.height = height;
            CHECK(try_emboss(project, &shape, {object, 0, SC_PART_PRINTED, ON_TOP}) == SC_INVALID_ARGUMENT);
        }
        CHECK(project.objects()[0]["parts"].size() == 1);
    }
}

TEST_CASE("A drawing follows the surface, and moves without its file", "[svg][surface]")
{
    Engine     engine;
    TempFolder folder;
    Project    project(engine, {write_obj(folder, "cylinder.obj", Slic3r::its_make_cylinder(15, 30, M_PI / 180))});
    const uint64_t object = object_id(project);
    uint64_t       id     = 0;
    {
        Drawing drawing(engine, PLATE);
        Shape   shape(drawing, 15, 5, 1);
        shape.emboss.follow_surface = true;
        id = emboss(project, &shape, {object, 0, SC_PART_PRINTED, sc_surface_place{{128, 113, 15}, {0, -1, 0}, 0, 0}});
    }
    const auto radii = [&] {
        std::pair<double, double> result = {1e9, 0};
        const auto                its    = part_mesh(project, object, id);
        for (const auto &vertex : its.vertices) {
            const double radius = std::hypot(vertex.x() - 128, vertex.y() - 128);
            result              = {std::min(result.first, radius), std::max(result.second, radius)};
        }
        return result;
    };
    CHECK(radii().first == Approx(14.985).margin(0.03));
    const double size = volume_of(part_mesh(project, object, id));
    CHECK(size == Approx(15 * 5 - 2.5 * 2.5).epsilon(0.03));
    REQUIRE(try_emboss(project, nullptr, {object, id, SC_PART_PRINTED, sc_surface_place{{113, 128, 12}, {-1, 0, 0}, 90, 0}}) == SC_OK);
    CHECK(box_of(part_mesh(project, object, id)).size().z() == Approx(15).margin(1e-2));
    CHECK(radii().first == Approx(14.985).margin(0.03));
    CHECK(box_of(part_mesh(project, object, id)).max.x() < 114);
    CHECK(describe(project, object, id)["drawing"]["width"] == Approx(15).margin(1e-3));
    // Also into it, and the shape is made again there.
    REQUIRE(try_emboss(project, nullptr, {object, id, SC_PART_NEGATIVE, sc_surface_place{{113, 128, 12}, {-1, 0, 0}, 90, 0}}) == SC_OK);
    CHECK(radii().second < 15.05);
}

TEST_CASE("A drawing of a part can be taken out, also from a file", "[svg][3mf]")
{
    Engine         engine;
    TempFolder     folder;
    Project        project(engine, {CUBE});
    Drawing        drawing(engine, PLATE, "Lögo & <Co>");
    Shape          shape(drawing, 15, 5, 1);
    const uint64_t object = object_id(project);
    const uint64_t id     = emboss(project, &shape, {object, 0, SC_PART_PRINTED, IN_FRONT});
    emboss(project, &shape, {object, 0, SC_PART_MODIFIER, AT_RIGHT}); // the same once more
    const auto        its  = part_mesh(project, object, id);
    const std::string path = save(project, folder);
    const std::string xml  = read_zip_entry(path, "Metadata/model_settings.config");
    CHECK(xml.find("slic3rpe:shape") != std::string::npos);
    CHECK(xml.find(drawing.folder.path.string()) == std::string::npos); // no folders
    CHECK(read_zip_entry(path, "3D/L__go___Co.svg") == PLATE);
    CHECK(read_zip_entry(path, "3D/L__go___Co_2.svg") == PLATE);

    Project    opened(engine, {path});
    const json parts = opened.objects()[0]["parts"];
    REQUIRE(parts.size() == 3);
    CHECK(parts[1]["emboss"] == "drawing");
    CHECK(parts[2]["emboss"] == "drawing");
    const uint64_t last = parts[1]["id"];
    check_same_shape(mesh_beside(opened, last, project), its);
    const json info = describe(opened, object_id(opened), last);
    CHECK(info["drawing"]["width"] == Approx(15).margin(1e-3));
    CHECK(info["drawing"]["height"] == Approx(5).margin(1e-3));
    CHECK(info["drawing"]["name"] == "Lögo & <Co>");

    sc_drawing *taken = nullptr;
    REQUIRE(sc_project_part_drawing(opened.handle, object_id(opened), last, &taken, engine.error.out()) == SC_OK);
    Shape again(drawing, 30, 10, 3);
    again.emboss.drawing = taken;
    REQUIRE(try_emboss(opened, &again, {object_id(opened), last}) == SC_OK);
    sc_drawing_destroy(taken);
    CHECK(box_of(part_mesh(opened, object_id(opened), last)).size().x() == Approx(30).margin(2e-3));
    CHECK(box_of(part_mesh(opened, object_id(opened), last)).size().y() == Approx(3).margin(2e-3));
    taken = nullptr;
    CHECK(sc_project_part_drawing(opened.handle, object_id(opened), parts[0]["id"], &taken, engine.error.out()) == SC_INVALID_ARGUMENT);
    CHECK(taken == nullptr);

    // The desktop app escapes the name once more each time it saves.
    ModelVolume &part                  = volume_of(opened, last);
    part.emboss_shape->svg_file->path = "L&amp;amp;ö &amp;amp;amp;lt;Co&gt;.svg";
    Project passed_on(engine, {save(opened, folder)});
    CHECK(describe(passed_on, object_id(passed_on), passed_on.objects()[0]["parts"][1]["id"])["drawing"]["name"] == "L&ö <Co>");
}

TEST_CASE("Names with characters that XML cannot keep do not spoil the project", "[svg][font][3mf]")
{
    Engine     engine;
    TempFolder folder;
    Project    project(engine, {CUBE});
    Drawing    drawing(engine, PLATE, "lo\x01go\x7f\n2");
    Shape      svg(drawing, 15, 5, 1);
    std::string data = read_file(NANUM);
    for (size_t at = 0; (at = data.find(std::string("\0N\0a\0n\0u\0m", 10), at)) != std::string::npos; ++at)
        data[at] = data[at + 1] = char(0xFF); // no character
    const std::string path = (folder.path / "My\x02 font.ttf").string();
    boost::filesystem::ofstream(path, std::ios::binary) << data;
    Font  font(engine, path);
    Shape text(font, "abc");
    CHECK(font.json()["family"].get<std::string>().size() == std::string("?anumGothic").size() + 2);
    const uint64_t object = object_id(project);
    emboss(project, &svg, {object, 0, SC_PART_PRINTED, IN_FRONT});
    emboss(project, &text, {object, 0, SC_PART_PRINTED, ON_TOP});
    Project    opened(engine, {save(project, folder)});
    const json parts = opened.objects()[0]["parts"];
    CHECK(describe(opened, object_id(opened), parts[1]["id"])["drawing"]["name"] == "logo2");
    CHECK(describe(opened, object_id(opened), parts[2]["id"])["font"]["family"] == "anumGothic");
    CHECK(describe(opened, object_id(opened), parts[2]["id"])["font"]["file"] == "My font.ttf");
}

TEST_CASE("A project cannot bring a harmful drawing", "[svg][3mf][errors]")
{
    Engine     engine;
    TempFolder folder;
    Project    project(engine, {CUBE});
    Drawing    drawing(engine, PLATE, "logo");
    Shape      shape(drawing, 15, 5, 1);
    emboss(project, &shape, {object_id(project), 0, SC_PART_PRINTED, ON_TOP});
    const std::string path = save(project, folder), entry = "Metadata/model_settings.config", xml = read_zip_entry(path, entry);

    SECTION("that is broken")
    {
        write_zip_entry(path, "3D/logo.svg", PLATE.substr(0, 120));
        Project        opened(engine, {path});
        const uint64_t id = opened.objects()[0]["parts"][1]["id"];
        char          *out = nullptr;
        CHECK(sc_project_part_emboss_json(opened.handle, object_id(opened), id, &out, engine.error.out()) == SC_FILE_ERROR);
        sc_drawing *taken = nullptr;
        CHECK(sc_project_part_drawing(opened.handle, object_id(opened), id, &taken, engine.error.out()) == SC_FILE_ERROR);
        CHECK(slice_summary(opened)["time"] > 0); // its shape is there
        // Another one can take its place.
        CHECK(try_emboss(opened, &shape, {object_id(opened), id}) == SC_OK);
        CHECK(describe(opened, object_id(opened), id)["drawing"]["name"] == "logo");
    }
    SECTION("that is too large")
    {
        write_zip_entry(path, "3D/logo.svg", PLATE + std::string(17 << 20, ' '));
        Project     opened(engine, {path});
        sc_drawing *taken = nullptr;
        CHECK(sc_project_part_drawing(opened.handle, object_id(opened), opened.objects()[0]["parts"][1]["id"], &taken, engine.error.out()) == SC_UNSUPPORTED);
        CHECK(engine.error.message() == "This drawing is too large.");
    }
    SECTION("that is somewhere else on this device")
    {
        const std::string secret = (folder.path / "secret.svg").string();
        fs::ofstream(secret) << PLATE;
        std::string       changed = xml;
        const std::string name    = "filepath=\"logo.svg\" filepath3mf=\"3D/logo.svg\"";
        REQUIRE(changed.find(name) != std::string::npos);
        changed.replace(changed.find(name), name.size(), "filepath=\"" + secret + "\" filepath3mf=\"3D/other.svg\"");
        write_zip_entry(path, entry, changed);
        Project opened(engine, {path});
        CHECK(opened.objects()[0]["parts"].size() == 2);
        CHECK(opened.objects()[0]["parts"][1]["emboss"].is_null()); // only a shape
        const std::string again = save(opened, folder, "again.3mf");
        CHECK(read_zip_entry(again, entry).find("secret") == std::string::npos);
    }
    SECTION("with the folders of someone")
    {
        std::string       changed = xml;
        const std::string name    = GENERATE("/Users/someone/logo.svg", "C:\\Users\\someone\\logo.svg");
        changed.replace(changed.find("filepath=\"logo.svg\""), 19, "filepath=\"" + name + "\"");
        write_zip_entry(path, entry, changed);
        Project opened(engine, {path});
        CHECK(describe(opened, object_id(opened), opened.objects()[0]["parts"][1]["id"])["drawing"]["name"] == "logo");
        CHECK(read_zip_entry(save(opened, folder, "again.3mf"), entry).find("someone") == std::string::npos);
    }
}

TEST_CASE("Pieces of a drawing are no drawings", "[svg]")
{
    Engine         engine;
    Project        project(engine, {CUBE});
    Drawing        drawing(engine, svg("<rect width=\"4\" height=\"4\"/><rect x=\"6\" width=\"4\" height=\"4\"/>"));
    Shape          shape(drawing, 10, 4, 1);
    const uint64_t object = object_id(project), id = emboss(project, &shape, {object, 0, SC_PART_PRINTED, ON_TOP});
    SECTION("parts")
    {
        size_t count = 0;
        REQUIRE(sc_project_split_to_parts(project.handle, object, &count, engine.error.out()) == SC_OK);
        CHECK(count == 3);
        const json parts = project.objects()[0]["parts"];
        for (const json &part : parts)
            CHECK(part["emboss"].is_null());
    }
    SECTION("objects")
    {
        engine.json([&](char **out, sc_error *e) { return sc_project_split_to_objects(project.handle, object, out, e); });
        REQUIRE(project.objects().size() == 2);
        CHECK(project.objects()[1]["parts"][0]["emboss"] == "drawing"); // this one is whole
        CHECK(describe(project, object_id(project, 1), project.objects()[1]["parts"][0]["id"])["drawing"]["width"] == Approx(10).margin(1e-3));
    }
    SECTION("undo")
    {
        const json info = describe(project, object, id);
        Snapshot   snapshot(project);
        REQUIRE(sc_project_part_remove(project.handle, object, id, engine.error.out()) == SC_OK);
        snapshot.restore();
        CHECK(describe(project, object, id) == info);
    }
}

TEST_CASE("A text is not turned into a drawing", "[svg][text][errors]")
{
    Engine         engine;
    Project        project(engine, {CUBE});
    Font           font(engine, NANUM);
    Drawing        drawing(engine, PLATE);
    Shape          text(font, "Text"), picture(drawing, 10, 5);
    const uint64_t object = object_id(project);
    const uint64_t a = emboss(project, &text, {object, 0, SC_PART_PRINTED, ON_TOP}), b = emboss(project, &picture, {object, 0, SC_PART_PRINTED, ON_TOP});
    CHECK(try_emboss(project, &picture, {object, a}) == SC_INVALID_ARGUMENT);
    CHECK(try_emboss(project, &text, {object, b}) == SC_INVALID_ARGUMENT);
    sc_drawing *taken = nullptr;
    CHECK(sc_project_part_drawing(project.handle, object, a, &taken, engine.error.out()) == SC_INVALID_ARGUMENT);
    text.emboss.drawing = drawing.handle; // both
    CHECK(try_emboss(project, &text, {object, a}) == SC_INVALID_ARGUMENT);
    CHECK(part_json(project, a)["emboss"] == "text");
}

TEST_CASE("Drawings and texts on several plates", "[svg][text][plates]")
{
    Engine         engine;
    Project        first(engine, {CUBE}), second(engine, {CUBE});
    Font           font(engine, NANUM);
    Drawing        wide(engine, svg("<rect width=\"8\" height=\"2\"/>"), "logo"), high(engine, svg("<rect width=\"2\" height=\"8\"/>"), "logo");
    Shape          one(wide, 8, 2), other(high, 2, 8), words(font, "Text");
    const uint64_t a = object_id(first), b = object_id(second);
    const uint64_t drawn[] = {emboss(first, &one, {a, 0, SC_PART_PRINTED, ON_TOP}), emboss(second, &other, {b, 0, SC_PART_PRINTED, ON_TOP})};
    const uint64_t text    = emboss(first, &words, {a, 0, SC_PART_PRINTED, IN_FRONT});

    SECTION("in one file they stay apart, also with the same name")
    {
        const std::string path   = (engine.folder.path / "plates.3mf").string();
        sc_project       *both[] = {first.handle, second.handle};
        REQUIRE(sc_projects_export_3mf(both, 2, path.c_str(), nullptr, engine.error.out()) == SC_OK);
        CHECK(!read_zip_entry(path, "3D/logo.svg").empty());
        CHECK(read_zip_entry(path, "3D/logo.svg") != read_zip_entry(path, "3D/logo_2.svg"));
        Project    opened(engine, {path});
        const json objects = opened.objects();
        REQUIRE(objects.size() == 2);
        const double sizes[2][2] = {{8, 2}, {2, 8}};
        for (size_t i : {0, 1}) {
            const json drawing = describe(opened, objects[i]["id"], objects[i]["parts"][1]["id"])["drawing"];
            CHECK(drawing["name"] == "logo");
            CHECK(drawing["width"] == Approx(sizes[i][0]).margin(1e-3));
            CHECK(drawing["height"] == Approx(sizes[i][1]).margin(1e-3));
        }
        CHECK(objects[0]["parts"][2]["emboss"] == "text");
    }
    SECTION("they move and can be changed there")
    {
        const json info[] = {describe(first, a, drawn[0]), describe(first, a, text)};
        uint64_t   id     = 0;
        REQUIRE(sc_project_object_move(first.handle, a, second.handle, &id, engine.error.out()) == SC_OK);
        CHECK(describe(second, id, drawn[0]) == info[0]);
        CHECK(describe(second, id, text) == info[1]);
        words.text.size = 5;
        CHECK(emboss(second, &words, {id, text}) == text);
        CHECK(describe(second, id, text)["text"]["size"] == Approx(5));

        REQUIRE(sc_project_object_copy(second.handle, id, first.handle, &id, engine.error.out()) == SC_OK);
        const json parts = first.objects()[0]["parts"];
        CHECK(describe(first, id, parts[1]["id"])["drawing"] == info[0]["drawing"]);
        CHECK(parts[2]["emboss"] == "text");
        CHECK(parts[2]["id"] != text);
    }
}
