// The letters of a text as flat shapes.
#pragma once

#include "emboss.hpp"
#include "font_file.hpp"

#include <libslic3r/Emboss.hpp>
#include <libslic3r/TextConfiguration.hpp>

struct sc_font
{
    sc_font(const std::string &path, int32_t number);

    const core::FontFile file;
    // The engine lines up the letters. It finds them in this cache, so it never reads the file itself.
    Slic3r::Emboss::FontFileWithCache letters;
    Slic3r::FontProp                  looks; // of the letters in the cache
};

namespace core {

// A name without the characters that no file can keep.
std::string kept_name(const std::string &name);

// Fails for text that no file can keep, and that is too long.
std::wstring checked_text(const std::string &text);

// The characters of a text that a font does not have, each once.
std::vector<std::string> missing_characters(const FontFile &font, const std::wstring &text);

// One shape for each character, also for those without a shape. `looks` says nothing about the font.
Slic3r::ExPolygonsWithIds shapes_of(sc_font &font, const std::wstring &text, const Slic3r::FontProp &looks, const Canceled &canceled);

// How the engine calls this font in a project.
void describe_font(const FontFile &font, Slic3r::EmbossStyle &style);
int  weight_of(const Slic3r::FontProp &font);
// The engine writes some of it into files as it is.
void clean_font(Slic3r::EmbossStyle &style);

} // namespace core
