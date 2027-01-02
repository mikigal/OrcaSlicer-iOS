// Engine set-up and presets.
#include "engine.hpp"
#include "object_settings.hpp"
#include "plate_settings.hpp"
#include "prime_tower.hpp"
#include "project.hpp"
#include "settings.hpp"
#include "user_presets.hpp"

#include <libslic3r_version.h>
#include <libslic3r/Model.hpp>
#include <libslic3r/Thread.hpp>
#include <libslic3r/Utils.hpp>

#include <boost/filesystem/operations.hpp>
#include <boost/nowide/fstream.hpp>
#include <tbb/task_arena.h>

#include <algorithm>
#include <memory>

using namespace Slic3r;
namespace fs = boost::filesystem;
using core::collection;
using core::Error;
using core::guard;
using core::is_installed;
using core::is_usable;
using core::require;
using core::require_printer;
using nlohmann::json;

static std::atomic<bool> s_engine_exists{false};

static constexpr const char *DEFAULT_FILAMENT_COLOUR = "#26A69A"; // the desktop app's

static void load_presets(sc_engine &engine)
{
    engine.load_errors.clear();
    engine.presets.load_presets(engine.app_config, ForwardCompatibilitySubstitutionRule::EnableSystemSilent, {}, &engine.load_errors);
}

static void copy_folder(const fs::path &from, const fs::path &to)
{
    fs::create_directories(to);
    for (const fs::directory_entry &entry : fs::directory_iterator(from)) {
        const fs::path target = to / entry.path().filename();
        if (fs::is_directory(entry.path()))
            copy_folder(entry.path(), target);
        else
            fs::copy_file(entry.path(), target);
    }
}

// Copies <vendor>.json and <vendor>/ from the resources. An interrupted copy leaves the installed version alone:
// the engine finds a vendor by its .json file, which is replaced last.
static void copy_vendor(const sc_engine &engine, const std::string &id)
{
    const fs::path source  = engine.resources_dir / "profiles";
    const fs::path staging = engine.temp_dir / fs::unique_path("vendor-%%%%%%%%");
    const auto     cleanup = [&staging] {
        boost::system::error_code ignored;
        fs::remove_all(staging, ignored);
    };
    try {
        fs::create_directories(staging);
        fs::copy_file(source / (id + ".json"), staging / (id + ".json"));
        if (fs::is_directory(source / id))
            copy_folder(source / id, staging / id);

        fs::remove(engine.system_dir / (id + ".opc")); // the engine's cache of the previous version
        fs::remove(engine.system_dir / (id + ".json"));
        fs::remove_all(engine.system_dir / id);
        if (fs::is_directory(staging / id))
            fs::rename(staging / id, engine.system_dir / id);
        fs::rename(staging / (id + ".json"), engine.system_dir / (id + ".json"));
    } catch (...) {
        cleanup();
        throw;
    }
    cleanup();
}

bool core::is_installed(const sc_engine &engine, const std::string &vendor_id)
{
    return fs::exists(engine.system_dir / (vendor_id + ".json"));
}

void core::reload_presets(sc_engine &engine)
{
    // Loading resets the selection, so take the names along.
    engine.presets.export_selections(engine.app_config);
    load_presets(engine);
    apply_changes(engine);
}

void core::install_vendor(sc_engine &engine, const std::string &id)
{
    // Other vendors' filaments inherit from the shared library.
    const std::string library = PresetBundle::ORCA_FILAMENT_LIBRARY;
    if (id != library && !is_installed(engine, library))
        copy_vendor(engine, library);
    copy_vendor(engine, id);
    reload_presets(engine);
    if (engine.presets.vendors.count(id) == 0)
        throw Error(SC_PRESET_ERROR, engine.load_errors.empty() ? "These presets could not be read." : engine.load_errors);
}

// Calls `visit` with the ID and the profile of each vendor in the resources folder.
template<class Visit> static void each_vendor(const sc_engine &engine, Visit &&visit, bool with_library = false)
{
    for (const fs::directory_entry &entry : fs::directory_iterator(engine.resources_dir / "profiles")) {
        if (entry.path().extension() != ".json")
            continue;
        boost::nowide::ifstream file(entry.path().string());
        const json              profile = json::parse(file, nullptr, false);
        const std::string       id      = entry.path().stem().string();
        // The folder also holds the filament library and other lists, which have no printers.
        if (profile.is_object() && ((with_library && id == PresetBundle::ORCA_FILAMENT_LIBRARY) ||
                                    !profile.value("machine_model_list", json::array()).empty()))
            visit(id, profile);
    }
}

