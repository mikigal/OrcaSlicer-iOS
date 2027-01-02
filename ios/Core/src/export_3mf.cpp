// Saving the plate as a project, like Plater::save_project() and Plater::export_3mf() in the desktop app.
#include "engine.hpp"
#include "picture.hpp"
#include "prime_tower.hpp"
#include "project.hpp"
#include "settings.hpp"

#include <libslic3r/Format/bbs_3mf.hpp>

#include <boost/filesystem/operations.hpp>

#include <algorithm>

using namespace Slic3r;
namespace fs = boost::filesystem;
using core::Error;
using core::guard;
using core::require;

// The desktop app takes every setting that is not listed here from the preset. The engine lists them for the process,
// the printer and the edited filament, because the desktop app has no changes in other filaments.
static void list_changed_filament_settings(const sc_engine &engine, DynamicPrintConfig &config)
{
    const std::vector<std::string> &slots  = engine.presets.filament_presets;
    std::vector<std::string>       &listed = config.option<ConfigOptionStrings>("different_settings_to_system", true)->values;
    listed.resize(slots.size() + 2); // the process, the filaments, the printer
    for (size_t slot = 0; slot < slots.size(); ++slot) {
        const auto changes = engine.changes[SC_PRESET_FILAMENT].find(slots[slot]);
        if (changes == engine.changes[SC_PRESET_FILAMENT].end())
            continue;
        std::vector<std::string> keys;
        unescape_strings_cstyle(listed[slot + 1], keys);
        for (const std::string &key : changes->second.keys())
            if (std::find(keys.begin(), keys.end(), key) == keys.end())
                keys.push_back(key);
        listed[slot + 1] = escape_strings_cstyle(keys);
    }
}

// The place where a slice puts the tower now.
static void place_prime_tower(sc_project &project, DynamicPrintConfig &config)
{
    DynamicPrintConfig settings = core::slicing_config(project.engine);
    Print              print;
    print.is_BBL_printer() = project.engine.presets.is_bbl_vendor();
    print.apply(project.model, settings);
    if (core::fit_prime_tower(print, settings, core::all_instances(project.model)))
        config.apply_only(settings, {"wipe_tower_x", "wipe_tower_y"});
}

static constexpr int PICTURE_SIZE = 512; // the desktop app's THUMBNAIL_SIZE_3MF

static void write_project(sc_project &project, const std::string &path, const sc_picture_source *pictures)
{
    core::require_printer(project.engine);
    PresetBundle      &presets = project.engine.presets;
    DynamicPrintConfig config;
    {
        const core::ChangedFilaments changed(project.engine);
        config = presets.full_config_secure(); // without addresses and passwords of printers
    }
    list_changed_filament_settings(project.engine, config);
    place_prime_tower(project, config);

    PlateData plate;
    plate.plate_index      = 0;
    plate.filament_maps    = config.option<ConfigOptionInts>("filament_map", true)->values;
    plate.printer_model_id = presets.printers.get_edited_preset().get_printer_type(&presets);
    plate.nozzle_diameters = config.option("nozzle_diameter")->serialize();
    for (size_t object = 0; object < project.model.objects.size(); ++object)
        for (size_t instance = 0; instance < project.model.objects[object]->instances.size(); ++instance)
            plate.objects_and_instances.emplace_back(int(object), int(instance));

    plate.plate_thumbnail = core::draw_picture(pictures, PICTURE_SIZE, PICTURE_SIZE);

    StoreParams params;
    params.path            = path;
    params.model           = &project.model;
    params.plate_data_list = {&plate};
    params.thumbnail_data  = {&plate.plate_thumbnail};
    params.config          = &config;
    params.strategy        = SaveStrategy::SplitModel | SaveStrategy::ShareMesh | SaveStrategy::Zip64 | SaveStrategy::Silence |
                      SaveStrategy::SkipAuxiliary;
    if (!store_bbs_3mf(params))
        throw Error(SC_FILE_ERROR, "The project could not be written. There may not be enough space.");
}

sc_status sc_project_export_3mf(sc_project *project, const char *path, const sc_picture_source *pictures, sc_error *error)
{
    return guard(error, SC_FILE_ERROR, [&] {
        require(__func__, project, path);
        const fs::path target = path;
        if (!fs::is_directory(target.parent_path()))
            throw Error(SC_FILE_ERROR, "The folder does not exist: " + target.parent_path().string());
        const fs::path partial = target.parent_path() / fs::unique_path(".%%%%%%%%.3mf");
        try {
            write_project(*project, partial.string(), pictures);
            fs::rename(partial, target);
        } catch (...) {
            boost::system::error_code ignored;
            fs::remove(partial, ignored);
            fs::remove(partial.string() + ".tmp", ignored); // where the engine writes first
            throw;
        }
    });
}
