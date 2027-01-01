// Pictures of the plate in G-code and 3MF files. Apple's decoder reads them back.
#include "support.hpp"

#include <catch2/catch_test_macros.hpp>
#include <catch2/generators/catch_generators.hpp>

#include <CoreGraphics/CoreGraphics.h>
#include <ImageIO/ImageIO.h>

#include <boost/beast/core/detail/base64.hpp>
#include <boost/filesystem/operations.hpp>

#include <algorithm>
#include <regex>
#include <thread>

using Color = std::array<int, 4>;
using Dimensions  = std::pair<int, int>;

static constexpr const char *MK4 = "Prusa MK4 0.4 nozzle";
static constexpr Color       TOP_LEFT{200, 30, 60, 255}, TOP_RIGHT{20, 180, 40, 255}, BOTTOM_LEFT{10, 50, 220, 255}, BOTTOM_RIGHT{0, 0, 0, 0};

// Draws four areas with different colours, so that a picture that is flipped or has its colours mixed up shows.
struct Painter
{
    std::vector<Dimensions>             asked;
    Dimensions                          refused; // has no picture
    bool                          started_empty = true;
    const std::thread::id         thread        = std::this_thread::get_id();
    bool                          same_thread   = true;
    sc_picture_source             source{this, [](void *context, int32_t width, int32_t height, uint8_t *rgba) {
        Painter &painter = *static_cast<Painter *>(context);
        painter.asked.emplace_back(width, height);
        painter.same_thread &= std::this_thread::get_id() == painter.thread;
        painter.started_empty &= std::all_of(rgba, rgba + size_t(width) * height * 4, [](uint8_t value) { return value == 0; });
        for (int y = 0; y < height; ++y)
            for (int x = 0; x < width; ++x) {
                const Color &color = y < height / 2 ? (x < width / 2 ? TOP_LEFT : TOP_RIGHT) : (x < width / 2 ? BOTTOM_LEFT : BOTTOM_RIGHT);
                std::copy(color.begin(), color.end(), rgba + (size_t(y) * width + x) * 4);
            }
        return Dimensions(width, height) != painter.refused;
    }};
};

struct Image
{
    explicit Image(const std::string &file)
    {
        CFDataRef        data   = CFDataCreate(nullptr, reinterpret_cast<const UInt8 *>(file.data()), CFIndex(file.size()));
        CGImageSourceRef source = CGImageSourceCreateWithData(data, nullptr);
        CGImageRef       image  = CGImageSourceCreateImageAtIndex(source, 0, nullptr);
        CFRelease(source);
        CFRelease(data);
        REQUIRE(image != nullptr);
        size  = {int(CGImageGetWidth(image)), int(CGImageGetHeight(image))};
        row   = CGImageGetBytesPerRow(image);
        bytes = CGImageGetBitsPerPixel(image) / 8;
        CFDataRef copied = CGDataProviderCopyData(CGImageGetDataProvider(image));
        pixels.assign(CFDataGetBytePtr(copied), CFDataGetBytePtr(copied) + CFDataGetLength(copied));
        CFRelease(copied);
        CGImageRelease(image);
    }

    Color at(int x, int y) const
    {
        const uint8_t *pixel = &pixels[y * row + x * bytes];
        return {pixel[0], pixel[1], pixel[2], bytes == 4 ? pixel[3] : 255};
    }

    void check_areas() const
    {
        const int x = size.first / 4, y = size.second / 4;
        CHECK(at(x, y) == TOP_LEFT);
        CHECK(at(3 * x, y) == TOP_RIGHT);
        CHECK(at(x, 3 * y) == BOTTOM_LEFT);
        CHECK(at(3 * x, 3 * y)[3] == 0);
    }

    Dimensions                 size;
    size_t               row, bytes;
    std::vector<uint8_t> pixels;
};

struct Embedded
{
    std::string tag;
    Dimensions        size;
    std::string file;
};

static std::vector<Embedded> pictures_in(const std::string &gcode)
{
    std::vector<Embedded> found;
    const std::regex      begin("; (thumbnail\\w*) begin (\\d+)x(\\d+) (\\d+)\n");
    for (std::sregex_iterator it(gcode.begin(), gcode.end(), begin), end; it != end; ++it) {
        const std::string tag   = (*it)[1];
        const size_t      start = it->position() + it->length(), stop = gcode.find("; " + tag + " end\n", start);
        REQUIRE(stop != std::string::npos);
        std::string text = std::regex_replace(gcode.substr(start, stop - start), std::regex("; |\n"), "");
        CHECK(text.size() == std::stoul((*it)[4]));
        std::string file(boost::beast::detail::base64::decoded_size(text.size()), '\0');
        file.resize(boost::beast::detail::base64::decode(file.data(), text.data(), text.size()).first);
        found.push_back({tag, {std::stoi((*it)[2]), std::stoi((*it)[3])}, std::move(file)});
    }
    return found;
}

static std::string slice(Project &project, const sc_picture_source *pictures)
{
    Slice slice(project, pictures);
    INFO(project.engine.error.message());
    REQUIRE(slice.started == SC_OK);
    REQUIRE(slice.wait() == SC_OK);
    return slice.gcode();
}

static void choose_mk4(Engine &engine)
{
    REQUIRE(sc_vendor_install(engine.handle, "Prusa", engine.error.out()) == SC_OK);
    REQUIRE(engine.select(SC_PRESET_PRINTER, MK4) == SC_OK);
}

