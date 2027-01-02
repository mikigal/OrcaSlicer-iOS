#include "support.hpp"

#include <catch2/catch_test_macros.hpp>

#include <boost/filesystem/operations.hpp>

#include <algorithm>
#include <cstdio>
#include <cstdlib>
#include <fstream>
#include <limits>
#include <sstream>

namespace fs = boost::filesystem;

std::string model(const std::string &name)
{
    return std::string(MODELS_DIR) + "/" + name;
}

std::string read_file(const fs::path &path)
{
    std::ifstream     file(path.string(), std::ios::binary);
    std::stringstream text;
    text << file.rdbuf();
    return text.str();
}

std::string read_zip_entry(const fs::path &archive, const std::string &entry)
{
    FILE *unzip = ::popen(("/usr/bin/unzip -p '" + archive.string() + "' '" + entry + "'").c_str(), "r");
    REQUIRE(unzip != nullptr);
    std::string text;
    char        buffer[4096];
    while (const size_t count = std::fread(buffer, 1, sizeof(buffer), unzip))
        text.append(buffer, count);
    INFO(entry);
    REQUIRE(::pclose(unzip) == 0);
    return text;
}

void write_zip_entry(const fs::path &archive, const std::string &entry, const std::string &text)
{
    const TempFolder folder;
    fs::create_directories((folder.path / entry).parent_path());
    std::ofstream((folder.path / entry).string(), std::ios::binary) << text;
    const std::string command = "cd '" + folder.path.string() + "' && /usr/bin/zip -q '" + archive.string() + "' '" + entry + "'";
    REQUIRE(std::system(command.c_str()) == 0);
}

nlohmann::json saved_settings(const fs::path &project)
{
    return nlohmann::json::parse(read_zip_entry(project, "Metadata/project_settings.config"));
}

TempFolder::TempFolder() : path(fs::temp_directory_path() / fs::unique_path("slicer-core-%%%%%%%%"))
{
    fs::create_directories(path);
}

TempFolder::~TempFolder()
{
    boost::system::error_code ignored;
    fs::remove_all(path, ignored);
}

static void copy_folder(const fs::path &from, const fs::path &to)
{
    fs::create_directories(to);
    for (const fs::directory_entry &entry : fs::directory_iterator(from))
        if (fs::is_directory(entry.path()))
            copy_folder(entry.path(), to / entry.path().filename());
        else
            fs::copy_file(entry.path(), to / entry.path().filename());
}

static sc_engine *create(const fs::path &folder, ErrorInfo &error)
{
    const std::string data = (folder / "data").string(), temp = (folder / "temp").string();
    sc_engine_options options = {RESOURCES_DIR, data.c_str(), temp.c_str()};
    sc_engine        *engine  = nullptr;
    if (sc_engine_create(&options, &engine, error.out()) != SC_OK)
        FAIL("No engine: " << error.message());
    return engine;
}

Engine::Engine(const char *printer)
{
    static TempFolder prepared;
    if (!fs::exists(prepared.path / "data")) {
        sc_engine *first = create(prepared.path, error);
        INFO(error.message());
        REQUIRE(sc_vendor_install(first, "BBL", error.out()) == SC_OK);
        sc_engine_destroy(first);
    }
    copy_folder(prepared.path, folder.path);
    handle = create(folder.path, error);
    if (printer != nullptr) {
        const sc_status status = select(SC_PRESET_PRINTER, printer);
        INFO(error.message());
        REQUIRE(status == SC_OK);
    }
}

void Engine::restart()
{
    sc_engine_destroy(handle);
    handle = nullptr;
    handle = create(folder.path, error);
}

Engine::~Engine()
{
    sc_engine_destroy(handle);
}

nlohmann::json Engine::json(const std::function<sc_status(char **, sc_error *)> &call)
{
    char           *text   = nullptr;
    const sc_status status = call(&text, error.out());
    INFO(error.message());
    REQUIRE(status == SC_OK);
    nlohmann::json parsed = nlohmann::json::parse(text);
    sc_string_free(text);
    return parsed;
}

nlohmann::json Engine::selection()
{
    return json([this](char **out, sc_error *e) { return sc_selection_json(handle, out, e); });
}

nlohmann::json Engine::plate()
{
    return json([this](char **out, sc_error *e) { return sc_plate_json(handle, out, e); });
}

sc_status Engine::select(sc_preset_kind kind, const char *name, int32_t slot)
{
    return sc_preset_select(handle, kind, slot, name, error.out());
}

