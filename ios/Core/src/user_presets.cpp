// Saving and deleting a person's own presets, like Tab::save_preset() and Tab::delete_preset() in the desktop app. Those
// change the presets in memory first and do not notice when a file cannot be written. Here the files come first.
#include "user_presets.hpp"
#include "settings.hpp"

#include <libslic3r/Utils.hpp>

#include <boost/algorithm/string/case_conv.hpp>
#include <boost/algorithm/string/predicate.hpp>
#include <boost/algorithm/string/trim.hpp>
#include <boost/filesystem/operations.hpp>

#include <algorithm>
#include <iterator>
#include <set>

using namespace Slic3r;
namespace fs = boost::filesystem;
using core::collection;
using core::Error;
using core::guard;
using core::require;
using nlohmann::json;

// --- Files -----------------------------------------------------------------------------------------------------------

core::StagingFolder::StagingFolder(const sc_engine &engine) : path(engine.temp_dir / fs::unique_path("preset-%%%%%%%%"))
{
    fs::create_directories(path);
}

core::StagingFolder::~StagingFolder()
{
    boost::system::error_code ignored;
    fs::remove_all(path, ignored);
}

static constexpr const char *UNFINISHED = "unfinished-", *STEPS = "steps";

static fs::path data_folder() { return fs::absolute(data_dir()); }

// Can be called again when it was interrupted itself. What cannot be moved now stays for the next time.
static void undo(const fs::path &folder)
{
    std::vector<std::pair<fs::path, fs::path>> taken; // and where they are now
    std::set<fs::path>                         known, added; // added are those that were not there at first
    fs::ifstream                               steps(folder / STEPS);
    for (std::string line; std::getline(steps, line);) {
        const json step = json::parse(line, nullptr, false);
        if (!step.is_array() || step.size() != 2 || !step[0].is_string() || !step[1].is_string())
            continue;
        const fs::path file = data_folder() / step[1].get<std::string>();
        if (known.insert(file).second && step[0] == "put")
            added.insert(file);
        if (step[0] == "take")
            taken.emplace_back(file, folder / std::to_string(taken.size()));
    }
    steps.close();

    boost::system::error_code failed;
    bool                      is_done = true;
    for (auto old = taken.rbegin(); old != taken.rend(); ++old)
        if (fs::exists(old->second, failed)) { // or it is back already, or was never taken
            fs::rename(old->second, old->first, failed);
            is_done = is_done && !failed;
        }
    for (const fs::path &file : added) {
        fs::remove(file, failed);
        is_done = is_done && !failed;
    }
    if (is_done)
        fs::remove(folder / STEPS, failed);
    if (is_done && !failed)
        fs::remove_all(folder, failed);
}

void core::undo_file_changes()
{
    boost::system::error_code failed;
    std::vector<fs::path>     folders;
    for (fs::directory_iterator entry(data_folder(), failed), end; !failed && entry != end; entry.increment(failed))
        if (boost::algorithm::starts_with(entry->path().filename().string(), UNFINISHED))
            folders.push_back(entry->path());
    for (const fs::path &folder : folders)
        undo(folder);
}

core::FileChanges::FileChanges() : m_folder(data_folder() / fs::unique_path(std::string(UNFINISHED) + "%%%%%%%%"))
{
    boost::system::error_code failed;
    fs::create_directories(m_folder, failed);
    m_steps.open(m_folder / STEPS);
}

core::FileChanges::~FileChanges()
{
    m_steps.close();
    undo(m_folder);
}

// Before it is done, so that nothing can happen that is not in the list. The system keeps what is written when the app is killed.
// The paths start in the data folder, which can be somewhere else next time.
void core::FileChanges::write_down(const char *step, const fs::path &file)
{
    const json line = json::array({step, fs::absolute(file).lexically_relative(data_folder()).string()});
    m_steps << line.dump(-1, ' ', false, json::error_handler_t::replace) << '\n' << std::flush;
    if (!m_steps)
        throw Error(SC_FILE_ERROR, "The presets could not be changed. There may not be enough space.");
}

void core::FileChanges::take(const fs::path &file)
{
    if (!fs::exists(file))
        return;
    write_down("take", file);
    boost::system::error_code failed;
    fs::rename(file, m_folder / std::to_string(m_taken++), failed);
    if (failed)
        throw Error(SC_FILE_ERROR, "The preset could not be deleted: " + failed.message());
}

