// Reading fonts, compared with the engine, which does it with stb_truetype.
#include "emboss.hpp"
#include "font_builder.hpp"

#include "../src/text.hpp"

#include <libslic3r/Emboss.hpp>

#include <catch2/matchers/catch_matchers.hpp>

#include <boost/filesystem/operations.hpp>

#include <random>

using Catch::Approx;
namespace fs = boost::filesystem;

// Both start a closed line at another point.
static Slic3r::Polygons in_order(const Slic3r::ExPolygons &shape)
{
    Slic3r::Polygons result = to_polygons(shape);
    for (Slic3r::Polygon &polygon : result)
        std::rotate(polygon.points.begin(), std::min_element(polygon.points.begin(), polygon.points.end()), polygon.points.end());
    std::sort(result.begin(), result.end(), [](const auto &a, const auto &b) { return a.points < b.points; });
    return result;
}

TEST_CASE("Letters are the same as those of the engine", "[font]")
{
    int compared = 0;
    for (const char *name : {"NanumGothic-Regular.ttf", "NanumGothic-Bold.ttf", "Sarabun-SemiBold.ttf", "Sarabun-Medium.ttf", "HarmonyOS_Sans_SC_Regular.ttf"}) {
        const std::string    path = FONTS + name;
        const core::FontFile font(path, 0);
        const auto           engine = Slic3r::Emboss::create_font_file(path.c_str());
        REQUIRE(engine != nullptr);
        CHECK(font.ascent == engine->infos[0].ascent);
        CHECK(font.descent == engine->infos[0].descent);
        CHECK(font.line_gap == engine->infos[0].linegap);
        CHECK(font.units_per_em == engine->infos[0].unit_per_em);
        for (char32_t c = 0x21; c < 0x3000; c += c < 0x250 ? 1 : 37) {
            const auto glyph = Slic3r::Emboss::letter2glyph(*engine, 0, c, 10.f);
            CHECK((font.glyph_of(c) != 0) == glyph.has_value());
            if (!glyph)
                continue;
            const int  number = font.glyph_of(c);
            const auto shape  = Slic3r::Emboss::heal_polygons(font.outline(number, 10.f)).expolygons;
            INFO(name << " " << uint32_t(c));
            CHECK(font.advance(number) == glyph->advance_width);
            CHECK(in_order(shape) == in_order(glyph->shape));
            ++compared;
        }
    }
    CHECK(compared > 1500);
}

TEST_CASE("Whole texts are the same as those of the engine", "[font]")
{
    for (const std::string &path : {NANUM, NANUM_BOLD, SARABUN}) {
        sc_font                           font(path, 0);
        Slic3r::Emboss::FontFileWithCache engine(Slic3r::Emboss::create_font_file(path.c_str()));
        Slic3r::FontProp                  looks(7.5f);
        const std::wstring                text = L"Ala ma\n\tkota, a kot ma 3 psy!\n한글 ก?";
        for (int change = 0; change < 6; ++change) {
            if (change == 1)
                looks.boldness = 40.f;
            if (change == 2)
                looks.skew = 0.3f;
            if (change == 3)
                looks.char_gap = 120;
            if (change == 4)
                looks.line_gap = -50;
            if (change == 5)
                looks.align = {Slic3r::FontProp::HorizontalAlign::right, Slic3r::FontProp::VerticalAlign::top};
            engine.cache->clear();
            const auto expected = Slic3r::Emboss::text2vshapes(engine, text, looks);
            const auto made     = core::shapes_of(font, text, looks, {});
            REQUIRE(made.size() == expected.size());
            for (size_t i = 0; i < made.size(); ++i) {
                INFO(path << " letter " << i << " change " << change);
                CHECK(made[i].id == expected[i].id);
                CHECK(in_order(made[i].expoly) == in_order(expected[i].expoly));
            }
            CHECK(Slic3r::Emboss::get_text_shape_scale(looks, *font.letters.font_file) == Slic3r::Emboss::get_text_shape_scale(looks, *engine.font_file));
            CHECK(Slic3r::Emboss::get_line_height(*font.letters.font_file, looks) == Slic3r::Emboss::get_line_height(*engine.font_file, looks));
        }
        // A tab is as wide as spaces, also when there is no space.
        sc_font    other(path, 0);
        const auto tabs = core::shapes_of(other, L"a\tb", looks, {}), expected = Slic3r::Emboss::text2vshapes(engine, L"a\tb", looks);
        REQUIRE(tabs.size() == 3);
        CHECK(in_order(tabs[2].expoly) == in_order(expected[2].expoly));
    }
}