std::string core::vendor_of_printer(const sc_engine &engine, const std::vector<std::string> &printers, const std::string &model)
{
    std::string by_name, by_model;
    each_vendor(engine, [&](const std::string &id, const json &profile) {
        for (const json &item : profile.value("machine_list", json::array()))
            if (std::find(printers.begin(), printers.end(), item.value("name", "")) != printers.end())
                by_name = id;
        for (const json &item : profile["machine_model_list"])
            if (!model.empty() && item.value("name", "") == model)
                by_model = id;
    });
    return by_name.empty() ? by_model : by_name;
}

std::map<core::PresetNames::value_type, std::string> core::vendors_of_presets(const sc_engine &engine, const PresetNames &names)
{
    std::map<PresetNames::value_type, std::string> found;
    if (names.empty())
        return found;
    each_vendor(
        engine,
        [&](const std::string &id, const json &profile) {
            for (const auto &[kind, list] : {std::pair(SC_PRESET_PRINTER, "machine_list"), std::pair(SC_PRESET_FILAMENT, "filament_list"),
                                             std::pair(SC_PRESET_PROCESS, "process_list")})
                for (const json &item : profile.value(list, json::array()))
                    if (const auto name = names.find({kind, item.value("name", "")}); name != names.end())
                        found.emplace(*name, id);
        },
        true);
    return found;
}

// --- Selection -------------------------------------------------------------------------------------------------------

PresetCollection &core::collection(sc_engine &engine, sc_preset_kind kind)
{
    switch (kind) {
    case SC_PRESET_PRINTER: return engine.presets.printers;
    case SC_PRESET_FILAMENT: return engine.presets.filaments;
    case SC_PRESET_PROCESS: return engine.presets.prints;
    }
    throw Error(SC_INVALID_ARGUMENT, "Unknown kind of preset.");
}

bool core::is_usable(const Preset &preset, sc_preset_kind kind)
{
    return !preset.is_default && !preset.is_external && (kind != SC_PRESET_PRINTER || preset.printer_technology() == ptFFF);
}

static Preset &find_preset(sc_engine &engine, sc_preset_kind kind, const std::string &name)
{
    Preset *preset = collection(engine, kind).find_preset(name, false, true);
    if (preset == nullptr || !is_usable(*preset, kind))
        throw Error(SC_PRESET_ERROR, "There is no preset named \"" + name + "\".");
    return *preset;
}

// The engine keeps colours and other lists next to the filament names. They must have the same length.
static void sync_filament_lists(PresetBundle &presets)
{
    const size_t count = presets.filament_presets.size();
    if (presets.project_config.option<ConfigOptionStrings>("filament_colour")->values.size() != count)
        presets.set_num_filaments((unsigned int) count, DEFAULT_FILAMENT_COLOUR);
}

// The engine prefers "installed" filaments and drops others from the selection when presets are loaded again.
static void install_filament(sc_engine &engine, Preset &filament)
{
    filament.is_visible = true;
    engine.app_config.set(AppConfig::SECTION_FILAMENTS, filament.name, "true");
}

// Of a printer, or of the one that a person's own preset is based on. NULL when its vendor does not describe it.
static const VendorProfile::PrinterModel *printer_model(const PresetBundle &presets, const Preset &printer)
{
    const Preset *base = presets.printers.get_preset_base(printer);
    return base == nullptr ? nullptr : PresetUtils::system_printer_model(*base);
}

std::vector<BedType> core::selectable_plate_types(sc_engine &engine)
{
    PresetBundle        &presets = engine.presets;
    std::vector<BedType> types;
    if (!presets.is_bbl_vendor() && !presets.printers.get_edited_preset().config.opt_bool("support_multi_bed_types"))
        return types;
    const VendorProfile::PrinterModel *model = printer_model(presets, presets.printers.get_selected_preset());
    const ConfigOptionDef             &def   = *print_config_def.get("curr_bed_type");
    for (size_t i = 0; i < def.enum_values.size(); ++i) {
        // Profiles name the plates a model does not have by their labels.
        if (model == nullptr || std::find(model->not_support_bed_types.begin(), model->not_support_bed_types.end(),
                                          def.enum_labels[i]) == model->not_support_bed_types.end())
            types.push_back(BedType(def.enum_keys_map->at(def.enum_values[i])));
    }
    return types;
}