void core::FileChanges::put(const fs::path &file, const fs::path &target)
{
    take(target);
    write_down("put", target);
    boost::system::error_code failed;
    fs::create_directories(target.parent_path(), failed);
    if (!failed)
        fs::rename(file, target, failed);
    if (failed)
        throw Error(SC_FILE_ERROR, "The preset could not be saved: " + failed.message());
}

// Without the list there is nothing to undo.
void core::FileChanges::finish()
{
    m_steps.close();
    boost::system::error_code failed;
    fs::remove(m_folder / STEPS, failed);
    if (failed)
        throw Error(SC_FILE_ERROR, "The presets could not be changed: " + failed.message());
}

// An interrupted or failed write leaves the old file alone. Preset::save() alone does not: without space for a second file it
// writes into the old one.
static void write(const sc_engine &engine, const Preset &preset, DynamicPrintConfig *parent)
{
    const core::StagingFolder staging(engine);
    Preset                    staged = preset;
    staged.file                      = (staging.path / "preset.json").string();
    if (!staged.save(parent))
        throw Error(SC_FILE_ERROR, "The preset could not be saved. There may not be enough space.");

    boost::system::error_code failed;
    fs::create_directories(fs::path(preset.file).parent_path(), failed);
    if (!failed)
        fs::rename(staged.file, preset.file, failed);
    if (failed)
        throw Error(SC_FILE_ERROR, "The preset could not be saved: " + failed.message());
}

// --- Names -----------------------------------------------------------------------------------------------------------

static std::vector<std::string> names_of_children(const PresetCollection &presets, const std::string &name)
{
    std::vector<std::string> children;
    for (const Preset &preset : presets.get_presets())
        if (!preset.is_default && preset.name != name && preset.inherits() == name)
            children.push_back(preset.name);
    return children;
}

// The preset that would be replaced. NULL for a new name and for the preset's own.
static Preset *find_other(PresetCollection &presets, const std::string &own_name, const std::string &name)
{
    return name == own_name ? nullptr : presets.find_preset(name, false, true);
}

// The first part is check_preset_name() of the desktop app's SavePresetDialog with its texts.
std::string core::find_name_problem(PresetCollection &presets, const std::string &own_name, const std::string &name)
{
    static const std::string           SYMBOLS  = "<>[]:/\\|?*\"";
    static const std::set<std::string> RESERVED = {"CON",  "PRN",  "AUX",  "NUL",  "COM0", "COM1", "COM2", "COM3",
                                                   "COM4", "COM5", "COM6", "COM7", "COM8", "COM9", "LPT0", "LPT1",
                                                   "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9"};
    if (name.empty())
        return "The name field is not allowed to be empty.";
    if (name.find_first_of(SYMBOLS) != std::string::npos)
        return "Name is invalid; illegal characters: " + SYMBOLS;
    if (name.find(PresetCollection::get_suffix_modified()) != std::string::npos)
        return "Name is invalid; illegal suffix:" + PresetCollection::get_suffix_modified();
    if (name == "Default Setting" || name == PresetBundle::ORCA_DEFAULT_FILAMENT_PLACEHOLDER || name == "Default Printer")
        return "Name is unavailable.";
    if (const Preset *existing = presets.find_preset(name, false, true); existing != nullptr && !existing->can_overwrite())
        return "Overwriting a system profile is not allowed.";
    if (name == own_name)
        return {}; // it has its file, whatever the name is
    if (std::any_of(name.begin(), name.end(), [](unsigned char c) { return c < 0x20 || c == 0x7F; }))
        return "Name is invalid; control characters are not allowed.";
    std::string device = name.substr(0, name.find('.'));
    boost::trim_right_if(device, [](char c) { return c == ' '; });
    if (RESERVED.count(boost::to_upper_copy(device)) != 0)
        return "The name is a reserved system name.";
    size_t utf16_units = 0;
    for (const unsigned char c : name)
        if ((c & 0xC0) != 0x80)
            utf16_units += c >= 0xF0 ? 2 : 1;
    if (name.size() > 230 || utf16_units > 150)
        return "The name is too long.";
    if (name.front() == ' ')
        return "The name is not allowed to start with a space.";
    if (name.back() == ' ')
        return "The name is not allowed to end with a space.";

    // The desktop app does not check the rest, and loses presets that way.
    if (boost::iends_with(name, ".json") || boost::iends_with(name, ".ini"))
        return "The name is not allowed to end with \".json\" or \".ini\"."; // the engine takes it off when it reads the name again
    const Preset *existing = find_other(presets, own_name, name);
    for (const bool stands_alone : {false, true}) { // in different folders
        const fs::path            file = presets.path_from_name(name, stands_alone);
        boost::system::error_code ignored;
        if (fs::exists(file) && (existing == nullptr || !fs::equivalent(file, existing->file, ignored)))
            return "There is a file with this name already. Its preset could not be read, or its name differs only in upper and lower case.";
    }
    return {};
}