// --- Fonts made for the tests ----------------------------------------------------------------------------------------

using namespace font_builder;

static std::string write(const TempFolder &folder, const std::string &bytes)
{
    const std::string path = (folder.path / "font.ttf").string();
    fs::ofstream(path, std::ios::binary | std::ios::trunc) << bytes;
    return path;
}

// Each uses other commands.
static const Strings LETTERS = {
    "endchar",
    "50 100 rmoveto 100 0 0 200 -100 0 rlineto endchar",
    "10 0 20 5 hstemhm 30 4 hintmask #e0 300 hmoveto 200 150 -200 hlineto endchar",
    "1 2 3 4 5 6 vstem 1 2 hstem 5 6 hstemhm 8 9 cntrmask #f8 20 vmoveto 100 50 80 120 hvcurveto -60 -40 -90 -30 5 vhcurveto endchar",
    "0 0 rmoveto 100 0 50 50 0 100 rrcurveto 10 20 30 40 50 60 -100 -30 rcurveline endchar",
    "0 0 rmoveto 100 0 0 50 20 30 -10 40 rlinecurve endchar",
    "0 0 rmoveto 5 40 10 30 60 vvcurveto 6 70 10 -30 80 hhcurveto 120 vlineto endchar",
    "0 0 rmoveto 50 20 30 50 50 20 50 hflex 0 200 rlineto -20 10 -30 10 -40 5 -20 0 -30 -15 -40 -10 50 flex endchar",
    "0 0 rmoveto 50 10 30 10 50 50 30 -10 50 hflex1 0 100 rlineto -20 10 -30 10 -40 5 -20 0 -30 -15 -40 flex1 endchar",
    "0 0 rmoveto 10 50 10 60 5 70 10 50 -30 60 20 flex1 200 100 rlineto endchar",
    "100 100 rmoveto -107 callsubr -107 callgsubr -106 callsubr endchar",
    "1.5 2.25 rmoveto 2000 0 0 1200.75 -1500 0 rlineto 100 -1100 rmoveto 50 500 50 -500 rlineto endchar",
};
static const Strings GLOBALS = {"150 vlineto -100 hlineto return"};
static const Strings LOCALS = {"100 hlineto return", "-50 20 rlineto -107 callgsubr return"}, OTHERS = {"300 hlineto return", "-70 20 rlineto return"};

static void check_like_engine(const std::string &path, int count)
{
    const core::FontFile font(path, 0);
    const auto           engine = Slic3r::Emboss::create_font_file(path.c_str());
    REQUIRE(engine != nullptr);
    for (int i = -1; i <= count; ++i) {
        INFO("letter " << i);
        const auto glyph = Slic3r::Emboss::letter2glyph(*engine, 0, 'A' + i, 3.f);
        REQUIRE(glyph.has_value() == (i >= 0 && i < count));
        const int number = font.glyph_of(char32_t('A' + i));
        CHECK((number != 0) == glyph.has_value());
        if (!glyph)
            continue;
        CHECK(font.advance(number) == glyph->advance_width);
        CHECK_FALSE(glyph->shape.empty());
        CHECK(in_order(Slic3r::Emboss::heal_polygons(font.outline(number, 3.f)).expolygons) == in_order(glyph->shape));
    }
}

