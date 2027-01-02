// The algorithms are those of stb_truetype 1.20 by Sean Barrett, which is in the public domain. See deps_src/imgui/imstb_truetype.h.
#include "font_file.hpp"
#include "common.hpp"

#include <boost/filesystem/fstream.hpp>
#include <boost/filesystem/operations.hpp>

#include <algorithm>
#include <cmath>
#include <map>

using namespace Slic3r;
namespace fs = boost::filesystem;
using core::Bytes;
using core::Error;
using core::FontFile;

// More than any real font needs. The largest ones of Apple have 60 MB of outlines and glyphs of 5000 points.
static constexpr size_t MAX_FONTS = 512, MAX_TABLES = 512, MAX_TABLE_SIZE = 200'000'000, MAX_VERTICES = 50'000, MAX_POINTS = 50'000;
static constexpr int    MAX_DEPTH = 16, MAX_PARTS = 2'000, MAX_STEPS = 500'000;

[[noreturn]] static void damaged()
{
    throw Error(SC_FILE_ERROR, "This font is damaged.");
}

[[noreturn]] static void too_complicated()
{
    throw Error(SC_UNSUPPORTED, "A letter of this font is too complicated.");
}

uint8_t Bytes::u8(size_t at) const
{
    if (at >= length)
        damaged();
    return data[at];
}

Bytes Bytes::part(size_t from, size_t size) const
{
    if (from > length || size > length - from)
        damaged();
    return {data + from, size};
}

// --- Tables ----------------------------------------------------------------------------------------------------------

static constexpr uint32_t tag(const char (&name)[5])
{
    return uint32_t(name[0]) << 24 | uint32_t(name[1]) << 16 | uint32_t(name[2]) << 8 | uint32_t(name[3]);
}

// Only what is needed is read, because a collection can have a hundred megabytes.
class Tables
{
public:
    explicit Tables(const std::string &path) : file(path, std::ios::binary)
    {
        boost::system::error_code failed;
        size = fs::file_size(path, failed);
        if (!file || failed || !fs::is_regular_file(path))
            throw Error(SC_FILE_ERROR, "The font file cannot be opened.");
        const std::vector<uint8_t> head = read(0, 12);
        const uint32_t             type = Bytes(head.data(), head.size()).u32(0);
        if (type == tag("ttcf")) {
            const uint32_t count = Bytes(head.data(), head.size()).u32(8);
            if (count == 0 || count > MAX_FONTS)
                damaged();
            const std::vector<uint8_t> list = read(12, 4 * count);
            for (size_t i = 0; i < count; ++i)
                offsets.push_back(Bytes(list.data(), list.size()).u32(4 * i));
        } else if (type == 0x00010000 || type == tag("true") || type == tag("OTTO"))
            offsets.push_back(0);
        else
            throw Error(SC_UNSUPPORTED, "This is not a font this app can read. It needs a TrueType or OpenType font.");
    }

    size_t count() const { return offsets.size(); }

    void open(size_t number)
    {
        entries.clear();
        const std::vector<uint8_t> head  = read(offsets[number], 12);
        const size_t               count = Bytes(head.data(), head.size()).u16(4);
        if (count == 0 || count > MAX_TABLES)
            damaged();
        const std::vector<uint8_t> list = read(offsets[number] + 12, 16 * count);
        const Bytes                bytes(list.data(), list.size());
        for (size_t i = 0; i < count; ++i)
            entries.emplace(bytes.u32(16 * i), std::make_pair(bytes.u32(16 * i + 8), bytes.u32(16 * i + 12)));
    }

    bool has(uint32_t name) const { return entries.count(name) > 0; }

    std::vector<uint8_t> table(uint32_t name)
    {
        const auto found = entries.find(name);
        if (found == entries.end())
            damaged();
        return read(found->second.first, found->second.second);
    }

private:
    std::vector<uint8_t> read(uint64_t from, uint64_t length)
    {
        if (length > MAX_TABLE_SIZE)
            throw Error(SC_UNSUPPORTED, "This font is too large.");
        if (from > size || length > size - from)
            damaged();
        std::vector<uint8_t> bytes(length);
        file.clear();
        file.seekg(std::streamoff(from));
        if (length > 0 && !file.read(reinterpret_cast<char *>(bytes.data()), std::streamsize(length)))
            throw Error(SC_FILE_ERROR, "The font file cannot be read.");
        return bytes;
    }

    fs::ifstream                                     file;
    uint64_t                                         size = 0;
    std::vector<uint32_t>                            offsets;
    std::map<uint32_t, std::pair<uint32_t, uint32_t>> entries;
};

