// Sliced G-code and its preview.
#include "result.hpp"

#include <boost/filesystem/operations.hpp>

#include <algorithm>

#include <unistd.h>

using namespace Slic3r;
namespace fs = boost::filesystem;
using core::guard;
using core::require;

static_assert(sizeof(sc_preview_move) == 32 && sizeof(sc_preview_layer) == 16, "The app reads these as raw memory");

static uint8_t to_contract(EMoveType type)
{
    switch (type) {
    case EMoveType::Travel: return SC_MOVE_TRAVEL;
    case EMoveType::Extrude: return SC_MOVE_EXTRUDE;
    case EMoveType::Wipe: return SC_MOVE_WIPE;
    case EMoveType::Retract: return SC_MOVE_RETRACT;
    case EMoveType::Unretract: return SC_MOVE_UNRETRACT;
    case EMoveType::Seam: return SC_MOVE_SEAM;
    default: return SC_MOVE_OTHER;
    }
}

static uint8_t to_contract(ExtrusionRole role)
{
    switch (role) {
    case erPerimeter: return SC_ROLE_INNER_WALL;
    case erExternalPerimeter: return SC_ROLE_OUTER_WALL;
    case erOverhangPerimeter: return SC_ROLE_OVERHANG_WALL;
    case erInternalInfill: return SC_ROLE_SPARSE_INFILL;
    case erSolidInfill: return SC_ROLE_SOLID_INFILL;
    case erTopSolidInfill: return SC_ROLE_TOP_SURFACE;
    case erBottomSurface: return SC_ROLE_BOTTOM_SURFACE;
    case erIroning: return SC_ROLE_IRONING;
    case erBridgeInfill: return SC_ROLE_BRIDGE;
    case erInternalBridgeInfill: return SC_ROLE_INTERNAL_BRIDGE;
    case erGapFill: return SC_ROLE_GAP_INFILL;
    case erSkirt: return SC_ROLE_SKIRT;
    case erBrim: return SC_ROLE_BRIM;
    case erSupportMaterial: return SC_ROLE_SUPPORT;
    case erSupportMaterialInterface: return SC_ROLE_SUPPORT_INTERFACE;
    case erSupportTransition: return SC_ROLE_SUPPORT_TRANSITION;
    case erWipeTower: return SC_ROLE_PRIME_TOWER;
    case erCustom: return SC_ROLE_CUSTOM;
    default: return SC_ROLE_NONE;
    }
}

sc_result::~sc_result()
{
    boost::system::error_code ignored;
    fs::remove(gcode, ignored);
    fs::remove(printer_file, ignored);
}

