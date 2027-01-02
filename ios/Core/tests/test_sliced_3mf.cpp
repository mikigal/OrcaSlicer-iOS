// The sliced plate as a 3MF, which printers take.
#include "../src/engine.hpp"
#include "../src/picture.hpp"
#include "image.hpp"
#include "parts.hpp"
#include "support.hpp"

#include <libslic3r/Format/bbs_3mf.hpp>
#include <libslic3r/Model.hpp>
#include <libslic3r/PrintConfig.hpp>
#include <libslic3r/TriangleMesh.hpp>

#include <catch2/catch_approx.hpp>
#include <catch2/catch_test_macros.hpp>
#include <catch2/generators/catch_generators.hpp>

#include <boost/algorithm/string/case_conv.hpp>
#include <boost/algorithm/string/replace.hpp>
#include <boost/filesystem/operations.hpp>
#include <boost/property_tree/xml_parser.hpp>

#include <Eigen/Geometry>

#include <algorithm>
#include <csignal>
#include <fstream>
#include <map>
#include <set>
#include <sstream>

#include <sys/resource.h>

using Catch::Approx;
using nlohmann::json;
namespace fs = boost::filesystem;
namespace pt = boost::property_tree;

static constexpr const char *H2D = "Bambu Lab H2D 0.4 nozzle";
static constexpr const char *MK4 = "Prusa MK4 0.4 nozzle";
static constexpr const char *X1C_MATTE = "Bambu PLA Matte @BBL X1C";

static std::string output_of(const std::string &command)
{
    FILE *pipe = ::popen(command.c_str(), "r");
    REQUIRE(pipe != nullptr);
    std::string text;
    char        buffer[4096];
    while (const size_t count = std::fread(buffer, 1, sizeof(buffer), pipe))
        text.append(buffer, count);
    INFO(command);
    REQUIRE(::pclose(pipe) == 0);
    return text;
}

// What Metadata/slice_info.config says about the plate.
struct SliceInfo
{
    explicit SliceInfo(const fs::path &file)
    {
        std::istringstream text(read_zip_entry(file, "Metadata/slice_info.config"));
        pt::ptree          tree;
        pt::read_xml(text, tree);
        for (const auto &[name, node] : tree.get_child("config.plate")) {
            std::map<std::string, std::string> values;
            if (const auto attributes = node.get_child_optional("<xmlattr>"))
                for (const auto &[key, value] : *attributes)
                    values[key] = value.data();
            if (name == "metadata")
                plate[values["key"]] = values["value"];
            else if (name == "object")
                objects.push_back(values);
            else if (name == "filament")
                filaments.push_back(values);
        }
    }

    std::map<std::string, std::string>              plate;
    std::vector<std::map<std::string, std::string>> objects, filaments;
};

static std::vector<std::string> entries(const fs::path &file)
{
    std::istringstream       lines(output_of("/usr/bin/unzip -Z1 '" + file.string() + "'"));
    std::vector<std::string> names;
    for (std::string line; std::getline(lines, line);)
        names.push_back(line);
    return names;
}

static std::string read_entry(const fs::path &file, const std::string &name)
{
    return read_zip_entry(file, name == "[Content_Types].xml" ? "\\[Content_Types\\].xml" : name); // unzip takes patterns
}

static std::map<std::string, std::string> read_entries(const fs::path &file)
{
    std::map<std::string, std::string> found;
    for (const std::string &name : entries(file))
        found[name] = read_entry(file, name);
    return found;
}

static bool has_entry(const fs::path &file, const std::string &name)
{
    const std::vector<std::string> names = entries(file);
    return std::find(names.begin(), names.end(), name) != names.end();
}

static sc_status save(Slice &slice, const fs::path &path)
{
    return sc_result_export_3mf(slice.result, path.c_str(), slice.engine.error.out());
}

// Slices and writes the file.
static void finish(Slice &slice, const fs::path &path)
{
    INFO(slice.engine.error.message());
    REQUIRE(slice.started == SC_OK);
    const sc_status sliced = slice.wait();
    INFO(slice.engine.error.message());
    REQUIRE(sliced == SC_OK);
    const sc_status saved = save(slice, path);
    INFO(slice.engine.error.message());
    REQUIRE(saved == SC_OK);
}

static void choose(Engine &engine, const char *vendor, const char *printer)
{
    REQUIRE(sc_vendor_install(engine.handle, vendor, engine.error.out()) == SC_OK);
    REQUIRE(engine.select(SC_PRESET_PRINTER, printer) == SC_OK);
}

static size_t files_in(const fs::path &folder)
{
    return size_t(std::distance(fs::directory_iterator(folder), fs::directory_iterator()));
}

