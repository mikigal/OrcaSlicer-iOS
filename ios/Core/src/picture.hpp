// Pictures of the plate in G-code and 3MF files. The app draws them.
#pragma once

#include <slicer_core.h>

#include <libslic3r/BoundingBox.hpp>
#include <libslic3r/GCode/ThumbnailData.hpp>
#include <libslic3r/Model.hpp>

#include <vector>

namespace core {

enum class Shown { All, Printed };

// Asks the app for pictures. Lives no longer than the call that got the source.
class PlatePictures
{
public:
    // For Shown::Printed the model must have its print_volume_state.
    PlatePictures(const sc_picture_source *source, const Slic3r::Model &model, const Slic3r::DynamicPrintConfig &config, Shown shown);

    // The result is not valid when the app has no picture. The engine then leaves it out.
    Slic3r::ThumbnailData draw(sc_picture_view view, int width, int height) const;

private:
    struct Instance
    {
        sc_picture_object object; // in the colour of its filament
        size_t            slot;
        size_t            number; // in files
    };

    const sc_picture_source *m_source;
    std::vector<Instance>    m_instances;
    Slic3r::BoundingBoxf     m_plate;
};

} // namespace core
