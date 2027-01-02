#include <libslic3r/GCode.hpp>
#include <libslic3r/Layer.hpp>

#include <atomic>

namespace Slic3r {

static std::atomic<const Print *> exported_once{nullptr};

// Says that nobody needs the layers of this print after its export, which job.cpp does. Otherwise they stay, as in the desktop
// app, which exports a print again when little has changed. Only one print at a time: others just need more memory.
void release_layers_of(const Print *print) { exported_once = print; }

// Called from our copy of GCode.cpp, see ios/CMakeLists.txt. Gives back what belongs to layers that are in the G-code: their
// paths, the outlines these were made from, and the places for seams. Only for a print that goes through its layers once: when
// objects are printed one after another, each copy reads them again. The islands stay, because the next layer looks at them,
// and the sliced 3MF at the first ones.
void release_layers(const Print &print, const std::vector<GCode::LayerToPrint> &layers, SeamPlacer &seams)
{
    if (&print != exported_once)
        return;
    const auto release_paths = [](ExtrusionEntityCollection &paths) {
        paths.clear(); // an assignment would not delete them
        paths.entities.shrink_to_fit();
    };
    for (const GCode::LayerToPrint &layer : layers) {
        if (auto *object_layer = const_cast<Layer *>(layer.object_layer)) {
            for (LayerRegion *region : object_layer->regions()) {
                release_paths(region->perimeters);
                release_paths(region->fills);
                release_paths(region->thin_fills);
                region->slices                     = {};
                region->raw_slices                 = {};
                region->fill_surfaces              = {};
                region->fill_expolygons            = {};
                region->fill_no_overlap_expolygons = {};
            }
            object_layer->lslices_extrudable = {};
            const auto   found = seams.m_seam_per_object.find(object_layer->object());
            const size_t index = object_layer->id() - object_layer->object()->slicing_parameters().raft_layers();
            if (found != seams.m_seam_per_object.end() && index < found->second.layers.size())
                found->second.layers[index] = {};
        }
        if (auto *support_layer = const_cast<SupportLayer *>(layer.support_layer))
            release_paths(support_layer->support_fills);
    }
}

} // namespace Slic3r