static sc_placement at(double x, double y)
{
    return {{x, y, 0}, {0, 0, 0}, {1, 1, 1}};
}

TEST_CASE("The sliced plate for a printer of Bambu Lab", "[sliced 3mf]")
{
    Engine engine;
    REQUIRE(engine.select(SC_PRESET_FILAMENT, X1C_MATTE, 1) == SC_OK);
    REQUIRE(engine.set(SC_PRESET_PROCESS, "sparse_infill_filament_id", "2") == SC_OK);
    REQUIRE(engine.set(SC_PRESET_PROCESS, "wall_loops", "3") == SC_OK);
    REQUIRE(sc_plate_type_select(engine.handle, "Textured PEI Plate", engine.error.out()) == SC_OK);
    Project project(engine, {model("20mm_cube.obj")});
    REQUIRE(project.add(model("pyramid.obj")) == SC_OK);
    REQUIRE(project.place(at(80, 120), 0) == SC_OK);
    REQUIRE(project.place(at(150, 120), 1) == SC_OK);
    Slice          slice(project);
    const fs::path path = engine.folder.path / "cube & pyramid.gcode.3mf";
    finish(slice, path);
    const json        summary = slice.summary();
    const std::string gcode   = slice.gcode();

    SECTION("has the G-code and its checksum")
    {
        CHECK((read_zip_entry(path, "Metadata/plate_1.gcode") == gcode));
        const fs::path plain = engine.folder.path / "plain.gcode";
        REQUIRE(sc_result_export_gcode(slice.result, plain.c_str(), engine.error.out()) == SC_OK);
        CHECK(read_zip_entry(path, "Metadata/plate_1.gcode.md5") ==
              boost::algorithm::to_upper_copy(output_of("/sbin/md5 -q '" + plain.string() + "'").substr(0, 32)));
        output_of("/usr/bin/unzip -tqq '" + path.string() + "'"); // every entry is whole
    }
    SECTION("has what the desktop app puts into it, and no models")
    {
        std::vector<std::string> names = entries(path);
        std::sort(names.begin(), names.end());
        CHECK(names == std::vector<std::string>{"3D/3dmodel.model", "Metadata/_rels/model_settings.config.rels", "Metadata/filament_sequence.json",
                                                "Metadata/model_settings.config", "Metadata/plate_1.gcode", "Metadata/plate_1.gcode.md5",
                                                "Metadata/plate_1.json", "Metadata/project_settings.config", "Metadata/slice_info.config",
                                                "[Content_Types].xml", "_rels/.rels"});
        CHECK(read_zip_entry(path, "3D/3dmodel.model").find("<vertex") == std::string::npos);
        CHECK(read_zip_entry(path, "Metadata/_rels/model_settings.config.rels").find("/Metadata/plate_1.gcode") != std::string::npos);
        CHECK(read_zip_entry(path, "Metadata/model_settings.config").find("key=\"gcode_file\" value=\"Metadata/plate_1.gcode\"") != std::string::npos);
    }
    SECTION("describes the slice")
    {
        const SliceInfo info(path);
        CHECK(info.plate.at("index") == "1");
        CHECK(info.plate.at("printer_model_id") == "BL-P001");
        CHECK(info.plate.at("nozzle_diameters") == "0.4");
        CHECK(info.plate.at("prediction") == std::to_string(summary["time"].get<int>()));
        CHECK(info.plate.at("outside") == "false");
        CHECK(info.plate.at("label_object_enabled") == "true");
        CHECK(info.plate.at("filament_maps") == "1 1");

        REQUIRE(info.filaments.size() == 2);
        double weight = 0;
        for (size_t slot = 0; slot < 2; ++slot) {
            const auto &filament = info.filaments[slot];
            CHECK(filament.at("id") == std::to_string(slot + 1));
            CHECK(filament.at("type") == "PLA");
            CHECK(filament.at("tray_info_idx") == (slot == 0 ? "GFA00" : "GFA01")); // Bambu Lab's names, which the printer knows
            CHECK(std::stod(filament.at("used_m")) == Approx(summary["filaments"][slot]["length"].get<double>() / 1000).epsilon(0.001));
            CHECK(std::stod(filament.at("used_g")) == Approx(summary["filaments"][slot]["weight"].get<double>()).epsilon(0.001));
            weight += std::stod(filament.at("used_g"));
        }
        CHECK(std::stod(info.plate.at("weight")) == Approx(weight).margin(0.02));

        // The numbers with which the printer skips an object.
        REQUIRE(info.objects.size() == 2);
        CHECK(info.objects[0].at("name") == "20mm_cube.obj");
        CHECK(info.objects[1].at("name") == "pyramid.obj");
        for (const auto &object : info.objects)
            CHECK(gcode.find("; start printing object, unique label id: " + object.at("identify_id") + "\n") != std::string::npos);
    }
    SECTION("describes the first layer")
    {
        const json layer = json::parse(read_zip_entry(path, "Metadata/plate_1.json"));
        CHECK(layer["bed_type"] == "textured_plate");
        CHECK(layer["filament_ids"] == json({0, 1}));
        CHECK(layer["filament_colors"].size() == 2);
        CHECK(layer["is_seq_print"] == false);
        CHECK(layer["nozzle_diameter"].get<double>() == Approx(0.4));
        REQUIRE(layer["bbox_objects"].size() == 3);
        CHECK(layer["bbox_objects"][0]["name"] == "20mm_cube.obj");
        const std::vector<double> cube = layer["bbox_objects"][0]["bbox"];
        CHECK(cube[0] == Approx(70).margin(1));
        CHECK(cube[3] == Approx(130).margin(1));
        CHECK(layer["bbox_objects"][2]["name"] == "wipe_tower");
    }
    SECTION("has the settings of the slice")
    {
        const json settings = saved_settings(path);
        CHECK(settings["printer_settings_id"] == X1C);
        CHECK(settings["filament_settings_id"] == json({X1C_PLA, X1C_MATTE}));
        CHECK(settings["wall_loops"] == "3");
        CHECK(settings["curr_bed_type"] == "Textured PEI Plate");
        CHECK(settings["different_settings_to_system"][0] == "sparse_infill_filament_id;wall_loops");
    }
    SECTION("can be read by the engine")
    {
        Slic3r::DynamicPrintConfig        config;
        Slic3r::ConfigSubstitutionContext substitutions(Slic3r::ForwardCompatibilitySubstitutionRule::Enable);
        Slic3r::Model                     model;
        Slic3r::PlateDataPtrs             plates;
        std::vector<Slic3r::Preset *>     presets;
        bool                              is_bbl = false, is_orca = false;
        Slic3r::Semver                    version;
        model.set_backup_path((engine.folder.path / "unpacked").string());
        REQUIRE(Slic3r::load_bbs_3mf(path.c_str(), &config, &substitutions, &model, &plates, &presets, &is_bbl, &is_orca, &version, nullptr,
                                     Slic3r::LoadStrategy::LoadModel | Slic3r::LoadStrategy::LoadConfig));
        CHECK(is_orca);
        CHECK(model.objects.empty());
        REQUIRE(plates.size() == 1);
        const Slic3r::PlateData &plate = *plates.front();
        CHECK((read_file(plate.gcode_file) == gcode));
        CHECK(std::stoi(plate.gcode_prediction) == summary["time"].get<int>());
        CHECK(plate.printer_model_id == "BL-P001");
        CHECK(plate.nozzle_diameters == "0.4");
        CHECK(plate.filament_maps == std::vector<int>{1, 1});
        CHECK(plate.is_label_object_enabled);
        CHECK_FALSE(plate.toolpath_outside);
        REQUIRE(plate.slice_filaments_info.size() == 2);
        for (size_t slot = 0; slot < 2; ++slot) {
            CHECK(plate.slice_filaments_info[slot].id == int(slot));
            CHECK(plate.slice_filaments_info[slot].type == "PLA");
            CHECK(plate.slice_filaments_info[slot].used_g == Approx(summary["filaments"][slot]["weight"].get<double>()).epsilon(0.001));
        }
        CHECK(config.opt_int("wall_loops") == 3);
        Slic3r::release_PlateData_list(plates);
    }
    SECTION("gives its settings back, but no models")
    {
        CHECK(project.add(path.string()) == SC_FILE_ERROR);
        CHECK(project.objects().size() == 2);
        const json selection = engine.selection(), loops = engine.settings(SC_PRESET_PROCESS)["values"]["wall_loops"];
        REQUIRE(engine.set(SC_PRESET_PROCESS, "wall_loops", "5") == SC_OK);
        REQUIRE(engine.select(SC_PRESET_FILAMENT, X1C_PETG) == SC_OK);
        engine.json([&](char **out, sc_error *error) { return sc_file_settings_apply(engine.handle, path.c_str(), out, error); });
        CHECK(engine.selection() == selection);
        CHECK(engine.settings(SC_PRESET_PROCESS)["values"]["wall_loops"] == loops);
    }
}

