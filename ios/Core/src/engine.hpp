#pragma once

#include "common.hpp"

#include <libslic3r/AppConfig.hpp>
#include <libslic3r/PresetBundle.hpp>

#include <boost/filesystem/path.hpp>

#include <atomic>
#include <string>

struct sc_engine
{
    Slic3r::AppConfig       app_config;
    Slic3r::PresetBundle    presets;
    boost::filesystem::path resources_dir;
    boost::filesystem::path system_dir; // installed vendors
    boost::filesystem::path temp_dir;
    std::string             load_errors;
    std::atomic<bool>       slicing{false};
};

namespace core {

// The settings a slice runs with. Same steps as Plater::priv::update_background_process() in the desktop app.
Slic3r::DynamicPrintConfig slicing_config(sc_engine &engine);

} // namespace core
