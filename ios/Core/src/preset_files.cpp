// Files with a person's presets, which take them to another device or to the desktop app and back. There they are written in
// ExportConfigsDialog and ExportPresetBundleDialog, and read in PresetBundle::import_presets(). That function puts each preset
// into the folder of the person as it goes, does not notice when a file cannot be written, and trusts what it reads. Here the
// engine reads the presets from a folder of their own, with the function that also reads them at the next launch. What cannot
// be used is known before anything changes, and all files are put in place together.
#include "settings.hpp"
#include "user_presets.hpp"

#include <libslic3r/miniz_extension.hpp>

#include <boost/algorithm/string/case_conv.hpp>
#include <boost/algorithm/string/join.hpp>
#include <boost/algorithm/string/predicate.hpp>
#include <boost/algorithm/string/trim.hpp>
#include <boost/filesystem/operations.hpp>
#include <boost/nowide/fstream.hpp>

#include <algorithm>
#include <cstring>
#include <ctime>
#include <map>
#include <memory>
#include <optional>
#include <set>

using namespace Slic3r;
namespace fs = boost::filesystem;
using core::collection;
using core::Error;
using core::guard;
using core::require;
using nlohmann::json;

static constexpr sc_preset_kind KINDS[] = {SC_PRESET_PRINTER, SC_PRESET_FILAMENT, SC_PRESET_PROCESS};

struct KindNames
{
    const char *one, *all; // in our JSON
    const char *folder;    // in an archive
    const char *id;        // the setting by which the desktop app tells the kind
    const char *list;      // in "bundle_structure.json"
};

static const KindNames &names_of(sc_preset_kind kind)
{
    static constexpr KindNames NAMES[] = {{"printer", "printers", "printer/", "printer_settings_id", "printer_config"},
                                          {"filament", "filaments", "filament/", "filament_settings_id", "filament_config"},
                                          {"process", "processes", "process/", "print_settings_id", "process_config"}};
    return NAMES[kind];
}

// Names of presets by kind. A kind that the caller does not mention has none.
using Names = std::array<std::optional<std::vector<std::string>>, 3>;

static Names parse_names(const char *text)
{
    const json given = json::parse(text, nullptr, false);
    const auto wrong = [] { return Error(SC_INVALID_ARGUMENT, "The names of the presets are not like {\"printers\": [\"My printer\"]}."); };
    if (!given.is_object())
        throw wrong();
    Names names;
    for (const sc_preset_kind kind : KINDS)
        if (const auto list = given.find(names_of(kind).all); list != given.end()) {
            if (!list->is_array() || !std::all_of(list->begin(), list->end(), [](const json &name) { return name.is_string(); }))
                throw wrong();
            names[kind] = list->get<std::vector<std::string>>();
        }
    return names;
}

static std::string extension_of(const fs::path &path)
{
    return boost::algorithm::to_lower_copy(path.extension().string());
}

// What means nothing on another device, or must not get there. Returns the scripts, plugins and plate pictures that it had.
static std::vector<std::string> forget_private(DynamicPrintConfig &config)
{
    for (const std::string &key : core::connection_settings())
        config.erase(key);
    std::vector<std::string> forgotten;
    for (const char *key : {"post_process", "slicing_pipeline_plugin", "print_plugin_config_overrides", "filament_plugin_config_overrides",
                            "printer_plugin_config_overrides", "bed_custom_model", "bed_custom_texture"})
        if (const ConfigOption *value = config.option(key)) {
            const std::string text = value->serialize();
            if (!text.empty() && text != "\"\"")
                forgotten.push_back(key);
            config.erase(key);
        }
    return forgotten;
}

// --- Export ----------------------------------------------------------------------------------------------------------

struct Chosen
{
    sc_preset_kind kind;
    const Preset  *preset;
};

static const Preset *parent_of(sc_engine &engine, sc_preset_kind kind, const Preset &preset)
{
    return preset.inherits().empty() ? nullptr : collection(engine, kind).find_preset2(preset.inherits());
}

// A preset after the person's own one on which it is based: nobody can import it without that.
static void choose(sc_engine &engine, sc_preset_kind kind, const std::string &name, std::vector<Chosen> &chosen)
{
    const Preset *preset = collection(engine, kind).find_preset(name, false, true);
    if (preset == nullptr || !core::is_usable(*preset, kind))
        throw Error(SC_PRESET_ERROR, "There is no preset named \"" + name + "\".");
    if (!preset->can_overwrite())
        throw Error(SC_PRESET_ERROR, "\"" + name + "\" is not your own preset, so it cannot be exported.");
    if (std::any_of(chosen.begin(), chosen.end(), [preset](const Chosen &other) { return other.preset == preset; }))
        return;
    if (const Preset *parent = parent_of(engine, kind, *preset); parent != nullptr && parent->can_overwrite())
        choose(engine, kind, parent->name, chosen);
    chosen.push_back({kind, preset});
}

// The same filaments and processes as in ExportConfigsDialog::data_init().
static std::vector<std::string> presets_for(sc_engine &engine, sc_preset_kind kind, const std::string &printer_name)
{
    const PresetCollection        &presets = collection(engine, kind);
    const PresetWithVendorProfile  printer = engine.presets.printers.get_preset_with_vendor_profile(
        core::stored_preset(engine, SC_PRESET_PRINTER, printer_name));
    std::vector<std::string> names;
    for (const Preset &preset : presets.get_presets())
        if (preset.is_user() && core::is_usable(preset, kind) && is_compatible_with_printer(presets.get_preset_with_vendor_profile(preset), printer))
            names.push_back(preset.name);
    return names;
}

