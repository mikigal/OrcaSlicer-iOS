#include "user_presets.hpp"
#include "../src/user_presets.hpp"

#include <catch2/catch_test_macros.hpp>
#include <catch2/generators/catch_generators.hpp>

#include <libslic3r/AppConfig.hpp>
#include <libslic3r/PresetBundle.hpp>
#include <libslic3r/PrinterBedAssets.hpp>

#include <boost/algorithm/string/predicate.hpp>

#include <algorithm>
#include <set>
#include <sstream>

static const std::string SAME_PARENT = R"("version": "2.5.5.0", "from": "User", "inherits": "0.20mm Standard @BBL X1C")";

static const char *kind_name(sc_preset_kind kind)
{
    return kind == PRINTER ? "printer" : kind == FILAMENT ? "filament" : "process";
}

static json of_kind(sc_preset_kind kind, const json &names)
{
    return {{kind == PRINTER ? "printers" : kind == FILAMENT ? "filaments" : "processes", names}};
}

static sc_status try_export(Engine &engine, const json &presets, const fs::path &path)
{
    char           *names  = nullptr;
    const sc_status status = sc_presets_export(engine.handle, presets.dump().c_str(), path.c_str(), &names, engine.error.out());
    CHECK((names == nullptr) == (status != SC_OK));
    sc_string_free(names);
    return status;
}

static json export_presets(Engine &engine, const json &presets, const fs::path &path)
{
    return engine.json([&](char **out, sc_error *e) { return sc_presets_export(engine.handle, presets.dump().c_str(), path.c_str(), out, e); });
}

static json look(Engine &engine, const fs::path &path)
{
    return engine.json([&](char **out, sc_error *e) { return sc_presets_file_json(engine.handle, path.c_str(), out, e); })["presets"];
}

static json import(Engine &engine, const fs::path &path, const json &replace = nullptr)
{
    const std::string names = replace.dump();
    return engine.json([&](char **out, sc_error *e) {
        return sc_presets_import(engine.handle, path.c_str(), replace.is_null() ? nullptr : names.c_str(), out, e);
    })["presets"];
}

static sc_status try_import(Engine &engine, const fs::path &path, const json &replace = nullptr)
{
    char             *out    = nullptr;
    const std::string names  = replace.dump();
    const sc_status   status = sc_presets_import(engine.handle, path.c_str(), replace.is_null() ? nullptr : names.c_str(), &out, engine.error.out());
    sc_string_free(out);
    return status;
}

static json entry(const json &presets, const std::string &name)
{
    for (const json &preset : presets)
        if (preset["name"] == name)
            return preset;
    return nullptr;
}

static std::vector<std::string> names_in(const json &presets)
{
    std::vector<std::string> names;
    for (const json &preset : presets)
        names.push_back(preset["name"]);
    return names;
}

using Entries = std::vector<std::pair<std::string, std::string>>;

static fs::path write_zip(const fs::path &path, const Entries &entries)
{
    mz_zip_archive zip;
    mz_zip_zero_struct(&zip);
    REQUIRE(Slic3r::open_zip_writer(&zip, path.string()));
    for (const auto &[name, text] : entries)
        REQUIRE(mz_zip_writer_add_mem(&zip, name.c_str(), text.data(), text.size(), MZ_DEFAULT_COMPRESSION));
    REQUIRE(mz_zip_writer_finalize_archive(&zip));
    REQUIRE(Slic3r::close_zip_writer(&zip));
    return path;
}

static Entries read_zip(const fs::path &path)
{
    Entries        entries;
    mz_zip_archive zip;
    mz_zip_zero_struct(&zip);
    REQUIRE(Slic3r::open_zip_reader(&zip, path.string()));
    for (mz_uint i = 0; i < mz_zip_reader_get_num_files(&zip); ++i) {
        mz_zip_archive_file_stat stat;
        REQUIRE(mz_zip_reader_file_stat(&zip, i, &stat));
        std::string text(stat.m_uncomp_size, 0);
        REQUIRE(mz_zip_reader_extract_to_mem(&zip, i, text.data(), text.size(), 0));
        entries.emplace_back(stat.m_filename, text);
    }
    Slic3r::close_zip_reader(&zip);
    return entries;
}

static std::vector<std::string> names_of_files(const Entries &entries)
{
    std::vector<std::string> names;
    for (const auto &[name, text] : entries)
        names.push_back(name);
    return names;
}

// A process like the desktop app writes it, with what is different from its parent.
static std::string process(const std::string &name, const json &settings = json::object(), const std::string &parent = STANDARD)
{
    json text = {{"name", name}, {"version", "2.5.5.0"}, {"from", "User"}, {"inherits", parent}, {"print_settings_id", name}};
    text.update(settings);
    return text.dump(4);
}

static fs::path write_text(const fs::path &path, const std::string &text)
{
    std::ofstream(path.string(), std::ios::binary) << text;
    return path;
}

// Selected and saved with changes, which are returned with everything else.
static json make_preset(Engine &engine, sc_preset_kind kind, const std::string &name)
{
    const json changes = kind == PRINTER  ? json({{"retraction_speed", "26"}, {"machine_end_gcode", "; \"quoted\"\nM84\n"}, {"printable_height", "200"}}) :
                         kind == FILAMENT ? json({{"nozzle_temperature", "213"}, {"filament_retraction_length", "0.9"}, {"filament_notes", "zażółć\n\"2\""}}) :
                                            json({{"wall_loops", "5"}, {"outer_wall_speed", "91"}, {"sparse_infill_density", "22%"}});
    const json old = engine.settings(kind)["values"];
    for (const auto &[key, value] : changes.items()) {
        json changed = old[key];
        (changed.is_array() ? changed.back() : changed) = value; // only for the last nozzle
        REQUIRE(engine.set(kind, key, changed) == SC_OK);
    }
    REQUIRE(save(engine, kind, name) == SC_OK);
    return engine.settings(kind);
}

TEST_CASE("Exported presets come back as they were", "[preset files]")
{
    const char *printer = GENERATE(X1C, H2D); // the second has values for several nozzles
    const auto [kind, extension] = GENERATE(table<sc_preset_kind, std::string>({
        {PRINTER, ".json"}, {PRINTER, ".zip"}, {PRINTER, ".orca_printer"}, {PRINTER, ".orca_bundle"},
        {FILAMENT, ".json"}, {FILAMENT, ".zip"}, {FILAMENT, ".orca_filament"}, {FILAMENT, ".orca_bundle"},
        {PROCESS, ".json"}, {PROCESS, ".zip"}, {PROCESS, ".orca_bundle"}}));
    const std::string name = "Zażółć 5% & 'gęślą'";
    CAPTURE(printer, kind, extension);
    Engine     engine(printer);
    const json before = engine.selection();
    const json saved  = make_preset(engine, kind, name);
    const json about  = find(engine, kind, name);

    const fs::path path  = engine.folder.path / ("Presets" + extension);
    const json     names = export_presets(engine, of_kind(kind, {name}), path);
    CHECK(names[of_kind(kind, 0).begin().key()] == json({name}));
    REQUIRE(remove(engine, kind, name) == SC_OK);
    REQUIRE(engine.select(PRINTER, printer) == SC_OK);

    const json everything_before = everything(engine);
    const json looked            = look(engine, path);
    CHECK(differences(everything_before, everything(engine)) == NONE);
    REQUIRE(looked.size() == 1);
    CHECK(looked[0]["kind"] == kind_name(kind));
    CHECK(looked[0]["name"] == name);
    CHECK(looked[0]["parent"] == about["parent"]);
    CHECK(looked[0]["exists"] == false);
    CHECK(looked[0]["problem"] == nullptr);
    CHECK(looked[0]["vendor"] == nullptr);
    CHECK(looked[0]["gcode"] == (kind == PRINTER ? json({"machine_end_gcode"}) : json::array()));
    CHECK(looked[0]["warnings"].empty());

    json imported = import(engine, path);
    CHECK(imported[0]["imported"] == true);
    imported[0].erase("imported");
    CHECK(imported == looked);
    CHECK(engine.selection() == before);
    CHECK_FALSE(left_something(engine));
    for (int run = 0; run < 2; ++run) {
        REQUIRE(engine.select(PRINTER, kind == PRINTER ? name.c_str() : printer) == SC_OK);
        REQUIRE(engine.select(kind, name.c_str()) == SC_OK);
        CHECK(differences(saved, engine.settings(kind)) == NONE);
        json now = find(engine, kind, name);
        CHECK(now == about);
        engine.restart();
    }
}

TEST_CASE("An imported preset has the same file as a saved one", "[preset files]")
{
    Engine     engine;
    const auto kind = GENERATE(PRINTER, FILAMENT, PROCESS);
    CAPTURE(kind);
    make_preset(engine, kind, "Mine");
    const json     file = json::parse(read_file(file_of(engine, kind, "Mine")));
    const fs::path path = engine.folder.path / "Mine.json";
    export_presets(engine, of_kind(kind, {"Mine"}), path);
    REQUIRE(remove(engine, kind, "Mine") == SC_OK);
    import(engine, path);
    CHECK(differences(file, json::parse(read_file(file_of(engine, kind, "Mine")))) == NONE);
    CHECK(fs::exists(user_folder(engine, kind) / "Mine.info"));
}