bool core::has_plate_types(sc_engine &engine)
{
    return !selectable_plate_types(engine).empty();
}

void core::update_plate_type(sc_engine &engine)
{
    PresetBundle              &presets = engine.presets;
    Preset                    &printer = presets.printers.get_edited_preset();
    const std::vector<BedType> types   = selectable_plate_types(engine);
    BedType                    type    = printer.get_default_bed_type(&presets);
    if (!types.empty()) {
        if (const auto chosen = engine.plate_types.find(printer.name); chosen != engine.plate_types.end())
            type = chosen->second;
        if (std::find(types.begin(), types.end(), type) == types.end())
            type = types.front();
    }
    presets.project_config.set_key_value("curr_bed_type", new ConfigOptionEnum<BedType>(type));
}

static void select_printer(sc_engine &engine, const std::string &name)
{
    PresetBundle &presets = engine.presets;
    Preset       &printer = find_preset(engine, SC_PRESET_PRINTER, name);

    // Choosing a printer installs it together with its usual filaments.
    if (const VendorProfile *vendor = presets.printers.get_preset_with_vendor_profile(printer).vendor)
        engine.app_config.set_variant(vendor->id, printer.config.opt_string("printer_model"),
                                      printer.config.opt_string("printer_variant"), true);
    printer.is_visible = true;
    if (const VendorProfile::PrinterModel *model = printer_model(presets, printer))
        for (const std::string &material : model->default_materials)
            if (Preset *filament = presets.filaments.find_preset(material, false, true))
                install_filament(engine, *filament);

    // Before that, what is selected comes from the engine, which takes the first printer it finds.
    const bool first_printer = !engine.printer_chosen || presets.printers.get_edited_preset().is_default;
    engine.printer_chosen    = true;
    presets.printers.select_preset_by_name(name, true);
    presets.reset_default_nozzle_volume_type(); // as in TabPrinter; it decides which speeds and temperatures are used

    const Preset &selected = presets.printers.get_edited_preset();

    // Start with the presets the printer's vendor recommends. Later the engine looks for the closest match itself, but it keeps
    // "Default Setting", which it takes for a printer without a process of its own.
    const std::string process = selected.config.opt_string("default_print_profile");
    if ((first_printer || presets.prints.get_selected_preset().is_default) && presets.prints.find_preset(process, false, true) != nullptr)
        presets.prints.select_preset_by_name(process, true);
    const std::vector<std::string> filaments = selected.config.option<ConfigOptionStrings>("default_filament_profile")->values;
    if (first_printer && !filaments.empty() && presets.filaments.find_preset(filaments.front(), false, true) != nullptr) {
        presets.filaments.select_preset_by_name(filaments.front(), true);
        presets.filament_presets.assign(1, filaments.front());
    }

    presets.update_multi_material_filament_presets();
    presets.update_compatible(PresetSelectCompatibleType::Always);
    sync_filament_lists(presets);
}

static void require_compatible(const Preset &preset, const PresetBundle &presets)
{
    if (!preset.is_compatible)
        throw Error(SC_PRESET_ERROR, "\"" + preset.name + "\" does not fit the printer \"" +
                                         presets.printers.get_edited_preset().name + "\".");
}

static void select_filament(sc_engine &engine, int32_t slot, const std::string &name)
{
    PresetBundle &presets = engine.presets;
    const size_t  count   = presets.filament_presets.size();
    if (slot < 0 || (size_t) slot > count || slot >= (int32_t) MAXIMUM_EXTRUDER_NUMBER)
        throw Error(SC_INVALID_ARGUMENT, "There is no filament slot " + std::to_string(slot) + ".");

    Preset &filament = find_preset(engine, SC_PRESET_FILAMENT, name);
    require_compatible(filament, presets);
    install_filament(engine, filament);

    if ((size_t) slot == count)
        presets.set_num_filaments((unsigned int) count + 1, DEFAULT_FILAMENT_COLOUR);
    presets.set_filament_preset(slot, name);
    if (slot == 0)
        presets.filaments.select_preset_by_name(name, true); // a single filament is read from the edited preset
    presets.update_compatible(PresetSelectCompatibleType::Never);
}

static void select_process(sc_engine &engine, const std::string &name)
{
    require_compatible(find_preset(engine, SC_PRESET_PROCESS, name), engine.presets);
    engine.presets.prints.select_preset_by_name(name, true);
    engine.presets.update_compatible(PresetSelectCompatibleType::Never, PresetSelectCompatibleType::OnlyIfWasCompatible);
}