TEST_CASE("The file for a printer belongs to the slice", "[sliced 3mf]")
{
    Engine         engine;
    const fs::path first = engine.folder.path / "first.gcode.3mf", second = engine.folder.path / "second.gcode.3mf";
    auto           project = std::make_unique<Project>(engine, std::vector{model("20mm_cube.obj")});
    Slice          slice(*project);
    finish(slice, first);

    // Another printer and another plate, and a slice that replaces what the engine remembers.
    choose(engine, "Prusa", MK4);
    REQUIRE(sc_project_remove_object(project->handle, project->objects()[0]["id"], engine.error.out()) == SC_OK);
    REQUIRE(project->add(model("pyramid.obj")) == SC_OK);
    {
        Slice other(*project);
        REQUIRE(other.started == SC_OK);
        CHECK(save(slice, second) == SC_OK); // also while it runs
        CHECK((read_entries(first) == read_entries(second)));
        REQUIRE(other.wait() == SC_OK);
    }
    project.reset();
    CHECK(save(slice, second) == SC_OK);
    CHECK((read_entries(first) == read_entries(second)));
}

TEST_CASE("The file for a printer has the filaments of its objects", "[sliced 3mf][objects]")
{
    Engine engine;
    for (const int32_t slot : {1, 2, 3})
        REQUIRE(engine.select(SC_PRESET_FILAMENT, slot == 3 ? X1C_MATTE : X1C_PLA, slot) == SC_OK);
    Project project(engine, {model("20mm_cube.obj"), model("pyramid.obj")});
    add_box(model_of(project), ModelVolumeType::PARAMETER_MODIFIER, {30, 30, 10}, {0, 0, 5});
    REQUIRE(Settings(project, 0).filament(3) == SC_OK);
    REQUIRE(Settings(project, 0, 1).filament(1) == SC_OK);
    REQUIRE(project.place(at(80, 120), 0) == SC_OK);
    REQUIRE(project.place(at(150, 120), 1) == SC_OK);
    Slice          slice(project);
    const fs::path path = engine.folder.path / "plate.gcode.3mf";
    finish(slice, path);

    // The printer asks for these in its AMS. Nothing is printed with the third.
    const SliceInfo info(path);
    const json      summary = slice.summary();
    REQUIRE(info.filaments.size() == 3);
    REQUIRE(used_slots(summary) == std::vector<int>{0, 1, 3});
    for (size_t i = 0; i < 3; ++i) {
        CHECK(info.filaments[i].at("id") == std::vector<std::string>{"1", "2", "4"}[i]);
        CHECK(info.filaments[i].at("tray_info_idx") == (i == 2 ? "GFA01" : "GFA00"));
        CHECK(std::stod(info.filaments[i].at("used_g")) == Approx(summary["filaments"][i]["weight"].get<double>()).epsilon(0.001));
    }
    CHECK(json::parse(read_zip_entry(path, "Metadata/plate_1.json"))["filament_ids"] == json({0, 1, 3}));
}