static std::vector<Chosen> choose_all(sc_engine &engine, Names names, const std::string &extension)
{
    const auto   count    = [&names](sc_preset_kind kind) { return names[kind] ? names[kind]->size() : 0; };
    const size_t printers = count(SC_PRESET_PRINTER), filaments = count(SC_PRESET_FILAMENT), processes = count(SC_PRESET_PROCESS);
    if (printers + filaments + processes == 0)
        throw Error(SC_INVALID_ARGUMENT, "No preset is chosen.");
    if (extension == ".json" && printers + filaments + processes != 1)
        throw Error(SC_INVALID_ARGUMENT, "A .json file holds one preset.");
    if (extension == ".orca_filament" && printers + processes != 0)
        throw Error(SC_INVALID_ARGUMENT, "An .orca_filament file holds only filaments.");
    if (extension == ".orca_printer" && printers != 1)
        throw Error(SC_INVALID_ARGUMENT, "An .orca_printer file holds one printer.");
    if (extension == ".orca_printer")
        for (const sc_preset_kind kind : {SC_PRESET_FILAMENT, SC_PRESET_PROCESS})
            if (!names[kind])
                names[kind] = presets_for(engine, kind, names[SC_PRESET_PRINTER]->front());

    std::vector<Chosen> chosen;
    for (const sc_preset_kind kind : KINDS)
        if (names[kind])
            for (const std::string &name : *names[kind])
                choose(engine, kind, name, chosen);
    if (extension == ".json" && chosen.size() != 1)
        throw Error(SC_UNSUPPORTED, "\"" + chosen.back().preset->name + "\" is based on your own preset \"" + chosen.front().preset->name +
                                        "\". A .json file cannot hold both.");
    return chosen;
}

static void write_preset(sc_engine &engine, const Chosen &chosen, const fs::path &path)
{
    Preset copy = *chosen.preset;
    copy.file   = path.string();
    core::set_id(copy);
    forget_private(copy.config);
    // As in the desktop app, a printer comes with all its settings and the others with what is different from their parent.
    const Preset      *parent = parent_of(engine, chosen.kind, *chosen.preset);
    DynamicPrintConfig usual  = parent == nullptr ? DynamicPrintConfig() : parent->config;
    if (!copy.save(parent == nullptr || chosen.kind == SC_PRESET_PRINTER ? nullptr : &usual))
        throw Error(SC_FILE_ERROR, "The preset could not be written. There may not be enough space.");
}

// The list of contents, as the desktop app writes it without an account. It needs one to import these files as a bundle.
static json bundle_structure(const std::vector<Chosen> &chosen, const std::vector<std::string> &entries, const std::string &extension)
{
    char              time[32];
    const std::time_t now = std::time(nullptr);
    std::tm           parts;
    std::strftime(time, sizeof(time), "%Y%m%d%H%M%S", localtime_r(&now, &parts));

    json        structure = {{"version", ""}};
    std::string name      = "export";
    if (extension == ".orca_filament") {
        name = chosen.front().preset->name;
        name = boost::trim_copy(name.substr(0, name.rfind('@')));
        structure.update({{"bundle_type", "filament config bundle"}, {"filament_name", name}});
        std::map<std::string, json> vendors;
        for (const std::string &entry : entries)
            vendors[entry.substr(0, entry.find('/'))].push_back(entry);
        for (const auto &[vendor, paths] : vendors)
            structure["printer_vendor"].push_back({{"vendor", vendor}, {"filament_path", paths}});
    } else {
        if (extension == ".orca_printer") // the last one: it can come after another one on which it is based
            name = std::find_if(chosen.rbegin(), chosen.rend(), [](const Chosen &item) { return item.kind == SC_PRESET_PRINTER; })->preset->name;
        structure.update({{"bundle_type", "printer config bundle"}, {"printer_preset_name", name}});
        for (const sc_preset_kind kind : KINDS)
            structure[names_of(kind).list] = json::array();
        for (size_t i = 0; i < chosen.size(); ++i)
            structure[names_of(chosen[i].kind).list].push_back(entries[i]);
    }
    structure["bundle_id"] = "offline_" + name + "_" + time;
    return structure;
}