// Why a preset cannot be saved under this name, or an empty text.
static std::string find_problem(PresetCollection &presets, const std::string &own_name, const std::string &name)
{
    if (const std::string problem = core::find_name_problem(presets, own_name, name); !problem.empty() || name == own_name)
        return problem;
    if (presets.get_preset_name_by_alias(name) != name)
        return "The name cannot be the same as a preset alias name.";
    if (find_other(presets, own_name, name) != nullptr && !names_of_children(presets, name).empty())
        return "Presets inherited by other presets cannot be replaced.";
    return {};
}

static void require_utf8(const std::string &name)
{
    try {
        json(name).dump();
    } catch (const json::exception &) {
        throw Error(SC_INVALID_ARGUMENT, "The name of the preset is not valid UTF-8.");
    }
}

// --- Saving ----------------------------------------------------------------------------------------------------------

const std::vector<std::string> &core::connection_settings()
{
    static const std::vector<std::string> KEYS = {"print_host", "print_host_webui", "printhost_apikey", "printhost_cafile", "printhost_user",
                                                  "printhost_password", "printhost_port", "flashforge_serial_number"};
    return KEYS;
}

static void forget_connection(DynamicPrintConfig &printer, const DynamicPrintConfig &usual)
{
    for (const std::string &key : core::connection_settings())
        if (const ConfigOption *value = usual.option(key))
            printer.set_key_value(key, value->clone());
}

void core::set_id(Preset &preset)
{
    if (preset.type == Preset::TYPE_FILAMENT)
        preset.config.option<ConfigOptionStrings>("filament_settings_id", true)->values = {preset.name};
    else
        preset.config.option<ConfigOptionString>(preset.type == Preset::TYPE_PRINT ? "print_settings_id" : "printer_settings_id", true)->value =
            preset.name;
}

// The same steps as for a new name in PresetCollection::save_current_preset().
static void make_new(sc_engine &engine, PresetCollection &presets, Preset &preset, const std::string &name, const Preset *replaced)
{
    if (preset.type == Preset::TYPE_FILAMENT && preset.is_system) { // from Tab::save_preset()
        std::vector<std::string> &printers = preset.config.option<ConfigOptionStrings>("compatible_printers", true)->values;
        if (printers.empty())
            printers.push_back(engine.presets.printers.get_selected_preset_base().name);
    }
    if (presets.is_base_preset(preset))
        preset.inherits() = preset.name;
    preset.name   = name;
    preset.vendor = nullptr;
    preset.alias.clear();
    preset.renamed_from.clear();
    preset.m_excluded_from.clear();
    preset.setting_id.clear();
    preset.bundle_id.clear();
    preset.is_default = preset.is_system = preset.is_external = preset.m_from_orca_filament_lib = false;
    if (replaced != nullptr) {
        preset.setting_id   = replaced->setting_id;
        preset.user_id      = replaced->user_id;
        preset.updated_time = replaced->updated_time;
    }
    preset.file = presets.path_for_preset(preset);
}