TEST_CASE("G-code has the pictures the printer wants", "[pictures]")
{
    Engine engine;
    choose_mk4(engine);
    REQUIRE(engine.settings(SC_PRESET_PRINTER)["values"]["thumbnails"] == "16x16/QOI, 313x173/QOI, 440x240/QOI, 480x240/QOI, 640x480/PNG");
    Project                 project(engine, {model("20mm_cube.obj")});
    const std::vector<Dimensions> wanted = {{16, 16}, {313, 173}, {440, 240}, {480, 240}, {640, 480}};

    SECTION("all of them, drawn before slicing")
    {
        Painter painter;
        Slice   slice(project, &painter.source);
        REQUIRE(slice.started == SC_OK);
        CHECK(painter.asked == wanted); // already
        CHECK(painter.same_thread);
        CHECK(painter.started_empty);
        REQUIRE(slice.wait() == SC_OK);
        CHECK(painter.asked.size() == wanted.size());

        const std::vector<Embedded> found = pictures_in(slice.gcode());
        REQUIRE(found.size() == wanted.size());
        for (size_t i = 0; i < 4; ++i) {
            CHECK(found[i].tag == "thumbnail_QOI");
            CHECK(found[i].size == wanted[i]);
            CHECK(found[i].file.substr(0, 4) == "qoif");
            CHECK(found[i].file.substr(14, 4) == "\xFE\xC8\x1E\x3C"); // the first pixel, TOP_LEFT
        }
        CHECK(found[4].tag == "thumbnail");
        const Image picture(found[4].file);
        CHECK(picture.size == wanted[4]);
        picture.check_areas();
    }
    SECTION("without the one the app could not draw")
    {
        Painter painter;
        painter.refused = {313, 173};
        const std::vector<Embedded> found = pictures_in(slice(project, &painter.source));
        REQUIRE(found.size() == 4);
        CHECK(std::none_of(found.begin(), found.end(), [&](const Embedded &picture) { return picture.size == painter.refused; }));
    }
    SECTION("they do not change the toolpaths")
    {
        Painter    painter;
        const auto toolpaths = [](const std::string &gcode) { return gcode.substr(gcode.find("\nG")); };
        CHECK((toolpaths(slice(project, &painter.source)) == toolpaths(slice(project, nullptr))));
        CHECK(pictures_in(slice(project, nullptr)).empty());
    }
    SECTION("a size in two formats is drawn once")
    {
        REQUIRE(engine.set(SC_PRESET_PRINTER, "thumbnails", "64x32/PNG, 64x32/JPG") == SC_OK);
        Painter                     painter;
        const std::vector<Embedded> found = pictures_in(slice(project, &painter.source));
        CHECK(painter.asked == std::vector<Dimensions>{{64, 32}});
        REQUIRE(found.size() == 2);
        Image(found[0].file).check_areas();
        CHECK(found[1].tag == "thumbnail_JPG");
        const Image jpg(found[1].file);
        CHECK(jpg.size == Dimensions(64, 32));
        for (int channel = 0; channel < 3; ++channel)
            CHECK(std::abs(jpg.at(8, 8)[channel] - TOP_LEFT[channel]) < 12);
    }
    SECTION("none when the setting is empty")
    {
        REQUIRE(engine.set(SC_PRESET_PRINTER, "thumbnails", "") == SC_OK);
        Painter painter;
        CHECK(pictures_in(slice(project, &painter.source)).empty());
        CHECK(painter.asked.empty());
    }
}

TEST_CASE("G-code for printers of Bambu Lab has no pictures", "[pictures]")
{
    Engine  engine;
    Project project(engine, {model("20mm_cube.obj")});
    Painter painter;
    CHECK(pictures_in(slice(project, &painter.source)).empty());
    CHECK(painter.asked.empty());
}

TEST_CASE("A saved project has a picture", "[pictures][3mf]")
{
    Engine                        engine;
    Project                       project(engine, {model("20mm_cube.obj")});
    const boost::filesystem::path path = engine.folder.path / "cube.3mf";
    Painter                       painter;
    const auto save = [&](const sc_picture_source *pictures) {
        const sc_status status = sc_project_export_3mf(project.handle, path.c_str(), pictures, engine.error.out());
        INFO(engine.error.message());
        REQUIRE(status == SC_OK);
    };

    SECTION("in the two sizes of the desktop app")
    {
        save(&painter.source);
        CHECK(painter.asked == std::vector<Dimensions>{{512, 512}});
        CHECK(painter.same_thread);
        const Image large(read_zip_entry(path, "Metadata/plate_1.png")), small(read_zip_entry(path, "Metadata/plate_1_small.png"));
        CHECK(large.size == Dimensions(512, 512));
        CHECK(small.size == Dimensions(128, 128));
        large.check_areas();
        small.check_areas();
        // File managers and printers find it through these.
        const std::string relations = read_zip_entry(path, "_rels/.rels");
        CHECK(relations.find("/Metadata/plate_1.png") != std::string::npos);
        CHECK(relations.find("/Metadata/plate_1_small.png") != std::string::npos);
        CHECK(read_zip_entry(path, "Metadata/model_settings.config").find("Metadata/plate_1.png") != std::string::npos);
    }
    SECTION("or none")
    {
        painter.refused = {512, 512};
        save(GENERATE(true, false) ? &painter.source : nullptr);
        CHECK(read_zip_entry(path, "_rels/.rels").find(".png") == std::string::npos);
        CHECK(read_zip_entry(path, "Metadata/model_settings.config").find(".png") == std::string::npos);
    }
    CHECK(Project(engine, {path.string()}).objects().size() == 1);
}