// --- Names -----------------------------------------------------------------------------------------------------------

static std::string from_utf16(Bytes text)
{
    std::string result;
    for (size_t i = 0; i + 1 < text.size(); i += 2) {
        char32_t c = text.u16(i);
        if (c >= 0xD800 && c < 0xDC00 && i + 3 < text.size() && text.u16(i + 2) >= 0xDC00 && text.u16(i + 2) < 0xE000) {
            c = 0x10000 + ((c - 0xD800) << 10) + (text.u16(i + 2) - 0xDC00);
            i += 2;
        }
        if (c < 0x20 || (c >= 0xD800 && c < 0xE000))
            continue;
        if (c < 0x80)
            result += char(c);
        else if (c < 0x800)
            result += {char(0xC0 | c >> 6), char(0x80 | (c & 0x3F))};
        else if (c < 0x10000)
            result += {char(0xE0 | c >> 12), char(0x80 | (c >> 6 & 0x3F)), char(0x80 | (c & 0x3F))};
        else
            result += {char(0xF0 | c >> 18), char(0x80 | (c >> 12 & 0x3F)), char(0x80 | (c >> 6 & 0x3F)), char(0x80 | (c & 0x3F))};
    }
    return result;
}

static std::string from_ascii(Bytes text)
{
    std::string result;
    for (size_t i = 0; i < text.size(); ++i)
        if (text.u8(i) >= 0x20)
            result += text.u8(i) < 0x80 ? char(text.u8(i)) : '?';
    return result;
}

// The best of the names of these kinds, the first kind being the best. English if there is one.
static std::string find_name(Bytes table, std::initializer_list<int> kinds)
{
    std::string best;
    int         best_score = 0;
    const int   count = table.u16(2), texts = table.u16(4);
    for (int i = 0; i < count; ++i) {
        const Bytes  entry    = table.part(6 + 12 * size_t(i), 12);
        const int    platform = entry.u16(0), language = entry.u16(4);
        const auto   kind     = std::find(kinds.begin(), kinds.end(), int(entry.u16(6)));
        if (kind == kinds.end() || size_t(texts) + entry.u16(10) + entry.u16(8) > table.size())
            continue;
        const bool is_unicode = platform == 3 || platform == 0, is_english = language == (platform == 3 ? 0x409 : 0);
        const int  score      = 1 + (is_unicode ? 1 : 0) + (is_english ? 2 : 0) + 4 * int(kinds.end() - kind);
        if (score <= best_score)
            continue;
        const Bytes       bytes = table.part(size_t(texts) + entry.u16(10), entry.u16(8));
        const std::string name  = is_unicode ? from_utf16(bytes) : from_ascii(bytes);
        if (!name.empty()) {
            best       = name;
            best_score = score;
        }
    }
    return best;
}

static FontFile::Name read_name(Tables &tables)
{
    if (!tables.has(tag("name")))
        return {};
    const std::vector<uint8_t> data = tables.table(tag("name"));
    const Bytes                table(data.data(), data.size());
    // The second of each are the old ones, which put "Helvetica Neue Light" into the family.
    return {find_name(table, {16, 1}), find_name(table, {17, 2})};
}

// --- Opening ---------------------------------------------------------------------------------------------------------

// The character map with the most characters that are numbered as in Unicode.
static Bytes choose_map(Bytes cmap)
{
    size_t    best = 0;
    int       best_score = 0;
    const int count = cmap.u16(2);
    for (int i = 0; i < count; ++i) {
        const Bytes entry    = cmap.part(4 + 8 * size_t(i), 8);
        const int   platform = entry.u16(0), encoding = entry.u16(2);
        if (platform != 0 && !(platform == 3 && (encoding == 1 || encoding == 10)))
            continue;
        int score = 0;
        switch (cmap.u16(entry.u32(4))) {
        case 12: score = 5; break;
        case 13: score = 4; break;
        case 4: score = 3; break;
        case 6: score = 2; break;
        case 0: score = 1; break;
        }
        if (score > best_score) {
            best       = entry.u32(4);
            best_score = score;
        }
    }
    if (best_score == 0)
        throw Error(SC_UNSUPPORTED, "This font has no list of its letters that this app can read.");
    return cmap.from(best);
}