static void save(sc_engine &engine, sc_preset_kind kind, int32_t slot, const std::string &name, bool replace)
{
    PresetCollection &presets  = collection(engine, kind);
    const std::string old_name = core::selected_name(engine, kind, slot);
    const Preset     &source   = core::stored_preset(engine, kind, old_name);
    if (const std::string problem = find_problem(presets, old_name, name); !problem.empty())
        throw Error(SC_VALIDATION_ERROR, problem);
    Preset *replaced = find_other(presets, old_name, name);
    if (replaced != nullptr && !replace)
        throw Error(SC_PRESET_ERROR, "Preset \"" + name + "\" already exists.");

    auto  &changes = engine.changes[kind];
    Preset saved   = source;
    if (const auto found = changes.find(old_name); found != changes.end())
        saved.config.apply(found->second);
    if (name != old_name)
        make_new(engine, presets, saved, name, replaced);
    core::set_id(saved);
    saved.is_visible = true;
    saved.sync_info  = name == old_name || replaced != nullptr ? "update" : "create"; // for a desktop app that gets this folder

    Preset *parent = saved.inherits().empty() ? nullptr : presets.find_preset2(saved.inherits());
    if (parent == nullptr && !saved.inherits().empty())
        throw Error(SC_PRESET_ERROR, "There is no preset named \"" + saved.inherits() + "\", on which this one is based.");
    Preset::normalize_inherits(saved.config, parent);
    if (parent != nullptr && saved.base_id.empty())
        saved.base_id = parent->setting_id;
    if (kind == SC_PRESET_PRINTER)
        forget_connection(saved.config, parent != nullptr && parent->is_system ? parent->config : presets.default_preset().config);

    write(engine, saved, parent == nullptr ? nullptr : &parent->config);
    if (replaced != nullptr) {
        if (replaced->file != saved.file) { // one that stands alone is in another folder
            boost::system::error_code failed, ignored;
            fs::remove(replaced->file, failed);
            if (failed) {
                fs::remove(saved.file, ignored);
                throw Error(SC_FILE_ERROR, "The preset could not be replaced: " + failed.message());
            }
            replaced->remove_files(true); // the .info file next to it
        }
        presets.set_printer_hold_alias(replaced->alias, *replaced, true);
    }
    Preset &stored = presets.load_preset(saved.file, name, DynamicPrintConfig(saved.config), false);
    stored         = std::move(saved);
    stored.save_info();

    changes.erase(old_name);
    changes.erase(name);
    std::vector<std::string> &slots = engine.presets.filament_presets;
    if (kind == SC_PRESET_FILAMENT)
        std::replace(slots.begin(), slots.end(), old_name, name);
    if (kind == SC_PRESET_PRINTER && name != old_name) {
        engine.plate_types.erase(name);
        if (const auto chosen = engine.plate_types.find(old_name); chosen != engine.plate_types.end())
            engine.plate_types.emplace(name, chosen->second);
    }
    presets.select_preset_by_name(kind == SC_PRESET_FILAMENT ? slots.front() : name, true);
    core::apply_changes(engine);
    engine.presets.update_compatible(PresetSelectCompatibleType::Never);
    if (!names_of_children(presets, name).empty())
        core::reload_presets(engine); // they get the new values of what they do not change themselves
}

// --- Deleting --------------------------------------------------------------------------------------------------------

using Names = std::vector<std::pair<sc_preset_kind, std::string>>;

// The presets that are deleted with a printer. Only a printer that stands alone has them.
static Names attached_presets(sc_engine &engine, sc_preset_kind kind, const Preset &preset)
{
    Names names;
    if (kind == SC_PRESET_PRINTER && preset.is_user() && preset.inherits().empty())
        for (const sc_preset_kind other : {SC_PRESET_FILAMENT, SC_PRESET_PROCESS})
            for (const Preset *attached : collection(engine, other).get_user_presets_for_printer(preset.name))
                names.emplace_back(other, attached->name);
    return names;
}

// From Tab::select_preset(). Empty when there is no other.
static std::string next_preset(sc_engine &engine, sc_preset_kind kind, const std::string &name)
{
    const std::deque<Preset> &all    = collection(engine, kind).get_presets();
    const auto                preset = std::find_if(all.begin(), all.end(), [&name](const Preset &item) { return item.name == name; });
    if (!preset->inherits().empty())
        return preset->inherits();
    const auto offered = [kind](const Preset &item) { return item.is_visible && core::is_usable(item, kind); };
    if (const auto next = std::find_if(std::next(preset), all.end(), offered); next != all.end())
        return next->name;
    const auto previous = std::find_if(std::make_reverse_iterator(preset), all.rend(), offered);
    return previous == all.rend() ? "" : previous->name;
}