TEST_CASE("What is in the exported files", "[preset files]")
{
    Engine engine;
    write_own_printer(engine, "Workshop");
    write_preset(engine, FILAMENT, "Workshop PLA", {{"inherits", X1C_PLA}, {"compatible_printers", {"Workshop"}}});
    engine.restart();
    REQUIRE(engine.select(PRINTER, X1C) == SC_OK);
    REQUIRE(engine.select(PROCESS, STANDARD) == SC_OK);
    REQUIRE(engine.select(FILAMENT, X1C_PLA) == SC_OK);
    make_preset(engine, PROCESS, "Strong");
    make_preset(engine, FILAMENT, "My PLA @X1C");
    make_preset(engine, PRINTER, "Low");
    REQUIRE(engine.select(PRINTER, "Workshop") == SC_OK);
    REQUIRE(save(engine, PRINTER, "Second workshop") == SC_OK);
    REQUIRE(engine.select(PRINTER, X1C) == SC_OK);
    const fs::path folder = engine.folder.path;
    const auto     files  = [&](const json &presets, const char *name) {
        export_presets(engine, presets, folder / name);
        return names_of_files(read_zip(folder / name));
    };
    using Files = std::vector<std::string>;

    // A printer brings the presets that fit it, and only those of the person.
    CHECK(files({{"printers", {"Low"}}}, "a.orca_printer") ==
          Files{"printer/Low.json", "filament/My PLA @X1C.json", "process/Strong.json", "bundle_structure.json"});
    json structure = json::parse(read_zip(folder / "a.orca_printer").back().second);
    CHECK(boost::starts_with(structure["bundle_id"].get<std::string>(), "offline_Low_20"));
    structure.erase("bundle_id");
    CHECK(structure == json({{"version", ""},
                             {"bundle_type", "printer config bundle"},
                             {"printer_preset_name", "Low"},
                             {"printer_config", {"printer/Low.json"}},
                             {"filament_config", {"filament/My PLA @X1C.json"}},
                             {"process_config", {"process/Strong.json"}}}));
    CHECK(files({{"printers", {"Low"}}, {"filaments", json::array()}}, "b.orca_printer") ==
          Files{"printer/Low.json", "process/Strong.json", "bundle_structure.json"});
    CHECK(files({{"printers", {"Workshop"}}}, "c.orca_printer") ==
          Files{"printer/Workshop.json", "filament/Workshop PLA.json", "bundle_structure.json"});

    // What a preset is based on comes before it, when that is the person's own one.
    CHECK(files({{"printers", {"Second workshop"}}, {"filaments", json::array()}}, "d.orca_printer") ==
          Files{"printer/Workshop.json", "printer/Second workshop.json", "bundle_structure.json"});
    CHECK(json::parse(read_zip(folder / "d.orca_printer").back().second)["printer_preset_name"] == "Second workshop");
    CHECK(files({{"printers", {"Second workshop", "Low", "Workshop"}}}, "e.zip") ==
          Files{"Workshop.json", "Second workshop.json", "Low.json"});

    CHECK(files({{"filaments", {"Workshop PLA", "My PLA @X1C"}}}, "f.orca_filament") ==
          Files{"BBL/Workshop PLA.json", "BBL/My PLA @X1C.json", "bundle_structure.json"});
    structure = json::parse(read_zip(folder / "f.orca_filament").back().second);
    CHECK(structure["bundle_type"] == "filament config bundle");
    CHECK(structure["filament_name"] == "Workshop PLA");
    CHECK(structure["printer_vendor"] == json({{{"vendor", "BBL"}, {"filament_path", {"BBL/Workshop PLA.json", "BBL/My PLA @X1C.json"}}}}));
    CHECK(files({{"filaments", {"My PLA @X1C"}}, {"processes", {"Strong"}}}, "g.zip") == Files{"filament/My PLA @X1C.json", "process/Strong.json"});
    CHECK(files({{"processes", {"Strong", "Strong"}}}, "h.zip") == Files{"Strong.json"});
    CHECK(json::parse(read_zip(folder / "g.zip").back().second)["wall_loops"] == "5");
    CHECK(export_presets(engine, {{"printers", {"Low"}}}, folder / "a.ORCA_PRINTER") ==
          json({{"printers", {"Low"}}, {"filaments", {"My PLA @X1C"}}, {"processes", {"Strong"}}}));

    // Unsaved changes are not in it.
    REQUIRE(engine.select(PROCESS, "Strong") == SC_OK);
    REQUIRE(engine.set(PROCESS, "wall_loops", "9") == SC_OK);
    export_presets(engine, {{"processes", {"Strong"}}}, folder / "h.json");
    CHECK(json::parse(read_file(folder / "h.json"))["wall_loops"] == "5");
    CHECK(engine.settings(PROCESS)["changed"].size() == 1);

    // Presets and files that do not go together leave the old file alone.
    const std::string old    = write_text(folder / "old.zip", "old").string();
    const auto        status = [&](const json &presets, const char *name) { return try_export(engine, presets, folder / name); };
    CHECK(status({{"processes", {STANDARD}}}, "old.zip") == SC_PRESET_ERROR);
    CHECK(status({{"processes", {"Nobody's"}}}, "old.zip") == SC_PRESET_ERROR);
    CHECK(status({{"processes", {"Low"}}}, "old.zip") == SC_PRESET_ERROR); // it is a printer
    CHECK(status({{"printers", {"Default Printer"}}}, "old.zip") == SC_PRESET_ERROR);
    CHECK(status(json::object(), "old.zip") == SC_INVALID_ARGUMENT);
    CHECK(status(nullptr, "old.zip") == SC_INVALID_ARGUMENT);
    CHECK(status({{"printers", "Low"}}, "old.zip") == SC_INVALID_ARGUMENT);
    CHECK(status({{"printers", {1}}}, "old.zip") == SC_INVALID_ARGUMENT);
    CHECK(read_file(old) == "old");
    CHECK(status({{"printers", {"Low", "Workshop"}}}, "x.orca_printer") == SC_INVALID_ARGUMENT);
    CHECK(status({{"processes", {"Strong"}}}, "x.orca_printer") == SC_INVALID_ARGUMENT);
    CHECK(status({{"processes", {"Strong"}}}, "x.orca_filament") == SC_INVALID_ARGUMENT);
    CHECK(status({{"printers", {"Low", "Workshop"}}}, "x.json") == SC_INVALID_ARGUMENT);
    CHECK(status({{"printers", {"Second workshop"}}}, "x.json") == SC_UNSUPPORTED);
    CHECK(status({{"printers", {"Low"}}}, "x.3mf") == SC_INVALID_ARGUMENT);
    CHECK(status({{"printers", {"Low"}}}, "no folder/x.zip") == SC_FILE_ERROR);
    CHECK_FALSE(left_something(engine));
}

TEST_CASE("A failed export leaves the old file alone", "[preset files]")
{
    Engine engine;
    make_preset(engine, PROCESS, "Strong");
    for (const char *name : {"old.zip", "old.json", "old.orca_bundle"}) {
        const fs::path path = write_text(engine.folder.path / name, "old");
        {
            const FullDisk full;
            CHECK(try_export(engine, {{"processes", {"Strong"}}}, path) == SC_FILE_ERROR);
        }
        CHECK(read_file(path) == "old");
    }
    fs::permissions(engine.folder.path, fs::owner_read | fs::owner_exe);
    CHECK(try_export(engine, {{"processes", {"Strong"}}}, engine.folder.path / "old.zip") == SC_FILE_ERROR);
    fs::permissions(engine.folder.path, fs::owner_all);
    CHECK(read_file(engine.folder.path / "old.zip") == "old");
    for (const fs::directory_entry &item : fs::directory_iterator(engine.folder.path))
        CHECK(item.path().filename().string()[0] != '.');
    CHECK_FALSE(left_something(engine));
}

// Settings that say something about a person or their computer.
static json private_settings()
{
    json settings = {{"bed_custom_texture", "/Users/somebody/plate.png"}, {"bed_custom_model", "/Users/somebody/plate.stl"}};
    for (const auto &[key, value] : SECRETS)
        settings[key] = value;
    return settings;
}

static void check_private(const std::string &text)
{
    for (const auto &[key, value] : SECRETS)
        CHECK(text.find(value) == std::string::npos);
    CHECK(text.find("/Users/") == std::string::npos);
}

