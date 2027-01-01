// Pictures of the plate in G-code and 3MF files. The app draws them.
#pragma once

#include <slicer_core.h>

#include <libslic3r/GCode/ThumbnailData.hpp>

namespace core {

// The result is not valid when the app has no picture. The engine then leaves it out.
Slic3r::ThumbnailData draw_picture(const sc_picture_source *source, int width, int height);

} // namespace core
