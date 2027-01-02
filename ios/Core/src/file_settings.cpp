// Taking over the settings of a 3MF project. As in the desktop app, PresetBundle::load_config_model() finds out what they
// are, but here it works on a copy of the presets. The differences it finds become changed settings of our own presets.
#include "engine.hpp"
#include "file_objects.hpp"
#include "settings.hpp"

#include <libslic3r/miniz_extension.hpp>

#include <boost/algorithm/string/case_conv.hpp>
#include <boost/algorithm/string/predicate.hpp>
#include <boost/filesystem/operations.hpp>
#include <boost/nowide/fstream.hpp>

#include <algorithm>
#include <optional>

using namespace Slic3r;
namespace fs = boost::filesystem;
using core::collection;
using core::Error;
using core::guard;
using core::require;
using nlohmann::json;

// --- Reading ---------------------------------------------------------------------------------------------------------

// For each preset there is a place in "inherits_group" and "different_settings_to_system": the process, the filaments, the
// printer.
struct FileSettings
{
    DynamicPrintConfig        config;
    ConfigSubstitutionContext replaced{ForwardCompatibilitySubstitutionRule::Enable}; // values this engine does not know
    Semver                    version;
    size_t                    filament_count = 0;
    std::vector<std::string>  unknown_keys; // marked as changed in the file; the engine drops them from its list
    bool                      places_prime_tower = false;

    size_t                    printer_place() const { return filament_count + 1; }
    std::vector<std::string> &texts(const char *key) { return config.option<ConfigOptionStrings>(key, true)->values; }
    std::string              &text(const char *key) { return config.option<ConfigOptionString>(key, true)->value; }
    std::string              &name(size_t place)
    {
        return place == 0               ? text("print_settings_id") :
               place == printer_place() ? text("printer_settings_id") :
                                          texts("filament_settings_id")[place - 1];
    }
    std::string &parent(size_t place) { return texts("inherits_group")[place]; }
    std::string &changed_keys(size_t place) { return texts("different_settings_to_system")[place]; }
};

struct ZipReader
{
    explicit ZipReader(const std::string &path)
    {
        mz_zip_zero_struct(&archive);
        if (!open_zip_reader(&archive, path))
            throw Error(SC_FILE_ERROR, "This is not a 3MF file, or it is damaged.");
    }
    ~ZipReader() { close_zip_reader(&archive); }
    mz_zip_archive archive;
};

std::optional<std::string> core::read_3mf_entry(const std::string &path, const char *name)
{
    static constexpr mz_uint64 MAX_BYTES = 64 << 20;
    if (!fs::is_regular_file(path))
        throw Error(SC_FILE_ERROR, "The file does not exist: " + path);
    if (boost::algorithm::to_lower_copy(fs::path(path).extension().string()) != ".3mf")
        return {};
    ZipReader                zip(path);
    const int                index = mz_zip_reader_locate_file(&zip.archive, name, nullptr, 0);
    mz_zip_archive_file_stat entry;
    if (index < 0)
        return {};
    if (!mz_zip_reader_file_stat(&zip.archive, index, &entry) || entry.m_uncomp_size > MAX_BYTES)
        throw Error(SC_FILE_ERROR, "This 3MF file is damaged.");
    std::string text(size_t(entry.m_uncomp_size), 0);
    if (!text.empty() && !mz_zip_reader_extract_to_mem(&zip.archive, index, text.data(), text.size(), 0))
        throw Error(SC_FILE_ERROR, "This 3MF file is damaged.");
    return text;
}

struct TemporaryFile
{
    explicit TemporaryFile(const fs::path &folder) : path(folder / fs::unique_path("settings-%%%%%%%%.json")) {}
    ~TemporaryFile()
    {
        boost::system::error_code ignored;
        fs::remove(path, ignored);
    }
    fs::path path;
};

