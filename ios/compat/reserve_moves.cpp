// Called from our copy of GCode/GCodeProcessor.cpp, see ios/CMakeLists.txt.
#include <libslic3r/GCode/GCodeProcessor.hpp>
#include <libslic3r/Layer.hpp>
#include <libslic3r/Print.hpp>

namespace Slic3r {

// The engine adds the moves of a print to one vector. Each time that is full, it takes a block twice as large, and the
// system keeps the old one for a while: at 3 million moves that is 300 MB for nothing. Memory that is reserved but never
// used costs nothing, so reserve more than the print is likely to need. A print with more moves still works.
void reserve_moves(std::vector<GCodeProcessorResult::MoveVertex> &moves, const Print *print)
{
    if (print == nullptr)
        return;
    // A line becomes up to three moves: the printer speeds up, keeps its speed and slows down. There are more between two
    // paths, and at the start of a layer.
    size_t     expected = 0;
    const auto add      = [&expected](const ExtrusionEntityCollection &extrusions, size_t copies) {
        for_each_extrusion_path(extrusions, [&](const ExtrusionPath &path) { expected += copies * (3 * path.polyline.size() + 5); });
    };
    for (const PrintObject *object : print->objects()) {
        const size_t copies = object->instances().size();
        for (const Layer *layer : object->layers()) {
            expected += 100;
            for (const LayerRegion *region : layer->regions()) {
                add(region->perimeters, copies);
                add(region->fills, copies);
            }
        }
        for (const SupportLayer *layer : object->support_layers()) {
            expected += 100;
            add(layer->support_fills, copies);
        }
    }
    for (const std::vector<WipeTower::ToolChangeResult> &layer : print->wipe_tower_data().tool_changes)
        for (const WipeTower::ToolChangeResult &change : layer)
            expected += 3 * change.extrusions.size();

    constexpr size_t MOST = (size_t(1) << 30) / sizeof(GCodeProcessorResult::MoveVertex); // addresses are limited too
    try {
        moves.reserve(moves.size() + std::min(expected, MOST));
    } catch (const std::exception &) {
        // Then the vector grows as it does in the desktop app.
    }
}

} // namespace Slic3r