static void export_presets(sc_engine &engine, const std::vector<Chosen> &chosen, const fs::path &target)
{
    const std::string         extension = extension_of(target);
    const core::StagingFolder staging(engine);
    std::vector<fs::path>     files;
    std::vector<std::string>  entries;
    const bool                one_kind = std::all_of(chosen.begin(), chosen.end(), [&](const Chosen &item) { return item.kind == chosen.front().kind; });
    for (const Chosen &item : chosen) {
        files.push_back(staging.path / (std::to_string(files.size()) + ".json"));
        write_preset(engine, item, files.back());
        std::string folder = extension == ".zip" && one_kind ? "" : names_of(item.kind).folder;
        if (extension == ".orca_filament") { // a folder for each vendor of printers
            const VendorProfile *vendor = collection(engine, item.kind).get_preset_with_vendor_profile(*item.preset).vendor;
            folder                      = (vendor == nullptr ? "User" : vendor->id) + "/";
        }
        entries.push_back(folder + item.preset->name + ".json");
    }

    if (!fs::is_directory(target.parent_path()))
        throw Error(SC_FILE_ERROR, "The folder does not exist: " + target.parent_path().string());
    struct Partial
    {
        ~Partial()
        {
            boost::system::error_code ignored;
            fs::remove(path, ignored);
        }
        fs::path path;
    } const partial{target.parent_path() / fs::unique_path(".%%%%%%%%.presets")};

    if (extension == ".json") {
        fs::copy_file(files.front(), partial.path);
    } else {
        mz_zip_archive zip;
        mz_zip_zero_struct(&zip);
        bool good = open_zip_writer(&zip, partial.path.string());
        for (size_t i = 0; good && i < files.size(); ++i)
            good = mz_zip_writer_add_file(&zip, entries[i].c_str(), files[i].c_str(), nullptr, 0, MZ_DEFAULT_COMPRESSION);
        if (good && extension != ".zip") {
            const std::string structure = bundle_structure(chosen, entries, extension).dump();
            good = mz_zip_writer_add_mem(&zip, BUNDLE_STRUCTURE_JSON_NAME, structure.data(), structure.size(), MZ_DEFAULT_COMPRESSION);
        }
        good = good && mz_zip_writer_finalize_archive(&zip);
        good = close_zip_writer(&zip) && good;
        if (!good)
            throw Error(SC_FILE_ERROR, "The file could not be written. There may not be enough space.");
    }
    fs::rename(partial.path, target);
}

// --- Reading ---------------------------------------------------------------------------------------------------------

// A printer with all its settings has some 60 KB. In memory all of it takes several times as much.
static constexpr size_t MAX_PRESETS       = 1000;
static constexpr size_t MAX_PRESET_BYTES  = 2 << 20;
static constexpr size_t MAX_TOTAL_BYTES   = 16 << 20;
static constexpr size_t MAX_ARCHIVE_BYTES = 256 << 20; // it can have a model and a picture of the plate, which are not read

// A file with a preset, by its name without ".json".
using Text = std::pair<std::string, std::string>;

static std::vector<Text> read_archive(const fs::path &path)
{
    const Error damaged(SC_FILE_ERROR, "This file is damaged.");
    struct Reader
    {
        ~Reader() { close_zip_reader(&zip); }
        mz_zip_archive zip;
    } reader;
    mz_zip_zero_struct(&reader.zip);
    if (!open_zip_reader(&reader.zip, path.string()))
        throw damaged;

    std::vector<Text> texts;
    size_t            total = 0;
    for (mz_uint i = 0; i < mz_zip_reader_get_num_files(&reader.zip); ++i) {
        mz_zip_archive_file_stat entry;
        if (!mz_zip_reader_file_stat(&reader.zip, i, &entry))
            throw damaged;
        // Folders do not count, as in the desktop app. An entry is never written under its own name.
        const std::string whole = entry.m_filename, name = whole.substr(whole.find_last_of("/\\") + 1);
        if (entry.m_is_directory || !boost::iends_with(name, ".json") || name == BUNDLE_STRUCTURE_JSON_NAME ||
            boost::starts_with(whole, "__MACOSX/") || boost::starts_with(name, "._")) // what a Mac adds to an archive
            continue;
        if (texts.size() == MAX_PRESETS || entry.m_uncomp_size > MAX_PRESET_BYTES || (total += entry.m_uncomp_size) > MAX_TOTAL_BYTES)
            throw Error(SC_FILE_ERROR, "This file is too large for a file with presets.");
        std::string text(entry.m_uncomp_size, 0);
        if (!text.empty() && !mz_zip_reader_extract_to_mem(&reader.zip, i, text.data(), text.size(), 0))
            throw damaged;
        texts.emplace_back(name.substr(0, name.size() - 5), std::move(text));
    }
    return texts;
}

static std::vector<Text> read_texts(const fs::path &path)
{
    if (!fs::is_regular_file(path))
        throw Error(SC_FILE_ERROR, "The file does not exist: " + path.string());
    const std::string extension = extension_of(path);
    const bool        single    = extension == ".json";
    if (!single && extension != ".zip" && extension != ".orca_printer" && extension != ".orca_filament" && extension != ".orca_bundle")
        throw Error(SC_UNSUPPORTED, "This is not a file with presets.");
    if (fs::file_size(path) > (single ? MAX_PRESET_BYTES : MAX_ARCHIVE_BYTES))
        throw Error(SC_FILE_ERROR, "This file is too large for a file with presets.");

    std::vector<Text> texts;
    if (single) {
        boost::nowide::ifstream file(path.string(), std::ios::binary);
        texts.emplace_back(path.stem().string(), std::string(std::istreambuf_iterator<char>(file), {}));
        if (file.bad())
            throw Error(SC_FILE_ERROR, "The file could not be read.");
    } else {
        texts = read_archive(path);
    }
    return texts;
}

// The engine and the JSON library go one level deeper for each bracket, so a file could use up the stack.
static json parse_settings(const std::string &text)
{
    static constexpr int MAX_DEPTH = 4; // an object of lists of lists
    bool                 too_deep  = false;
    json settings = json::parse(text, [&too_deep](int depth, json::parse_event_t, json &) { return !(too_deep |= depth > MAX_DEPTH); }, false);
    return too_deep ? json(json::value_t::discarded) : settings;
}

// These lists tell the engine how many values the others have. It fills those up before anything can be checked.
static bool has_sane_lists(const json &settings)
{
    for (const char *key : {"nozzle_diameter", "printer_extruder_id", "printer_extruder_variant", "print_extruder_id", "print_extruder_variant",
                            "filament_extruder_variant", "filament_self_index"}) {
        const auto value = settings.find(key);
        if (value != settings.end() && (value->size() > 2 * MAXIMUM_EXTRUDER_NUMBER || value->dump().size() > 100 * 2 * MAXIMUM_EXTRUDER_NUMBER))
            return false;
    }
    return true;
}

