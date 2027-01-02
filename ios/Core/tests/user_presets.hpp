// What the tests of a person's presets share.
#pragma once

#include "support.hpp"

#include <catch2/catch_test_macros.hpp>

#include <boost/filesystem/operations.hpp>

#include <csignal>
#include <fstream>
#include <sys/resource.h>

using nlohmann::json;
namespace fs = boost::filesystem;

static constexpr sc_preset_kind PRINTER = SC_PRESET_PRINTER, FILAMENT = SC_PRESET_FILAMENT, PROCESS = SC_PRESET_PROCESS;

static constexpr const char *STANDARD = "0.20mm Standard @BBL X1C";
static constexpr const char *H2D      = "Bambu Lab H2D 0.4 nozzle";
static constexpr const char *A1_MINI  = "Bambu Lab A1 mini 0.4 nozzle";
static constexpr const char *LIBRARY  = "Eolas Prints PETG @System"; // fits every printer

inline sc_status save(Engine &engine, sc_preset_kind kind, const std::string &name, int32_t slot = 0, bool replace = false)
{
    return sc_preset_save(engine.handle, kind, slot, name.c_str(), replace, engine.error.out());
}

inline sc_status remove(Engine &engine, sc_preset_kind kind, const std::string &name)
{
    return sc_preset_delete(engine.handle, kind, name.c_str(), engine.error.out());
}

inline json check_name(Engine &engine, sc_preset_kind kind, const std::string &name, int32_t slot = 0)
{
    return engine.json([&](char **out, sc_error *e) { return sc_preset_name_json(engine.handle, kind, slot, name.c_str(), out, e); });
}

// Null when the list does not have it.
inline json find(Engine &engine, sc_preset_kind kind, const std::string &name)
{
    for (const json &item : engine.json([&](char **out, sc_error *e) { return sc_presets_json(engine.handle, kind, out, e); }))
        if (item["name"] == name)
            return item;
    return nullptr;
}

inline fs::path user_folder(const Engine &engine, sc_preset_kind kind)
{
    return engine.folder.path / "data" / "user" / "default" / (kind == PRINTER ? "machine" : kind == FILAMENT ? "filament" : "process");
}

inline fs::path file_of(const Engine &engine, sc_preset_kind kind, const std::string &name)
{
    return user_folder(engine, kind) / (name + ".json");
}

// Everything a person sees of the selection, and the files of their presets.
inline json everything(Engine &engine)
{
    json all = {{"selection", engine.selection()}, {"plate", engine.plate()}};
    all["printer"] = engine.settings(PRINTER);
    all["process"] = engine.settings(PROCESS);
    for (size_t slot = 0; slot < all["selection"]["filaments"].size(); ++slot)
        all["filaments"].push_back(engine.settings(FILAMENT, int32_t(slot)));
    for (const fs::directory_entry &entry : fs::recursive_directory_iterator(engine.folder.path / "data" / "user"))
        if (fs::is_regular_file(entry.path()))
            all["files"][entry.path().string()] = read_file(entry.path());
    return all;
}

// What a failed test has to say. The documents themselves are too long to read.
inline std::vector<std::string> differences(const json &a, const json &b)
{
    std::vector<std::string> found;
    for (const json &step : json::diff(a, b))
        found.push_back(step.dump());
    return found;
}
static const std::vector<std::string> NONE;

inline bool left_something(const Engine &engine)
{
    for (const fs::directory_entry &entry : fs::directory_iterator(engine.folder.path / "data"))
        if (entry.path().filename().string().rfind("unfinished-", 0) == 0)
            return true;
    for (const fs::directory_entry &entry : fs::directory_iterator(engine.folder.path / "temp"))
        if (entry.path().filename().string().rfind("preset-", 0) == 0)
            return true;
    return false;
}

// A preset as another program could have put it into the folder.
inline void write_preset(const Engine &engine, sc_preset_kind kind, const std::string &name, json settings, const std::string &subfolder = {})
{
    settings["name"] = name;
    settings["from"] = "User";
    if (!settings.contains("version"))
        settings["version"] = "2.5.5.0";
    const fs::path folder = user_folder(engine, kind) / subfolder;
    fs::create_directories(folder);
    std::ofstream((folder / (name + ".json")).string()) << settings.dump(4);
}

// A printer that is based on no other, with everything the X1 Carbon has.
inline void write_own_printer(Engine &engine, const std::string &name)
{
    REQUIRE(engine.select(PRINTER, X1C) == SC_OK);
    json settings                   = engine.settings(PRINTER)["values"];
    settings["inherits"]            = "";
    settings["printer_model"]       = "Workshop";
    settings["printer_variant"]     = "0.4";
    settings["printer_settings_id"] = name;
    write_preset(engine, PRINTER, name, settings, "base");
}

// What a preset must not tell anybody.
static const std::vector<std::pair<const char *, const char *>> SECRETS = {
    {"print_host", "192.0.2.7"}, {"print_host_webui", "http://192.0.2.8"}, {"printhost_apikey", "TOPSECRET-KEY"},
    {"printhost_cafile", "/Users/somebody/ca.pem"}, {"printhost_user", "somebody"}, {"printhost_password", "TOPSECRET-PASSWORD"},
    {"printhost_port", "TOPSECRET-PORT"}, {"flashforge_serial_number", "TOPSECRET-SERIAL"}};

// While it lives, no file can become larger. Writing then fails like on a full disk.
struct FullDisk
{
    FullDisk()
    {
        std::signal(SIGXFSZ, SIG_IGN);
        ::getrlimit(RLIMIT_FSIZE, &before);
        rlimit small   = before;
        small.rlim_cur = 64;
        ::setrlimit(RLIMIT_FSIZE, &small);
    }
    ~FullDisk() { ::setrlimit(RLIMIT_FSIZE, &before); }
    rlimit before;
};