void core::select(sc_engine &engine, Selection &&selection)
{
    PresetBundle &presets = engine.presets;
    select_printer(engine, selection.printer);
    for (const std::string &filament : selection.filaments)
        install_filament(engine, find_preset(engine, SC_PRESET_FILAMENT, filament));
    presets.filament_presets = selection.filaments;
    presets.filaments.select_preset_by_name(selection.filaments.front(), true); // as in select_filament()
    presets.prints.select_preset_by_name(selection.process, true);

    engine.changes = std::move(selection.changes);
    apply_changes(engine);
    presets.project_config.apply(selection.project);
    std::vector<int>       &nozzles = presets.project_config.option<ConfigOptionEnumsGeneric>("nozzle_volume_type")->values;
    const std::vector<int> &usual   = presets.printers.get_edited_preset().config.option<ConfigOptionEnumsGeneric>("default_nozzle_volume_type")->values;
    if (nozzles.size() < usual.size())
        nozzles = usual; // not every project has them
    presets.update_multi_material_filament_presets(); // a changed printer can need more filaments
    presets.update_compatible(PresetSelectCompatibleType::Never);
    sync_filament_lists(presets);

    engine.plate_types[selection.printer] = selection.project.opt_enum<BedType>("curr_bed_type");
    update_plate_type(engine);
    forget_tower_places(engine);
    if (!selection.project.has("wipe_tower_x"))
        place_prime_tower(engine);
}

void core::select_instead(sc_engine &engine, sc_preset_kind kind, const std::string &name, const std::string &next)
{
    PresetBundle             &presets = engine.presets;
    std::vector<std::string> &slots   = presets.filament_presets;
    if (kind == SC_PRESET_PRINTER && next.empty()) {
        presets.printers.select_preset(0); // the engine's stand-in for no printer
    } else if (kind == SC_PRESET_PRINTER) {
        select_printer(engine, next);
    } else if (kind == SC_PRESET_PROCESS) {
        presets.prints.select_preset_by_name(next, true);
    } else {
        if (!next.empty())
            install_filament(engine, find_preset(engine, SC_PRESET_FILAMENT, next));
        std::replace(slots.begin(), slots.end(), name, next);
        presets.filaments.select_preset_by_name(slots.front(), true);
    }
    presets.update_compatible(PresetSelectCompatibleType::Always);
    presets.filaments.select_preset_by_name(slots.front(), true); // as in select_filament()
    apply_changes(engine);
    if (kind == SC_PRESET_PRINTER && !next.empty())
        place_prime_tower(engine);
}

void core::require_printer(const sc_engine &engine)
{
    if (engine.presets.printers.get_edited_preset().is_default)
        throw Error(SC_PRESET_ERROR, "No printer is selected.");
}

DynamicPrintConfig core::slicing_config(sc_engine &engine)
{
    require_printer(engine);
    const ChangedFilaments changed(engine);
    PresetBundle          &presets = engine.presets;
    if (presets.get_printer_extruder_count() > 1) {
        std::vector<int> maps        = presets.project_config.option<ConfigOptionInts>("filament_map")->values;
        std::vector<int> volume_maps = presets.get_default_nozzle_volume_types_for_filaments(maps);
        return presets.full_config(false, maps, volume_maps);
    }
    return presets.full_config(false);
}

// --- Contract --------------------------------------------------------------------------------------------------------

int32_t sc_contract_version(void)
{
    return SC_CONTRACT_VERSION;
}

const char *sc_engine_version(void)
{
    return SoftFever_VERSION;
}