TEST_CASE("The file for a printer with two extruders", "[sliced 3mf]")
{
    Engine engine(H2D);
    REQUIRE(engine.select(SC_PRESET_FILAMENT, "Bambu PETG Basic @BBL H2D 0.4 nozzle", 1) == SC_OK);
    REQUIRE(engine.set(SC_PRESET_PROCESS, "sparse_infill_filament_id", "2") == SC_OK);
    Project        project(engine, {model("20mm_cube.obj")});
    Slice          slice(project);
    const fs::path path = engine.folder.path / "cube.gcode.3mf";
    finish(slice, path);

    const json      summary = slice.summary();
    const SliceInfo info(path);
    CHECK(info.plate.at("printer_model_id") == "O1D");
    CHECK(info.plate.at("nozzle_diameters") == "0.4,0.4");
    CHECK(info.plate.at("nozzle_volume_type") == "0 0");
    // The engine gives each filament its own extruder. The project still has what was selected before, 1 for both.
    std::string maps = info.plate.at("filament_maps");
    CHECK((maps == "1 2" || maps == "2 1"));
    CHECK(maps == boost::algorithm::replace_all_copy(used_setting(slice.gcode(), "filament_map"), ",", " "));
    const std::string plate = read_zip_entry(path, "Metadata/model_settings.config");
    CHECK(plate.find("key=\"filament_map_mode\" value=\"Auto For Flush\"") != std::string::npos);
    CHECK(plate.find("key=\"filament_maps\" value=\"" + maps + "\"") != std::string::npos);
    REQUIRE(info.filaments.size() == 2);
    for (size_t slot = 0; slot < 2; ++slot) {
        CHECK(std::stoi(info.filaments[slot].at("group_id")) == maps[2 * slot] - '1');
        CHECK(std::stod(info.filaments[slot].at("used_g")) == Approx(summary["filaments"][slot]["weight"].get<double>()).epsilon(0.001));
    }
}