FontFile::FontFile(const std::string &path, int32_t number) : number(number), file(fs::path(path).filename().string())
{
    Tables tables(path);
    if (number < 0 || size_t(number) >= tables.count())
        throw Error(SC_INVALID_ARGUMENT, "The file has no font number " + std::to_string(number) + ".");
    for (size_t i = 0; i < tables.count(); ++i) {
        tables.open(i);
        fonts.push_back(read_name(tables));
    }

    tables.open(size_t(number));
    const bool is_truetype = tables.has(tag("glyf"));
    if (!is_truetype && !tables.has(tag("CFF ")))
        throw Error(SC_UNSUPPORTED, "The letters of this font are stored in a way this app cannot read.");

    const std::vector<uint8_t> head_data = tables.table(tag("head")), hhea_data = tables.table(tag("hhea")), maxp_data = tables.table(tag("maxp"));
    const Bytes                head(head_data.data(), head_data.size()), hhea(hhea_data.data(), hhea_data.size());
    units_per_em  = head.u16(18);
    long_offsets  = head.u16(50) != 0;
    italic        = head.u16(44) & 2;
    ascent        = hhea.i16(4);
    descent       = hhea.i16(6);
    line_gap      = hhea.i16(8);
    long_advances = hhea.u16(34);
    glyph_count   = Bytes(maxp_data.data(), maxp_data.size()).u16(4);
    if (units_per_em < 16 || units_per_em > 16384 || long_advances == 0 || ascent - descent + line_gap <= 0)
        damaged();
    if (tables.has(tag("OS/2"))) {
        const std::vector<uint8_t> data = tables.table(tag("OS/2"));
        const Bytes                os2(data.data(), data.size());
        weight = std::clamp(int(os2.u16(4)), 1, 1000);
        italic |= bool(os2.u16(62) & 0x201); // italic or oblique
    }
    variable = tables.has(tag("fvar"));

    cmap_data = tables.table(tag("cmap"));
    hmtx_data = tables.table(tag("hmtx"));
    hmtx      = {hmtx_data.data(), hmtx_data.size()};
    map       = choose_map({cmap_data.data(), cmap_data.size()});
    if (is_truetype) {
        loca_data = tables.table(tag("loca"));
        glyf_data = tables.table(tag("glyf"));
        loca      = {loca_data.data(), loca_data.size()};
        glyf      = {glyf_data.data(), glyf_data.size()};
    } else {
        cff_data = tables.table(tag("CFF "));
        cff      = {cff_data.data(), cff_data.size()};
        read_cff();
    }
}

// --- Characters ------------------------------------------------------------------------------------------------------

static uint32_t glyph_in_segments(Bytes map, char32_t character) // format 4
{
    if (character > 0xFFFF)
        return 0;
    const size_t segments = map.u16(6) / 2;
    size_t       low = 0, high = segments; // the first segment that ends at the character or after it
    while (low < high) {
        const size_t middle = (low + high) / 2;
        if (map.u16(14 + 2 * middle) < character)
            low = middle + 1;
        else
            high = middle;
    }
    if (low == segments)
        return 0;
    const size_t   starts = 16 + 2 * segments, deltas = starts + 2 * segments, offsets = deltas + 2 * segments;
    const uint32_t start = map.u16(starts + 2 * low), delta = map.u16(deltas + 2 * low), offset = map.u16(offsets + 2 * low);
    if (character < start)
        return 0;
    if (offset == 0)
        return (character + delta) & 0xFFFF;
    const size_t at = offsets + 2 * low + offset + 2 * (character - start);
    if (at + 2 > map.size())
        return 0;
    const uint32_t glyph = map.u16(at);
    return glyph == 0 ? 0 : (glyph + delta) & 0xFFFF;
}

static uint32_t glyph_in_groups(Bytes map, char32_t character, bool same) // formats 12 and 13
{
    size_t low = 0, high = map.u32(12);
    if (high > map.size() / 12)
        damaged();
    while (low < high) {
        const size_t middle = (low + high) / 2;
        const Bytes  group  = map.part(16 + 12 * middle, 12);
        if (character < group.u32(0))
            high = middle;
        else if (character > group.u32(4))
            low = middle + 1;
        else
            return group.u32(8) + (same ? 0 : uint32_t(character) - group.u32(0));
    }
    return 0;
}

int FontFile::glyph_of(char32_t character) const
{
    uint32_t glyph = 0;
    switch (map.u16(0)) {
    case 0:
        if (character < 256)
            glyph = map.u8(6 + character);
        break;
    case 4: glyph = glyph_in_segments(map, character); break;
    case 6:
        if (character >= map.u16(6) && character - map.u16(6) < map.u16(8))
            glyph = map.u16(10 + 2 * (character - map.u16(6)));
        break;
    case 12: glyph = glyph_in_groups(map, character, false); break;
    case 13: glyph = glyph_in_groups(map, character, true); break;
    }
    return glyph < uint32_t(glyph_count) ? int(glyph) : 0;
}

