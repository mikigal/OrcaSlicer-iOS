#pragma once

#include "common.hpp"

#include <libslic3r/GCode/GCodeProcessor.hpp>

#include <boost/filesystem/path.hpp>

#include <string>
#include <vector>

struct sc_result
{
    // Takes over the G-code file and deletes it at the end.
    explicit sc_result(boost::filesystem::path gcode) : gcode(std::move(gcode)) {}
    ~sc_result();
    sc_result(const sc_result &)            = delete;
    sc_result &operator=(const sc_result &) = delete;

    // Converts the engine's moves (108 bytes each) to ours (32 bytes).
    void set_moves(const std::vector<Slic3r::GCodeProcessorResult::MoveVertex> &source);

    boost::filesystem::path       gcode;
    nlohmann::json                summary;
    sc_preview_move              *moves      = nullptr; // starts on a page and fills whole pages
    size_t                        move_count = 0;
    std::vector<sc_preview_layer> layers;
};