TEST_CASE("Files with presets hold no secrets", "[preset files]")
{
    Engine     engine;
    const bool stands_alone = GENERATE(false, true);
    CAPTURE(stands_alone);
    json printer = private_settings();
    if (stands_alone) {
        write_own_printer(engine, "Foreign");
        json all = json::parse(read_file(user_folder(engine, PRINTER) / "base" / "Foreign.json"));
        all.update(printer);
        write_preset(engine, PRINTER, "Foreign", all, "base");
        write_preset(engine, PRINTER, "Child", {{"inherits", "Foreign"}, {"printable_height", "200"}});
    } else {
        printer["inherits"] = X1C;
        write_preset(engine, PRINTER, "Foreign", printer);
    }
    json process        = private_settings(); // in the wrong preset
    process["inherits"] = STANDARD;
    process["post_process"] = {"/Users/somebody/script.py;"};
    write_preset(engine, PROCESS, "Scripted", process);
    engine.restart();
    REQUIRE(engine.select(PRINTER, "Foreign") == SC_OK);

    const fs::path folder = engine.folder.path;
    const json     names  = {{"printers", {"Foreign"}}, {"processes", {"Scripted"}}};
    export_presets(engine, names, folder / "a.zip");
    export_presets(engine, names, folder / "a.orca_bundle");
    export_presets(engine, names, folder / "a.orca_printer");
    for (const char *name : {"a.zip", "a.orca_bundle", "a.orca_printer"})
        for (const auto &[file, text] : read_zip(folder / name)) {
            CAPTURE(name, file);
            check_private(text);
        }
    export_presets(engine, {{"printers", {"Foreign"}}}, folder / "a.json");
    check_private(read_file(folder / "a.json"));
    export_presets(engine, {{"processes", {"Scripted"}}}, folder / "b.json");
    check_private(read_file(folder / "b.json"));
    if (stands_alone) {
        export_presets(engine, {{"printers", {"Child"}}}, folder / "c.zip");
        for (const auto &[file, text] : read_zip(folder / "c.zip"))
            check_private(text);
    }
}

TEST_CASE("Secrets, scripts and paths in a file are not imported", "[preset files]")
{
    Engine engine;
    json   printer = private_settings();
    printer.update({{"name", "Foreign"}, {"version", "2.5.5.0"}, {"inherits", X1C}, {"printer_settings_id", "Foreign"}, {"printable_height", "200"},
                    {"octoprint_host", "192.0.2.7"}, {"octoprint_apikey", "TOPSECRET-KEY"}}); // as they were called once
    const fs::path path = write_zip(engine.folder.path / "a.zip",
                                    {{"Foreign.json", printer.dump()}, {"S.json", process("Scripted", {{"post_process", {"/Users/somebody/script.py;"}}, {"wall_loops", "5"}})}});
    const json looked = look(engine, path);
    INFO(looked.dump());
    CHECK(entry(looked, "Foreign")["problem"] == nullptr);
    std::vector<std::string> warned;
    const json printer_found = entry(looked, "Foreign");
    for (const json &warning : printer_found["warnings"])
        warned.push_back(warning["setting"].is_null() ? warning["text"] : warning["setting"]);
    CHECK(warned == std::vector<std::string>{"This app does not have these settings of the preset: octoprint_apikey, octoprint_host.",
                                             "bed_custom_model", "bed_custom_texture"});
    CHECK(entry(looked, "Scripted")["warnings"] ==
          json({{{"text", "The preset has scripts or plugins. They do not run on this device."}, {"setting", "post_process"}}}));
    check_private(looked.dump()); // a person can send this to somebody
    import(engine, path);
    for (const fs::directory_entry &item : fs::recursive_directory_iterator(engine.folder.path / "data"))
        if (fs::is_regular_file(item.path()) && item.path().string().find("/user/") != std::string::npos)
            check_private(read_file(item.path()));
    REQUIRE(engine.select(PRINTER, "Foreign") == SC_OK);
    CHECK(engine.settings(PRINTER)["values"]["printable_height"] == "200");
    CHECK(engine.settings(PRINTER)["values"]["bed_custom_model"] == "");
    REQUIRE(engine.select(PROCESS, "Scripted") == SC_OK);
    CHECK(engine.settings(PROCESS)["values"]["wall_loops"] == "5");
}

// --- The desktop app -------------------------------------------------------------------------------------------------

using Slic3r::Preset;
using Slic3r::PresetBundle;

// The presets in the folder of this engine, as the desktop app has them.
struct Desktop
{
    explicit Desktop(Engine &engine)
    {
        engine.restart(); // it sets the folders that the functions of the desktop app use
        bundle.setup_directories();
        bundle.load_presets(config, Slic3r::ForwardCompatibilitySubstitutionRule::EnableSystemSilent);
    }
    // What is behind "Import Configs".
    void import(const fs::path &path)
    {
        std::vector<std::string> files = {path.string()};
        bundle.import_presets(files, [](const std::string &) { return 1; }, Slic3r::ForwardCompatibilitySubstitutionRule::Enable, config);
    }
    static const Preset *find(const Slic3r::PresetCollection &presets, const std::string &name, bool from_bundle = false)
    {
        for (const Preset &preset : presets.get_presets())
            if (Slic3r::get_preset_bare_name(preset.name) == name && (from_bundle ? preset.is_from_bundle() : preset.is_user()))
                return &preset;
        return nullptr;
    }

    PresetBundle      bundle;
    Slic3r::AppConfig config;
};

TEST_CASE("The desktop app reads the exported files", "[preset files]")
{
    const std::string extension = GENERATE(".zip", ".orca_printer", ".orca_bundle");
    CAPTURE(extension);
    const TempFolder folder;
    const fs::path   path = folder.path / ("Presets" + extension);
    std::string      parent;
    {
        Engine engine(H2D);
        parent = engine.selection()["process"];
        make_preset(engine, PROCESS, "Strong");
        make_preset(engine, FILAMENT, "My PLA");
        make_preset(engine, PRINTER, "Low");
        export_presets(engine, {{"printers", {"Low"}}, {"filaments", {"My PLA"}}, {"processes", {"Strong"}}}, path);
    }
    Engine  engine(nullptr);
    Desktop desktop(engine);
    desktop.import(path);
    const bool    from_bundle = extension != ".zip";
    const Preset *printer     = Desktop::find(desktop.bundle.printers, "Low", from_bundle);
    const Preset *filament    = Desktop::find(desktop.bundle.filaments, "My PLA", from_bundle);
    const Preset *process     = Desktop::find(desktop.bundle.prints, "Strong", from_bundle);
    REQUIRE(printer != nullptr);
    REQUIRE(filament != nullptr);
    REQUIRE(process != nullptr);
    CHECK(printer->config.opt_float("printable_height") == 200);
    CHECK(printer->config.opt_string("machine_end_gcode") == "; \"quoted\"\nM84\n");
    CHECK(printer->inherits() == H2D);
    CHECK(filament->config.opt_string("filament_notes", 0u) == "zażółć\n\"2\"");
    CHECK(process->config.opt_int("wall_loops") == 5);
    CHECK(process->inherits() == parent);
}

TEST_CASE("The desktop app reads exported filaments and single presets", "[preset files]")
{
    const std::string extension = GENERATE(".orca_filament", ".json");
    CAPTURE(extension);
    const TempFolder folder;
    const fs::path   path = folder.path / ("Filament" + extension);
    {
        Engine engine;
        make_preset(engine, FILAMENT, "My PLA");
        export_presets(engine, {{"filaments", {"My PLA"}}}, path);
    }
    Engine  engine(nullptr);
    Desktop desktop(engine);
    desktop.import(path);
    const Preset *filament = Desktop::find(desktop.bundle.filaments, "My PLA", extension != ".json");
    REQUIRE(filament != nullptr);
    CHECK(filament->config.opt_string("filament_notes", 0u) == "zażółć\n\"2\"");
}

// What the contract says about presets that are based on another one of the same file.
TEST_CASE("The desktop app finds a parent in a .zip, and not in its bundles", "[preset files]")
{
    const std::string extension = GENERATE(".zip", ".orca_printer");
    CAPTURE(extension);
    const TempFolder folder;
    const fs::path   path = folder.path / ("Presets" + extension);
    {
        Engine engine;
        write_own_printer(engine, "Workshop");
        write_preset(engine, PRINTER, "Second workshop", {{"inherits", "Workshop"}, {"printable_height", "200"}});
        engine.restart();
        export_presets(engine, {{"printers", {"Second workshop"}}}, path);
    }
    Engine  engine(nullptr);
    Desktop desktop(engine);
    desktop.import(path);
    const bool from_bundle = extension != ".zip";
    CHECK(Desktop::find(desktop.bundle.printers, "Workshop", from_bundle) != nullptr);
    CHECK((Desktop::find(desktop.bundle.printers, "Second workshop", from_bundle) != nullptr) == !from_bundle);
}

// The steps of ExportConfigsDialog, which is one of the desktop app's windows.
static void add_file(mz_zip_archive &zip, const std::string &entry, const fs::path &file)
{
    REQUIRE(mz_zip_writer_add_file(&zip, entry.c_str(), file.c_str(), nullptr, 0, MZ_DEFAULT_COMPRESSION));
}

