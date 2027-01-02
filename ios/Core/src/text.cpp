// Fonts and letters. See get_glyph() in the engine's Emboss.cpp, which does this with a reader that trusts the file.
#include "text.hpp"

#include <libslic3r/ClipperUtils.hpp>

#include <boost/nowide/convert.hpp>
#include <boost/nowide/utf/utf.hpp>

#include <algorithm>
#include <cmath>
#include <cstring>
#include <set>

using namespace Slic3r;
using core::Error;
using core::guard;
using core::require;
using nlohmann::json;

static constexpr size_t MAX_LETTERS = 1000, MAX_POINTS = 200'000;
static constexpr double SHAPE_SCALE = 0.001;          // from the engine: letters are in thousandths of a unit of the font
static constexpr double MAX_EXTENT  = 1'000'000'000.; // of a text in these, because the engine puts some of them in 32 bits

sc_font::sc_font(const std::string &path, int32_t number) : file(path, number)
{
    using Engine = Emboss::FontFile;
    letters      = Emboss::FontFileWithCache(
        std::make_unique<Engine>(std::make_unique<std::vector<unsigned char>>(1), // must not be empty
                                 std::vector<Engine::Info>{{file.ascent, file.descent, file.line_gap, file.units_per_em}}));
}

// --- Characters ------------------------------------------------------------------------------------------------------

using Utf8 = boost::nowide::utf::utf_traits<char>;

// XML cannot keep all characters, and a project with others could not be opened again.
static bool can_be_kept(uint32_t c)
{
    return boost::nowide::utf::is_valid_codepoint(c) && c >= 0x20 && (c < 0x7F || c >= 0xA0) && (c & 0xFFFE) != 0xFFFE;
}

std::string core::kept_name(const std::string &name)
{
    std::string result;
    for (auto at = name.begin(); at != name.end();) {
        const auto start = at;
        if (can_be_kept(Utf8::decode(at, name.end())))
            result.append(start, at);
    }
    return result;
}

std::wstring core::checked_text(const std::string &text)
{
    std::wstring result;
    for (auto at = text.begin(); at != text.end();) {
        const auto c = Utf8::decode(at, text.end());
        if (c == '\r')
            continue;
        if (!can_be_kept(c) && c != '\n' && c != '\t')
            throw Error(SC_VALIDATION_ERROR, "The text has characters that cannot be used.");
        if (result.size() == MAX_LETTERS)
            throw Error(SC_VALIDATION_ERROR, "The text is too long. It can have " + std::to_string(MAX_LETTERS) + " characters.");
        result += wchar_t(c);
    }
    return result;
}

std::vector<std::string> core::missing_characters(const FontFile &font, const std::wstring &text)
{
    std::vector<std::string> missing;
    std::set<wchar_t>        seen = {L'\n', L'\t'};
    for (const wchar_t c : text)
        if (seen.insert(c).second && font.glyph_of(char32_t(c)) == 0)
            missing.push_back(boost::nowide::narrow(std::wstring(1, c)));
    return missing;
}

// --- Shapes ----------------------------------------------------------------------------------------------------------

static Emboss::Glyph read_letter(const core::FontFile &font, int number, const FontProp &looks)
{
    static constexpr float RESOLUTION = 0.0125f; // mm
    Emboss::Glyph          letter;
    letter.advance_width = int((font.advance(number) + looks.char_gap.value_or(0)) / SHAPE_SCALE);
    const Polygons outline = font.outline(number, std::max(font.ascent * RESOLUTION / looks.size_in_mm, RESOLUTION));
    if (outline.empty())
        return letter;
    core::check_effort(outline, "A letter of this font is too complicated.");
    letter.shape = Emboss::heal_polygons(outline);
    if (letter.shape.empty())
        return letter;
    if (looks.boldness)
        letter.shape = union_ex(offset_ex(letter.shape, float(*looks.boldness / SHAPE_SCALE / looks.size_in_mm)));
    if (looks.skew) {
        const double slant = *looks.skew;
        const auto   lean  = [slant](Polygon &polygon) {
            for (Point &point : polygon.points)
                point.x() += coord_t(std::round(point.y() * slant));
        };
        for (ExPolygon &piece : letter.shape) {
            lean(piece.contour);
            std::for_each(piece.holes.begin(), piece.holes.end(), lean);
        }
    }
    return letter;
}

// Fills the cache with all letters of the text.
static void read_letters(sc_font &font, const std::wstring &text, const FontProp &looks, const core::Canceled &canceled)
{
    Emboss::Glyphs &letters = *font.letters.cache;
    const FontProp &old     = font.looks;
    if (old.size_in_mm != looks.size_in_mm || old.char_gap != looks.char_gap || old.boldness != looks.boldness || old.skew != looks.skew ||
        letters.size() > 2 * MAX_LETTERS) {
        letters.clear();
        font.looks = looks;
    }
    const auto add = [&](wchar_t c) {
        if (letters.count(c))
            return;
        canceled.check();
        const int number = font.file.glyph_of(char32_t(c));
        // What the font does not have takes no room, as in the desktop app.
        letters.emplace(int(c), number == 0 ? Emboss::Glyph() : read_letter(font.file, number, looks));
    };
    for (const wchar_t c : text)
        add(c == L'\t' ? L' ' : c);
}

