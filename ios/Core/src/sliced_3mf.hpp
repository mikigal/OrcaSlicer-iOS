// The sliced plate as a 3MF, which printers take.
#pragma once

#include "picture.hpp"
#include "project.hpp"

#include <libslic3r/GCode/GCodeProcessor.hpp>
#include <libslic3r/Print.hpp>

#include <boost/filesystem/path.hpp>

#include <string>

namespace core {

// The engine writes this file together with the G-code, and compresses that in memory. So a slice leaves a file with
// everything else, and the G-code goes in only when somebody wants the file.
class Sliced3mf
{
public:
    // Takes what it needs from the presets and the app. Both can change during the slice, and an app in the background
    // cannot draw.
    Sliced3mf(const sc_project &project, const PlatePictures &pictures);

    // Writes the file without the G-code. Call it once. Only right after the G-code was made, and before another slice starts: the
    // engine remembers the kind of printer in a global variable.
    void write_frame(const boost::filesystem::path &path, Slic3r::Model &model, const Slic3r::Print &print, Slic3r::GCodeProcessorResult &gcode);

private:
    const boost::filesystem::path m_filament_ids; // empty when the printer knows our names
    Slic3r::DynamicPrintConfig    m_config;
    const std::string             m_printer_model_id;
    const Plate                   m_plate; // only with the settings that count
    Slic3r::ThumbnailData         m_front, m_front_flat, m_top, m_top_flat;
};

} // namespace core
