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

        if (draws)
            layer.z = std::max(layer.z, to.z);
        layer.time += from.time[size_t(PrintEstimatedStatistics::ETimeMode::Normal)];
        ++layer.move_count;
        ++move_count;
    }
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