// --- Checking --------------------------------------------------------------------------------------------------------

struct FoundPreset
{
    std::optional<sc_preset_kind> kind;
    std::string                   name, parent;
    json                          settings; // as in the file
    std::string                   problem;
    std::string                   vendor; // to be installed first
    bool                          exists   = false;
    bool                          left_out = false; // the person keeps the one that exists
    bool                          imported = false;
    std::set<std::string>         gcode;
    json                          warnings = json::array();

    bool usable() const { return problem.empty() && !left_out; }
    void warn(const std::string &text, const std::string &setting = {})
    {
        json warning = {{"text", text}, {"setting", setting.empty() ? json(nullptr) : json(setting)}};
        if (std::find(warnings.begin(), warnings.end(), warning) == warnings.end())
            warnings.push_back(std::move(warning));
    }
};

// The presets of a file, and a folder where the engine can read them without touching those of the person.
struct PresetFile
{
    PresetFile(const sc_engine &engine, const std::string &path) : staging(engine)
    {
        for (Text &text : read_texts(path)) {
            FoundPreset found;
            found.name     = std::move(text.first);
            found.settings = parse_settings(text.second);
            presets.push_back(std::move(found));
        }
    }
    fs::path path_of(const FoundPreset &preset) const { return staging.path / names_of(*preset.kind).folder / (preset.name + ".json"); }

    core::StagingFolder      staging;
    std::vector<FoundPreset> presets; // by kind, each after the one it is based on
    PresetBundle             bundle;  // the usable ones as the engine reads them, and their parents
};

static constexpr const char *DAMAGED = "This preset is damaged.";

static std::string missing_parent(const std::string &name)
{
    return "There is no preset named \"" + name + "\", on which this one is based.";
}

static PresetCollection &collection_of(PresetBundle &bundle, sc_preset_kind kind)
{
    if (kind == SC_PRESET_PRINTER)
        return bundle.printers;
    return kind == SC_PRESET_FILAMENT ? bundle.filaments : bundle.prints;
}

static std::string text_of(const json &settings, const char *key)
{
    const auto found = settings.find(key);
    return found != settings.end() && found->is_string() ? found->get<std::string>() : std::string();
}

// What the file says about its presets: their kinds, names and parents.
static void identify(sc_engine &engine, PresetFile &file)
{
    std::vector<FoundPreset> presets;
    for (FoundPreset &preset : file.presets) {
        if (preset.settings.is_object())
            for (const sc_preset_kind kind : KINDS)
                if (!preset.kind && preset.settings.contains(names_of(kind).id))
                    preset.kind = kind;
        if (!preset.kind) {
            preset.problem = preset.settings.is_discarded() ? DAMAGED : "This is not a preset.";
            presets.push_back(std::move(preset));
            continue;
        }
        if (preset.settings.contains(BBL_JSON_KEY_NAME))
            preset.name = text_of(preset.settings, BBL_JSON_KEY_NAME);
        preset.parent          = text_of(preset.settings, BBL_JSON_KEY_INHERITS);
        PresetCollection &ours = collection(engine, *preset.kind);
        preset.problem         = core::find_name_problem(ours, {}, preset.name);
        if (preset.problem.empty()) {
            preset.exists = ours.find_preset(preset.name, false, true) != nullptr;
            if (!Semver::parse(text_of(preset.settings, BBL_JSON_KEY_VERSION)) || !has_sane_lists(preset.settings) ||
                (preset.settings.contains(BBL_JSON_KEY_INHERITS) && !preset.settings[BBL_JSON_KEY_INHERITS].is_string()))
                preset.problem = DAMAGED;
            // The disk decides whether two names are the same.
            if (const fs::path staged = file.path_of(preset); !fs::exists(staged)) {
                fs::create_directories(staged.parent_path());
                boost::nowide::ofstream empty(staged.string());
                if (!empty)
                    throw Error(SC_FILE_ERROR, "The presets could not be read. There may not be enough space.");
            } else if (std::any_of(presets.begin(), presets.end(), [&preset](const FoundPreset &other) {
                           return other.kind == preset.kind && other.name == preset.name && other.settings == preset.settings;
                       })) {
                continue; // the desktop app writes a filament once for each vendor of printers it fits
            } else {
                preset.problem = "The file has another preset with this name.";
            }
        }
        presets.push_back(std::move(preset));
    }
    if (std::none_of(presets.begin(), presets.end(), [](const FoundPreset &preset) { return preset.kind.has_value(); })) {
        if (!presets.empty() && presets.front().problem == DAMAGED)
            throw Error(SC_FILE_ERROR, "This file is damaged.");
        throw Error(SC_UNSUPPORTED, "There are no presets in this file.");
    }
    file.presets = std::move(presets);
}

