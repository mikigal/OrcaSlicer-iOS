// Reads the outlines of letters from a font file.
//
// The engine does this with stb_truetype, which trusts every number in the file, so that a damaged font makes it read anywhere in the
// memory. Here fonts come from strangers, so this does the same with every step checked. The tests compare the points of both.
#pragma once

#include <libslic3r/Polygon.hpp>

#include <cstddef>
#include <cstdint>
#include <string>
#include <vector>

namespace core {

// A part of a file that is in the memory. Reading something that is not there is a contract error.
class Bytes
{
public:
    Bytes() = default;
    Bytes(const uint8_t *data, size_t size) : data(data), length(size) {}

    size_t   size() const { return length; }
    uint8_t  u8(size_t at) const;
    uint16_t u16(size_t at) const { return uint16_t(u8(at) << 8 | u8(at + 1)); }
    int16_t  i16(size_t at) const { return int16_t(u16(at)); }
    uint32_t u32(size_t at) const { return uint32_t(u16(at)) << 16 | u16(at + 2); }
    Bytes    part(size_t from, size_t size) const;
    Bytes    from(size_t at) const { return part(at, at > length ? 0 : length - at); }

private:
    const uint8_t *data   = nullptr;
    size_t         length = 0;
};

class FontFile
{
public:
    // `number` is the place in a collection, a file that holds several fonts. Fails with a contract error.
    FontFile(const std::string &path, int32_t number);
    FontFile(const FontFile &)            = delete;
    FontFile &operator=(const FontFile &) = delete;

    struct Name
    {
        std::string family, style; // "Helvetica Neue", "Bold Italic"
    };
    std::vector<Name> fonts; // all in the file
    int32_t           number;
    const Name       &name() const { return fonts[size_t(number)]; }
    std::string       file; // its name, without the folder
    int               weight = 400; // 700 is bold
    bool              italic = false;
    bool              variable = false; // has axes, like the weight. Only its default looks are used.
    int               units_per_em = 0, ascent = 0, descent = 0, line_gap = 0;

    // 0 when the font does not have the character.
    int glyph_of(char32_t character) const;
    int advance(int glyph) const;
    // In thousandths of a font unit, as the engine keeps letters. Curves become lines that are about `flatness` font units away.
    Slic3r::Polygons outline(int glyph, float flatness) const;

private:
    struct Vertex
    {
        enum Type { Move, Line, Curve, Cubic } type;
        int x, y, cx = 0, cy = 0, cx1 = 0, cy1 = 0; // where it goes, and the points that bend it
    };
    using Vertices = std::vector<Vertex>;
    struct Index // a list of pieces in a CFF font
    {
        Index() = default;
        Index(Bytes bytes, size_t at);
        Bytes  piece(size_t number) const;
        Bytes  bytes;
        size_t count = 0, width = 0, begin = 0, end = 0;
    };

    void  read_cff();
    Index subrs_of(Bytes dict) const;
    void  add_truetype(int glyph, int depth, int &parts, Vertices &vertices) const;
    void  add_cff(int glyph, Vertices &vertices) const;

    std::vector<uint8_t> cmap_data, hmtx_data, loca_data, glyf_data, cff_data;
    Bytes                map, hmtx, loca, glyf, cff; // `map` is the chosen one of the character maps
    int                  glyph_count = 0, long_advances = 0;
    bool                 long_offsets = false;
    Index                char_strings, global_subrs, local_subrs, font_dicts;
    Bytes                dict_select; // which of the `font_dicts` a glyph has
};

} // namespace core