Project::Project(Engine &engine, const std::vector<std::string> &files) : engine(engine)
{
    REQUIRE(sc_project_create(engine.handle, &handle, engine.error.out()) == SC_OK);
    for (const std::string &file : files) {
        const sc_status status = add(file);
        INFO(engine.error.message());
        REQUIRE(status == SC_OK);
    }
}

sc_status Project::add(const std::string &path, int32_t plate)
{
    return sc_project_add_file(handle, path.c_str(), plate, engine.error.out());
}

nlohmann::json Project::objects()
{
    return engine.json([this](char **out, sc_error *e) { return sc_project_objects_json(handle, out, e); });
}

sc_placement Project::placement(size_t index)
{
    const nlohmann::json object = objects().at(index);
    sc_placement         placement;
    for (int axis = 0; axis < 3; ++axis) {
        placement.position[axis] = object["position"][axis];
        placement.rotation[axis] = object["rotation"][axis];
        placement.scale[axis]    = object["scale"][axis];
    }
    return placement;
}

sc_status Project::place(const sc_placement &placement, size_t index)
{
    return sc_project_object_place(handle, objects().at(index)["id"], &placement, engine.error.out());
}

// Of the mesh the app draws.
Box Project::box(size_t index)
{
    sc_mesh mesh = {};
    REQUIRE(sc_project_object_mesh(handle, objects().at(index)["id"], &mesh, engine.error.out()) == SC_OK);
    Box box;
    box.min.fill(std::numeric_limits<double>::max());
    box.max.fill(std::numeric_limits<double>::lowest());
    for (size_t i = 0; i < mesh.vertex_count * 3; ++i) {
        box.min[i % 3] = std::min(box.min[i % 3], double(mesh.positions[i]));
        box.max[i % 3] = std::max(box.max[i % 3], double(mesh.positions[i]));
    }
    sc_mesh_clear(&mesh);
    return box;
}

Slice::Slice(Project &project, const sc_picture_source *pictures) : engine(project.engine)
{
    sc_job_callbacks callbacks;
    callbacks.context  = this;
    callbacks.progress = [](void *context, int32_t percent, const char *stage) {
        Slice &slice = *static_cast<Slice *>(context);
        std::function<void(int32_t)> notify;
        {
            std::scoped_lock lock(slice.mutex);
            slice.progress.emplace_back(percent, stage);
            notify = slice.on_progress;
        }
        if (notify)
            notify(percent);
    };
    callbacks.finished = [](void *context, sc_status status, const sc_error *) {
        Slice           &slice = *static_cast<Slice *>(context);
        std::scoped_lock lock(slice.mutex);
        slice.finished.push_back(status);
    };
    started = sc_slice_start(project.handle, &callbacks, pictures, &job, engine.error.out());
}

Slice::~Slice()
{
    sc_job_destroy(job);
    sc_result_destroy(result);
}

sc_status Slice::wait()
{
    return sc_job_take_result(job, &result, engine.error.out());
}

nlohmann::json Slice::summary()
{
    return engine.json([this](char **out, sc_error *e) { return sc_result_summary_json(result, out, e); });
}

std::string Slice::gcode()
{
    TempFolder        target;
    const std::string path = (target.path / "out.gcode").string();
    REQUIRE(sc_result_export_gcode(result, path.c_str(), engine.error.out()) == SC_OK);
    return read_file(path);
}

sc_preview Slice::preview()
{
    sc_preview preview = {};
    REQUIRE(sc_result_preview(result, &preview, engine.error.out()) == SC_OK);
    return preview;
}

nlohmann::json Engine::settings(sc_preset_kind kind, int32_t slot)
{
    return json([&](char **out, sc_error *e) { return sc_settings_json(handle, kind, slot, out, e); });
}

sc_status Engine::set(sc_preset_kind kind, const std::string &key, const nlohmann::json &value, int32_t slot)
{
    return sc_setting_set(handle, kind, slot, key.c_str(), value.dump().c_str(), error.out());
}

sc_status Engine::reset(sc_preset_kind kind, const char *key, int32_t slot)
{
    return sc_setting_reset(handle, kind, slot, key, error.out());
}

std::string slice_cube(Engine &engine)
{
    Project         project(engine, {model("20mm_cube.obj")});
    Slice           slice(project);
    const sc_status status = slice.wait();
    INFO(engine.error.message());
    REQUIRE(status == SC_OK);
    return slice.gcode();
}

std::string used_setting(const std::string &gcode, const std::string &key)
{
    const std::string line  = "\n; " + key + " = ";
    const size_t      start = gcode.find(line);
    return start == std::string::npos ? "" : gcode.substr(start + line.size(), gcode.find('\n', start + 1) - start - line.size());
}