sc_status sc_engine_create(const sc_engine_options *options, sc_engine **engine, sc_error *error)
{
    return guard(error, SC_PRESET_ERROR, [&] {
        require(__func__, options, engine);
        require(__func__, options->resources_dir, options->data_dir, options->temp_dir);
        if (!fs::is_directory(fs::path(options->resources_dir) / "profiles"))
            throw Error(SC_FILE_ERROR, std::string("There are no printer profiles in ") + options->resources_dir);
        if (s_engine_exists.exchange(true))
            throw Error(SC_BUSY, "Another engine exists already.");

        try {
            fs::create_directories(options->data_dir);
            fs::create_directories(options->temp_dir);
            set_logging_level(1); // errors only
            set_resources_dir(options->resources_dir);
            set_var_dir((fs::path(options->resources_dir) / "images").string());
            set_local_dir((fs::path(options->resources_dir) / "i18n").string());
            set_data_dir(options->data_dir);
            set_temporary_dir(options->temp_dir);

            // The first slice would wait here until all threads of the pool have come, to give them names. Now and then one
            // does not come, and the slice never ends. In an arena for one thread there is nobody to wait for, and the engine
            // does this only once. It also sets the locale "C", which is the one an app has anyway.
            tbb::task_arena(1).execute([] { name_tbb_thread_pool_threads_set_locale(); });

            auto created           = std::make_unique<sc_engine>();
            created->resources_dir = options->resources_dir;
            created->system_dir    = fs::path(options->data_dir) / PRESET_SYSTEM_DIR;
            created->temp_dir      = options->temp_dir;
            created->presets.setup_directories();
            core::undo_file_changes();
            load_presets(*created);
            *engine = created.release();
        } catch (...) {
            s_engine_exists = false;
            throw;
        }
    });
}

void sc_engine_destroy(sc_engine *engine)
{
    if (engine == nullptr)
        return;
    delete engine;
    s_engine_exists = false;
}

sc_status sc_vendors_json(sc_engine *engine, char **out, sc_error *error)
{
    return guard(error, SC_PRESET_ERROR, [&] {
        require(__func__, engine, out);
        json vendors = json::array();
        each_vendor(*engine, [&](const std::string &id, const json &profile) {
            const bool installed = is_installed(*engine, id);
            json       vendor    = {{"id", id}, {"name", profile.value("name", id)}, {"installed", installed}};
            if (installed && engine->presets.vendors.count(id) == 0)
                vendor["error"] = engine->load_errors.empty() ? "These presets could not be read." : engine->load_errors;
            vendors.push_back(std::move(vendor));
        });
        std::sort(vendors.begin(), vendors.end(), [](const json &a, const json &b) { return a["id"] < b["id"]; });
        *out = core::to_c_json(vendors);
    });
}

sc_status sc_vendor_install(sc_engine *engine, const char *vendor_id, sc_error *error)
{
    return guard(error, SC_PRESET_ERROR, [&] {
        require(__func__, engine, vendor_id);
        const std::string id = vendor_id;
        if (id.empty() || id.find('/') != std::string::npos || !fs::exists(engine->resources_dir / "profiles" / (id + ".json")))
            throw Error(SC_PRESET_ERROR, "There are no presets for the vendor \"" + id + "\".");
        core::install_vendor(*engine, id);
    });
}

sc_status sc_presets_json(sc_engine *engine, sc_preset_kind kind, char **out, sc_error *error)
{
    return guard(error, SC_PRESET_ERROR, [&] {
        require(__func__, engine, out);
        const PresetCollection         &presets  = collection(*engine, kind);
        const std::vector<std::string> &slots    = engine->presets.filament_presets;
        const std::string               selected = presets.get_selected_preset_name();
        json                            list     = json::array();
        for (const Preset &preset : presets.get_presets()) {
            if (!is_usable(preset, kind))
                continue;
            json item = {{"name", preset.name}, {"system", preset.is_system}, {"compatible", preset.is_compatible}};
            item["vendor"]   = preset.vendor ? json(preset.vendor->id) : json(nullptr);
            item["selected"] = kind == SC_PRESET_FILAMENT ? std::find(slots.begin(), slots.end(), preset.name) != slots.end() :
                                                            preset.name == selected;
            if (kind == SC_PRESET_PRINTER) {
                item["compatible"] = true;
                item["model"]      = preset.config.opt_string("printer_model");
                item["nozzle"]     = preset.config.opt_string("printer_variant");
            }
            if (!preset.is_system)
                core::describe_user_preset(*engine, kind, preset, item);
            list.push_back(std::move(item));
        }
        *out = core::to_c_json(list);
    });
}

sc_status sc_preset_select(sc_engine *engine, sc_preset_kind kind, int32_t slot, const char *name, sc_error *error)
{
    return guard(error, SC_PRESET_ERROR, [&] {
        require(__func__, engine, name);
        if (kind != SC_PRESET_FILAMENT && slot != 0)
            throw Error(SC_INVALID_ARGUMENT, "Only filaments have slots.");
        if (kind != SC_PRESET_PRINTER)
            require_printer(*engine);
        switch (kind) {
        case SC_PRESET_PRINTER: select_printer(*engine, name); break;
        case SC_PRESET_FILAMENT: select_filament(*engine, slot, name); break;
        case SC_PRESET_PROCESS: select_process(*engine, name); break;
        default: throw Error(SC_INVALID_ARGUMENT, "Unknown kind of preset.");
        }
        core::apply_changes(*engine);
        if (kind == SC_PRESET_PRINTER)
            core::place_prime_tower(*engine);
    });
}