// Projects from before version 2 look like the prime tower of that time. From Plater::priv::load_files().
static void keep_old_prime_tower(FileSettings &settings)
{
    if (settings.version >= Semver(2, 0, 0))
        return;
    DynamicPrintConfig &config = settings.config;
    if (auto *volume = config.option<ConfigOptionFloats>("filament_prime_volume"); volume != nullptr && !volume->empty())
        volume->values.resize(settings.filament_count, volume->values.front());
    config.set_key_value("wipe_tower_wall_type", new ConfigOptionEnum<WipeTowerWallType>(WipeTowerWallType::wtwRectangle));
    config.set_key_value("prime_tower_infill_gap", new ConfigOptionPercent(100));
    config.set_key_value("filament_adhesiveness_category", new ConfigOptionInts(settings.filament_count, 100));
    const auto mark = [&settings](size_t place, std::vector<std::string> added) {
        std::vector<std::string> keys;
        unescape_strings_cstyle(settings.changed_keys(place), keys);
        keys.insert(keys.end(), added.begin(), added.end());
        settings.changed_keys(place) = escape_strings_cstyle(keys);
    };
    mark(0, {"wipe_tower_wall_type", "prime_tower_infill_gap"});
    for (size_t slot = 0; slot < settings.filament_count; ++slot)
        mark(slot + 1, {"filament_adhesiveness_category"});
}

static std::vector<std::string> find_unknown_keys(const fs::path &path)
{
    boost::nowide::ifstream  file(path.string());
    std::vector<std::string> marked, unknown;
    for (const json &item : json::parse(file).value("different_settings_to_system", json::array()))
        if (item.is_string())
            unescape_strings_cstyle(item.get<std::string>(), marked); // appends
    for (const std::string &key : marked) {
        std::string renamed = key, value; // the engine empties the name of a key it does not know
        PrintConfigDef::handle_legacy(renamed, value);
        if (renamed.empty() && !key.empty())
            unknown.push_back(key);
    }
    return unknown;
}

// Nothing when the file has no settings to take over.
static std::optional<FileSettings> read_settings(const sc_engine &engine, const std::string &path)
{
    static constexpr const char *ENTRY     = "Metadata/project_settings.config";
    static constexpr mz_uint64   MAX_BYTES = 64 << 20; // real ones have less than 1 MB

    if (!fs::is_regular_file(path))
        throw Error(SC_FILE_ERROR, "The file does not exist: " + path);
    if (boost::algorithm::to_lower_copy(fs::path(path).extension().string()) != ".3mf")
        return {};

    const Error   damaged(SC_FILE_ERROR, "The settings in this file are damaged.");
    TemporaryFile extracted(engine.temp_dir);
    {
        ZipReader zip(path);
        const int index = mz_zip_reader_locate_file(&zip.archive, ENTRY, nullptr, 0);
        if (index < 0)
            return {};
        mz_zip_archive_file_stat entry;
        if (!mz_zip_reader_file_stat(&zip.archive, index, &entry) || entry.m_uncomp_size > MAX_BYTES)
            throw damaged;
        if (entry.m_uncomp_size == 0)
            return {};
        if (!extract_zip_entry_to_file(&zip.archive, index, extracted.path))
            throw damaged;
    }

    std::optional<FileSettings>        settings(std::in_place);
    std::map<std::string, std::string> header;
    std::string                        reason;
    DynamicPrintConfig                 stored;
    if (stored.load_from_json(extracted.path.string(), settings->replaced, true, header, reason) != 0)
        throw damaged;
    const auto *colours = stored.option<ConfigOptionStrings>("filament_colour");
    const auto *names   = stored.option<ConfigOptionStrings>("filament_settings_id");
    const bool  printer = !stored.opt_string("printer_settings_id", true).empty() || !stored.opt_string("printer_model", true).empty();
    settings->filament_count = colours != nullptr && !colours->empty() ? colours->size() : names != nullptr ? names->size() : 0;
    if (!printer || settings->filament_count == 0 || Preset::printer_technology(stored) != ptFFF)
        return {};
    if (settings->filament_count > size_t(MAXIMUM_EXTRUDER_NUMBER))
        throw damaged;
    if (const auto version = Semver::parse(header["version"]))
        settings->version = *version;
    settings->unknown_keys       = find_unknown_keys(extracted.path);
    settings->places_prime_tower = stored.has("wipe_tower_x") && stored.has("wipe_tower_y");

    settings->config.apply(static_cast<const ConfigBase &>(FullPrintConfig::defaults()));
    settings->config += std::move(stored);
    Preset::normalize(settings->config);
    settings->texts("filament_colour").resize(settings->filament_count);
    settings->texts("filament_settings_id").resize(settings->filament_count);
    settings->texts("inherits_group").resize(settings->filament_count + 2);
    settings->texts("different_settings_to_system").resize(settings->filament_count + 2);
    keep_old_prime_tower(*settings);
    return settings;
}

