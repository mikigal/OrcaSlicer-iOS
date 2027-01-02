#pragma once

#include "common.hpp"

#include <libslic3r/AppConfig.hpp>
#include <libslic3r/PresetBundle.hpp>

#include <boost/filesystem/path.hpp>

#include <array>
#include <atomic>
#include <map>
#include <set>
#include <string>
#include <utility>
#include <vector>

// After it, the later slots are other filaments.
struct RemovedFilament
{
    int32_t slot;
    size_t  left; // how many slots there were then
};

struct sc_engine
{
    Slic3r::AppConfig       app_config;
    Slic3r::PresetBundle    presets;
    boost::filesystem::path resources_dir;
    boost::filesystem::path system_dir; // installed vendors
    boost::filesystem::path temp_dir;
    std::string             load_errors;
    // Settings changed since their preset was selected: for each sc_preset_kind, by preset name. The engine itself can
    // only hold the changes of one filament.
    std::array<std::map<std::string, Slic3r::DynamicPrintConfig>, 3> changes;
    std::map<std::string, Slic3r::BedType> plate_types; // chosen by a person, by printer name
    bool                    printer_chosen = false; // since the start, by the app
    std::atomic<bool>       slicing{false};
    std::set<sc_project *>  projects; // their objects name the filaments by slot
    std::vector<RemovedFilament> removed_filaments; // all since the start, for paintings and snapshots from before
};

namespace core {

Slic3r::PresetCollection &collection(sc_engine &engine, sc_preset_kind kind);
void                      require_printer(const sc_engine &engine);

// Whether the preset can be offered to a person.
bool is_usable(const Slic3r::Preset &preset, sc_preset_kind kind);

// Reads all presets again and keeps the selection with its changes. Pointers to presets are invalid afterwards.
void reload_presets(sc_engine &engine);

// Copies a vendor's presets from the resources and loads them. Pointers to presets are invalid afterwards.
void install_vendor(sc_engine &engine, const std::string &id);

// The vendor in the resources folder, installed or not, that has one of these printers or this model. Empty when none has.
std::string vendor_of_printer(const sc_engine &engine, const std::vector<std::string> &printers, const std::string &model);
bool        is_installed(const sc_engine &engine, const std::string &vendor_id);

// The vendors in the resources folder that have these presets, installed or not. A preset that none has is left out.
using PresetNames = std::set<std::pair<sc_preset_kind, std::string>>;
std::map<PresetNames::value_type, std::string> vendors_of_presets(const sc_engine &engine, const PresetNames &names);

// Everything that is selected at once, and the changes that replace the current ones. The presets must exist.
struct Selection
{
    std::string                printer, process;
    std::vector<std::string>   filaments;
    decltype(sc_engine::changes) changes;
    Slic3r::DynamicPrintConfig project; // colours, purge volumes, plate type, and the place of the prime tower if it is known
};
void select(sc_engine &engine, Selection &&selection);

// Selects `next` wherever `name` is selected, as the desktop app does before it deletes a preset. Then replaces what does not
// fit together. With an empty `next` the engine chooses a filament or process, and no printer is selected.
void select_instead(sc_engine &engine, sc_preset_kind kind, const std::string &name, const std::string &next);

// Call after the printer or its settings changed.
void update_plate_type(sc_engine &engine);

// What the desktop app offers in its sidebar for the selected printer. Empty when it shows nothing.
std::vector<Slic3r::BedType> selectable_plate_types(sc_engine &engine);
// Whether there are kinds of plates to choose from for the selected printer.
bool has_plate_types(sc_engine &engine);

// The settings a slice runs with. Same steps as Plater::priv::update_background_process() in the desktop app.
Slic3r::DynamicPrintConfig slicing_config(sc_engine &engine);

} // namespace core