int FontFile::advance(int glyph) const
{
    return hmtx.i16(4 * size_t(std::min(glyph, long_advances - 1)));
}

// --- TrueType outlines -----------------------------------------------------------------------------------------------

// The engine keeps these numbers in 16 bits. No real font has larger ones.
static int checked(double coordinate)
{
    if (!(std::abs(coordinate) <= 32767.))
        damaged();
    return int(coordinate);
}

void FontFile::add_truetype(int glyph, int depth, int &parts, Vertices &vertices) const
{
    if (depth > MAX_DEPTH || ++parts > MAX_PARTS)
        damaged();
    if (glyph >= glyph_count)
        damaged();
    const size_t at   = long_offsets ? loca.u32(4 * size_t(glyph)) : 2 * size_t(loca.u16(2 * size_t(glyph)));
    const size_t next = long_offsets ? loca.u32(4 * size_t(glyph) + 4) : 2 * size_t(loca.u16(2 * size_t(glyph) + 2));
    if (at == next)
        return; // a space
    const Bytes data     = glyf.from(at);
    const int   contours = data.i16(0);

    if (contours < 0) { // made of other glyphs
        size_t   position = 10;
        uint16_t flags    = 0;
        do {
            flags               = data.u16(position);
            const int component = data.u16(position + 2);
            position += 4;
            if (!(flags & 2)) // two points that must meet, which no common font uses
                throw Error(SC_UNSUPPORTED, "A letter of this font is put together in a way this app cannot read.");
            float dx, dy;
            if (flags & 1) {
                dx = data.i16(position);
                dy = data.i16(position + 2);
                position += 4;
            } else {
                dx = int8_t(data.u8(position));
                dy = int8_t(data.u8(position + 1));
                position += 2;
            }
            float      m[4]   = {1, 0, 0, 1};
            const auto number = [&] {
                position += 2;
                return data.i16(position - 2) / 16384.f;
            };
            if (flags & 8)
                m[0] = m[3] = number();
            else if (flags & 0x40) {
                m[0] = number();
                m[3] = number();
            } else if (flags & 0x80)
                for (float &value : m)
                    value = number();
            if (flags & 0x800) { // the distance is scaled too
                dx *= std::sqrt(m[0] * m[0] + m[1] * m[1]);
                dy *= std::sqrt(m[2] * m[2] + m[3] * m[3]);
            }
            const size_t first = vertices.size();
            add_truetype(component, depth + 1, parts, vertices);
            const auto move = [&](int &x, int &y) {
                const float old_x = float(x), old_y = float(y);
                x = checked(m[0] * old_x + m[2] * old_y + dx);
                y = checked(m[1] * old_x + m[3] * old_y + dy);
            };
            for (size_t i = first; i < vertices.size(); ++i) {
                move(vertices[i].x, vertices[i].y);
                if (vertices[i].type == Vertex::Curve)
                    move(vertices[i].cx, vertices[i].cy);
            }
        } while (flags & 0x20);
        return;
    }
    if (contours == 0)
        return;

    struct Point { int x, y; bool on; };
    const size_t         ends  = 10, hints = ends + 2 * size_t(contours);
    const size_t         count = size_t(data.u16(hints - 2)) + 1;
    size_t               position = hints + 2 + data.u16(hints);
    std::vector<uint8_t> flags;
    flags.reserve(count);
    while (flags.size() < count) {
        const uint8_t flag = data.u8(position++);
        flags.insert(flags.end(), flag & 8 ? size_t(data.u8(position++)) + 1 : 1, flag);
    }
    std::vector<Point> points(count);
    const auto         read = [&](int Point::*coordinate, uint8_t is_short, uint8_t same) {
        int value = 0;
        for (size_t i = 0; i < count; ++i) {
            if (flags[i] & is_short)
                value += flags[i] & same ? data.u8(position++) : -int(data.u8(position++));
            else if (!(flags[i] & same)) {
                value += data.i16(position);
                position += 2;
            }
            points[i].*coordinate = checked(value);
        }
    };
    read(&Point::x, 2, 16);
    read(&Point::y, 4, 32);
    for (size_t i = 0; i < count; ++i)
        points[i].on = flags[i] & 1;

    size_t begin = 0;
    for (int contour = 0; contour < contours; ++contour) {
        const size_t end = size_t(data.u16(ends + 2 * size_t(contour))) + 1;
        if (end < begin || end > count)
            damaged();
        if (end - begin < 2) { // a mark for other programs
            begin = end;
            continue;
        }
        if (vertices.size() + 2 * (end - begin) > MAX_VERTICES)
            too_complicated();
        // Between two points off the line is one on the line.
        const Point first = points[begin], second = points[begin + 1];
        size_t      i     = begin + 1;
        Point       start = first;
        if (!first.on) {
            start = second.on ? second : Point{(first.x + second.x) >> 1, (first.y + second.y) >> 1, true};
            i += second.on ? 1 : 0;
        }
        vertices.push_back({Vertex::Move, start.x, start.y});
        bool  was_off = false;
        Point bend    = {};
        for (; i < end; ++i) {
            const Point &point = points[i];
            if (point.on && was_off)
                vertices.push_back({Vertex::Curve, point.x, point.y, bend.x, bend.y});
            else if (point.on)
                vertices.push_back({Vertex::Line, point.x, point.y});
            else if (was_off)
                vertices.push_back({Vertex::Curve, (bend.x + point.x) >> 1, (bend.y + point.y) >> 1, bend.x, bend.y});
            was_off = !point.on;
            if (was_off)
                bend = point;
        }
        if (!first.on) {
            if (was_off)
                vertices.push_back({Vertex::Curve, (bend.x + first.x) >> 1, (bend.y + first.y) >> 1, bend.x, bend.y});
            vertices.push_back({Vertex::Curve, start.x, start.y, first.x, first.y});
        } else if (was_off)
            vertices.push_back({Vertex::Curve, start.x, start.y, bend.x, bend.y});
        else
            vertices.push_back({Vertex::Line, start.x, start.y});
        begin = end;
    }
}

