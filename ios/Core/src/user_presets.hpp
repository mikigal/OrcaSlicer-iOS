// Presets a person made.
#pragma once

#include "engine.hpp"

#include <boost/filesystem/fstream.hpp>
#include <nlohmann/json.hpp>

#include <string>
#include <utility>
#include <vector>

namespace core {

// Adds what sc_presets_json() says about presets that are not part of the system.
void describe_user_preset(sc_engine &engine, sc_preset_kind kind, const Slic3r::Preset &preset, nlohmann::json &item);

// Why there cannot be a preset with this name, or an empty text. `own_name` is the one it has now, if any. A name that another
// preset of the person has is fine: that one would be replaced.
std::string find_name_problem(Slic3r::PresetCollection &presets, const std::string &own_name, const std::string &name);

// How to reach a printer and log in. That belongs in the Keychain. The app never puts it into a preset, but a preset from another
// program can have it. The engine leaves out the same settings in PresetBundle::full_config_secure().
const std::vector<std::string> &connection_settings();

// Writes the preset's name into the setting that holds it. Files are recognized by this setting.
void set_id(Slic3r::Preset &preset);

// A folder for files that are not complete yet. It disappears with the object.
struct StagingFolder
{
    explicit StagingFolder(const sc_engine &engine);
    ~StagingFolder();
    StagingFolder(const StagingFolder &)            = delete;
    StagingFolder &operator=(const StagingFolder &) = delete;

    boost::filesystem::path path;
};

// Takes files in the data folder away and puts new ones in place. All of it is undone unless finish() is called, also when the app is
// killed in the middle: a folder beside the presets has the old files and a list of the steps until then.
class FileChanges
{
public:
    FileChanges();
    ~FileChanges();
    FileChanges(const FileChanges &)            = delete;
    FileChanges &operator=(const FileChanges &) = delete;
    void take(const boost::filesystem::path &file);
    void put(const boost::filesystem::path &file, const boost::filesystem::path &target);
    void finish();

private:
    void write_down(const char *step, const boost::filesystem::path &file);

    boost::filesystem::path     m_folder;
    boost::filesystem::ofstream m_steps;
    size_t                      m_taken = 0;
};

// Undoes what the app could not finish before it was killed. Before the presets are loaded.
void undo_file_changes();

} // namespace core
