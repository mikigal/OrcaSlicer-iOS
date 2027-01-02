// Saving the plate as a project, like Plater::save_project() and Plater::export_3mf() in the desktop app.
#include "export_3mf.hpp"
#include "calibration.hpp"
#include "emboss.hpp"
#include "engine.hpp"
#include "file_objects.hpp"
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

DynamicPrintConfig core::file_config(sc_engine &engine)
{
    core::require_printer(engine);
    DynamicPrintConfig config;
    {
        const core::ChangedFilaments changed(engine);
        config = engine.presets.full_config_secure();
    }
    config.erase("flashforge_serial_number"); // the engine forgets this one
    list_changed_filament_settings(engine, config);
    return config;
}

DynamicPrintConfig core::file_config(const sc_project &project)
{
    const core::CalibrationSettings calibration(project);
    return file_config(project.engine);
}

std::string core::printer_model_id(sc_engine &engine)
{
    return engine.presets.printers.get_edited_preset().get_printer_type(&engine.presets);
}

// Where a slice puts the prime tower of this plate now.
static Vec2d find_prime_tower(const sc_project &project)
{
    DynamicPrintConfig settings = core::slicing_config(project);
    Print              print;
    print.is_BBL_printer() = project.engine.presets.is_bbl_vendor();
    Model model = project.model; // shares the meshes
    core::apply_with_layer_actions(print, model, settings, project.plate.layer_actions);
    core::fit_prime_tower(print, settings, core::all_instances(project.model));
    return {settings.option<ConfigOptionFloats>("wipe_tower_x")->get_at(0), settings.option<ConfigOptionFloats>("wipe_tower_y")->get_at(0)};
}

// Each project is a plate. As PartPlateList::store_to_3mf_structure(). `pictures` is NULL or has a source for each.
static void write_projects(const std::vector<sc_project *> &projects, const std::string &path, const sc_picture_source *pictures)
{
    sc_engine             &engine = projects.front()->engine;
    DynamicPrintConfig     config = core::file_config(*projects.front());
    const Pointfs          shape  = config.option<ConfigOptionPoints>("printable_area")->values;
    std::vector<double>    tower_x, tower_y;
    std::vector<PlateData> plates(projects.size());
    Model                  model; // with the objects of all plates, next to each other as in the desktop app
    StoreParams            params;
    for (size_t i = 0; i < projects.size(); ++i) {
        const sc_project &project = *projects[i];
        const Vec2d       tower   = find_prime_tower(project);
        tower_x.push_back(tower.x());
        tower_y.push_back(tower.y());

        PlateData &plate       = plates[i];
        plate.plate_index      = int(i);
        plate.plate_name       = project.plate.name;
        plate.config           = core::used_settings(project);
        plate.filament_maps    = config.option<ConfigOptionInts>("filament_map", true)->values;
        plate.printer_model_id = core::printer_model_id(engine);
        plate.nozzle_diameters = config.option("nozzle_diameter")->serialize();
        if (!project.plate.layer_actions.gcodes.empty())
            model.plates_custom_gcodes[int(i)] = project.plate.layer_actions;
        const Vec3d offset     = to_3d(core::plate_offset(shape, projects.size(), int(i) + 1), 0.);
        for (const ModelObject *object : project.model.objects) {
            ModelObject &placed = *model.add_object(*object);
            for (size_t instance = 0; instance < placed.instances.size(); ++instance) {
                placed.instances[instance]->set_offset(placed.instances[instance]->get_offset() + offset);
                plate.objects_and_instances.emplace_back(int(model.objects.size()) - 1, int(instance));
            }
            placed.invalidate_bounding_box();
        }
        plate.plate_thumbnail = core::PlatePictures(pictures == nullptr ? nullptr : &pictures[i], project.model, config, core::Shown::All)
                                    .draw(SC_PICTURE_FRONT, core::PICTURE_SIZE_3MF, core::PICTURE_SIZE_3MF);
        params.plate_data_list.push_back(&plate);
        params.thumbnail_data.push_back(&plate.plate_thumbnail);
    }
    if (const auto &calibration = projects.front()->plate.calibration)
        core::draw_pattern(*calibration, model, core::slicing_config(*projects.front()), engine.presets.is_bbl_vendor());
    config.set_key_value("wipe_tower_x", new ConfigOptionFloats(tower_x));
    config.set_key_value("wipe_tower_y", new ConfigOptionFloats(tower_y));

    core::name_drawings(model);
    params.path     = path;
    params.model    = &model;
    params.config   = &config;
    params.strategy = SaveStrategy::SplitModel | SaveStrategy::ShareMesh | SaveStrategy::Zip64 | SaveStrategy::Silence | SaveStrategy::SkipAuxiliary;
    if (!store_bbs_3mf(params))
        throw Error(SC_FILE_ERROR, "The project could not be written. There may not be enough space.");
}

// Writes next to the target first, so that an older file stays until the new one is complete.
static void export_projects(const std::vector<sc_project *> &projects, const fs::path &target, const sc_picture_source *pictures)
{
    if (!fs::is_directory(target.parent_path()))
        throw Error(SC_FILE_ERROR, "The folder does not exist: " + target.parent_path().string());
    const fs::path partial = target.parent_path() / fs::unique_path(".%%%%%%%%.3mf");
    try {
        write_projects(projects, partial.string(), pictures);
        fs::rename(partial, target);
    } catch (...) {
        boost::system::error_code ignored;
        fs::remove(partial, ignored);
        fs::remove(partial.string() + ".tmp", ignored); // where the engine writes first
        throw;
    }
}

sc_status sc_project_export_3mf(sc_project *project, const char *path, const sc_picture_source *pictures, sc_error *error)
{
    return guard(error, SC_FILE_ERROR, [&] {
        require(__func__, project, path);
        export_projects({project}, path, pictures);
    });
}

sc_status sc_projects_export_3mf(sc_project *const *projects, size_t count, const char *path, const sc_picture_source *pictures, sc_error *error)
{
    static constexpr size_t MOST = 36; // MAX_PLATE_COUNT in the desktop app
    return guard(error, SC_FILE_ERROR, [&] {
        require(__func__, projects, path);
        const std::vector<sc_project *> plates(projects, projects + count);
        if (plates.empty())
            throw Error(SC_INVALID_ARGUMENT, "There is no plate to save.");
        for (size_t i = 0; i < count; ++i) {
            require(__func__, plates[i]);
            if (std::find(plates.begin(), plates.begin() + i, plates[i]) != plates.begin() + i)
                throw Error(SC_INVALID_ARGUMENT, "A project can only be one plate of the file.");
            if (count > 1) // a file has the settings of the presets only once
                core::refuse_calibration(*plates[i], "Other plates cannot be in the same file as");
        }
        if (count > MOST)
            throw Error(SC_VALIDATION_ERROR, "A file can have at most " + std::to_string(MOST) + " plates.");
        export_projects(plates, path, pictures);
    });
}