// Finds the presets on which the usable ones are based: in the same file, here, or at a vendor that is not installed.
static void find_parents(sc_engine &engine, PresetFile &file)
{
    using Key = core::PresetNames::value_type;
    std::map<Key, std::string> parents; // in the file
    for (const FoundPreset &preset : file.presets)
        if (preset.usable())
            parents.emplace(Key(*preset.kind, preset.name), preset.parent);
    const auto here = [&engine](sc_preset_kind kind, const std::string &name) {
        return collection(engine, kind).find_preset(name, false, true);
    };

    // How many presets come before it, following the parents. None can lead back: the engine could not read it again.
    std::map<const FoundPreset *, size_t> depths;
    std::vector<std::pair<size_t, FoundPreset *>> order;
    for (FoundPreset &preset : file.presets) {
        std::set<std::string> seen;
        for (std::string name = preset.usable() ? preset.name : ""; !name.empty();) {
            if (!seen.insert(name).second) {
                preset.problem = "This preset is based on itself.";
                break;
            }
            const auto    found = parents.find(Key(*preset.kind, name));
            const Preset *ours  = found != parents.end() ? nullptr : here(*preset.kind, name);
            name                = found != parents.end() ? found->second : ours != nullptr && ours->can_overwrite() ? ours->inherits() : "";
        }
        order.emplace_back(seen.size(), &preset);
    }
    std::stable_sort(order.begin(), order.end(), [](const auto &a, const auto &b) {
        const auto rank = [](const FoundPreset &preset) { return preset.kind ? int(*preset.kind) : 3; };
        return std::pair(rank(*a.second), a.first) < std::pair(rank(*b.second), b.first);
    });
    std::vector<FoundPreset> sorted;
    for (const auto &[depth, preset] : order)
        sorted.push_back(std::move(*preset));
    file.presets = std::move(sorted);

    core::PresetNames missing;
    for (const FoundPreset &preset : file.presets)
        if (preset.usable() && !preset.parent.empty() && here(*preset.kind, preset.parent) == nullptr)
            missing.emplace(*preset.kind, preset.parent);
    const std::map<Key, std::string> known = core::vendors_of_presets(engine, missing);

    std::map<Key, std::string> done; // the vendor each one needs
    for (FoundPreset &preset : file.presets) {
        if (!preset.usable())
            continue;
        const Key parent(preset.kind.value(), preset.parent);
        if (const auto found = done.find(parent); found != done.end()) {
            preset.vendor = found->second;
        } else if (!preset.parent.empty()) {
            const Preset *ours   = here(*preset.kind, preset.parent);
            const auto    vendor = known.find(parent);
            if (ours == nullptr && vendor != known.end() && !core::is_installed(engine, vendor->second))
                preset.vendor = vendor->second;
            else if (ours == nullptr)
                ours = collection(engine, *preset.kind).find_preset2(preset.parent); // can find a similar one in the filament library
            if (ours != nullptr)
                preset.parent = ours->name; // it can have been renamed
            else if (preset.vendor.empty())
                preset.problem = missing_parent(preset.parent);
        }
        if (preset.usable())
            done.emplace(Key(*preset.kind, preset.name), preset.vendor);
    }
}

// --- Loading ---------------------------------------------------------------------------------------------------------

static bool has_text(const json &value)
{
    return value.is_string() ? !value.get_ref<const std::string &>().empty() : value.is_array() && std::any_of(value.begin(), value.end(), has_text);
}

// Texts, and lists of them. Of a list with anything else the engine loses not only the value but also all settings after it.
static bool is_readable(const json &value)
{
    return value.is_string() || (value.is_array() && std::all_of(value.begin(), value.end(), is_readable));
}

static void drop_unreadable(FoundPreset &preset)
{
    for (auto item = preset.settings.begin(); item != preset.settings.end();) {
        if (is_readable(item.value())) {
            ++item;
            continue;
        }
        preset.warn("The value of \"" + item.key() + "\" cannot be read. The usual value is used.",
                    print_config_def.get(item.key()) != nullptr ? item.key() : "");
        item = preset.settings.erase(item);
    }
}

static bool is_gcode(const std::string &key)
{
    return boost::algorithm::ends_with(key, "_gcode");
}

static void warn_about_unknown(FoundPreset &preset)
{
    static const std::set<std::string> HEADER = {BBL_JSON_KEY_VERSION,     BBL_JSON_KEY_NAME,        BBL_JSON_KEY_URL,         BBL_JSON_KEY_TYPE,
                                                 BBL_JSON_KEY_FROM,        BBL_JSON_KEY_SETTING_ID,  BBL_JSON_KEY_FILAMENT_ID, BBL_JSON_KEY_DESCRIPTION,
                                                 BBL_JSON_KEY_INSTANTIATION, BBL_JSON_KEY_IS_CUSTOM, ORCA_JSON_KEY_RENAMED_FROM};
    std::vector<std::string> unknown;
    for (const auto &[key, value] : preset.settings.items()) {
        std::string renamed = key, text; // the engine empties the name of a key it does not know
        PrintConfigDef::handle_legacy(renamed, text);
        if (HEADER.count(key) == 0 && renamed.empty())
            unknown.push_back(key);
    }
    if (!unknown.empty())
        preset.warn("This app does not have these settings of the preset: " + boost::algorithm::join(unknown, ", ") + ".");
}