// --- CFF outlines ----------------------------------------------------------------------------------------------------

static size_t read_number(Bytes bytes, size_t at, size_t width)
{
    size_t number = 0;
    for (size_t i = 0; i < width; ++i)
        number = number << 8 | bytes.u8(at + i);
    return number;
}

FontFile::Index::Index(Bytes bytes, size_t at) : bytes(bytes), count(bytes.u16(at)), begin(at)
{
    end = at + 2;
    if (count == 0)
        return;
    width = bytes.u8(at + 2);
    if (width < 1 || width > 4)
        damaged();
    end = at + 2 + (count + 1) * width + read_number(bytes, at + 3 + count * width, width);
    if (end > bytes.size())
        damaged();
}

Bytes FontFile::Index::piece(size_t number) const
{
    if (number >= count)
        damaged();
    const size_t from = read_number(bytes, begin + 3 + number * width, width), to = read_number(bytes, begin + 3 + (number + 1) * width, width);
    if (from < 1 || to < from)
        damaged();
    return bytes.part(begin + 2 + (count + 1) * width + from, to - from);
}

// The numbers of an entry of a dictionary, which come before its key. Only whole ones are needed. 12 is the first of two bytes of a key.
static std::vector<int64_t> find_entry(Bytes dict, int key)
{
    std::vector<int64_t> numbers;
    for (size_t at = 0; at < dict.size();) {
        const int b = dict.u8(at++);
        if (b == 28) {
            numbers.push_back(dict.i16(at));
            at += 2;
        } else if (b == 29) {
            numbers.push_back(int32_t(dict.u32(at)));
            at += 4;
        } else if (b == 30) { // with a decimal point
            uint8_t digits;
            do
                digits = dict.u8(at++);
            while ((digits & 0xF) != 0xF && digits >> 4 != 0xF);
            numbers.push_back(0);
        } else if (b >= 32 && b <= 246)
            numbers.push_back(b - 139);
        else if (b >= 247 && b <= 250)
            numbers.push_back((b - 247) * 256 + dict.u8(at++) + 108);
        else if (b >= 251 && b <= 254)
            numbers.push_back(-(b - 251) * 256 - dict.u8(at++) - 108);
        else if (b < 22) {
            if ((b == 12 ? 0x100 | dict.u8(at++) : b) == key)
                return numbers;
            numbers.clear();
        } else
            damaged();
    }
    return {};
}

static size_t find_offset(Bytes dict, int key)
{
    const std::vector<int64_t> numbers = find_entry(dict, key);
    if (numbers.empty())
        return 0;
    if (numbers.back() < 0)
        damaged();
    return size_t(numbers.back());
}

