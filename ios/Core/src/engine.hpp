#pragma once

#include "common.hpp"

#include <libslic3r/AppConfig.hpp>
#include <libslic3r/PresetBundle.hpp>

#include <boost/filesystem/path.hpp>

#include <array>
#include <atomic>
#include <map>
#include <string>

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
    std::atomic<bool>       slicing{false};
};

namespace core {

Slic3r::PresetCollection &collection(sc_engine &engine, sc_preset_kind kind);
void                      require_printer(const sc_engine &engine);

// Call after the printer or its settings changed.
void update_plate_type(sc_engine &engine);

// The settings a slice runs with. Same steps as Plater::priv::update_background_process() in the desktop app.
Slic3r::DynamicPrintConfig slicing_config(sc_engine &engine);

} // namespace core