TEST_CASE("The file for a printer knows where the slice put the prime tower", "[sliced 3mf][tower]")
{
    Engine            engine("Bambu Lab A1 mini 0.2 nozzle");
    const std::string filament = engine.selection()["filaments"][0];
    for (int32_t slot = 1; slot < 4; ++slot)
        REQUIRE(engine.select(SC_PRESET_FILAMENT, filament.c_str(), slot) == SC_OK);
    for (const auto &[key, slot] : {std::pair("sparse_infill_filament_id", "2"), std::pair("internal_solid_filament_id", "3"), std::pair("top_surface_filament_id", "4")})
        REQUIRE(engine.set(SC_PRESET_PROCESS, key, slot) == SC_OK);
    Project        project(engine, {model("20mm_cube.obj")});
    Slice          slice(project);
    const fs::path path = engine.folder.path / "tower.gcode.3mf";
    finish(slice, path);

    const json        settings = saved_settings(path);
    const std::string gcode    = slice.gcode();
    for (const char *key : {"wipe_tower_x", "wipe_tower_y"}) {
        CAPTURE(key);
        CHECK(std::stod(settings[key][0].get<std::string>()) == Approx(std::stod(used_setting(gcode, key))).margin(0.001));
    }
}

TEST_CASE("The file for a printer of another vendor", "[sliced 3mf]")
{
    Engine engine;
    choose(engine, "Prusa", MK4);
    REQUIRE(engine.set(SC_PRESET_PRINTER, "use_3mf", "1") == SC_OK);
    Project project(engine, {model("20mm_cube.obj"), model("pyramid.obj")});
    REQUIRE(project.place(at(80, 100), 0) == SC_OK);
    REQUIRE(project.place(at(150, 100), 1) == SC_OK);
    Slice          slice(project);
    const fs::path path = engine.folder.path / "plate.gcode.3mf";
    finish(slice, path);

    CHECK((read_zip_entry(path, "Metadata/plate_1.gcode") == slice.gcode()));
    const SliceInfo info(path);
    REQUIRE(info.objects.size() == 2);
    // These printers know the objects by the names in the G-code.
    for (const auto &object : info.objects) {
        INFO(object.at("name"));
        CHECK(object.at("name").find("_copy_0") != std::string::npos);
        CHECK(slice.gcode().find(object.at("name")) != std::string::npos);
    }
    REQUIRE(info.filaments.size() == 1);
    CHECK(info.filaments[0].at("tray_info_idx") == saved_settings(path)["filament_ids"][0]);
}

TEST_CASE("The file for a printer has no secrets", "[sliced 3mf]")
{
    const std::map<std::string, std::string> secrets = {
        {"print_host", "192.0.2.71"},         {"print_host_webui", "http://192.0.2.72"}, {"printhost_apikey", "key-5f1c"},
        {"printhost_cafile", "/ca-5f1c.pem"}, {"printhost_user", "user-5f1c"},           {"printhost_password", "password-5f1c"},
        {"printhost_port", "port-5f1c"},      {"flashforge_serial_number", "serial-5f1c"},
    };
    Engine engine(nullptr);
    // As the presets of a person could have them one day.
    const fs::path preset = engine.folder.path / "data" / "system" / "BBL" / "machine" / (std::string(X1C) + ".json");
    json           stored = json::parse(read_file(preset));
    for (const auto &[key, value] : secrets)
        stored[key] = value;
    std::ofstream(preset.string()) << stored.dump(4);
    fs::remove(engine.folder.path / "data" / "system" / "BBL.opc"); // the engine's cache of these files
    sc_engine_destroy(engine.handle);
    const std::string data = (engine.folder.path / "data").string(), temp = (engine.folder.path / "temp").string();
    sc_engine_options options = {RESOURCES_DIR, data.c_str(), temp.c_str()};
    engine.handle             = nullptr;
    REQUIRE(sc_engine_create(&options, &engine.handle, engine.error.out()) == SC_OK);
    REQUIRE(engine.select(SC_PRESET_PRINTER, X1C) == SC_OK);
    for (const auto &[key, value] : secrets)
        REQUIRE(engine.handle->presets.printers.get_edited_preset().config.opt_string(key) == value);

    Project        project(engine, {model("20mm_cube.obj")});
    Slice          slice(project);
    const fs::path path = engine.folder.path / "cube.gcode.3mf";
    finish(slice, path);
    for (const auto &[entry, text] : read_entries(path)) {
        for (const auto &[key, value] : secrets) {
            INFO(entry << " " << key);
            CHECK(text.find(value) == std::string::npos);
        }
        for (const std::string &folder : {engine.folder.path.string(), std::string(MODELS_DIR), std::string(RESOURCES_DIR), std::string("/Users/")}) {
            INFO(entry << " " << folder);
            CHECK(text.find(folder) == std::string::npos);
        }
    }
}

