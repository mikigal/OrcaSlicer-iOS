#pragma once

#include "common.hpp"

#include <libslic3r/GCode/GCodeProcessor.hpp>

#include <boost/filesystem/path.hpp>

#include <memory>
#include <string>
#include <utility>
#include <vector>

#include <sys/mman.h>

struct Unmap
{
    size_t bytes = 0;
    void   operator()(void *memory) const { ::munmap(memory, bytes); }
};

// A number for each move that stays the same for many moves: only the moves where it changes are stored.
class ValueTrack
{
public:
    void set(size_t move, float value)
    {
        if (m_changes.empty() || m_changes.back().second != value)
            m_changes.emplace_back(uint32_t(move), value);
    }
    void finish() { m_changes.shrink_to_fit(); }
    void write(float *values, size_t count) const;

private:
    std::vector<std::pair<uint32_t, float>> m_changes;
};

struct sc_result
{
    // Takes over the G-code file and deletes it at the end, like `printer_file`.
    explicit sc_result(boost::filesystem::path gcode) : gcode(std::move(gcode)) {}
    ~sc_result();
    sc_result(const sc_result &)            = delete;
    sc_result &operator=(const sc_result &) = delete;

    // Converts the engine's moves (108 bytes each) to ours (32 bytes).
    void set_moves(const std::vector<Slic3r::GCodeProcessorResult::MoveVertex> &source);

    boost::filesystem::path       gcode;
    boost::filesystem::path       printer_file;         // the sliced 3MF, but without the G-code; see Sliced3mf
    core::Failure                 printer_file_failure; // why there is none
    nlohmann::json                summary;
    // Whole pages straight from the system. Metal uses them without a copy, and the simulator crashes when such memory
    // comes from the heap.
    std::unique_ptr<sc_preview_move[], Unmap> moves;
    size_t                                    move_count = 0;
    std::vector<sc_preview_layer> layers;

    // For sc_result_preview_values(). The actual speed is different for almost every move.
    std::vector<float> actual_speed;
    ValueTrack         mm3_per_mm, fan_speed, temperature, pressure_advance, acceleration, jerk;
};