std::optional<Pointfs> core::file_plate_shape(const sc_engine &engine, const std::string &path)
{
    const std::optional<FileSettings> settings = read_settings(engine, path);
    return settings ? std::optional(settings->config.option<ConfigOptionPoints>("printable_area")->values) : std::nullopt;
}

std::optional<Vec2d> core::file_tower_place(const sc_engine &engine, const std::string &path, int32_t plate)
{
    const std::optional<FileSettings> settings = read_settings(engine, path);
    const DynamicPrintConfig         &printer  = engine.presets.printers.get_edited_preset().config;
    if (!settings || !settings->places_prime_tower || *settings->config.option("printable_area") != *printer.option("printable_area"))
        return {};
    const auto place = [&](const char *key) { return settings->config.option<ConfigOptionFloats>(key)->get_at(size_t(plate - 1)); };
    return Vec2d(place("wipe_tower_x"), place("wipe_tower_y"));
}

// --- Finding our presets ---------------------------------------------------------------------------------------------

static const Preset *find_preset(sc_engine &engine, sc_preset_kind kind, FileSettings &settings, size_t place)
{
    for (std::string name : {settings.name(place), settings.parent(place)}) {
        if (kind == SC_PRESET_FILAMENT)
            PresetBundle::convert_filament_preset_name(settings.name(settings.printer_place()), name);
        const Preset *preset = name.empty() ? nullptr : collection(engine, kind).find_preset(name, false, true);
        if (preset != nullptr && core::is_usable(*preset, kind))
            return preset;
    }
    return nullptr;
}

// A printer of the same model, if possible with the same nozzle.
static const Preset *find_similar_printer(sc_engine &engine, FileSettings &settings)
{
    const Preset *found = nullptr;
    for (const Preset &preset : engine.presets.printers.get_presets()) {
        if (!core::is_usable(preset, SC_PRESET_PRINTER) || !preset.is_system || settings.text("printer_model").empty() ||
            preset.config.opt_string("printer_model") != settings.text("printer_model"))
            continue;
        if (preset.config.opt_string("printer_variant") == settings.text("printer_variant"))
            return &preset;
        if (found == nullptr)
            found = &preset;
    }
    return found;
}

static std::string vendor_to_install(sc_engine &engine, FileSettings &settings)
{
    const size_t      place  = settings.printer_place();
    const std::string vendor = core::vendor_of_printer(engine, {settings.name(place), settings.parent(place)}, settings.text("printer_model"));
    return core::is_installed(engine, vendor) ? "" : vendor;
}

// Empty for an empty list, where the engine's opt_string() reads memory that is not there.
static std::string first_text(const DynamicPrintConfig &config, const char *key)
{
    const auto *texts = config.option<ConfigOptionStrings>(key);
    return texts == nullptr || texts->empty() ? "" : texts->values.front();
}

// For a filament, the type of material counts most, and then that it has values for as many kinds of nozzles.
static const Preset &find_similar(sc_engine &engine, sc_preset_kind kind, const Preset &printer, const std::string &filament_type = {},
                                  size_t nozzle_kinds = 0)
{
    const std::string usual = kind == SC_PRESET_PROCESS ? printer.config.opt_string("default_print_profile") :
                                                          first_text(printer.config, "default_filament_profile");
    PresetCollection &presets = collection(engine, kind);
    const auto        rate    = [&](const Preset &preset) {
        const bool same_type = kind == SC_PRESET_FILAMENT && first_text(preset.config, "filament_type") == filament_type;
        const bool complete  = kind == SC_PRESET_FILAMENT &&
                              preset.config.option<ConfigOptionStrings>("filament_extruder_variant")->size() >= nozzle_kinds;
        return 8 * same_type + 4 * complete + 2 * (preset.name == usual) + boost::algorithm::starts_with(preset.name, "Generic");
    };
    const Preset *best = nullptr;
    for (const Preset &preset : presets.get_presets())
        if (core::is_usable(preset, kind) && preset.is_system && (best == nullptr || rate(preset) > rate(*best)) &&
            is_compatible_with_printer(presets.get_preset_with_vendor_profile(preset),
                                       engine.presets.printers.get_preset_with_vendor_profile(printer)))
            best = &preset;
    if (best == nullptr)
        throw Error(SC_PRESET_ERROR, "This app has no presets that fit the printer \"" + printer.name + "\".");
    return *best;
}