TEST_CASE("Letters of OpenType fonts are the same as those of the engine", "[font]")
{
    TempFolder folder;
    const int  count = int(LETTERS.size()) - 1;
    check_like_engine(write(folder, opentype(LETTERS, GLOBALS, {LOCALS}).file()), count);
    // With two dictionaries: the letter that calls a local part is the eleventh glyph.
    const std::string ranges = u8(3) + u16(2) + u16(0) + u8(0) + u16(10) + u8(1) + u16(count + 1);
    check_like_engine(write(folder, opentype(LETTERS, GLOBALS, {LOCALS, OTHERS}, ranges).file()), count);
    check_like_engine(write(folder, opentype(LETTERS, GLOBALS, {LOCALS, OTHERS}, u8(0) + std::string(10, 0) + std::string(size_t(count) - 9, 1)).file()), count);
}

TEST_CASE("All kinds of character maps are the same as in the engine", "[font]")
{
    TempFolder folder;
    Strings    letters = {""};
    for (int i = 0; i < 20; ++i)
        letters.push_back(rectangle(i, 10, 100 + i, 200));
    for (int format : {0, 4, 6, 12, 13}) {
        INFO("format " << format);
        Tables font  = truetype(letters);
        font["cmap"] = characters(format, 20);
        check_like_engine(write(folder, font.file()), 20);
    }
    Tables font  = truetype(letters);
    font["cmap"] = characters(2, 20); // for old Chinese fonts
    CHECK_THROWS_WITH(core::FontFile(write(folder, font.file()), 0), "This font has no list of its letters that this app can read.");
    // More characters than glyphs.
    font["cmap"] = characters(6, 30);
    const core::FontFile few(write(folder, font.file()), 0);
    CHECK(few.glyph_of('A' + 19) == 20);
    CHECK(few.glyph_of('A' + 20) == 0);
}

TEST_CASE("Letters are put together from others", "[font]")
{
    TempFolder folder;
    const auto box = [](const core::FontFile &font, char32_t c) {
        const Slic3r::BoundingBox box = get_extents(font.outline(font.glyph_of(c), 1.f));
        return std::vector<coord_t>{box.min.x(), box.min.y(), box.max.x(), box.max.y()};
    };
    const core::FontFile font(write(folder, truetype({"", rectangle(100, 200, 300, 400), composite(1, 10, 20), composite(1, 10, 20, 8, {0.5}),
                                                      composite(1, 10, 20, 0x40, {0.5, 1.5}), composite(1, 10, 20, 0x80, {0., 1., -1., 0.}),
                                                      composite(3, 5, 5, 8, {0.5}), composite(1, 10, 20, 8 | 0x800, {0.5})}).file()), 0);
    using Box = std::vector<coord_t>;
    CHECK(box(font, 'A') == Box{100000, 200000, 400000, 600000});
    CHECK(box(font, 'B') == Box{110000, 220000, 410000, 620000});
    CHECK(box(font, 'C') == Box{60000, 120000, 210000, 320000});
    CHECK(box(font, 'D') == Box{60000, 320000, 210000, 920000});
    CHECK(box(font, 'E') == Box{-590000, 120000, -190000, 420000}); // a quarter turn
    CHECK(box(font, 'F') == Box{35000, 65000, 110000, 165000});
    CHECK(box(font, 'G') == Box{55000, 110000, 205000, 310000}); // the distance is scaled too
}

TEST_CASE("A font of a collection is found by its number", "[font]")
{
    TempFolder folder;
    Tables     first = truetype({"", rectangle(0, 0, 100, 100)}), second = opentype(LETTERS, GLOBALS, {LOCALS});
    first["name"]    = names({{1, "Old Light"}, {2, "Regular"}, {16, "Old"}, {17, "Light"}});
    const std::string path = write(folder, collection(first, second));
    for (int number : {0, 1}) {
        const core::FontFile font(path, number);
        REQUIRE(font.fonts.size() == 2);
        CHECK(font.fonts[0].family == "Old");
        CHECK(font.fonts[0].style == "Light");
        CHECK(font.fonts[1].family == "Test");
        CHECK(font.name().family == (number == 0 ? "Old" : "Test"));
        CHECK((font.glyph_of('C') != 0) == (number == 1));
    }
    for (int number : {-1, 2, 1000000})
        CHECK_THROWS_WITH(core::FontFile(path, number), "The file has no font number " + std::to_string(number) + ".");
}