// Lists that the engine reads by position, and that tell it how many extruders and kinds of nozzles there are.
static bool has_valid_lists(sc_preset_kind kind, const DynamicPrintConfig &config)
{
    const auto size = [&config](const char *key) {
        const ConfigOption *option = config.option(key);
        return option == nullptr ? 0 : static_cast<const ConfigOptionVectorBase *>(option)->size();
    };
    const auto ids_fit = [&](const char *ids, const char *variants, size_t extruders) {
        const auto *values = config.option<ConfigOptionInts>(ids);
        return values != nullptr && !values->empty() && values->size() == size(variants) &&
               std::all_of(values->values.begin(), values->values.end(), [extruders](int id) { return id >= 1 && size_t(id) <= extruders; });
    };
    if (kind == SC_PRESET_FILAMENT)
        return size("filament_extruder_variant") > 0;
    if (kind == SC_PRESET_PROCESS)
        return ids_fit("print_extruder_id", "print_extruder_variant", MAXIMUM_EXTRUDER_NUMBER);
    const auto  *nozzles   = config.option<ConfigOptionFloats>("nozzle_diameter"); // the engine reads an empty list as 0
    const size_t extruders = size("nozzle_diameter");
    return extruders > 0 && extruders <= size_t(MAXIMUM_EXTRUDER_NUMBER) &&
           std::all_of(nozzles->values.begin(), nozzles->values.end(), [](double diameter) { return diameter > 0; }) && ids_fit("printer_extruder_id", "printer_extruder_variant", extruders);
}

// The engine evaluates these whenever presets are loaded, also at launch, and goes one level deeper for each of the counted
// signs. 200 of them use up the stack of a thread. Those of the system have up to 120 characters and 8 signs.
static bool is_safe_condition(const std::string &condition)
{
    size_t depth = std::count_if(condition.begin(), condition.end(), [](char c) { return std::strchr("([{!-+", c) != nullptr; });
    for (size_t at = condition.find("not"); at != std::string::npos; at = condition.find("not", at + 3))
        ++depth;
    return condition.size() <= 1000 && depth <= 50;
}

// Has the engine read the usable presets, and finds out what to tell about them.
static void load(sc_engine &engine, PresetFile &file)
{
    std::map<core::PresetNames::value_type, const FoundPreset *> in_file;
    for (const FoundPreset &preset : file.presets)
        if (preset.usable())
            in_file.emplace(core::PresetNames::value_type(*preset.kind, preset.name), &preset);
    const auto parent_in_file = [&in_file](const FoundPreset &preset) {
        const auto found = in_file.find({*preset.kind, preset.parent});
        return found == in_file.end() ? nullptr : found->second;
    };

    for (const sc_preset_kind kind : KINDS) { // identify() made empty files
        fs::remove_all(file.staging.path / names_of(kind).folder);
        fs::create_directories(file.staging.path / names_of(kind).folder);
    }
    for (FoundPreset &preset : file.presets) {
        if (!preset.usable())
            continue;
        drop_unreadable(preset);
        warn_about_unknown(preset);
        if (!preset.vendor.empty()) { // without its parent, all of it can be new
            for (const auto &[key, value] : preset.settings.items())
                if (is_gcode(key) && has_text(value))
                    preset.gcode.insert(key);
            continue;
        }
        PresetCollection &read = collection_of(file.bundle, *preset.kind);
        if (!preset.parent.empty() && parent_in_file(preset) == nullptr && read.find_preset(preset.parent, false, true) == nullptr)
            if (const Preset *parent = collection(engine, *preset.kind).find_preset(preset.parent, false, true))
                read.load_preset(parent->file, parent->name, DynamicPrintConfig(parent->config), false) = *parent;
        preset.settings[BBL_JSON_KEY_INHERITS] = preset.parent;
        boost::nowide::ofstream staged(file.path_of(preset).string(), std::ios::binary);
        staged << preset.settings.dump();
        staged.close();
        if (!staged) // or the preset would look damaged
            throw Error(SC_FILE_ERROR, "The presets could not be read. There may not be enough space.");
    }

    for (const sc_preset_kind kind : KINDS) {
        PresetCollection          &read = collection_of(file.bundle, kind);
        PresetsConfigSubstitutions replaced;
        try {
            read.load_presets(file.staging.path.string(), names_of(kind).folder, replaced, ForwardCompatibilitySubstitutionRule::Enable, nullptr,
                              PresetOrigin(PresetOrigin::Kind::User), true);
        } catch (const Slic3r::RuntimeError &) {} // seen below, because a preset is missing then
        for (FoundPreset &preset : file.presets) {
            if (preset.kind != kind || !preset.usable() || !preset.vendor.empty())
                continue;
            if (const FoundPreset *parent = parent_in_file(preset); parent != nullptr && !parent->problem.empty()) {
                preset.problem = missing_parent(preset.parent);
                continue;
            }
            Preset       *loaded = read.find_preset(preset.name, false, true);
            const Preset *parent = preset.parent.empty() ? nullptr : read.find_preset(preset.parent, false, true);
            if (loaded == nullptr || (parent == nullptr && !preset.parent.empty()) || loaded->inherits() != preset.parent) {
                preset.problem = DAMAGED;
                continue;
            }
            if (!core::is_usable(*loaded, kind)) {
                preset.problem = "This preset is for a printer that prints with resin.";
                continue;
            }
            const DynamicPrintConfig &usual = parent != nullptr ? parent->config : read.default_preset_for(loaded->config).config;
            for (const PresetConfigSubstitutions &item : replaced)
                if (item.preset_name == preset.name)
                    for (const ConfigSubstitution &change : item.substitutions)
                        preset.warn(change.opt_def->label + ": this app does not know the value \"" + change.old_value + "\" and uses \"" +
                                        change.new_value->serialize() + "\".", change.opt_def->opt_key);
            for (const char *key : {"compatible_printers_condition", "compatible_prints_condition"})
                if (const auto *condition = loaded->config.option<ConfigOptionString>(key); condition != nullptr && !is_safe_condition(condition->value)) {
                    const auto *other = usual.option<ConfigOptionString>(key);
                    loaded->config.set_key_value(key, other != nullptr ? other->clone() : new ConfigOptionString());
                    preset.warn("The condition for other presets is too complicated. The usual value is used.", key);
                }
            std::vector<Error> refused;
            core::check_values(kind, loaded->config, usual, refused);
            for (const Error &error : refused)
                preset.warn(std::string(error.what()) + " The usual value is used.", error.setting);
            if (!has_valid_lists(kind, loaded->config)) {
                preset.problem = DAMAGED;
                continue;
            }
            for (const std::string &key : loaded->config.keys())
                if (const ConfigOption *value = loaded->config.option(key), *other = usual.option(key);
                    is_gcode(key) && (other == nullptr || *value != *other))
                    preset.gcode.insert(key);
            for (const std::string &key : forget_private(loaded->config))
                preset.warn(boost::starts_with(key, "bed_custom") ? "The preset has its own picture or model of the plate. This app does not show it." :
                                                                   "The preset has scripts or plugins. They do not run on this device.", key);
        }
    }
}

