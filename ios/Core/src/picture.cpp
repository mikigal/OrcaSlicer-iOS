#include "picture.hpp"

#include <algorithm>

Slic3r::ThumbnailData core::draw_picture(const sc_picture_source *source, int width, int height)
{
    Slic3r::ThumbnailData picture;
    if (source == nullptr || source->draw == nullptr || width <= 0 || height <= 0)
        return picture;
    picture.set(width, height); // all 0
    if (!source->draw(source->context, width, height, picture.pixels.data())) {
        picture.reset();
        return picture;
    }
    // The engine expects the order of OpenGL, where the bottom row comes first.
    const size_t row = size_t(width) * 4;
    for (int top = 0, bottom = height - 1; top < bottom; ++top, --bottom)
        std::swap_ranges(picture.pixels.begin() + top * row, picture.pixels.begin() + (top + 1) * row, picture.pixels.begin() + bottom * row);
    return picture;
}