static void export_like_desktop(const PresetBundle &bundle, const fs::path &folder)
{
    // earse_preset_fields_for_safe()
    Preset printer = *Desktop::find(bundle.printers, "Low");
    printer.file   = (folder / "Temp" / "Low.json").string();
    for (const char *key : {"print_host", "print_host_webui", "printhost_apikey", "printhost_cafile", "printhost_user", "printhost_password", "printhost_port"})
        printer.config.erase(key);
    write_text(folder / "plate.png", "a picture");
    printer.config.opt_string("bed_custom_texture", true) = (folder / "plate.png").string();
    REQUIRE(printer.save(nullptr));
    const Preset *filament = Desktop::find(bundle.filaments, "My PLA"), *process = Desktop::find(bundle.prints, "Strong");

    const auto write = [&](const char *name, const auto &add, json structure) {
        mz_zip_archive zip;
        mz_zip_zero_struct(&zip);
        REQUIRE(mz_zip_writer_init_file(&zip, (folder / name).c_str(), 0));
        add(zip, structure);
        if (!structure.is_null()) {
            const std::string text = structure.dump();
            REQUIRE(mz_zip_writer_add_mem(&zip, BUNDLE_STRUCTURE_JSON_NAME, text.data(), text.size(), MZ_DEFAULT_COMPRESSION));
        }
        REQUIRE(mz_zip_writer_finalize_archive(&zip));
        mz_zip_writer_end(&zip);
    };
    // archive_preset_bundle_to_file()
    write("Low.orca_printer",
          [&](mz_zip_archive &zip, json &structure) {
              add_file(zip, "printer/Low.json", printer.file);
              add_file(zip, "filament/My PLA.json", filament->file);
              add_file(zip, "process/Strong.json", process->file);
              REQUIRE(Slic3r::append_printer_bed_assets(zip, printer.config, structure, "printer/Low.json", 0));
          },
          {{"version", "02.05.05.50"}, {"bundle_id", "1234_Low_20270102030405"}, {"bundle_type", "printer config bundle"}, {"printer_preset_name", "Low"},
           {"printer_config", {"printer/Low.json"}}, {"filament_config", {"filament/My PLA.json"}}, {"process_config", {"process/Strong.json"}}});
    // archive_filament_bundle_to_file(), for a filament that fits printers of two vendors
    write("My PLA.orca_filament",
          [&](mz_zip_archive &zip, json &) {
              add_file(zip, "BBL/My PLA.json", filament->file);
              add_file(zip, "Prusa/My PLA.json", filament->file);
          },
          {{"version", ""}, {"bundle_id", "offline_My PLA_20270102030405"}, {"bundle_type", "filament config bundle"}, {"filament_name", "My PLA"},
           {"printer_vendor", {{{"vendor", "BBL"}, {"filament_path", {"BBL/My PLA.json"}}}, {{"vendor", "Prusa"}, {"filament_path", {"Prusa/My PLA.json"}}}}}});
    // save_presets_to_zip()
    write("Process presets.zip", [&](mz_zip_archive &zip, json &) { add_file(zip, "Strong.json", process->file); }, nullptr);
    fs::copy_file(process->file, folder / "Strong.json");
}

TEST_CASE("Files of the desktop app", "[preset files]")
{
    const char *model = GENERATE(X1C, H2D);
    CAPTURE(model);
    const TempFolder folder;
    json             printer, filament, strong;
    {
        Engine engine(model);
        strong   = make_preset(engine, PROCESS, "Strong");
        filament = make_preset(engine, FILAMENT, "My PLA");
        printer  = make_preset(engine, PRINTER, "Low");
        Desktop desktop(engine);
        export_like_desktop(desktop.bundle, folder.path);
    }

    Engine     engine(model);
    const json before = everything(engine);
    SECTION("a printer with everything that fits it")
    {
        const fs::path path   = folder.path / "Low.orca_printer";
        const json     looked = look(engine, path);
        CHECK(names_in(looked) == std::vector<std::string>{"Low", "My PLA", "Strong"});
        for (const json &preset : looked) {
            CHECK(preset["problem"] == nullptr);
            CHECK(preset["exists"] == false);
        }
        CHECK(looked[0]["gcode"] == json({"machine_end_gcode"})); // though the file has all of it
        CHECK(looked[0]["warnings"].size() == 1);
        CHECK(looked[0]["warnings"][0]["setting"] == "bed_custom_texture");
        CHECK(looked[1]["warnings"].empty());
        CHECK(looked[2]["warnings"].empty());
        import(engine, path);
        REQUIRE(engine.select(PRINTER, "Low") == SC_OK);
        REQUIRE(engine.select(FILAMENT, "My PLA") == SC_OK);
        REQUIRE(engine.select(PROCESS, "Strong") == SC_OK);
        CHECK(differences(printer, engine.settings(PRINTER)) == NONE);
        CHECK(differences(filament, engine.settings(FILAMENT)) == NONE);
        CHECK(differences(strong, engine.settings(PROCESS)) == NONE);
        CHECK(used_setting(slice_cube(engine), "wall_loops") == "5");
    }
    SECTION("a filament, which is in the file twice")
    {
        const json imported = import(engine, folder.path / "My PLA.orca_filament");
        REQUIRE(imported.size() == 1);
        CHECK(imported[0]["imported"] == true);
        REQUIRE(engine.select(FILAMENT, "My PLA") == SC_OK);
        CHECK(differences(filament, engine.settings(FILAMENT)) == NONE);
    }
    SECTION("processes, and one alone")
    {
        import(engine, folder.path / GENERATE("Process presets.zip", "Strong.json"));
        CHECK(engine.selection() == before["selection"]);
        REQUIRE(engine.select(PROCESS, "Strong") == SC_OK);
        CHECK(differences(strong, engine.settings(PROCESS)) == NONE);
    }
}

// --- Choices ---------------------------------------------------------------------------------------------------------

TEST_CASE("Presets that exist already are replaced on demand", "[preset files]")
{
    Engine engine;
    REQUIRE(engine.set(PROCESS, "wall_loops", "3") == SC_OK);
    REQUIRE(save(engine, PROCESS, "One") == SC_OK);
    REQUIRE(save(engine, PROCESS, "Two") == SC_OK);
    REQUIRE(save(engine, FILAMENT, "One") == SC_OK);
    REQUIRE(engine.select(PROCESS, STANDARD) == SC_OK);
    REQUIRE(engine.select(FILAMENT, X1C_PLA) == SC_OK);
    const fs::path path  = write_zip(engine.folder.path / "a.zip", {{"1.json", process("One", {{"wall_loops", "7"}})},
                                                                    {"2.json", process("Two", {{"wall_loops", "8"}})},
                                                                    {"3.json", process("Three", {{"wall_loops", "9"}})}});
    const auto     loops = [&engine](const char *name) {
        REQUIRE(engine.select(PROCESS, name) == SC_OK);
        const json value = engine.settings(PROCESS)["values"]["wall_loops"];
        REQUIRE(engine.select(PROCESS, STANDARD) == SC_OK);
        return value;
    };
    json looked = look(engine, path);
    CHECK(entry(looked, "One")["exists"] == true);
    CHECK(entry(looked, "Three")["exists"] == false);
    CHECK(entry(looked, "One")["problem"] == nullptr);

    const json imported = import(engine, path, GENERATE(json(nullptr), json::object(), json({{"filaments", {"One"}}, {"processes", {"Three", "Nobody's"}}})));
    CHECK(entry(imported, "One")["imported"] == false);
    CHECK(entry(imported, "One")["exists"] == true);
    CHECK(entry(imported, "Two")["imported"] == false);
    CHECK(entry(imported, "Three")["imported"] == true);
    CHECK(loops("One") == "3");
    CHECK(loops("Two") == "3");
    CHECK(loops("Three") == "9");

    CHECK(entry(import(engine, path, {{"processes", {"Two"}}}), "Two")["imported"] == true);
    CHECK(loops("One") == "3");
    CHECK(loops("Two") == "8");
    import(engine, path, {{"processes", {"One", "Two", "Three"}}});
    engine.restart();
    REQUIRE(engine.select(PRINTER, X1C) == SC_OK);
    CHECK(loops("One") == "7");
    CHECK_FALSE(find(engine, FILAMENT, "One").is_null());

    const json before = everything(engine);
    CHECK(try_import(engine, path, json::array()) == SC_INVALID_ARGUMENT);
    CHECK(try_import(engine, path, {{"processes", "One"}}) == SC_INVALID_ARGUMENT);
    CHECK(differences(before, everything(engine)) == NONE);
}

TEST_CASE("An import leaves the selection and unsaved changes alone", "[preset files]")
{
    Engine engine;
    REQUIRE(save(engine, PROCESS, "Mine") == SC_OK);
    REQUIRE(engine.select(FILAMENT, X1C_PETG, 1) == SC_OK);
    REQUIRE(engine.select(FILAMENT, X1C_PLA, 2) == SC_OK);
    REQUIRE(sc_plate_type_select(engine.handle, "Textured PEI Plate", engine.error.out()) == SC_OK);
    REQUIRE(engine.set(PRINTER, "printable_height", "200") == SC_OK);
    REQUIRE(engine.set(PROCESS, "wall_loops", "5") == SC_OK);
    REQUIRE(engine.set(FILAMENT, "filament_cost", {"11"}) == SC_OK);
    REQUIRE(engine.set(FILAMENT, "filament_cost", {"12"}, 1) == SC_OK);
    json before = everything(engine);
    // "0" comes first in the list, and the engine remembers the selected one by its number.
    import(engine, write_zip(engine.folder.path / "a.zip", {{"0.json", process("0")}, {"z.json", process("z", json::object(), "Mine")}}));
    json after = everything(engine);
    CHECK(after["files"].size() == before["files"].size() + 4);
    before.erase("files");
    after.erase("files");
    CHECK(differences(before, after) == NONE);
    CHECK(used_setting(slice_cube(engine), "wall_loops") == "5");
}