TEST_CASE("G-code that cannot be printed does not go into a file for a printer", "[sliced 3mf]")
{
    Engine         engine;
    const fs::path path = engine.folder.path / "cube.gcode.3mf";
    const auto     is_blocked = [](const json &summary) {
        return std::any_of(summary["warnings"].begin(), summary["warnings"].end(), [](const json &warning) { return warning["blocking"] == true; });
    };
    const auto sliced = [&](Project &project) {
        auto slice = std::make_unique<Slice>(project);
        REQUIRE(slice->started == SC_OK);
        const sc_status status = slice->wait();
        INFO(engine.error.message());
        REQUIRE(status == SC_OK);
        return slice;
    };

    SECTION("it leaves the plate")
    {
        REQUIRE(engine.set(SC_PRESET_PROCESS, "skirt_loops", "2") == SC_OK);
        REQUIRE(engine.set(SC_PRESET_PROCESS, "skirt_distance", "10") == SC_OK);
        Project project(engine, {model("20mm_cube.obj")});
        REQUIRE(project.place(at(245, 128)) == SC_OK);
        const auto slice = sliced(project);
        CHECK(is_blocked(slice->summary()));
        CHECK(save(*slice, path) == SC_VALIDATION_ERROR);
        CHECK(engine.error.message().find("outside the area") != std::string::npos);
        CHECK_FALSE(slice->gcode().empty()); // the plain G-code can be saved as before
    }
    SECTION("the plate is not for this filament")
    {
        choose(engine, "Prusa", MK4);
        for (const char *key : {"hot_plate_temp", "hot_plate_temp_initial_layer", "cool_plate_temp", "cool_plate_temp_initial_layer",
                                "textured_plate_temp", "textured_plate_temp_initial_layer"})
            REQUIRE(engine.set(SC_PRESET_FILAMENT, key, json::array({"0"})) == SC_OK);
        Project    project(engine, {model("20mm_cube.obj")});
        const auto slice = sliced(project);
        CHECK(save(*slice, path) == SC_VALIDATION_ERROR);
        CHECK(engine.error.message() == "Filament 1 cannot be printed directly on the surface of this plate.");
    }
    SECTION("but the desktop app lets toolpaths run into each other")
    {
        Project project(engine, {model("20mm_cube.obj"), model("20mm_cube.obj")});
        REQUIRE(project.place(at(100, 128), 0) == SC_OK);
        REQUIRE(project.place(at(112, 128), 1) == SC_OK);
        const auto slice = sliced(project);
        CHECK(is_blocked(slice->summary()));
        CHECK(save(*slice, path) == SC_OK);
        return;
    }
    CHECK_FALSE(fs::exists(path));
}

TEST_CASE("Writing the file for a printer over an older one, and where it is not possible", "[sliced 3mf]")
{
    Engine         engine;
    const fs::path folder = engine.folder.path / "saved", path = folder / "Zażółć & co.gcode.3mf";
    fs::create_directories(folder);
    std::ofstream(path.string()) << "older file";
    {
        Project project(engine, {model("20mm_cube.obj")});
        Slice   slice(project);
        REQUIRE(slice.wait() == SC_OK);

        SECTION("the folder is missing")
        {
            CHECK(save(slice, engine.folder.path / "no-such-folder" / "cube.gcode.3mf") == SC_FILE_ERROR);
            CHECK((read_file(path) == "older file"));
        }
        SECTION("the folder is read-only")
        {
            fs::permissions(folder, fs::owner_read | fs::owner_exe);
            CHECK(save(slice, path) == SC_FILE_ERROR);
            fs::permissions(folder, fs::owner_all);
            CHECK((read_file(path) == "older file"));
        }
        SECTION("there is not enough space")
        {
            REQUIRE(save(slice, engine.folder.path / "whole.3mf") == SC_OK);
            const rlim_t size = fs::file_size(engine.folder.path / "whole.3mf");
            // As good as a full disk: writing fails after this many bytes.
            const auto before = std::signal(SIGXFSZ, SIG_IGN);
            rlimit     limit;
            REQUIRE(::getrlimit(RLIMIT_FSIZE, &limit) == 0);
            const rlim_t missing = GENERATE(rlim_t(1), rlim_t(20000)); // each run has a file of another size
            const rlimit small   = {size - missing, limit.rlim_max};
            ::setrlimit(RLIMIT_FSIZE, &small);
            const sc_status status = save(slice, path);
            ::setrlimit(RLIMIT_FSIZE, &limit);
            std::signal(SIGXFSZ, before);
            CHECK(status == SC_FILE_ERROR);
            CHECK((read_file(path) == "older file"));
        }
        SECTION("it replaces the file and leaves nothing else")
        {
            REQUIRE(save(slice, path) == SC_OK);
            CHECK((read_zip_entry(path, "Metadata/plate_1.gcode") == slice.gcode()));
        }
        SECTION("the system has deleted the temporary files")
        {
            for (const fs::directory_entry &file : fs::directory_iterator(engine.folder.path / "temp"))
                fs::remove(file.path());
            CHECK(save(slice, path) == SC_FILE_ERROR);
            CHECK((read_file(path) == "older file"));
        }
        CHECK(files_in(folder) == 1);
    }
    CHECK(files_in(engine.folder.path / "temp") == 0); // the slice has taken its own files with it
}