// Without `replace` all presets count as wanted.
static std::unique_ptr<PresetFile> read_file(sc_engine &engine, const std::string &path, const Names *replace)
{
    auto file = std::make_unique<PresetFile>(engine, path);
    identify(engine, *file);
    for (FoundPreset &preset : file->presets)
        if (preset.exists && replace != nullptr) {
            const auto &names = (*replace)[*preset.kind];
            preset.left_out   = !names || std::find(names->begin(), names->end(), preset.name) == names->end();
        }
    find_parents(engine, *file);
    load(engine, *file);
    return file;
}

static json describe(const PresetFile &file)
{
    json presets = json::array();
    for (const FoundPreset &preset : file.presets)
        presets.push_back({{"kind", preset.kind ? json(names_of(*preset.kind).one) : json(nullptr)},
                           {"name", preset.name},
                           {"parent", preset.parent.empty() ? json(nullptr) : json(preset.parent)},
                           {"exists", preset.exists},
                           {"problem", preset.problem.empty() ? json(nullptr) : json(preset.problem)},
                           {"vendor", preset.vendor.empty() ? json(nullptr) : json(preset.vendor)},
                           {"gcode", preset.gcode},
                           {"warnings", preset.warnings}});
    return {{"presets", presets}};
}

// --- Import ----------------------------------------------------------------------------------------------------------

// What a person sees of the selected presets that are replaced, by kind and name.
using ValuesInUse = std::map<core::PresetNames::value_type, DynamicPrintConfig>;

static ValuesInUse values_in_use(sc_engine &engine, const PresetFile &file)
{
    ValuesInUse values;
    if (engine.presets.printers.get_edited_preset().is_default)
        return values; // nothing is selected
    const auto add = [&](sc_preset_kind kind, int32_t slot) {
        const std::string name = core::selected_name(engine, kind, slot);
        if (std::any_of(file.presets.begin(), file.presets.end(), [&](const FoundPreset &preset) {
                return preset.usable() && preset.kind == kind && preset.name == name;
            }))
            values.emplace(ValuesInUse::key_type(kind, name), core::current_config(engine, kind, slot));
    };
    add(SC_PRESET_PRINTER, 0);
    add(SC_PRESET_PROCESS, 0);
    for (size_t slot = 0; slot < engine.presets.filament_presets.size(); ++slot)
        add(SC_PRESET_FILAMENT, int32_t(slot));
    return values;
}

static void put_in_place(sc_engine &engine, PresetFile &file)
{
    for (const FoundPreset &preset : file.presets) {
        if (!preset.usable())
            continue;
        PresetCollection &read   = collection_of(file.bundle, *preset.kind);
        Preset            saved  = *read.find_preset(preset.name, false, true);
        const Preset     *parent = preset.parent.empty() ? nullptr : read.find_preset(preset.parent, false, true);
        const Preset     *old    = collection(engine, *preset.kind).find_preset(preset.name, false, true);
        core::set_id(saved);
        saved.sync_info = old != nullptr ? "update" : "create"; // for a desktop app that gets this folder
        if (parent != nullptr)
            saved.base_id = parent->setting_id;
        if (old != nullptr) {
            saved.setting_id   = old->setting_id;
            saved.user_id      = old->user_id;
            saved.updated_time = old->updated_time;
        }
        DynamicPrintConfig usual = parent == nullptr ? DynamicPrintConfig() : parent->config;
        if (!saved.save(parent == nullptr ? nullptr : &usual))
            throw Error(SC_FILE_ERROR, "The presets could not be saved. There may not be enough space.");
    }

    const auto info_of = [](const fs::path &path) { return fs::path(path).replace_extension(".info"); };
    core::FileChanges changes(engine);
    for (const FoundPreset &preset : file.presets) {
        if (!preset.usable())
            continue;
        const PresetCollection &ours   = collection(engine, *preset.kind);
        const fs::path          staged = file.path_of(preset), target = ours.path_from_name(preset.name, preset.parent.empty());
        if (const Preset *old = collection(engine, *preset.kind).find_preset(preset.name, false, true)) { // can be in another folder
            changes.take(old->file);
            changes.take(info_of(old->file));
        }
        changes.put(staged, target);
        if (fs::exists(info_of(staged)))
            changes.put(info_of(staged), info_of(target));
    }
    changes.finish();
}