// What happens to the first letter of a font.
static std::string failure(const TempFolder &folder, const Tables &font)
{
    try {
        const core::FontFile file(write(folder, font.file()), 0);
        file.outline(file.glyph_of('A'), 1.f);
        return "";
    } catch (const core::Error &error) {
        return error.what();
    }
}

TEST_CASE("Fonts that lie are refused", "[font][errors]")
{
    TempFolder        folder;
    const std::string damaged = "This font is damaged.", complicated = "A letter of this font is too complicated.";
    const Strings     square  = {"", rectangle(0, 0, 100, 100)};
    REQUIRE(failure(folder, truetype(square)) == "");
    REQUIRE(failure(folder, opentype(LETTERS, GLOBALS, {LOCALS})) == "");
    const auto change = [&](const std::string &table, size_t at, const std::string &bytes) {
        Tables font = truetype(square);
        font[table].replace(at, bytes.size(), bytes);
        return failure(folder, font);
    };
    CHECK(change("head", 18, u16(0)) == damaged);                          // no size
    CHECK(change("hhea", 34, u16(0)) == damaged);                          // no widths
    CHECK(change("hhea", 4, u16(0) + u16(0) + u16(0)) == damaged);         // no height
    CHECK(change("loca", 4, u32(0x7FFFFFF0)) == damaged);                  // a letter beyond the end
    CHECK(change("glyf", 10, u16(0xFFFF)) == damaged);                     // more points than there are
    Tables font = truetype(square);
    font.erase("hmtx");
    CHECK(failure(folder, font) == damaged);
    font.erase("glyf");
    CHECK(failure(folder, font) == "The letters of this font are stored in a way this app cannot read.");

    std::string large = truetype(square).file(); // the list says that the first table has 300 MB
    large.replace(12 + 12, 4, u32(300'000'000));
    CHECK_THROWS_WITH(core::FontFile(write(folder, large), 0), "This font is too large.");
    large.replace(12 + 12, 4, u32(1'000'000)); // and now more than there is
    CHECK_THROWS_WITH(core::FontFile(write(folder, large), 0), damaged);

    // Letters that are made of themselves, directly and by another, and that say they are made of a great many.
    CHECK(failure(folder, truetype({"", composite(1, 0, 0)})) == damaged);
    CHECK(failure(folder, truetype({"", composite(2, 0, 0), composite(1, 0, 0)})) == damaged);
    CHECK(failure(folder, truetype({"", composite(9, 0, 0)})) == damaged);
    Strings doubled = {""};
    for (int i = 1; i <= 14; ++i)
        doubled.push_back(composite(i + 1, 0, 0, 0x20) + composite(i + 1, 1, 1).substr(10));
    doubled.push_back(rectangle(0, 0, 100, 100));
    CHECK(failure(folder, truetype(doubled)) == damaged);

    const auto letter = [&](const std::string &text, const Strings &locals = LOCALS) {
        return failure(folder, opentype({"endchar", text, "endchar", "endchar"}, GLOBALS, {locals}));
    };
    CHECK(letter("10 10 rmoveto 100 hlineto 100 vlineto endchar") == "");
    CHECK(letter("10 10 rmoveto 100 hlineto 100 vlineto") == damaged); // no end
    CHECK(letter("rmoveto endchar") == damaged);
    CHECK(letter("10 rmoveto endchar") == damaged);
    CHECK(letter("return") == damaged);
    CHECK(letter("20 callsubr endchar") == damaged);
    CHECK(letter("-108 callsubr endchar") == damaged);
    CHECK(letter("-107 callsubr endchar", {"-107 callsubr return"}) == damaged);
    CHECK(letter("30000 30000 rmoveto 30000 hlineto endchar") == damaged);
    std::string many, twice;
    for (int i = 0; i < 49; ++i)
        many += "1 ";
    CHECK(letter(many + "rlineto endchar") == damaged);
    // Each calls the next one forty times.
    Strings locals;
    for (int i = 0; i < 5; ++i) {
        std::string calls;
        for (int k = 0; k < 40; ++k)
            calls += std::to_string(i - 106) + " callsubr ";
        locals.push_back(calls + "return");
    }
    locals.push_back("return");
    CHECK(letter("-107 callsubr endchar", locals) == complicated);
    locals.back() = "0 hlineto return";
    CHECK(letter("0 0 rmoveto -107 callsubr endchar", locals) == complicated);
}

