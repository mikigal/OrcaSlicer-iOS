#pragma once

#include <slicer_core.h>

#include <nlohmann/json.hpp>

#include <boost/filesystem/path.hpp>

#include <array>
#include <functional>
#include <mutex>
#include <string>
#include <vector>

static constexpr const char *X1C      = "Bambu Lab X1 Carbon 0.4 nozzle";
static constexpr const char *X1C_PLA  = "Bambu PLA Basic @BBL X1C";
static constexpr const char *X1C_PETG = "Bambu PETG Basic @BBL X1C";

std::string model(const std::string &name); // from upstream's tests/data

// Keeps the description of the last failure, and releases it.
struct ErrorInfo
{
    sc_error raw = {};
    ~ErrorInfo() { sc_error_clear(&raw); }
    sc_error *out()
    {
        sc_error_clear(&raw);
        return &raw;
    }
    std::string message() const { return raw.message ? raw.message : ""; }
};

// An empty folder that disappears with the object.
struct TempFolder
{
    TempFolder();
    ~TempFolder();
    boost::filesystem::path path;
};

// An engine with Bambu Lab's presets installed. Installing takes a while, so the files are prepared once per run.
struct Engine
{
    explicit Engine(const char *printer = X1C);
    ~Engine();

    void           restart(); // as at the next launch of the app
    nlohmann::json json(const std::function<sc_status(char **, sc_error *)> &call);
    nlohmann::json selection();
    nlohmann::json plate();
    sc_status      select(sc_preset_kind kind, const char *name, int32_t slot = 0);
    nlohmann::json settings(sc_preset_kind kind, int32_t slot = 0);
    sc_status      set(sc_preset_kind kind, const std::string &key, const nlohmann::json &value, int32_t slot = 0);
    sc_status      reset(sc_preset_kind kind, const char *key = nullptr, int32_t slot = 0);

    TempFolder folder;
    sc_engine *handle = nullptr;
    ErrorInfo  error;
};

struct Box
{
    std::array<double, 3> min, max;
};

struct Project
{
    explicit Project(Engine &engine, const std::vector<std::string> &files = {});
    ~Project() { sc_project_destroy(handle); }

    sc_status      add(const std::string &path, int32_t plate = 0);
    nlohmann::json objects();
    sc_placement   placement(size_t index = 0); // as the app reads it, from the JSON
    sc_status      place(const sc_placement &placement, size_t index = 0);
    Box            box(size_t index = 0);

    Engine     &engine;
    sc_project *handle = nullptr;
};

// Starts a slice and records what the callbacks say.
struct Slice
{
    explicit Slice(Project &project, const sc_picture_source *pictures = nullptr);
    ~Slice();

    sc_status      wait(); // takes the result
    nlohmann::json summary();
    std::string    gcode();
    sc_preview     preview();

    Engine                                      &engine;
    sc_status                                    started;
    sc_job                                      *job    = nullptr;
    sc_result                                   *result = nullptr;
    std::mutex                                   mutex;
    std::vector<std::pair<int32_t, std::string>> progress;
    std::vector<sc_status>                       finished;
    std::function<void(int32_t)>                 on_progress;
};

// The G-code of a 20 mm cube. Fails the test when it cannot be sliced.
std::string slice_cube(Engine &engine);
// The value of a setting in the block the engine writes at the end of the G-code.
std::string used_setting(const std::string &gcode, const std::string &key);

std::string read_file(const boost::filesystem::path &path);
std::string read_zip_entry(const boost::filesystem::path &archive, const std::string &entry);
void        write_zip_entry(const boost::filesystem::path &archive, const std::string &entry, const std::string &text);

// The settings in a 3MF project.
nlohmann::json saved_settings(const boost::filesystem::path &project);