// Without the lines that name the time and the version.
static std::string moves(const std::string &gcode)
{
    std::istringstream lines(gcode);
    std::string        text;
    for (std::string line; std::getline(lines, line);)
        if (!line.empty() && line[0] != ';')
            text += line + "\n";
    return text;
}

TEST_CASE("An import changes nothing about the next slice", "[preset files]")
{
    // With one and two extruders, and with a nozzle for a high flow
    const char *printer = GENERATE(X1C, H2D, "Prusa CORE One HF 0.4 nozzle");
    CAPTURE(printer);
    Engine engine;
    if (std::string(printer).find("Prusa") == 0)
        REQUIRE(sc_vendor_install(engine.handle, "Prusa", engine.error.out()) == SC_OK);
    REQUIRE(engine.select(PRINTER, printer) == SC_OK);
    REQUIRE(engine.select(FILAMENT, engine.selection()["filaments"][0].get<std::string>().c_str(), 1) == SC_OK);
    const json        before = everything(engine);
    const std::string sliced = moves(slice_cube(engine));
    import(engine, write_zip(engine.folder.path / "a.zip", {{"0.json", process("0")}, {"z.json", process("z")}}));
    json after = everything(engine);
    after.erase("files");
    CHECK(differences(before, after) == NONE);
    CHECK(moves(slice_cube(engine)) == sliced);
}

TEST_CASE("A selected preset that is replaced keeps its values as changes", "[preset files]")
{
    Engine engine;
    REQUIRE(engine.set(PROCESS, "wall_loops", "3") == SC_OK);
    REQUIRE(save(engine, PROCESS, "Mine") == SC_OK);
    REQUIRE(engine.select(FILAMENT, X1C_PETG, 1) == SC_OK);
    REQUIRE(engine.set(FILAMENT, "filament_cost", {"12"}, 1) == SC_OK);
    REQUIRE(save(engine, FILAMENT, "Mine", 1) == SC_OK);
    REQUIRE(engine.set(PROCESS, "top_shell_layers", "8") == SC_OK); // not saved
    json before = everything(engine);

    json filament = json::parse(read_file(file_of(engine, FILAMENT, "Mine")));
    filament["filament_cost"] = {"99"};
    const fs::path path = write_zip(engine.folder.path / "a.zip", {{"p.json", process("Mine", {{"wall_loops", "7"}, {"top_shell_layers", "6"}})},
                                                                   {"f.json", filament.dump()}});
    import(engine, path, {{"processes", {"Mine"}}, {"filaments", {"Mine"}}});
    CHECK(engine.selection() == before["selection"]);
    CHECK(differences(before["process"]["values"], engine.settings(PROCESS)["values"]) == NONE);
    CHECK(differences(before["filaments"][1]["values"], engine.settings(FILAMENT, 1)["values"]) == NONE);
    CHECK(engine.settings(PROCESS)["changed"] == json({{"wall_loops", "7"}, {"top_shell_layers", "6"}}));
    CHECK(engine.settings(FILAMENT, 1)["changed"] == json({{"filament_cost", {"99"}}}));
    const std::string sliced = slice_cube(engine); // with what a person sees
    CHECK(used_setting(sliced, "wall_loops") == "3");
    CHECK(used_setting(sliced, "top_shell_layers") == "8");

    REQUIRE(engine.reset(PROCESS) == SC_OK);
    REQUIRE(engine.reset(FILAMENT, nullptr, 1) == SC_OK);
    CHECK(engine.settings(PROCESS)["values"]["wall_loops"] == "7");
    CHECK(engine.settings(FILAMENT, 1)["values"]["filament_cost"] == json({"99"}));
    CHECK(used_setting(slice_cube(engine), "wall_loops") == "7");

    // The same file again changes nothing.
    before = everything(engine);
    import(engine, path, {{"processes", {"Mine"}}, {"filaments", {"Mine"}}});
    CHECK(differences(before, everything(engine)) == NONE);
}

TEST_CASE("A selected printer can be replaced by one with more extruders", "[preset files]")
{
    Engine engine;
    write_own_printer(engine, "Workshop");
    engine.restart();
    REQUIRE(engine.select(PRINTER, "Workshop") == SC_OK);
    REQUIRE(engine.set(PRINTER, "printable_height", "190") == SC_OK);
    REQUIRE(engine.set(PRINTER, "use_relative_e_distances", "0") == SC_OK); // or it needs G-code for each layer

    json two = json::parse(read_file(user_folder(engine, PRINTER) / "base" / "Workshop.json"));
    two.update({{"nozzle_diameter", {"0.4", "0.6"}}, {"printer_extruder_id", {"1", "2"}}, {"extruder_type", {"Direct Drive", "Direct Drive"}},
                {"printer_extruder_variant", {"Direct Drive Standard", "Direct Drive Standard"}}, {"single_extruder_multi_material", "0"},
                {"extruder_offset", {"0x0", "0x0"}}, {"use_relative_e_distances", "0"}, {"printable_height", "300"}});
    import(engine, write_text(engine.folder.path / "two.json", two.dump()), {{"printers", {"Workshop"}}});
    CHECK(engine.selection()["printer"] == "Workshop");
    CHECK(engine.settings(PRINTER)["values"]["nozzle_diameter"].size() == 2);
    CHECK(engine.settings(PRINTER)["values"]["printable_height"] == "190");
    CHECK(engine.settings(PRINTER)["changed"]["printable_height"] == "300");
    CHECK(engine.selection()["filaments"].size() == 2); // one for each
    slice_cube(engine);
    engine.restart();
    REQUIRE(engine.select(PRINTER, "Workshop") == SC_OK);
    CHECK(engine.settings(PRINTER)["values"]["nozzle_diameter"] == json({"0.4", "0.6"}));
    slice_cube(engine);
}

// As when it is imported first and selected then
TEST_CASE("A selected printer can be replaced by another model", "[preset files]")
{
    json seen[2], saved[2];
    for (const bool while_selected : {false, true}) {
        Engine     engine;
        const auto import_printer = [&engine](const char *parent) {
            const json printer = {{"name", "Mine"}, {"version", "2.5.5.0"}, {"inherits", parent}, {"printer_settings_id", "Mine"}};
            import(engine, write_text(engine.folder.path / "Mine.json", printer.dump()), {{"printers", {"Mine"}}});
        };
        import_printer(while_selected ? X1C : A1_MINI);
        REQUIRE(engine.set(PROCESS, "enable_prime_tower", "1") == SC_OK);
        REQUIRE(engine.set(PROCESS, "wall_loops", "5") == SC_OK);
        REQUIRE(engine.select(FILAMENT, X1C_PETG, 1) == SC_OK);
        REQUIRE(engine.select(PRINTER, "Mine") == SC_OK);
        if (while_selected) {
            import_printer(A1_MINI);
            CHECK(engine.settings(PRINTER)["changed"].size() > 0);
        }
        REQUIRE(engine.reset(PRINTER) == SC_OK);
        seen[while_selected] = everything(engine);
        seen[while_selected].erase("files");
        CHECK(find(engine, PROCESS, engine.selection()["process"])["compatible"] == true);

        Project        project(engine, {model("20mm_cube.obj")});
        const fs::path file = engine.folder.path / "project.3mf";
        REQUIRE(sc_project_export_3mf(project.handle, file.c_str(), nullptr, engine.error.out()) == SC_OK);
        saved[while_selected] = json::parse(read_zip_entry(file, "Metadata/project_settings.config"));
        // The tower was placed for the size of the old plate, which was a changed setting until the reset. Slicing moves it.
        saved[while_selected].erase("wipe_tower_x");
        saved[while_selected].erase("wipe_tower_y");
        slice_cube(engine);
    }
    CHECK(differences(seen[false], seen[true]) == NONE);
    CHECK(differences(saved[false], saved[true]) == NONE);
}

// --- Parents ---------------------------------------------------------------------------------------------------------