// Draws the plate as an app would: with the meshes it has read before, and what the core tells about each picture.
struct App
{
    struct Asked
    {
        sc_picture                     picture;
        std::vector<sc_picture_object> objects;
    };

    explicit App(Project &project)
    {
        for (const json &object : project.objects()) {
            sc_mesh mesh = {};
            REQUIRE(sc_project_object_mesh(project.handle, object["id"], &mesh, project.engine.error.out()) == SC_OK);
            const std::vector<double> numbers = object["matrix"];
            const Eigen::Matrix4d     back    = Eigen::Map<const Eigen::Matrix4d>(numbers.data()).inverse();
            for (size_t i = 0; i < mesh.vertex_count; ++i) {
                const float *v = mesh.positions + 3 * i;
                meshes[object["id"]].push_back(back * Eigen::Vector4d(v[0], v[1], v[2], 1));
            }
            sc_mesh_clear(&mesh);
        }
    }

    // Fills the box around each object, as seen from above.
    bool draw(const sc_picture &picture, uint8_t *rgba)
    {
        asked.push_back({picture, {picture.objects, picture.objects + picture.object_count}});
        if (missing.count(picture.view) > 0)
            return false;
        const double scale_x = picture.width / (picture.max_x - picture.min_x), scale_y = picture.height / (picture.max_y - picture.min_y);
        for (const sc_picture_object &object : asked.back().objects) {
            Eigen::AlignedBox2d box;
            for (const Eigen::Vector4d &corner : meshes.at(object.object_id)) {
                const Eigen::Vector4d p = Eigen::Map<const Eigen::Matrix4d>(object.matrix) * corner;
                box.extend(Eigen::Vector2d((p.x() - picture.min_x) * scale_x, (picture.max_y - p.y()) * scale_y));
            }
            for (int y = std::max(0, int(box.min().y())); y < std::min<int>(picture.height, int(box.max().y())); ++y)
                for (int x = std::max(0, int(box.min().x())); x < std::min<int>(picture.width, int(box.max().x())); ++x)
                    std::copy_n(object.color, 4, rgba + (size_t(y) * picture.width + x) * 4);
        }
        return true;
    }

    std::map<uint64_t, std::vector<Eigen::Vector4d>> meshes;
    std::set<sc_picture_view>                        missing;
    std::vector<Asked>                               asked;
    sc_picture_source source{this, [](void *app, const sc_picture *picture, uint8_t *rgba) { return static_cast<App *>(app)->draw(*picture, rgba); }};
};

