// What happens at single layers of a plate: pauses, G-code and changes of the filament. In the desktop app a person adds them in the
// preview, and the engine calls them custom G-code.
#pragma once

#include "common.hpp"

#include <libslic3r/CustomGCode.hpp>

#include <functional>
#include <string>

struct RemovedFilament;

namespace Slic3r {
class DynamicPrintConfig;
class Model;
class Print;
} // namespace Slic3r

namespace core {

using LayerActions = Slic3r::CustomGCode::Info; // sorted by height, and only with types that the engine carries out

using WarnAboutLayers = std::function<void(const std::string &text, const std::string &setting)>;

// What a 3MF project says about a plate, as it is in the file. Empty for other files.
LayerActions read_layer_actions(const std::string &path, int32_t plate);
// Without what cannot be used here. `filaments` is the number of slots.
LayerActions usable_layer_actions(LayerActions actions, size_t filaments, const WarnAboutLayers &warn);

void forget_filament(LayerActions &actions, const RemovedFilament &filament);
void fit_filaments(LayerActions &actions, size_t count);

// Applies a model that is not that of the project, because it gets the actions, without those that its settings and objects rule
// out. For an empty list this is the same as Print::apply().
void apply_with_layer_actions(Slic3r::Print &print, Slic3r::Model &model, const Slic3r::DynamicPrintConfig &config, const LayerActions &actions,
                              const WarnAboutLayers &warn = {});

// Call after Print::process(), which finds the layers. Takes those out of the model that have no layer, or not one for themselves.
// Returns whether the model has to be applied and processed again.
bool forget_missing_layers(const Slic3r::Print &print, Slic3r::Model &model, const WarnAboutLayers &warn);

} // namespace core