static void check_extent(const sc_font &font, const std::wstring &text, const FontProp &looks)
{
    const Emboss::Glyphs &letters = *font.letters.cache;
    double                width = 0., height = 0.;
    size_t                points = 0;
    const auto            check = [](double x, double y) {
        if (x > MAX_EXTENT || y > MAX_EXTENT)
            throw Error(SC_VALIDATION_ERROR, "The text is too large.");
    };
    for (const wchar_t c : text) {
        if (c == L'\n') {
            width = 0.;
            height += std::abs(double(Emboss::get_line_height(*font.letters.font_file, looks)));
        } else {
            const Emboss::Glyph &letter = letters.at(c == L'\t' ? L' ' : c);
            width += std::abs(double(letter.advance_width)) * (c == L'\t' ? 4. : 1.);
            for (const ExPolygon &piece : letter.shape) {
                points += count_points(piece);
                for (const Point &point : piece.contour.points)
                    check(std::abs(double(point.x())) + width, std::abs(double(point.y())) + height);
            }
        }
        check(width, height);
        if (points > MAX_POINTS)
            throw Error(SC_UNSUPPORTED, "The text is too long for this font, whose letters are very complicated.");
    }
}

ExPolygonsWithIds core::shapes_of(sc_font &font, const std::wstring &text, const FontProp &looks, const Canceled &canceled)
{
    read_letters(font, text, looks, canceled);
    check_extent(font, text, looks);
    ExPolygonsWithIds shapes = Emboss::text2vshapes(font.letters, text, looks);
    if (std::all_of(shapes.begin(), shapes.end(), [](const ExPolygonsWithId &shape) { return shape.expoly.empty(); })) {
        const bool is_blank = std::all_of(text.begin(), text.end(), [](wchar_t c) { return c <= L' '; });
        throw Error(SC_VALIDATION_ERROR, !missing_characters(font.file, text).empty() ? "This font does not have the letters of this text." :
                                         looks.boldness && !is_blank                  ? "With this boldness nothing is left of the letters." :
                                                                                        "There are no letters in this text.");
    }
    return shapes;
}

// --- Names -----------------------------------------------------------------------------------------------------------

// From wxWidgets, as the desktop app writes them. It leaves out what is normal.
static constexpr std::pair<int, const char *> WEIGHTS[] = {{100, "thin"},     {200, "extraLight"}, {300, "light"}, {400, "normal"}, {500, "medium"},
                                                           {600, "semibold"}, {700, "bold"},       {800, "extraBold"}, {900, "heavy"}, {1000, "extraHeavy"}};

void core::describe_font(const FontFile &font, EmbossStyle &style)
{
    style.type = EmbossStyle::Type::file_path;
    style.path = kept_name(font.file);
    FontProp &prop = style.prop;
    prop.family.reset();
    prop.face_name.reset();
    prop.style.reset();
    prop.weight.reset();
    prop.collection_number.reset();
    if (!font.name().family.empty())
        prop.face_name = kept_name(font.name().family);
    if (font.italic)
        prop.style = "italic";
    const int weight = std::clamp((font.weight + 50) / 100, 1, 10) * 100;
    if (weight != 400)
        prop.weight = WEIGHTS[weight / 100 - 1].second;
    if (font.number != 0)
        prop.collection_number = unsigned(font.number);
    style.name = prop.face_name.value_or("");
    clean_font(style);
}

void core::clean_font(EmbossStyle &style)
{
    FontProp &prop = style.prop;
    for (std::optional<std::string> *text : {&prop.family, &prop.face_name, &prop.style, &prop.weight})
        if (*text) {
            std::string &name = **text;
            const auto   is_bad = [](char c) { return static_cast<unsigned char>(c) < 0x20 || std::strchr("<>&\"", c) != nullptr; };
            name.erase(std::remove_if(name.begin(), name.end(), is_bad), name.end());
            if (name.empty())
                text->reset();
        }
    if (style.type == EmbossStyle::Type::file_path || style.type == EmbossStyle::Type::undefined)
        style.path.erase(0, style.path.find_last_of("/\\") + 1); // the folder
    const auto [align, anchor] = prop.align;
    if (align < FontProp::HorizontalAlign::left || align > FontProp::HorizontalAlign::right || anchor < FontProp::VerticalAlign::top ||
        anchor > FontProp::VerticalAlign::bottom)
        prop.align = FontProp().align;
}

int core::weight_of(const FontProp &font)
{
    for (const auto &[weight, name] : WEIGHTS)
        if (font.weight == name)
            return weight;
    return 400;
}

// --- Contract --------------------------------------------------------------------------------------------------------

sc_status sc_font_open(const char *path, int32_t number, sc_font **font, sc_error *error)
{
    return guard(error, SC_FILE_ERROR, [&] {
        require(__func__, path, font);
        *font = new sc_font(path, number);
    });
}

void sc_font_destroy(sc_font *font)
{
    delete font;
}

sc_status sc_font_json(const sc_font *font, const char *text, char **out, sc_error *error)
{
    return guard(error, SC_INTERNAL_ERROR, [&] {
        require(__func__, font, out);
        const core::FontFile &file  = font->file;
        json                  fonts = json::array();
        for (const core::FontFile::Name &name : file.fonts)
            fonts.push_back({{"family", name.family}, {"style", name.style}});
        json result = fonts[size_t(file.number)];
        result.update({{"weight", file.weight},
                       {"italic", file.italic},
                       {"variable", file.variable},
                       {"unitsPerEm", file.units_per_em},
                       {"fonts", std::move(fonts)},
                       {"missing", text == nullptr ? std::vector<std::string>() : core::missing_characters(file, core::checked_text(text))}});
        *out = core::to_c_json(result);
    });
}