sc_status sc_filament_remove(sc_engine *engine, int32_t slot, sc_error *error)
{
    return guard(error, SC_PRESET_ERROR, [&] {
        require(__func__, engine);
        require_printer(*engine);
        PresetBundle &presets = engine->presets;
        const size_t  count   = presets.filament_presets.size();
        if (slot < 0 || (size_t) slot >= count)
            throw Error(SC_INVALID_ARGUMENT, "There is no filament slot " + std::to_string(slot) + ".");
        // As in PresetBundle::min_filament_count(), which is private.
        const bool   one_for_all = presets.printers.get_edited_preset().config.opt_bool("single_extruder_multi_material");
        const size_t needed      = one_for_all ? 1 : std::max(presets.get_printer_extruder_count(), 1);
        if (count <= needed)
            throw Error(SC_INVALID_ARGUMENT, "This printer needs all its filament slots.");
        const RemovedFilament removed{slot, count - 1};
        core::forget_filament(*engine, removed);
        for (sc_project *project : engine->projects)
            core::forget_filament(project->plate, removed);
        engine->removed_filaments.push_back(removed);
        presets.update_num_filaments((unsigned int) slot);
        presets.filaments.select_preset_by_name(presets.filament_presets.front(), true); // as in select_filament()
        presets.update_compatible(PresetSelectCompatibleType::Never);
        core::apply_changes(*engine);
    });
}

sc_status sc_selection_json(sc_engine *engine, char **out, sc_error *error)
{
    return guard(error, SC_PRESET_ERROR, [&] {
        require(__func__, engine, out);
        require_printer(*engine);
        const PresetBundle &presets = engine->presets;
        *out = core::to_c_json({{"printer", presets.printers.get_selected_preset_name()},
                                {"process", presets.prints.get_selected_preset_name()},
                                {"filaments", presets.filament_presets}});
    });
}

sc_status sc_plate_json(sc_engine *engine, char **out, sc_error *error)
{
    return guard(error, SC_PRESET_ERROR, [&] {
        require(__func__, engine, out);
        require_printer(*engine);
        const DynamicPrintConfig &printer = engine->presets.printers.get_edited_preset().config;
        const auto                points  = [&printer](const char *key) {
            json list = json::array();
            if (const auto *option = printer.option<ConfigOptionPoints>(key))
                for (const Vec2d &point : option->values)
                    list.push_back({point.x(), point.y()});
            return list;
        };
        json exclude = points("bed_exclude_area");
        if (exclude.size() < 3)
            exclude = json::array(); // "0x0" means none
        const ConfigOptionDef &def   = *print_config_def.get("curr_bed_type");
        json                   types = json::array();
        for (const BedType type : core::selectable_plate_types(*engine))
            for (size_t i = 0; i < def.enum_values.size(); ++i)
                if (def.enum_keys_map->at(def.enum_values[i]) == type)
                    types.push_back({{"type", def.enum_values[i]}, {"label", def.enum_labels[i]}});
        *out = core::to_c_json({{"shape", points("printable_area")},
                                {"exclude", exclude},
                                {"height", printer.opt_float("printable_height")},
                                {"type", engine->presets.project_config.opt_serialize("curr_bed_type")},
                                {"types", types}});
    });
}

sc_status sc_plate_type_select(sc_engine *engine, const char *type, sc_error *error)
{
    return guard(error, SC_PRESET_ERROR, [&] {
        require(__func__, engine, type);
        require_printer(*engine);
        const std::vector<BedType> types = core::selectable_plate_types(*engine);
        const auto                &names = *print_config_def.get("curr_bed_type")->enum_keys_map;
        const auto                 found = names.find(type);
        if (found == names.end() || std::find(types.begin(), types.end(), BedType(found->second)) == types.end())
            throw Error(SC_INVALID_ARGUMENT, "This printer has no plate type \"" + std::string(type) + "\" to choose.");
        engine->plate_types[engine->presets.printers.get_edited_preset().name] = BedType(found->second);
        core::update_plate_type(*engine);
    });
}
