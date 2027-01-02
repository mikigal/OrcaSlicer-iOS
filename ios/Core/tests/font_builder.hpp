// Makes small fonts, for what the fonts in resources/fonts do not have: OpenType outlines, other character maps, collections and lies.
#pragma once

#include <cstdint>
#include <cstdlib>
#include <map>
#include <sstream>
#include <stdexcept>
#include <string>
#include <utility>
#include <vector>

namespace font_builder {

using Strings = std::vector<std::string>;

inline std::string u8(int value) { return std::string(1, char(value)); }
inline std::string u16(int value) { return u8(value >> 8) + u8(value); }
inline std::string u32(uint32_t value) { return u16(int(value >> 16)) + u16(int(value & 0xFFFF)); }

// --- Files -----------------------------------------------------------------------------------------------------------

struct Tables : std::map<std::string, std::string>
{
    std::string type = std::string("\0\1\0\0", 4);
    // `start` is where it will be in a collection.
    std::string file(size_t start = 0) const
    {
        std::string list = type + u16(int(size())) + std::string(6, 0), data;
        for (const auto &[name, bytes] : *this) {
            list += name + u32(0) + u32(uint32_t(start + 12 + 16 * size() + data.size())) + u32(uint32_t(bytes.size()));
            data += bytes + std::string((4 - bytes.size() % 4) % 4, 0);
        }
        return list + data;
    }
};

inline std::string collection(const Tables &first, const Tables &second)
{
    const size_t size = first.file().size();
    return "ttcf" + u32(0x00010000) + u32(2) + u32(20) + u32(uint32_t(20 + size)) + first.file(20) + second.file(20 + size);
}

// Kind, and the text in ASCII.
inline std::string names(const std::vector<std::pair<int, std::string>> &entries)
{
    std::string list, texts;
    for (const auto &[kind, text] : entries) {
        list += u16(3) + u16(1) + u16(0x409) + u16(kind) + u16(int(2 * text.size())) + u16(int(texts.size()));
        for (char c : text)
            texts += u16(c);
    }
    return u16(0) + u16(int(entries.size())) + u16(int(6 + list.size())) + list + texts;
}

// "A" is glyph 1, "B" glyph 2 and so on.
inline std::string characters(int format, int count)
{
    std::string map = u16(format);
    switch (format) {
    case 0:
        map += u16(262) + u16(0);
        for (int c = 0; c < 256; ++c)
            map += u8(c >= 'A' && c < 'A' + count ? c - 'A' + 1 : 0);
        break;
    case 4: { // "A" by the difference, the others by a list
        std::string list;
        for (int i = 1; i < count; ++i)
            list += u16(i + 1);
        map += u16(int(40 + list.size())) + u16(0) + u16(6) + u16(4) + u16(1) + u16(2) + u16('A') + u16('A' + count - 1) + u16(0xFFFF) + u16(0) +
               u16('A') + u16('B') + u16(0xFFFF) + u16(1 - 'A') + u16(0) + u16(1) + u16(0) + u16(4) + u16(0) + list;
        break;
    }
    case 6:
        map += u16(10 + 2 * count) + u16(0) + u16('A') + u16(count);
        for (int i = 0; i < count; ++i)
            map += u16(i + 1);
        break;
    case 12:
    case 13: // all the same letter
        map += u16(0) + u32(28) + u32(0) + u32(1) + u32('A') + u32(uint32_t('A' + count - 1)) + u32(1);
        break;
    }
    return u16(0) + u16(1) + u16(3) + u16(1) + u32(12) + map;
}

// What all fonts have. The last glyphs share their width.
inline Tables tables(int glyphs, int widths)
{
    Tables font;
    font["head"] = std::string(18, 0) + u16(1000) + std::string(30, 0) + u16(1) + u16(0);
    font["hhea"] = u32(0x00010000) + u16(800) + u16(-200) + u16(90) + std::string(24, 0) + u16(widths);
    font["maxp"] = u32(0x00005000) + u16(glyphs);
    for (int i = 0; i < glyphs; ++i)
        font["hmtx"] += i < widths ? u16(500 + 10 * i) + u16(0) : u16(0);
    font["cmap"] = characters(12, glyphs - 1);
    font["name"] = names({{1, "Test"}, {2, "Regular"}});
    return font;
}

// --- TrueType --------------------------------------------------------------------------------------------------------

using Corners = std::vector<std::pair<int, int>>;

inline std::string polygon(const Corners &corners)
{
    std::string xs, ys;
    int         x = 0, y = 0;
    for (const auto &[to_x, to_y] : corners) {
        xs += u16(to_x - x);
        ys += u16(to_y - y);
        x = to_x;
        y = to_y;
    }
    return u16(1) + std::string(8, 0) + u16(int(corners.size()) - 1) + u16(0) + std::string(corners.size(), 1) + xs + ys;
}

inline std::string rectangle(int x, int y, int width, int height)
{
    return polygon({{x, y}, {x + width, y}, {x + width, y + height}, {x, y + height}});
}

// `scales` are those in the file, with the flag that says how many they are.
inline std::string composite(int glyph, int x, int y, int flag = 0, const std::vector<double> &scales = {})
{
    std::string bytes = u16(-1) + std::string(8, 0) + u16(1 | 2 | flag) + u16(glyph) + u16(x) + u16(y);
    for (double scale : scales)
        bytes += u16(int(scale * 16384));
    return bytes;
}

inline Tables truetype(const Strings &glyphs)
{
    Tables font = tables(int(glyphs.size()), int(glyphs.size()));
    for (const std::string &glyph : glyphs) {
        font["loca"] += u32(uint32_t(font["glyf"].size()));
        font["glyf"] += glyph;
    }
    font["loca"] += u32(uint32_t(font["glyf"].size()));
    return font;
}

// --- OpenType --------------------------------------------------------------------------------------------------------

// The commands of a letter, written like "10 20 rmoveto 1.5 hlineto endchar". "#e0" is a byte.
inline std::string commands(const std::string &text)
{
    static const std::map<std::string, std::string> CODES = {
        {"hstem", u8(1)}, {"vstem", u8(3)}, {"vmoveto", u8(4)}, {"rlineto", u8(5)}, {"hlineto", u8(6)}, {"vlineto", u8(7)}, {"rrcurveto", u8(8)},
        {"callsubr", u8(10)}, {"return", u8(11)}, {"endchar", u8(14)}, {"hstemhm", u8(18)}, {"hintmask", u8(19)}, {"cntrmask", u8(20)},
        {"rmoveto", u8(21)}, {"hmoveto", u8(22)}, {"vstemhm", u8(23)}, {"rcurveline", u8(24)}, {"rlinecurve", u8(25)}, {"vvcurveto", u8(26)},
        {"hhcurveto", u8(27)}, {"callgsubr", u8(29)}, {"vhcurveto", u8(30)}, {"hvcurveto", u8(31)}, {"hflex", u8(12) + u8(34)},
        {"flex", u8(12) + u8(35)}, {"hflex1", u8(12) + u8(36)}, {"flex1", u8(12) + u8(37)}};
    std::istringstream words(text);
    std::string        bytes;
    for (std::string word; words >> word;) {
        if (const auto code = CODES.find(word); code != CODES.end()) {
            bytes += code->second;
            continue;
        }
        if (word[0] == '#') {
            bytes += u8(std::stoi(word.substr(1), nullptr, 16));
            continue;
        }
        const double number = std::stod(word);
        const int    whole  = int(number);
        if (whole != number)
            bytes += u8(255) + u32(uint32_t(int32_t(number * 0x10000)));
        else if (std::abs(whole) <= 107)
            bytes += u8(whole + 139);
        else if (std::abs(whole) <= 1131)
            bytes += u8((whole > 0 ? 247 : 251) + (std::abs(whole) - 108) / 256) + u8((std::abs(whole) - 108) % 256);
        else
            bytes += u8(28) + u16(whole);
    }
    return bytes;
}

inline std::string index(const Strings &pieces)
{
    if (pieces.empty())
        return u16(0);
    std::string offsets = u16(1), data;
    for (const std::string &piece : pieces) {
        data += piece;
        offsets += u16(int(data.size() + 1));
    }
    return u16(int(pieces.size())) + u8(2) + offsets + data;
}

// A number of a dictionary that always takes up five bytes.
inline std::string number(size_t value) { return u8(29) + u32(uint32_t(value)); }

// With several lists of `locals` each has a dictionary of its own, and `select` says which a glyph has.
inline Tables opentype(const Strings &glyphs, const Strings &globals, const std::vector<Strings> &locals, const std::string &select = "")
{
    const auto  all        = [](const Strings &texts) { Strings bytes; for (const std::string &text : texts) bytes.push_back(commands(text)); return bytes; };
    std::string data       = std::string("\1\0\4\2", 4) + index({"Test"});
    const bool  has_select = !select.empty();
    const size_t dict_size = has_select ? 6 + 7 + 7 : 6 + 11;
    const std::string subrs = index(all(globals)), letters = index(all(glyphs));
    const size_t glyphs_at = data.size() + index({std::string(dict_size, 0)}).size() + 2 + subrs.size();
    std::string  after;      // the letters
    Strings      privates;   // size and place
    for (const Strings &list : locals) {
        privates.push_back(number(6) + number(glyphs_at + letters.size() + after.size()) + u8(18));
        after += number(6) + u8(19) + index(all(list));
    }
    std::string dict = number(glyphs_at) + u8(17);
    if (has_select) {
        const size_t select_at = glyphs_at + letters.size() + after.size();
        after += select;
        dict += number(select_at + select.size()) + u8(12) + u8(36) + number(select_at) + u8(12) + u8(37);
        after += index(privates);
    } else
        dict += privates.at(0);
    if (dict.size() != dict_size)
        throw std::logic_error("The dictionary has another size.");
    Tables font  = tables(int(glyphs.size()), int(glyphs.size()) - 2);
    font.type    = "OTTO";
    font["CFF "] = data + index({dict}) + u16(0) + subrs + letters + after;
    return font;
}

} // namespace font_builder