static bool is_selected(sc_engine &engine, sc_preset_kind kind, const std::string &name)
{
    const std::vector<std::string> &slots = engine.presets.filament_presets;
    return kind == SC_PRESET_FILAMENT ? std::find(slots.begin(), slots.end(), name) != slots.end() :
                                        collection(engine, kind).get_edited_preset().name == name;
}

static void delete_preset(sc_engine &engine, sc_preset_kind kind, const std::string &name)
{
    PresetCollection &presets = collection(engine, kind);
    const Preset     *preset  = presets.find_preset(name, false, true);
    if (preset == nullptr || !core::is_usable(*preset, kind))
        throw Error(SC_PRESET_ERROR, "There is no preset named \"" + name + "\".");
    if (!preset->can_overwrite())
        throw Error(SC_PRESET_ERROR, "\"" + name + "\" is not your own preset, so it cannot be deleted.");
    if (const std::vector<std::string> children = names_of_children(presets, name); !children.empty()) {
        std::string message = "Presets inherited by other presets cannot be deleted! These inherit this preset:";
        for (const std::string &child : children)
            message += "\n" + child;
        throw Error(SC_PRESET_ERROR, message);
    }

    Names doomed = {{kind, name}}; // the printer first: without it, its attached presets do not fit and are replaced
    for (auto &attached : attached_presets(engine, kind, *preset))
        doomed.push_back(std::move(attached));

    core::FileChanges removed;
    for (const auto &[kind, name] : doomed)
        removed.take(core::stored_preset(engine, kind, name).file);
    for (const auto &[kind, name] : doomed)
        if (is_selected(engine, kind, name))
            core::select_instead(engine, kind, name, next_preset(engine, kind, name));
    removed.finish();

    for (const auto &[kind, name] : doomed) {
        PresetCollection &presets  = collection(engine, kind);
        const std::string selected = presets.get_edited_preset().name;
        presets.delete_preset(name);
        presets.select_preset_by_name(selected, true); // the engine remembers a number, which can be another preset now
    }
    if (kind == SC_PRESET_PRINTER)
        engine.plate_types.erase(name);
    core::apply_changes(engine);
}

void core::describe_user_preset(sc_engine &engine, sc_preset_kind kind, const Preset &preset, json &item)
{
    item["parent"] = preset.inherits().empty() ? json(nullptr) : json(preset.inherits());
    if (const Names attached = attached_presets(engine, kind, preset); !attached.empty()) {
        item["attached"] = {{"filaments", json::array()}, {"processes", json::array()}};
        for (const auto &[other, name] : attached)
            item["attached"][other == SC_PRESET_FILAMENT ? "filaments" : "processes"].push_back(name);
    }
}

// --- Contract --------------------------------------------------------------------------------------------------------

sc_status sc_preset_name_json(sc_engine *engine, sc_preset_kind kind, int32_t slot, const char *name, char **out, sc_error *error)
{
    return guard(error, SC_PRESET_ERROR, [&] {
        require(__func__, engine, name, out);
        require_utf8(name);
        PresetCollection &presets  = collection(*engine, kind);
        const std::string own_name = core::selected_name(*engine, kind, slot);
        const std::string problem  = find_problem(presets, own_name, name);
        const Preset     *other    = find_other(presets, own_name, name);
        *out = core::to_c_json({{"problem", problem.empty() ? json(nullptr) : json(problem)},
                                {"exists", other != nullptr && other->can_overwrite()}});
    });
}

sc_status sc_preset_save(sc_engine *engine, sc_preset_kind kind, int32_t slot, const char *name, bool replace, sc_error *error)
{
    return guard(error, SC_PRESET_ERROR, [&] {
        require(__func__, engine, name);
        require_utf8(name);
        save(*engine, kind, slot, name, replace);
    });
}

sc_status sc_preset_delete(sc_engine *engine, sc_preset_kind kind, const char *name, sc_error *error)
{
    return guard(error, SC_PRESET_ERROR, [&] {
        require(__func__, engine, name);
        delete_preset(*engine, kind, name);
    });
}