// Our presets for the process, the filaments and the printer. Afterwards the settings name them.
static std::vector<const Preset *> match_presets(sc_engine &engine, FileSettings &settings)
{
    std::vector<const Preset *> matched(settings.filament_count + 2);
    const auto                  match = [&](size_t place, sc_preset_kind kind, const auto &find_other) {
        const Preset *preset = find_preset(engine, kind, settings, place);
        if (preset == nullptr) {
            // Nothing in this app has the values the file does not mark as changed, so all of them count.
            preset                       = find_other();
            settings.changed_keys(place) = escape_strings_cstyle(collection(engine, kind).default_preset().config.keys());
        }
        settings.name(place) = preset->name;
        if (preset->is_system)
            settings.parent(place).clear();
        matched[place] = preset;
    };

    const size_t      place = settings.printer_place();
    const std::string name  = settings.name(place);
    if (find_preset(engine, SC_PRESET_PRINTER, settings, place) == nullptr && find_similar_printer(engine, settings) == nullptr)
        if (const std::string vendor = vendor_to_install(engine, settings); !vendor.empty())
            core::install_vendor(engine, vendor);
    match(place, SC_PRESET_PRINTER, [&] {
        const Preset *similar = find_similar_printer(engine, settings);
        if (similar == nullptr)
            throw Error(SC_PRESET_ERROR, "This app does not know the printer \"" + name + "\".");
        return similar;
    });
    const Preset &printer   = *matched[place];
    const size_t  extruders = printer.config.option<ConfigOptionFloats>("nozzle_diameter")->size();
    if (settings.config.option<ConfigOptionFloats>("nozzle_diameter")->size() != extruders)
        throw Error(SC_UNSUPPORTED, "The printer \"" + name + "\" has another number of extruders than \"" + printer.name +
                                        "\", on which it is based. This app cannot change that yet.", "nozzle_diameter");

    match(0, SC_PRESET_PROCESS, [&] { return &find_similar(engine, SC_PRESET_PROCESS, printer); });
    const std::vector<int> slots = settings.config.option<ConfigOptionInts>("filament_self_index", true)->values; // of each value
    for (size_t slot = 0; slot < settings.filament_count; ++slot)
        match(slot + 1, SC_PRESET_FILAMENT, [&] {
            return &find_similar(engine, SC_PRESET_FILAMENT, printer, settings.config.opt_string("filament_type", (unsigned int) slot),
                                 std::count(slots.begin(), slots.end(), int(slot + 1)));
        });
    return matched;
}

// --- Taking over -----------------------------------------------------------------------------------------------------

struct Warnings
{
    json list = json::array();
    void add(const std::string &text, const std::string &setting = {})
    {
        json warning = {{"text", text}, {"setting", setting.empty() ? json(nullptr) : json(setting)}};
        if (std::find(list.begin(), list.end(), warning) == list.end())
            list.push_back(std::move(warning));
    }
};

// Settings that a person changed and this engine does not have, or not with this value.
static void warn_about_unknown(FileSettings &settings, Warnings &warnings)
{
    for (const std::string &key : settings.unknown_keys)
        warnings.add("The project changes the setting \"" + key + "\", which this app does not have.");
    std::vector<std::string> changed;
    for (size_t place = 0; place < settings.filament_count + 2; ++place)
        unescape_strings_cstyle(settings.changed_keys(place), changed);
    for (const ConfigSubstitution &item : settings.replaced.substitutions)
        if (std::find(changed.begin(), changed.end(), item.opt_def->opt_key) != changed.end())
            warnings.add(item.opt_def->label + ": this app does not know the value \"" + item.old_value + "\" and uses \"" +
                             item.new_value->serialize() + "\".", item.opt_def->opt_key);
}