// --- Damage ----------------------------------------------------------------------------------------------------------

static sc_status open_and_use(const std::string &path)
{
    try {
        const core::FontFile font(path, 0);
        for (char32_t c : U"Ab%ż한éAgBCDEFGHIJK") {
            const int glyph = font.glyph_of(c);
            font.advance(glyph);
            font.outline(glyph, 10.f);
        }
        return SC_OK;
    } catch (const core::Error &error) {
        CHECK_FALSE(std::string(error.what()).empty());
        return error.status;
    }
}

TEST_CASE("Damaged fonts never crash", "[font][errors]")
{
    TempFolder        folder;
    const std::string path = (folder.path / "font.ttf").string();
    std::mt19937      random(3);
    int               good = 0, damaged = 0;
    for (const std::string &name : {std::string("NanumGothic-Regular.ttf"), std::string("Sarabun-Medium.ttf")}) {
        const std::string whole = read_file(FONTS + name);
        for (size_t part = 0; part < 60; ++part) { // cut off
            fs::ofstream(path, std::ios::binary | std::ios::trunc) << whole.substr(0, part < 30 ? part * 12 : whole.size() * part / 60);
            const sc_status status = open_and_use(path);
            CHECK((status == SC_FILE_ERROR || status == SC_UNSUPPORTED || part >= 50)); // the last tables are not used
        }
        for (int i = 0; i < 1000; ++i) {
            std::string text = whole;
            // The tables that are read, and their list, which are a small part of the file.
            for (int change = 0; change < 1 + i % 8; ++change)
                text[i % 2 ? random() % 400 : random() % text.size()] = char(random() % 256);
            fs::ofstream(path, std::ios::binary | std::ios::trunc) << text;
            const sc_status status = open_and_use(path);
            CHECK((status == SC_OK || status == SC_FILE_ERROR || status == SC_UNSUPPORTED));
            status == SC_OK ? ++good : ++damaged;
        }
    }
    CHECK(good > 200);
    CHECK(damaged > 200);

    good = damaged = 0;
    const std::string ranges = u8(3) + u16(2) + u16(0) + u8(0) + u16(10) + u8(1) + u16(int(LETTERS.size()));
    for (const std::string &whole : {opentype(LETTERS, GLOBALS, {LOCALS}).file(), opentype(LETTERS, GLOBALS, {LOCALS, OTHERS}, ranges).file()})
        for (int i = 0; i < 5000; ++i) {
            std::string text = whole;
            for (int change = 0; change < 1 + i % 4; ++change)
                text[random() % text.size()] = char(random() % 256);
            if (i % 10 == 0)
                text.resize(random() % text.size());
            const sc_status status = open_and_use(write(folder, text));
            CHECK((status == SC_OK || status == SC_FILE_ERROR || status == SC_UNSUPPORTED));
            status == SC_OK ? ++good : ++damaged;
        }
    CHECK(good > 1000);
    CHECK(damaged > 1000);
}