FontFile::Index FontFile::subrs_of(Bytes dict) const
{
    const std::vector<int64_t> place = find_entry(dict, 18); // size and offset
    if (place.size() < 2 || place[0] <= 0 || place[1] <= 0)
        return {};
    const size_t offset = find_offset(cff.part(size_t(place[1]), size_t(place[0])), 19);
    return offset == 0 ? Index() : Index(cff, size_t(place[1]) + offset);
}

void FontFile::read_cff()
{
    const Index names(cff, cff.u8(2)), dicts(cff, names.end), strings(cff, dicts.end);
    const Bytes dict = dicts.piece(0);
    global_subrs     = Index(cff, strings.end);
    local_subrs      = subrs_of(dict);
    const std::vector<int64_t> type = find_entry(dict, 0x106);
    if (!type.empty() && type.back() != 2)
        throw Error(SC_UNSUPPORTED, "The letters of this font are stored in a way this app cannot read.");
    const size_t glyphs = find_offset(dict, 17);
    if (glyphs == 0)
        damaged();
    char_strings = Index(cff, glyphs);
    if (const size_t array = find_offset(dict, 0x124); array != 0) {
        const size_t select = find_offset(dict, 0x125);
        if (select == 0)
            damaged();
        font_dicts  = Index(cff, array);
        dict_select = cff.from(select);
    }
}

// Which of several dictionaries a glyph has.
static size_t select_dict(Bytes select, int glyph)
{
    if (select.u8(0) == 0)
        return select.u8(1 + size_t(glyph));
    if (select.u8(0) != 3)
        damaged();
    const size_t ranges = select.u16(1);
    for (size_t i = 0; i < ranges; ++i)
        if (glyph >= select.u16(3 + 3 * i) && glyph < select.u16(6 + 3 * i))
            return select.u8(5 + 3 * i);
    damaged();
}