static void warn_about_scripts(const DynamicPrintConfig &stored, const DynamicPrintConfig &read, Warnings &warnings)
{
    for (const char *key : {"post_process", "slicing_pipeline_plugin", "print_plugin_config_overrides", "filament_plugin_config_overrides",
                            "printer_plugin_config_overrides"})
        if (const ConfigOption *old = stored.option(key), *found = read.option(key); old != nullptr && found != nullptr && *old != *found)
            warnings.add("The project has scripts or plugins. They do not run on this device.", key);
}

// The same lists as sync_loaded_project_filament_config() in the desktop app, which the engine reads by slot.
static void fit_project_lists(DynamicPrintConfig &project, size_t filament_count, int extruder_count)
{
    const std::vector<std::string> &colours = project.option<ConfigOptionStrings>("filament_colour", true)->values;
    std::vector<std::string>       &blends  = project.option<ConfigOptionStrings>("filament_multi_colour", true)->values;
    std::vector<std::string>       &kinds   = project.option<ConfigOptionStrings>("filament_colour_type", true)->values;
    blends.resize(filament_count);
    kinds.resize(filament_count);
    for (size_t slot = 0; slot < filament_count; ++slot) {
        if (blends[slot].substr(0, blends[slot].find(' ')) != colours[slot])
            blends[slot] = colours[slot];
        if (kinds[slot].empty())
            kinds[slot] = "1";
    }
    std::vector<int> &extruders = project.option<ConfigOptionInts>("filament_map", true)->values;
    extruders.resize(filament_count, 1);
    for (int &extruder : extruders)
        if (extruder < 1 || extruder > extruder_count)
            extruder = 1;
    project.option<ConfigOptionInts>("filament_nozzle_map", true)->values.resize(filament_count, 0);
    project.option<ConfigOptionInts>("filament_volume_map", true)->values.resize(filament_count, int(NozzleVolumeType::nvtStandard));
    for (const char *key : {"has_filament_switcher", "enable_filament_dynamic_map"}) // what a connected printer says
        if (auto *option = project.option<ConfigOptionBool>(key))
            option->value = false;
}

static core::Selection find_selection(sc_engine &engine, FileSettings &settings, const std::vector<const Preset *> &ours, Warnings &warnings)
{
    PresetBundle read(engine.presets);
    for (PresetCollection *presets : {&static_cast<PresetCollection &>(read.printers), &read.filaments, &read.prints})
        presets->discard_current_changes();
    read.load_config_model("project.3mf", settings.config, settings.version);

    core::Selection    selection;
    std::vector<Error> refused;
    const auto         changes = [&](sc_preset_kind kind, const Preset &preset, const DynamicPrintConfig &config) {
        warn_about_scripts(preset.config, config, warnings);
        return core::find_changes(kind, preset.config, config, refused);
    };

    const Preset &printer = *ours[settings.printer_place()], &process = *ours[0];
    selection.printer     = printer.name;
    selection.process     = process.name;
    selection.changes[SC_PRESET_PRINTER][printer.name] = changes(SC_PRESET_PRINTER, printer, read.printers.get_edited_preset().config);
    selection.changes[SC_PRESET_PROCESS][process.name] = changes(SC_PRESET_PROCESS, process, read.prints.get_edited_preset().config);
    for (size_t slot = 0; slot < settings.filament_count; ++slot) {
        const Preset &filament = *ours[slot + 1];
        // The engine selects the first one. The others are stored, under a new name when they have changes.
        const Preset *loaded = slot == 0 ? &read.filaments.get_edited_preset() :
                                           read.filaments.find_preset(read.filament_presets[slot], false, true);
        const DynamicPrintConfig changed = changes(SC_PRESET_FILAMENT, filament, loaded->config);
        const auto [first, added]        = selection.changes[SC_PRESET_FILAMENT].emplace(filament.name, changed);
        if (!added && first->second != changed) // equals() ignores settings that only one of them has
            warnings.add("The project changes the filament \"" + filament.name + "\" in a different way for filament " + std::to_string(slot + 1) +
                         ". This app uses the same settings for all slots with this filament.");
        selection.filaments.push_back(filament.name);
    }
    for (auto &kind : selection.changes)
        for (auto it = kind.begin(); it != kind.end();)
            it = it->second.empty() ? kind.erase(it) : std::next(it);
    for (const Error &error : refused)
        warnings.add(std::string(error.what()) + " The value of the preset is used.", error.setting);

    selection.project = read.project_config;
    if (!settings.places_prime_tower) { // what is here is a general default, which not every plate has room for
        selection.project.erase("wipe_tower_x");
        selection.project.erase("wipe_tower_y");
    }
    fit_project_lists(selection.project, settings.filament_count, int(printer.config.option<ConfigOptionFloats>("nozzle_diameter")->size()));
    return selection;
}