TEST_CASE("The pictures in the file for a printer", "[sliced 3mf][pictures]")
{
    const char *printer = GENERATE(X1C, H2D); // a plate of 256 x 256 mm, and one of 350 x 320 mm
    Engine      engine(printer);
    Project     project(engine, {model("20mm_cube.obj"), model("20mm_cube.obj"), model("pyramid.obj")});
    REQUIRE(project.place(at(60, 80), 0) == SC_OK);
    REQUIRE(project.place(at(200, 180), 1) == SC_OK);
    REQUIRE(project.place(at(-100, 80), 2) == SC_OK); // is not printed
    App            app(project);
    const fs::path path    = engine.folder.path / "cubes.gcode.3mf";
    const auto     picture = [&](const char *name) { return Image(read_zip_entry(path, std::string("Metadata/") + name + ".png")); };

    SECTION("all of them, drawn before slicing")
    {
        Slice slice(project, &app.source);
        REQUIRE(app.asked.size() == 4);
        finish(slice, path);
        CHECK(app.asked.size() == 4);
        for (int view = 0; view < 4; ++view) {
            CHECK(app.asked[view].picture.view == view);
            CHECK(app.asked[view].picture.width == 512);
            CHECK(app.asked[view].picture.height == 512);
            REQUIRE(app.asked[view].objects.size() == 2);
            for (size_t i = 0; i < 2; ++i)
                CHECK(app.asked[view].objects[i].object_id == project.objects()[i]["id"]);
        }
        // All of the plate, in the middle.
        const sc_picture &top  = app.asked[SC_PICTURE_TOP].picture;
        const double      side = printer == H2D ? 350 : 256, depth = printer == H2D ? 320 : 256;
        CHECK(top.max_x - top.min_x == Approx(side));
        CHECK(top.max_y - top.min_y == Approx(side));
        CHECK(top.min_x == Approx(0).margin(1e-6));
        CHECK(top.min_y == Approx((depth - side) / 2).margin(1e-6));

        for (const char *name : {"plate_1", "plate_no_light_1", "top_1", "pick_1"})
            CHECK(picture(name).size == Dimensions(512, 512));
        CHECK(picture("plate_1_small").size == Dimensions(128, 128));
        const std::string plate = read_zip_entry(path, "Metadata/model_settings.config");
        for (const std::string name : {"plate_1.png", "plate_no_light_1.png", "top_1.png", "pick_1.png"})
            CHECK(plate.find(std::string("value=\"Metadata/") + name + "\"") != std::string::npos);

        // A program that looks up the object under a point finds its number in the G-code.
        const Image     pick = picture("pick_1"), seen = picture("top_1");
        const SliceInfo info(path);
        REQUIRE(info.objects.size() == 2);
        const double scale = 512 / side;
        const double middle[2][2] = {{60, 80}, {200, 180}};
        for (size_t i = 0; i < 2; ++i) {
            const int   x = int((middle[i][0] - top.min_x) * scale), y = int((top.max_y - middle[i][1]) * scale);
            const Color number = pick.at(x, y);
            CHECK(std::to_string(number[0] + 256 * number[1] + 65536 * number[2]) == info.objects[i].at("identify_id"));
            CHECK(number[3] == 255);
            CHECK(seen.at(x, y)[3] == 255);
            CHECK(slice.gcode().find("unique label id: " + info.objects[i].at("identify_id") + "\n") != std::string::npos);
        }
        CHECK(pick.at(256, 20) == Color{0, 0, 0, 0});
    }
    SECTION("only the view from the front")
    {
        app.missing = {SC_PICTURE_FRONT_FLAT, SC_PICTURE_TOP, SC_PICTURE_TOP_FLAT};
        Slice slice(project, &app.source);
        finish(slice, path);
        CHECK(has_entry(path, "Metadata/plate_1.png"));
        for (const char *name : {"plate_no_light_1.png", "top_1.png", "pick_1.png"}) {
            CHECK_FALSE(has_entry(path, std::string("Metadata/") + name));
            CHECK(read_zip_entry(path, "Metadata/model_settings.config").find(name) == std::string::npos);
        }
    }
    SECTION("the view from above, but not its numbers")
    {
        app.missing = {SC_PICTURE_TOP_FLAT};
        Slice slice(project, &app.source);
        finish(slice, path);
        CHECK(has_entry(path, "Metadata/top_1.png"));
        CHECK_FALSE(has_entry(path, "Metadata/pick_1.png"));
    }
}

TEST_CASE("Programs find the filament in the picture without light", "[sliced 3mf][pictures]")
{
    // Only the pictures, which need no slice.
    Slic3r::Model        model;
    Slic3r::ModelObject *object = model.add_object("cube", "", Slic3r::make_cube(10, 10, 10));
    object->add_instance();
    const int slot = GENERATE(0, 1, 2);
    object->config.set("extruder", slot + 1);
    Slic3r::DynamicPrintConfig config = Slic3r::DynamicPrintConfig::full_print_config();
    config.option<Slic3r::ConfigOptionStrings>("filament_colour")->values = {"#FF0000", "#00FF80", "#0000FF"};

    std::map<sc_picture_view, std::vector<uint8_t>> colours;
    const sc_picture_source source{&colours, [](void *context, const sc_picture *picture, uint8_t *) {
        const uint8_t *colour = picture->objects[0].color;
        (*static_cast<decltype(colours) *>(context))[picture->view] = {colour, colour + 4};
        return true;
    }};
    const core::PlatePictures pictures(&source, model, config, core::Shown::All);
    for (sc_picture_view view : {SC_PICTURE_FRONT, SC_PICTURE_FRONT_FLAT, SC_PICTURE_TOP})
        CHECK(pictures.draw(view, 8, 8).is_valid());

    std::vector<uint8_t> colour = std::vector<std::vector<uint8_t>>{{255, 0, 0, 255}, {0, 255, 128, 255}, {0, 0, 255, 255}}[slot];
    CHECK(colours[SC_PICTURE_FRONT] == colour);
    CHECK(colours[SC_PICTURE_TOP] == colour);
    colour[3] = uint8_t(255 - slot);
    CHECK(colours[SC_PICTURE_FRONT_FLAT] == colour);
}