void FontFile::add_cff(int glyph, Vertices &vertices) const
{
    Index locals = local_subrs;
    if (dict_select.size() > 0)
        locals = subrs_of(font_dicts.piece(select_dict(dict_select, glyph)));

    float      x = 0, y = 0, first_x = 0, first_y = 0;
    const auto add = [&](const Vertex &vertex) {
        if (vertices.size() >= MAX_VERTICES)
            too_complicated();
        vertices.push_back(vertex);
    };
    const auto line = [&](float dx, float dy) {
        x += dx;
        y += dy;
        add({Vertex::Line, checked(x), checked(y)});
    };
    const auto close = [&] {
        if (first_x != x || first_y != y)
            add({Vertex::Line, checked(first_x), checked(first_y)});
    };
    const auto move = [&](float dx, float dy) {
        close();
        first_x = x = x + dx;
        first_y = y = y + dy;
        add({Vertex::Move, checked(x), checked(y)});
    };
    const auto curve = [&](float dx1, float dy1, float dx2, float dy2, float dx3, float dy3) {
        const float cx1 = x + dx1, cy1 = y + dy1, cx2 = cx1 + dx2, cy2 = cy1 + dy2;
        x = cx2 + dx3;
        y = cy2 + dy3;
        add({Vertex::Cubic, checked(x), checked(y), checked(cx1), checked(cy1), checked(cx2), checked(cy2)});
    };
    const auto call = [](const Index &subrs, int number) {
        number += subrs.count >= 33900 ? 32768 : subrs.count >= 1240 ? 1131 : 107;
        if (number < 0)
            damaged();
        return subrs.piece(size_t(number));
    };

    struct Place { Bytes code; size_t at; };
    std::vector<Place> callers;
    Place              place = {char_strings.piece(size_t(glyph)), 0};
    float              s[48]; // the stack
    int                count = 0, hints = 0;
    bool               in_header = true;
    const auto         need = [&](int numbers) {
        if (count < numbers)
            damaged();
    };
    for (int step = 0;; ++step) {
        if (step > MAX_STEPS)
            too_complicated();
        const int b = place.code.u8(place.at++);
        int       i = 0;
        if (b >= 32 || b == 28) { // a number
            if (count >= 48)
                damaged();
            float number;
            if (b == 28) {
                number = place.code.i16(place.at);
                place.at += 2;
            } else if (b == 255) {
                number = float(int32_t(place.code.u32(place.at))) / 0x10000;
                place.at += 4;
            } else if (b <= 246)
                number = float(b - 139);
            else if (b <= 250)
                number = float((b - 247) * 256 + place.code.u8(place.at++) + 108);
            else
                number = float(-(b - 251) * 256 - place.code.u8(place.at++) - 108);
            s[count++] = number;
            continue;
        }
        switch (b) {
        case 0x13: // hintmask
        case 0x14: // cntrmask
            if (in_header)
                hints += count / 2;
            in_header = false;
            place.at += size_t(hints + 7) / 8;
            break;
        case 0x01: // hstem
        case 0x03: // vstem
        case 0x12: // hstemhm
        case 0x17: // vstemhm
            hints += count / 2;
            break;
        case 0x15: // rmoveto
            in_header = false;
            need(2);
            move(s[count - 2], s[count - 1]);
            break;
        case 0x04: // vmoveto
            in_header = false;
            need(1);
            move(0, s[count - 1]);
            break;
        case 0x16: // hmoveto
            in_header = false;
            need(1);
            move(s[count - 1], 0);
            break;
        case 0x05: // rlineto
            need(2);
            for (; i + 1 < count; i += 2)
                line(s[i], s[i + 1]);
            break;
        case 0x06: // hlineto
        case 0x07: // vlineto
            need(1);
            for (bool horizontal = b == 0x06; i < count; ++i, horizontal = !horizontal)
                line(horizontal ? s[i] : 0, horizontal ? 0 : s[i]);
            break;
        case 0x1E: // vhcurveto
        case 0x1F: // hvcurveto
            need(4);
            for (bool horizontal = b == 0x1F; i + 3 < count; i += 4, horizontal = !horizontal) {
                const float last = count - i == 5 ? s[i + 4] : 0;
                if (horizontal)
                    curve(s[i], 0, s[i + 1], s[i + 2], last, s[i + 3]);
                else
                    curve(0, s[i], s[i + 1], s[i + 2], s[i + 3], last);
            }
            break;
        case 0x08: // rrcurveto
            need(6);
            for (; i + 5 < count; i += 6)
                curve(s[i], s[i + 1], s[i + 2], s[i + 3], s[i + 4], s[i + 5]);
            break;
        case 0x18: // rcurveline
            need(8);
            for (; i + 7 < count; i += 6)
                curve(s[i], s[i + 1], s[i + 2], s[i + 3], s[i + 4], s[i + 5]);
            line(s[i], s[i + 1]);
            break;
        case 0x19: // rlinecurve
            need(8);
            for (; i + 7 < count; i += 2)
                line(s[i], s[i + 1]);
            curve(s[i], s[i + 1], s[i + 2], s[i + 3], s[i + 4], s[i + 5]);
            break;
        case 0x1A: // vvcurveto
        case 0x1B: { // hhcurveto
            need(4);
            float across = count & 1 ? s[i++] : 0;
            for (; i + 3 < count; i += 4, across = 0)
                if (b == 0x1B)
                    curve(s[i], across, s[i + 1], s[i + 2], s[i + 3], 0);
                else
                    curve(across, s[i], s[i + 1], s[i + 2], 0, s[i + 3]);
            break;
        }
        case 0x0A: // callsubr
        case 0x1D: // callgsubr
            need(1);
            if (callers.size() >= 10)
                damaged();
            callers.push_back(place);
            place = {call(b == 0x0A ? locals : global_subrs, int(s[--count])), 0};
            continue;
        case 0x0B: // return
            if (callers.empty())
                damaged();
            place = callers.back();
            callers.pop_back();
            continue;
        case 0x0E: // endchar
            if (count >= 4) // an old way to put an accent on a letter
                throw Error(SC_UNSUPPORTED, "A letter of this font is put together in a way this app cannot read.");
            close();
            return;
        case 0x0C:
            switch (place.code.u8(place.at++)) {
            case 0x22: // hflex
                need(7);
                curve(s[0], 0, s[1], s[2], s[3], 0);
                curve(s[4], 0, s[5], -s[2], s[6], 0);
                break;
            case 0x23: // flex
                need(13);
                curve(s[0], s[1], s[2], s[3], s[4], s[5]);
                curve(s[6], s[7], s[8], s[9], s[10], s[11]);
                break;
            case 0x24: // hflex1
                need(9);
                curve(s[0], s[1], s[2], s[3], s[4], 0);
                curve(s[5], 0, s[6], s[7], s[8], -(s[1] + s[3] + s[7]));
                break;
            case 0x25: { // flex1
                need(11);
                const float dx = s[0] + s[2] + s[4] + s[6] + s[8], dy = s[1] + s[3] + s[5] + s[7] + s[9];
                const bool  flat = std::abs(dx) > std::abs(dy);
                curve(s[0], s[1], s[2], s[3], s[4], s[5]);
                curve(s[6], s[7], s[8], s[9], flat ? s[10] : -dx, flat ? -dy : s[10]);
                break;
            }
            default: throw Error(SC_UNSUPPORTED, "A letter of this font is drawn in a way this app cannot read.");
            }
            break;
        default: damaged();
        }
        count = 0;
    }
}