static json changed_gcode(const sc_engine &engine)
{
    std::set<std::string> keys;
    for (const auto &kind : engine.changes)
        for (const auto &[name, changes] : kind)
            for (const std::string &key : changes.keys())
                if (boost::algorithm::ends_with(key, "_gcode"))
                    keys.insert(key);
    return keys;
}

// --- Contract --------------------------------------------------------------------------------------------------------

sc_status sc_file_settings_json(sc_engine *engine, const char *path, char **out, sc_error *error)
{
    return guard(error, SC_FILE_ERROR, [&] {
        require(__func__, engine, path, out);
        json description = nullptr;
        if (std::optional<FileSettings> settings = read_settings(*engine, path)) {
            const size_t  place   = settings->printer_place();
            const Preset *printer = find_preset(*engine, SC_PRESET_PRINTER, *settings, place);
            if (printer == nullptr)
                printer = find_similar_printer(*engine, *settings);
            // A person's own preset has the vendor of the one it is based on.
            const VendorProfile *installed = printer == nullptr ? nullptr :
                                                                  engine->presets.printers.get_preset_with_vendor_profile(*printer).vendor;
            const std::string vendor = printer == nullptr   ? vendor_to_install(*engine, *settings) :
                                       installed != nullptr ? installed->id :
                                                              "";
            description = {{"printer", settings->name(place)},
                           {"process", settings->name(0)},
                           {"filaments", settings->texts("filament_settings_id")},
                           {"vendor", vendor.empty() ? json(nullptr) : json(vendor)},
                           {"installed", printer != nullptr}};
        }
        *out = core::to_c_json(description);
    });
}

sc_status sc_file_settings_apply(sc_engine *engine, const char *path, char **out, sc_error *error)
{
    return guard(error, SC_FILE_ERROR, [&] {
        require(__func__, engine, path, out);
        std::optional<FileSettings> settings = read_settings(*engine, path);
        if (!settings)
            throw Error(SC_UNSUPPORTED, "This file has no settings that this app can take over.");

        std::vector<json> names;
        for (size_t place = 0; place < settings->filament_count + 2; ++place)
            names.push_back({{"name", settings->name(place)}});
        Warnings warnings;
        warn_about_unknown(*settings, warnings);
        const std::vector<const Preset *> ours = match_presets(*engine, *settings);
        for (size_t place = 0; place < names.size(); ++place)
            names[place]["preset"] = ours[place]->name;

        core::Selection   selection = find_selection(*engine, *settings, ours, warnings);
        const std::string plate     = selection.project.opt_serialize("curr_bed_type");
        core::select(*engine, std::move(selection));
        // Without a choice of plates, the printer's own one counts.
        if (core::has_plate_types(*engine) && engine->presets.project_config.opt_serialize("curr_bed_type") != plate)
            warnings.add("This printer has no plate type \"" + plate + "\" to choose.");

        const size_t printer = settings->printer_place();
        *out                 = core::to_c_json({{"printer", names[printer]},
                                                {"process", names[0]},
                                                {"filaments", std::vector<json>(names.begin() + 1, names.begin() + printer)},
                                                {"gcode", changed_gcode(*engine)},
                                                {"warnings", warnings.list}});
    });
}