TEST_CASE("Presets that are based on each other", "[preset files]")
{
    Engine engine;
    json   root = engine.settings(FILAMENT)["values"];
    root["filament_extruder_variant"] = {"Direct Drive Standard", "Direct Drive High Flow"};
    root.update({{"name", "Root"}, {"version", "2.5.5.0"}, {"inherits", ""}, {"filament_settings_id", {"Root"}}, {"filament_cost", {"33"}}});
    const auto child = [](const std::string &name, const std::string &parent, const json &settings) {
        json text = {{"name", name}, {"version", "2.5.5.0"}, {"inherits", parent}, {"filament_settings_id", {name}}};
        text.update(settings);
        return text.dump();
    };
    const Entries  files = {{"c.json", child("Grandchild", "Child", {{"filament_density", {"1.3"}}})},
                            {"b.json", child("Child", "Root", {{"nozzle_temperature", {"213", "213"}}})},
                            {"a.json", root.dump()}};
    const fs::path path  = write_zip(engine.folder.path / "a.orca_filament", files);
    CHECK(names_in(look(engine, path)) == std::vector<std::string>{"Root", "Child", "Grandchild"});
    for (const json &preset : import(engine, path))
        CHECK(preset["imported"] == true);
    for (int run = 0; run < 2; ++run) {
        REQUIRE(engine.select(PRINTER, X1C) == SC_OK);
        REQUIRE(engine.select(FILAMENT, "Grandchild") == SC_OK);
        const json values = engine.settings(FILAMENT)["values"];
        CHECK(values["filament_cost"] == json({"33"}));
        CHECK(values["nozzle_temperature"] == json({"213", "213"}));
        CHECK(values["filament_density"] == json({"1.3"}));
        CHECK(find(engine, FILAMENT, "Root")["parent"] == nullptr);
        engine.restart();
    }
    REQUIRE(engine.select(PRINTER, X1C) == SC_OK);

    SECTION("the parent can be replaced, and the others get its values")
    {
        root["filament_cost"] = {"44"};
        import(engine, write_text(engine.folder.path / "root.json", root.dump()), {{"filaments", {"Root"}}});
        REQUIRE(engine.select(FILAMENT, "Grandchild") == SC_OK);
        CHECK(engine.settings(FILAMENT)["values"]["filament_cost"] == json({"44"}));
    }
    SECTION("the parent that is kept counts")
    {
        root["filament_cost"] = {"44"};
        const fs::path again  = write_zip(engine.folder.path / "b.zip", {{"d.json", child("Another", "Root", json::object())}, {"a.json", root.dump()}});
        import(engine, again);
        REQUIRE(engine.select(FILAMENT, "Another") == SC_OK);
        CHECK(engine.settings(FILAMENT)["values"]["filament_cost"] == json({"33"}));
        import(engine, again, {{"filaments", {"Root"}}});
        REQUIRE(engine.select(FILAMENT, X1C_PLA) == SC_OK);
        REQUIRE(engine.select(FILAMENT, "Another") == SC_OK);
        CHECK(engine.settings(FILAMENT)["values"]["filament_cost"] == json({"44"}));
    }
    SECTION("none can be based on itself")
    {
        const json before = everything(engine);
        const auto refused = [&](const Entries &entries, size_t count) {
            const fs::path circle = engine.folder.path / fs::unique_path("%%%%.zip");
            write_zip(circle, entries);
            size_t found = 0;
            for (const json &preset : import(engine, circle, {{"filaments", {"Root", "Child", "Grandchild"}}})) {
                CHECK(preset["imported"] == false);
                found += preset["problem"] == "This preset is based on itself.";
            }
            CHECK(found == count);
        };
        refused({{"a.json", child("Root", "Grandchild", json::object())}}, 1); // through those that are here
        refused({{"a.json", child("A", "B", json::object())}, {"b.json", child("B", "A", json::object())}}, 2);
        refused({{"a.json", child("A", "A", json::object())}}, 1);
        CHECK(differences(before, everything(engine)) == NONE);
    }
}

TEST_CASE("A missing vendor is installed", "[preset files]")
{
    static constexpr const char *MINI = "Prusa MINI 0.4 nozzle";
    Engine     engine;
    const json printer = {{"name", "My MINI"}, {"version", "2.5.5.0"}, {"inherits", MINI}, {"printer_settings_id", "My MINI"},
                          {"printable_height", "150"}, {"machine_start_gcode", "G28\n"}, {"machine_end_gcode", ""}};
    json child = printer;
    child.update({{"name", "My other MINI"}, {"printer_settings_id", "My other MINI"}, {"inherits", "My MINI"}});
    const fs::path path = write_zip(engine.folder.path / "a.orca_printer",
                                    {{"printer/My MINI.json", printer.dump()}, {"printer/My other MINI.json", child.dump()}, {"process/P.json", process("P")},
                                     {"process/Lost.json", process("Lost", json::object(), "0.20mm Nobody's")}});
    REQUIRE(engine.set(PROCESS, "wall_loops", "5") == SC_OK);
    const json before    = everything(engine);
    const auto installed = [&engine] {
        for (const json &vendor : engine.json([&](char **out, sc_error *e) { return sc_vendors_json(engine.handle, out, e); }))
            if (vendor["id"] == "Prusa")
                return vendor["installed"].get<bool>();
        return false;
    };
    const json looked = look(engine, path);
    for (const char *name : {"My MINI", "My other MINI"}) {
        CHECK(entry(looked, name)["vendor"] == "Prusa");
        CHECK(entry(looked, name)["problem"] == nullptr);
        CHECK(entry(looked, name)["gcode"] == json({"machine_start_gcode"}));
    }
    CHECK(entry(looked, "P")["vendor"] == nullptr);
    CHECK(entry(looked, "Lost")["problem"] == "There is no preset named \"0.20mm Nobody's\", on which this one is based.");
    CHECK_FALSE(installed());
    CHECK(differences(before, everything(engine)) == NONE);

    const json imported = import(engine, path);
    CHECK(installed());
    CHECK(entry(imported, "My MINI")["imported"] == true);
    CHECK(entry(imported, "My other MINI")["imported"] == true);
    CHECK(entry(imported, "My MINI")["vendor"] == "Prusa"); // that was installed
    CHECK(entry(look(engine, path), "My MINI")["vendor"] == nullptr);
    CHECK(entry(imported, "P")["imported"] == true);
    CHECK(entry(imported, "Lost")["imported"] == false);
    CHECK(engine.settings(PROCESS)["changed"] == before["process"]["changed"]);
    engine.restart();
    REQUIRE(engine.select(PRINTER, "My other MINI") == SC_OK);
    CHECK(engine.settings(PRINTER)["values"]["printable_height"] == "150");
    CHECK(find(engine, PRINTER, "My other MINI")["model"] == "Prusa MINI");
    slice_cube(engine);
}

TEST_CASE("Presets can be imported before anything is installed", "[preset files]")
{
    const TempFolder  folder;
    const std::string data = (folder.path / "data").string(), temp = (folder.path / "temp").string();
    const json        printer = {{"name", "Mine"}, {"version", "2.5.5.0"}, {"inherits", X1C}, {"printer_settings_id", "Mine"}};
    const fs::path    path    = write_zip(folder.path / "a.zip", {{"P.json", process("P", {{"wall_loops", "5"}})}, {"Mine.json", printer.dump()}});
    sc_engine_options options = {RESOURCES_DIR, data.c_str(), temp.c_str()};
    ErrorInfo         error;
    sc_engine        *engine = nullptr;
    REQUIRE(sc_engine_create(&options, &engine, error.out()) == SC_OK);
    char *out = nullptr;
    CHECK(sc_presets_import(engine, path.c_str(), nullptr, &out, error.out()) == SC_OK);
    REQUIRE(out != nullptr);
    for (const json &preset : json::parse(out)["presets"])
        CHECK(preset["imported"] == true);
    sc_string_free(out);
    REQUIRE(sc_preset_select(engine, PRINTER, 0, "Mine", error.out()) == SC_OK);
    REQUIRE(sc_selection_json(engine, &out, error.out()) == SC_OK);
    CHECK(json::parse(out)["process"] == STANDARD); // the usual one, as without the import
    sc_string_free(out);
    CHECK(sc_preset_select(engine, PROCESS, 0, "P", error.out()) == SC_OK);
    sc_engine_destroy(engine);
}

// --- Hostile and damaged files ---------------------------------------------------------------------------------------

// Nothing may change, and nothing may be left behind. Returns the message.
static std::string check_refused(Engine &engine, const fs::path &path, sc_status expected)
{
    CAPTURE(path.filename().string());
    const json before = everything(engine);
    char      *out    = nullptr;
    CHECK(sc_presets_file_json(engine.handle, path.c_str(), &out, engine.error.out()) == expected);
    CHECK(out == nullptr);
    CHECK_FALSE(engine.error.message().empty());
    CHECK(try_import(engine, path) == expected);
    const std::string message = engine.error.message();
    CHECK(differences(before, everything(engine)) == NONE);
    CHECK_FALSE(left_something(engine));
    return message;
}

// The only preset of the file, which must not be imported.
static std::string problem_of(Engine &engine, const fs::path &path)
{
    const json before = everything(engine);
    const json looked = look(engine, path);
    const json result = import(engine, path);
    REQUIRE(result.size() == 1);
    CHECK(looked[0]["problem"] == result[0]["problem"]);
    CHECK(result[0]["imported"] == false);
    CHECK(differences(before, everything(engine)) == NONE);
    CHECK_FALSE(left_something(engine));
    return result[0]["problem"].is_null() ? "" : result[0]["problem"];
}