// The printer that replaces the selected one can be of another model, which the selected process and filaments do not fit. Its
// parent of the system then finds the closest ones, as when a person chooses it. Loading the presets again only finds stand-ins.
static void change_model(sc_engine &engine, PresetFile &file)
{
    PresetBundle      &presets = engine.presets;
    const std::string  name    = presets.printers.get_edited_preset().name;
    const Preset      *base    = file.bundle.printers.find_preset(name, false, true);
    const PresetWithVendorProfile printer(*base, nullptr);
    const auto fits = [&](PresetCollection &all, const std::string &selected) {
        const Preset *preset = all.find_preset(selected, false, true);
        return preset != nullptr && is_compatible_with_printer(all.get_preset_with_vendor_profile(*preset), printer);
    };
    if (fits(presets.prints, presets.prints.get_edited_preset().name) &&
        std::all_of(presets.filament_presets.begin(), presets.filament_presets.end(),
                    [&](const std::string &filament) { return fits(presets.filaments, filament); }))
        return;
    while (base != nullptr && !base->is_system) {
        const std::string parent = base->inherits();
        base = file.bundle.printers.find_preset(parent, false, true);
        if (base == nullptr)
            base = presets.printers.find_preset(parent, false, true);
    }
    if (base != nullptr)
        core::select_instead(engine, SC_PRESET_PRINTER, name, base->name);
}

static void import(sc_engine &engine, PresetFile &file)
{
    if (std::none_of(file.presets.begin(), file.presets.end(), [](const FoundPreset &preset) { return preset.usable(); }))
        return;

    const ValuesInUse values = values_in_use(engine, file);
    put_in_place(engine, file);
    for (FoundPreset &preset : file.presets)
        preset.imported = preset.usable();

    // As in the desktop app, a selected preset that is replaced keeps the values it had until now, as changed settings.
    for (const auto &[key, config] : values)
        engine.changes[key.first].erase(key.second);
    const std::string printer          = engine.presets.printers.get_edited_preset().name;
    const bool        replaces_printer = values.count({SC_PRESET_PRINTER, printer}) != 0;
    if (replaces_printer)
        change_model(engine, file);
    core::reload_presets(engine);
    for (const auto &[key, config] : values) {
        std::vector<Error> ignored;
        DynamicPrintConfig changes = core::find_changes(key.first, core::stored_preset(engine, key.first, key.second).config, config, ignored);
        if (!changes.empty())
            engine.changes[key.first][key.second] = std::move(changes);
    }
    if (replaces_printer)
        core::select_instead(engine, SC_PRESET_PRINTER, printer, printer); // it can have other extruders
    core::apply_changes(engine);
    engine.presets.update_compatible(PresetSelectCompatibleType::Never);
}

// --- Contract --------------------------------------------------------------------------------------------------------

sc_status sc_presets_export(sc_engine *engine, const char *presets, const char *path, char **out, sc_error *error)
{
    return guard(error, SC_FILE_ERROR, [&] {
        require(__func__, engine, presets, path, out);
        static const std::set<std::string> KNOWN = {".json", ".zip", ".orca_printer", ".orca_filament", ".orca_bundle"};
        const fs::path                     target = path;
        if (KNOWN.count(extension_of(target)) == 0)
            throw Error(SC_INVALID_ARGUMENT, "There is no file with presets that ends in \"" + extension_of(target) + "\".");
        const std::vector<Chosen> chosen = choose_all(*engine, parse_names(presets), extension_of(target));
        json                      names;
        for (const sc_preset_kind kind : KINDS)
            names[names_of(kind).all] = json::array();
        for (const Chosen &item : chosen)
            names[names_of(item.kind).all].push_back(item.preset->name);
        export_presets(*engine, chosen, target);
        *out = core::to_c_json(names);
    });
}

sc_status sc_presets_file_json(sc_engine *engine, const char *path, char **out, sc_error *error)
{
    return guard(error, SC_FILE_ERROR, [&] {
        require(__func__, engine, path, out);
        *out = core::to_c_json(describe(*read_file(*engine, path, nullptr)));
    });
}

sc_status sc_presets_import(sc_engine *engine, const char *path, const char *replace, char **out, sc_error *error)
{
    return guard(error, SC_FILE_ERROR, [&] {
        require(__func__, engine, path, out);
        const Names names = replace == nullptr ? Names() : parse_names(replace);
        auto        file  = read_file(*engine, path, &names);
        std::map<core::PresetNames::value_type, std::string> vendors; // for which preset
        for (const FoundPreset &preset : file->presets)
            if (preset.usable() && !preset.vendor.empty() && vendors.emplace(std::pair(*preset.kind, preset.name), preset.vendor).second)
                if (!core::is_installed(*engine, preset.vendor))
                    core::install_vendor(*engine, preset.vendor);
        if (!vendors.empty()) { // now with the presets on which the others are based
            file = read_file(*engine, path, &names);
            for (FoundPreset &preset : file->presets)
                if (preset.usable() && !preset.vendor.empty())
                    preset.problem = missing_parent(preset.parent);
        }
        import(*engine, *file);
        json document = describe(*file);
        for (size_t i = 0; i < file->presets.size(); ++i) {
            const FoundPreset &preset = file->presets[i];
            document["presets"][i]["imported"] = preset.imported;
            if (const auto vendor = preset.kind ? vendors.find({*preset.kind, preset.name}) : vendors.end(); vendor != vendors.end())
                document["presets"][i]["vendor"] = vendor->second;
        }
        *out = core::to_c_json(document);
    });
}