void sc_result::set_moves(const std::vector<GCodeProcessorResult::MoveVertex> &source)
{
    layers.clear();
    move_count = 0;
    moves.reset();
    if (source.empty())
        return;
    actual_speed.reserve(source.size());

    const size_t page   = size_t(::getpagesize());
    const size_t bytes  = (source.size() * sizeof(sc_preview_move) + page - 1) / page * page;
    void        *memory = ::mmap(nullptr, bytes, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
    if (memory == MAP_FAILED)
        throw std::bad_alloc();
    moves = {static_cast<sc_preview_move *>(memory), Unmap{bytes}};

    unsigned int engine_layer = source.front().layer_id;
    for (const GCodeProcessorResult::MoveVertex &from : source) {
        // The engine may skip a number or, when printing by object, start again from a lower one.
        if (layers.empty() || from.layer_id != engine_layer) {
            layers.push_back({0.f, 0.f, uint32_t(move_count), 0});
            engine_layer = from.layer_id;
        }
        sc_preview_layer &layer = layers.back();

        sc_preview_move &to    = moves[move_count];
        const bool       first = move_count == 0;
        const bool       draws = !first && from.type == EMoveType::Extrude;
        to.x        = from.position.x();
        to.y        = from.position.y();
        to.z        = from.position.z();
        to.width    = draws ? from.width : 0.f;
        to.height   = draws ? from.height : 0.f;
        to.feedrate = from.feedrate;
        to.layer    = uint32_t(layers.size() - 1);
        to.move     = first ? uint8_t(SC_MOVE_TRAVEL) : to_contract(from.type);
        to.role     = to_contract(from.extrusion_role);
        to.filament = from.extruder_id;
        to.reserved = 0;

        actual_speed.push_back(from.actual_feedrate);
        if (draws)
            mm3_per_mm.set(move_count, from.mm3_per_mm);
        fan_speed.set(move_count, from.fan_speed);
        temperature.set(move_count, from.temperature);
        pressure_advance.set(move_count, from.pressure_advance);
        acceleration.set(move_count, from.acceleration);
        jerk.set(move_count, from.jerk);

        if (draws)
            layer.z = std::max(layer.z, to.z);
        layer.time += from.time[size_t(PrintEstimatedStatistics::ETimeMode::Normal)];
        ++layer.move_count;
        ++move_count;
    }
    for (ValueTrack *track : {&mm3_per_mm, &fan_speed, &temperature, &pressure_advance, &acceleration, &jerk})
        track->finish();
}

void ValueTrack::write(float *values, size_t count) const
{
    std::fill(values, values + (m_changes.empty() ? count : m_changes.front().first), 0.f);
    for (size_t i = 0; i < m_changes.size(); ++i)
        std::fill(values + m_changes[i].first, values + (i + 1 < m_changes.size() ? m_changes[i + 1].first : count), m_changes[i].second);
}

void sc_result_destroy(sc_result *result)
{
    delete result;
}

sc_status sc_result_summary_json(const sc_result *result, char **json, sc_error *error)
{
    return guard(error, SC_INTERNAL_ERROR, [&] {
        require(__func__, result, json);
        *json = core::to_c_json(result->summary);
    });
}

sc_status sc_result_export_gcode(const sc_result *result, const char *path, sc_error *error)
{
    return guard(error, SC_FILE_ERROR, [&] {
        require(__func__, result, path);
        const fs::path target  = path;
        const fs::path partial = target.parent_path() / fs::unique_path(".%%%%%%%%.gcode");
        try {
            fs::copy_file(result->gcode, partial);
            fs::rename(partial, target);
        } catch (...) {
            boost::system::error_code ignored;
            fs::remove(partial, ignored);
            throw;
        }
    });
}

sc_status sc_result_preview(const sc_result *result, sc_preview *preview, sc_error *error)
{
    return guard(error, SC_INTERNAL_ERROR, [&] {
        require(__func__, result, preview);
        *preview = {result->moves.get(), result->layers.data(), result->move_count, result->layers.size()};
    });
}

sc_status sc_result_preview_values(const sc_result *result, sc_preview_value value, float *values, size_t count, sc_error *error)
{
    return guard(error, SC_INTERNAL_ERROR, [&] {
        require(__func__, result, values);
        if (count != result->move_count)
            throw core::Error(SC_INVALID_ARGUMENT, "The preview has " + std::to_string(result->move_count) + " moves, not " + std::to_string(count) + ".");
        // The track has values for lines only, so leave out what is between them.
        const auto write_flow = [&](const auto &speed) {
            result->mm3_per_mm.write(values, count);
            for (size_t i = 0; i < count; ++i)
                values[i] *= result->moves[i].width > 0.f ? speed(i) : 0.f;
        };
        switch (value) {
        case SC_VALUE_ACTUAL_SPEED: std::copy(result->actual_speed.begin(), result->actual_speed.end(), values); return;
        case SC_VALUE_FLOW: write_flow([&](size_t i) { return result->moves[i].feedrate; }); return;
        case SC_VALUE_ACTUAL_FLOW: write_flow([&](size_t i) { return result->actual_speed[i]; }); return;
        case SC_VALUE_FAN_SPEED: result->fan_speed.write(values, count); return;
        case SC_VALUE_TEMPERATURE: result->temperature.write(values, count); return;
        case SC_VALUE_PRESSURE_ADVANCE: result->pressure_advance.write(values, count); return;
        case SC_VALUE_ACCELERATION: result->acceleration.write(values, count); return;
        case SC_VALUE_JERK: result->jerk.write(values, count); return;
        }
        throw core::Error(SC_INVALID_ARGUMENT, "There is no value " + std::to_string(int(value)) + " for the preview.");
    });
}