// --- Curves ----------------------------------------------------------------------------------------------------------

// As stbtt_FlattenCurves(), with the same order of operations so that the numbers are the same.
struct Flattener
{
    std::vector<Vec2f> points;
    float              limit; // squared

    void add(float x, float y)
    {
        if (points.size() >= MAX_POINTS)
            too_complicated();
        points.emplace_back(x, y);
    }

    void curve(float x0, float y0, float x1, float y1, float x2, float y2, int depth = 0)
    {
        const float mx = (x0 + 2 * x1 + x2) / 4, my = (y0 + 2 * y1 + y2) / 4;
        const float dx = (x0 + x2) / 2 - mx, dy = (y0 + y2) / 2 - my;
        if (depth > 16)
            return;
        if (dx * dx + dy * dy > limit) {
            curve(x0, y0, (x0 + x1) / 2.0f, (y0 + y1) / 2.0f, mx, my, depth + 1);
            curve(mx, my, (x1 + x2) / 2.0f, (y1 + y2) / 2.0f, x2, y2, depth + 1);
        } else
            add(x2, y2);
    }

    void cubic(float x0, float y0, float x1, float y1, float x2, float y2, float x3, float y3, int depth = 0)
    {
        const float dx0 = x1 - x0, dy0 = y1 - y0, dx1 = x2 - x1, dy1 = y2 - y1, dx2 = x3 - x2, dy2 = y3 - y2, dx = x3 - x0, dy = y3 - y0;
        const float longest  = std::sqrt(dx0 * dx0 + dy0 * dy0) + std::sqrt(dx1 * dx1 + dy1 * dy1) + std::sqrt(dx2 * dx2 + dy2 * dy2);
        const float shortest = std::sqrt(dx * dx + dy * dy);
        if (depth > 16)
            return;
        if (longest * longest - shortest * shortest > limit) {
            const float x01 = (x0 + x1) / 2, y01 = (y0 + y1) / 2, x12 = (x1 + x2) / 2, y12 = (y1 + y2) / 2, x23 = (x2 + x3) / 2, y23 = (y2 + y3) / 2;
            const float xa = (x01 + x12) / 2, ya = (y01 + y12) / 2, xb = (x12 + x23) / 2, yb = (y12 + y23) / 2;
            const float mx = (xa + xb) / 2, my = (ya + yb) / 2;
            cubic(x0, y0, x01, y01, xa, ya, mx, my, depth + 1);
            cubic(mx, my, xb, yb, x23, y23, x3, y3, depth + 1);
        } else
            add(x3, y3);
    }
};

Polygons FontFile::outline(int glyph, float flatness) const
{
    Vertices vertices;
    int      parts = 0;
    if (glyf.size() > 0)
        add_truetype(glyph, 0, parts, vertices);
    else if (cff.size() > 0)
        add_cff(glyph, vertices);

    Flattener flattener{{}, flatness * flatness};
    Polygons  contours;
    size_t    total = 0;
    const auto finish = [&] {
        std::vector<Vec2f> &points = flattener.points;
        total += points.size();
        if (points.size() >= 4) { // the last one is the first one again
            Polygon contour;
            for (size_t i = points.size() - 1; i-- > 0;) // the engine has the other direction
                contour.points.emplace_back(coord_t(int(std::round(points[i].x() / 0.001))), coord_t(int(std::round(points[i].y() / 0.001))));
            contours.push_back(std::move(contour));
        }
        if (total > MAX_POINTS)
            too_complicated();
        points.clear();
    };
    float x = 0, y = 0;
    for (const Vertex &vertex : vertices) {
        const float to_x = float(vertex.x), to_y = float(vertex.y), cx = float(vertex.cx), cy = float(vertex.cy);
        switch (vertex.type) {
        case Vertex::Move: finish(); flattener.add(to_x, to_y); break;
        case Vertex::Line: flattener.add(to_x, to_y); break;
        case Vertex::Curve: flattener.curve(x, y, cx, cy, to_x, to_y); break;
        case Vertex::Cubic: flattener.cubic(x, y, cx, cy, float(vertex.cx1), float(vertex.cy1), to_x, to_y); break;
        }
        x = to_x;
        y = to_y;
    }
    finish();
    return contours;
}