TEST_CASE("Files that cannot be read are refused", "[preset files]")
{
    Engine            engine;
    const fs::path    folder = engine.folder.path / "files";
    fs::create_directories(folder);
    REQUIRE(save(engine, PROCESS, "Mine") == SC_OK);
    const fs::path    good  = write_zip(folder / "good.zip", {{"P.json", process("P", {{"notes", std::string(5000, 'x')}})}});
    const std::string bytes = read_file(good);

    check_refused(engine, folder / "missing.zip", SC_FILE_ERROR);
    check_refused(engine, folder, SC_FILE_ERROR);
    check_refused(engine, write_text(folder / "empty.zip", ""), SC_FILE_ERROR);
    check_refused(engine, write_text(folder / "empty.json", ""), SC_FILE_ERROR);
    check_refused(engine, write_text(folder / "text.orca_printer", "This is not an archive."), SC_FILE_ERROR);
    check_refused(engine, write_text(folder / "text.json", "This is not JSON."), SC_FILE_ERROR);
    check_refused(engine, write_text(folder / "cut.zip", bytes.substr(0, bytes.size() / 2)), SC_FILE_ERROR);
    check_refused(engine, write_text(folder / "cut.json", process("P").substr(0, 50)), SC_FILE_ERROR);
    check_refused(engine, write_text(folder / "latin.json", "{\"name\": \"\xe9\", \"print_settings_id\": \"\"}"), SC_FILE_ERROR);
    std::string damaged = bytes;
    damaged[60] ^= 0x55; // in the compressed text
    check_refused(engine, write_text(folder / "damaged.zip", damaged), SC_FILE_ERROR);
    check_refused(engine, write_text(folder / "other.stl", bytes), SC_UNSUPPORTED);
    check_refused(engine, write_text(folder / "other.json", R"({"name": "my-app", "version": "1.0.0"})"), SC_UNSUPPORTED);
    check_refused(engine, write_text(folder / "list.json", "[1, 2, 3]"), SC_UNSUPPORTED);
    check_refused(engine, write_zip(folder / "nothing.zip", {}), SC_UNSUPPORTED);
    check_refused(engine, write_zip(folder / "others.zip", {{"readme.txt", "Hello"}, {"bundle_structure.json", "{}"}, {"__MACOSX/P.json", process("P")},
                                                            {"._P.json", "x"}}), SC_UNSUPPORTED);
    check_refused(engine, write_text(folder / "deep.json", "{\"print_settings_id\": " + std::string(1000000, '[')), SC_FILE_ERROR);
    check_refused(engine, write_text(folder / "deep and whole.json", "{\"print_settings_id\": " + std::string(500000, '[') + std::string(500000, ']') + "}"),
                  SC_FILE_ERROR);

    // Too much of everything.
    const std::string large(3 << 20, ' ');
    check_refused(engine, write_text(folder / "large.json", process("P") + large), SC_FILE_ERROR);
    check_refused(engine, write_zip(folder / "large.zip", {{"P.json", process("P") + large}}), SC_FILE_ERROR);
    Entries many, heavy;
    for (int i = 0; i < 1001; ++i)
        many.emplace_back(std::to_string(i) + ".json", "{}");
    for (int i = 0; i < 20; ++i)
        heavy.emplace_back(std::to_string(i) + ".json", large.substr(0, 1 << 20));
    check_refused(engine, write_zip(folder / "many.zip", many), SC_FILE_ERROR);
    CHECK(check_refused(engine, write_zip(folder / "heavy.zip", heavy), SC_FILE_ERROR) == "This file is too large for a file with presets.");
}

TEST_CASE("No file gets out of its folder", "[preset files]")
{
    Engine engine;
    const json before  = everything(engine);
    const auto escaped = [&engine] { // in the folder of this engine, and where the names lead
        std::vector<std::string> files;
        const auto               add = [&files](const fs::path &path) {
            if (path.filename().string().find("evil") != std::string::npos)
                files.push_back(path.string());
        };
        for (const fs::directory_entry &item : fs::recursive_directory_iterator(engine.folder.path))
            add(item.path());
        for (fs::path folder : {engine.folder.path.parent_path(), engine.folder.path.parent_path().parent_path(), fs::path("/tmp")})
            for (const fs::directory_entry &item : fs::directory_iterator(folder))
                add(item.path());
        return files;
    };
    const std::vector<std::string> others = escaped(); // of somebody else
    // Where an entry says that it belongs makes no difference.
    const fs::path path = write_zip(engine.folder.path / "a.orca_printer", {{"../../../../evil1.json", process("Good 1")},
                                                                            {"process\\..\\..\\..\\evil2.json", process("Good 2")},
                                                                            {"_tmp/evil3.json", process("Good 3")},
                                                                            {"bundle_structure.json", R"({"bundle_id": "../../../evil4", "process_config": ["../evil5"]})"}});
    std::string bytes = read_file(path);
    for (size_t at; (at = bytes.find("_tmp/evil3")) != std::string::npos;)
        bytes[at] = '/'; // miniz does not write such a name
    write_text(path, bytes);
    CHECK(names_of_files(read_zip(path))[2] == "/tmp/evil3.json");
    CHECK(names_in(import(engine, path)) == std::vector<std::string>{"Good 1", "Good 2", "Good 3"});
    for (const char *name : {"Good 1", "Good 2", "Good 3"})
        CHECK(fs::exists(file_of(engine, PROCESS, name)));
    CHECK(everything(engine)["files"].size() == (before.contains("files") ? before["files"].size() : 0) + 6);
    // What a preset calls itself is checked.
    for (const char *name : {"../evil", "../../../../evil", "..\\evil", "/tmp/evil", "evil/a", "evil\n", "evil:", "", " evil", "evil.json", "CON"}) {
        CAPTURE(name);
        CHECK(problem_of(engine, write_text(engine.folder.path / "b.json", process(name))) != "");
    }
    CHECK(problem_of(engine, write_text(engine.folder.path / "b.json", process(std::string(300, 'x')))) == "The name is too long.");
    CHECK(problem_of(engine, write_text(engine.folder.path / "b.json", process(STANDARD))) == "Overwriting a system profile is not allowed.");
    CHECK(escaped() == others);
}

TEST_CASE("Presets that cannot be used say why", "[preset files]")
{
    Engine     engine;
    const auto problem = [&](const json &settings) { return problem_of(engine, write_text(engine.folder.path / "a.json", settings.dump())); };
    json       good    = json::parse(process("P"));
    const auto with    = [&good](const json &changes) {
        json settings = good;
        settings.update(changes);
        return settings;
    };
    CHECK(problem(with({{"inherits", "Nobody's"}})) == "There is no preset named \"Nobody's\", on which this one is based.");
    CHECK(problem(with({{"inherits", X1C_PLA}})) != ""); // of another kind
    CHECK(problem(with({{"version", nullptr}})) == "This preset is damaged.");
    CHECK(problem(with({{"version", "new"}})) == "This preset is damaged.");
    CHECK(problem(with({{"layer_height", "abc"}})) == "This preset is damaged."); // as in the desktop app
    CHECK(problem(with({{"inherits", {STANDARD}}})) == "This preset is damaged.");
    CHECK(problem(with({{"print_extruder_id", std::vector<std::string>(10000, "1")}})) == "This preset is damaged.");
    CHECK(problem(with({{"print_extruder_id", std::string(100000, ',')}})) == "This preset is damaged.");
    const json printer = {{"name", "P"}, {"version", "2.5.5.0"}, {"inherits", X1C}, {"printer_settings_id", "P"}};
    json       other   = printer;
    other["nozzle_diameter"] = std::vector<std::string>(5000, "0.4");
    CHECK(problem(other) == "This preset is damaged.");
    for (const json &nozzles : {json::array(), json({"0"}), json({"-0.4"})}) {
        other["nozzle_diameter"] = nozzles;
        CHECK(problem(other) == "This preset is damaged.");
    }
    other.erase("nozzle_diameter");
    other["printer_technology"] = "SLA";
    CHECK(problem(other) == "This preset is for a printer that prints with resin.");

    // One of them does not stop the others.
    const fs::path path = write_zip(engine.folder.path / "a.zip", {{"a.json", process("Good", {{"wall_loops", "5"}})}, {"b.json", "damaged"},
                                                                   {"c\xff.json", "{}"}, {"d.json", process("Twice")}, {"e.json", process("Twice", {{"wall_loops", "5"}})},
                                                                   {"f.json", process("good")}, {"g.json", process("Lost", json::object(), "Nobody's")},
                                                                   {"h.json", process("Child of the lost", json::object(), "Lost")}});
    const json imported = import(engine, path);
    CHECK(imported.size() == 8);
    CHECK(entry(imported, "Good")["imported"] == true);
    CHECK(entry(imported, "b")["kind"] == nullptr);
    CHECK(entry(imported, "b")["problem"] == "This preset is damaged.");
    size_t count = 0;
    for (const json &preset : imported)
        count += preset["imported"].get<bool>();
    CHECK(count == 2);
    CHECK(entry(imported, "Child of the lost")["problem"] == "There is no preset named \"Lost\", on which this one is based.");
    CHECK_FALSE(left_something(engine));
    engine.restart();
    REQUIRE(engine.select(PRINTER, X1C) == SC_OK);
    CHECK_FALSE(find(engine, PROCESS, "Good").is_null());
    REQUIRE(engine.select(PROCESS, "Twice") == SC_OK);
    CHECK(engine.settings(PROCESS)["values"]["wall_loops"] == "2"); // the first one
}

TEST_CASE("Values that make no sense become the usual ones", "[preset files]")
{
    Engine engine;
    const std::string deep = std::string(300, '(') + "1==1" + std::string(300, ')');
    const json usual       = engine.settings(PROCESS)["values"];
    const fs::path path = write_text(engine.folder.path / "P.json",
                                     process("P", {{"wall_loops", "-5"}, {"layer_height", 7}, {"outer_wall_speed", {1, 2}}, {"seam_position", "moon"},
                                                   {"sparse_infill_density", {{"a", 1}}}, {"enable_support", nullptr}, {"top_shell_layers", "6"},
                                                   {"print_flow_ratio", "99"}, {"setting_of_tomorrow", "1"},
                                                   {"compatible_printers", json::array()}, {"compatible_printers_condition", GENERATE_COPY(json(deep), json({deep}))}}));
    const json imported = import(engine, path);
    INFO(imported.dump());
    REQUIRE(imported[0]["imported"] == true);
    std::set<std::string> warned;
    for (const json &warning : imported[0]["warnings"])
        warned.insert(warning["setting"].is_null() ? "" : warning["setting"].get<std::string>());
    CHECK(warned == std::set<std::string>{"", "compatible_printers_condition", "enable_support", "layer_height", "outer_wall_speed", "print_flow_ratio",
                                          "seam_position", "sparse_infill_density", "wall_loops"});
    for (int run = 0; run < 2; ++run) {
        REQUIRE(engine.select(PRINTER, X1C) == SC_OK);
        REQUIRE(engine.select(PROCESS, "P") == SC_OK);
        const json values = engine.settings(PROCESS)["values"];
        for (const char *key : {"wall_loops", "layer_height", "outer_wall_speed", "seam_position", "sparse_infill_density", "enable_support", "print_flow_ratio"}) {
            CAPTURE(key);
            CHECK(values[key] == usual[key]);
        }
        CHECK(values["top_shell_layers"] == "6");
        CHECK(used_setting(slice_cube(engine), "top_shell_layers") == "6");
        engine.restart();
    }
}

// The engine uses them to find the values for a nozzle.
TEST_CASE("Numbers of nozzles that make no sense do no harm", "[preset files]")
{
    const json ids = GENERATE(json::array(), json({"0"}), json({"7000000"}), json({"1", "1", "1"}), json({"x"}));
    const bool stands_alone = GENERATE(true, false);
    CAPTURE(ids.dump(), stands_alone);
    Engine engine;
    json   printer = {{"inherits", X1C}};
    if (stands_alone) {
        printer = engine.settings(PRINTER)["values"];
        printer.update({{"inherits", ""}, {"printer_model", "Workshop"}, {"printer_variant", "0.4"}});
    }
    printer.update({{"name", "Mine"}, {"version", "2.5.5.0"}, {"printer_settings_id", "Mine"}, {"printer_extruder_id", ids}});
    const fs::path path = write_zip(engine.folder.path / "a.zip",
                                    {{"a.json", printer.dump()},
                                     {"b.json", process("P", {{"print_extruder_id", ids}, {"print_extruder_variant", {"Direct Drive Standard"}}},
                                                        stands_alone ? "" : STANDARD)}});
    const json imported = import(engine, path);
    for (int run = 0; run < 2; ++run) {
        const bool usable = entry(imported, "Mine")["imported"];
        CHECK(find(engine, PRINTER, "Mine").is_null() == !usable);
        REQUIRE(engine.select(PRINTER, usable ? "Mine" : X1C) == SC_OK);
        if (entry(imported, "P")["imported"] == true)
            REQUIRE(engine.select(PROCESS, "P") == SC_OK);
        REQUIRE(engine.set(PRINTER, "use_relative_e_distances", "0") == SC_OK);
        slice_cube(engine);
        engine.restart();
    }
}

TEST_CASE("Imported G-code is reported", "[preset files]")
{
    Engine engine;
    const std::string usual = engine.settings(PRINTER)["values"]["machine_start_gcode"];
    const fs::path path = write_zip(engine.folder.path / "a.zip",
        {{"a.json", json({{"name", "Printer"}, {"version", "2.5.5.0"}, {"inherits", X1C}, {"printer_settings_id", ""}, {"machine_start_gcode", usual},
                          {"machine_end_gcode", "M104 S300"}, {"layer_change_gcode", ""}}).dump()},
         {"b.json", json({{"name", "Filament"}, {"version", "2.5.5.0"}, {"inherits", X1C_PLA}, {"filament_settings_id", {""}}, {"filament_start_gcode", {"M109 S300"}}}).dump()},
         {"c.json", process("Process", {{"process_change_extrusion_role_gcode", "M1"}})},
         {"d.json", process("Child", json::object(), "Process")}});
    const json looked = look(engine, path);
    CHECK(entry(looked, "Printer")["gcode"] == json({"layer_change_gcode", "machine_end_gcode"}));
    CHECK(entry(looked, "Filament")["gcode"] == json({"filament_start_gcode"}));
    CHECK(entry(looked, "Process")["gcode"] == json({"process_change_extrusion_role_gcode"}));
    CHECK(entry(looked, "Child")["gcode"] == json::array()); // the one it is based on has it
}

TEST_CASE("A failed import changes nothing", "[preset files]")
{
    Engine engine;
    REQUIRE(save(engine, PROCESS, "Mine") == SC_OK);
    REQUIRE(save(engine, FILAMENT, "Mine") == SC_OK);
    REQUIRE(engine.set(PROCESS, "wall_loops", "6") == SC_OK);
    json filament = json::parse(read_file(file_of(engine, FILAMENT, "Mine")));
    filament["filament_cost"] = {"99"};
    const fs::path path = write_zip(engine.folder.path / "a.zip", {{"f.json", filament.dump()}, {"n.json", process("New")}, {"p.json", process("Mine", {{"wall_loops", "7"}})}});
    const json     all  = {{"filaments", {"Mine"}}, {"processes", {"Mine"}}};
    const json     before = everything(engine);

    SECTION("no space")
    {
        const FullDisk full;
        CHECK(try_import(engine, path, all) == SC_FILE_ERROR);
    }
    SECTION("the second folder is read-only, when the first one has the new files already")
    {
        fs::permissions(user_folder(engine, PROCESS), fs::owner_read | fs::owner_exe);
        CHECK(try_import(engine, path, all) == SC_FILE_ERROR);
        fs::permissions(user_folder(engine, PROCESS), fs::owner_all);
    }
    SECTION("there is no folder for temporary files")
    {
        fs::remove_all(engine.folder.path / "temp");
        write_text(engine.folder.path / "temp", "a file");
        CHECK(try_import(engine, path, all) == SC_FILE_ERROR);
        fs::remove(engine.folder.path / "temp");
        fs::create_directories(engine.folder.path / "temp");
    }
    CHECK(differences(before, everything(engine)) == NONE);
    CHECK(find(engine, PROCESS, "New").is_null());
    CHECK_FALSE(left_something(engine));
    import(engine, path, all);
    CHECK_FALSE(find(engine, PROCESS, "New").is_null());
}

TEST_CASE("An import that the end of the app interrupts is undone at the next start", "[preset files]")
{
    Engine engine;
    REQUIRE(save(engine, PROCESS, "Mine") == SC_OK);
    REQUIRE(save(engine, FILAMENT, "Mine") == SC_OK);
    const auto start = [&] {
        engine.restart();
        REQUIRE(engine.select(PRINTER, X1C) == SC_OK);
        REQUIRE(engine.select(PROCESS, "Mine") == SC_OK);
        REQUIRE(engine.select(FILAMENT, "Mine") == SC_OK);
    };
    start();
    const json     before = everything(engine);
    const fs::path mine = file_of(engine, PROCESS, "Mine"), other = file_of(engine, FILAMENT, "Mine"), added = file_of(engine, PROCESS, "New");
    const fs::path staged = engine.folder.path / "temp" / "staged.json";
    const auto     stage = [&] {
        write_text(staged, "{}");
        return staged;
    };
    auto *changes = new core::FileChanges; // never destroyed, as when the app is killed
    SECTION("before anything happened") {}
    SECTION("when the old file is away")
    {
        changes->take(mine);
        CHECK_FALSE(fs::exists(mine));
    }
    SECTION("with new files")
    {
        changes->put(stage(), mine);
        changes->put(stage(), added);
        changes->take(other);
        CHECK(read_file(mine) == "{}");
        CHECK((fs::exists(added) && !fs::exists(other)));
        SECTION("and once more while it is undone")
        {
            // The first old file is back, and the list is still there.
            fs::path folder;
            for (const fs::directory_entry &entry : fs::directory_iterator(engine.folder.path / "data"))
                if (entry.path().filename().string().rfind("unfinished-", 0) == 0)
                    folder = entry.path();
            fs::rename(folder / "0", mine);
        }
    }
    SECTION("with a file that is replaced twice, and a new one that is replaced")
    {
        for (const fs::path &file : {mine, mine, added, added})
            changes->put(stage(), file);
    }
    fs::remove_all(engine.folder.path / "temp"); // iOS may do that while the app is not running
    start();
    CHECK(differences(before, everything(engine)) == NONE);
    CHECK_FALSE(left_something(engine));
}

TEST_CASE("A change of files that was finished stays", "[preset files]")
{
    Engine engine;
    REQUIRE(save(engine, PROCESS, "Mine") == SC_OK);
    REQUIRE(engine.select(PROCESS, STANDARD) == SC_OK);
    auto *changes = new core::FileChanges;
    changes->take(file_of(engine, PROCESS, "Mine"));
    changes->finish(); // killed before the rest is cleaned up
    CHECK(left_something(engine));
    engine.restart();
    CHECK(find(engine, PROCESS, "Mine").is_null());
    CHECK_FALSE(left_something(engine));
}
