// A project for each plate: names and settings of plates, objects that change the plate, and files with several plates.
#include "../src/engine.hpp"
#include "image.hpp"
#include "parts.hpp"
#include "support.hpp"

#include <libslic3r/Format/bbs_3mf.hpp>

#include <catch2/catch_approx.hpp>
#include <catch2/catch_test_macros.hpp>
#include <catch2/generators/catch_generators.hpp>

#include <boost/algorithm/string/replace.hpp>
#include <boost/filesystem/operations.hpp>

#include <algorithm>
#include <cmath>
#include <map>
#include <set>

using Catch::Approx;
using nlohmann::json;
namespace fs = boost::filesystem;

static constexpr const char *A1_MINI = "Bambu Lab A1 mini 0.4 nozzle", *MK4 = "Prusa MK4 0.4 nozzle", *H2D = "Bambu Lab H2D 0.4 nozzle";
static constexpr uint32_t    ALL = SC_FILE_SETTINGS | SC_FILE_PAINTING | SC_FILE_PLACES;
static constexpr const char *TOP = "2147483646"; // the last layer of a range

static const std::string CUBE = model("20mm_cube.obj");

namespace { // other files have classes with these names

// The name and the settings of a plate through the contract.
struct Plate
{
    explicit Plate(Project &project) : project(project) {}

    json settings()
    {
        return engine().json([this](char **out, sc_error *e) { return sc_project_settings_json(project.handle, 0, 0, out, e); });
    }
    json      value(const std::string &key) { return settings()["values"].at(key); }
    json      changed() { return settings()["changed"]; }
    json      rules() { return engine().json([this](char **out, sc_error *e) { return sc_project_setting_rules_json(project.handle, 0, 0, out, e); }); }
    sc_status set(const std::string &key, const json &value)
    {
        return sc_project_setting_set(project.handle, 0, 0, key.c_str(), value.dump().c_str(), engine().error.out());
    }
    sc_status   reset(const char *key = nullptr) { return sc_project_setting_reset(project.handle, 0, 0, key, engine().error.out()); }
    sc_status   rename(const std::string &name) { return sc_project_name_set(project.handle, name.c_str(), engine().error.out()); }
    std::string name()
    {
        char *text = nullptr;
        REQUIRE(sc_project_name(project.handle, &text, engine().error.out()) == SC_OK);
        const std::string name = text;
        sc_string_free(text);
        return name;
    }
    json take_over(const fs::path &file, int number)
    {
        return engine().json([&](char **out, sc_error *e) { return sc_project_plate_take_over(project.handle, file.c_str(), number, out, e); })["warnings"];
    }

    Engine  &engine() { return project.engine; }
    Project &project;
};

} // namespace

static void add_filaments(Engine &engine, int count)
{
    for (int slot = 1; slot < count; ++slot)
        REQUIRE(engine.select(SC_PRESET_FILAMENT, X1C_PLA, slot) == SC_OK);
}

static void stand(Project &project, size_t object, double x, double y)
{
    REQUIRE(project.place({{x, y, 0}, {0, 0, 0}, {1, 1, 1}}, object) == SC_OK);
}

// A cube for each filament, beside each other.
static void add_cubes(Project &project, int count)
{
    for (int i = 0; i < count; ++i) {
        REQUIRE(project.add(CUBE) == SC_OK);
        stand(project, size_t(i), 60. + 45. * i, 100);
        REQUIRE(Settings(project, size_t(i)).filament(i) == SC_OK);
    }
}

namespace {

struct Sliced
{
    explicit Sliced(Project &project) : slice(project)
    {
        const sc_status status = slice.started == SC_OK ? slice.wait() : slice.started;
        INFO(project.engine.error.message());
        REQUIRE(status == SC_OK);
        moves = slice.preview();
        gcode = slice.gcode();
    }
    // The order in which the objects are printed on a layer that starts with 1.
    std::vector<int> filaments(size_t layer) const
    {
        std::vector<int>        order;
        const sc_preview_layer &found = moves.layers[layer - 1];
        for (size_t i = found.first_move; i < found.first_move + found.move_count; ++i) {
            const sc_preview_move &move = moves.moves[i];
            if (move.move == SC_MOVE_EXTRUDE && move.role == SC_ROLE_OUTER_WALL && (order.empty() || order.back() != move.filament + 1))
                order.push_back(move.filament + 1);
        }
        return order;
    }
    size_t count(uint8_t role) const
    {
        return size_t(std::count_if(moves.moves, moves.moves + moves.move_count,
                                    [role](const sc_preview_move &move) { return move.move == SC_MOVE_EXTRUDE && move.role == role; }));
    }

    Slice       slice;
    sc_preview  moves;
    std::string gcode;
};

} // namespace

using Order = std::vector<int>;

static json plates_of(Engine &engine, const fs::path &file)
{
    return engine.json([&](char **out, sc_error *e) { return sc_file_plates_json(file.c_str(), out, e); });
}

static void apply_settings(Engine &engine, const fs::path &file)
{
    engine.json([&](char **out, sc_error *e) { return sc_file_settings_apply(engine.handle, file.c_str(), out, e); });
}

static void take_over_objects(Project &project)
{
    for (const json &object : project.objects())
        CHECK(project.engine.json([&](char **out, sc_error *e) { return sc_project_object_take_over(project.handle, object["id"], ALL, out, e); })["warnings"].empty());
}

static sc_status save_status(const std::vector<Project *> &projects, const fs::path &path, const sc_picture_source *pictures = nullptr)
{
    std::vector<sc_project *> handles;
    for (Project *project : projects)
        handles.push_back(project->handle);
    return sc_projects_export_3mf(handles.data(), handles.size(), path.c_str(), pictures, projects.front()->engine.error.out());
}

static fs::path save(const std::vector<Project *> &projects, const std::string &name = "plates.3mf", const sc_picture_source *pictures = nullptr)
{
    const fs::path  path   = projects.front()->engine.folder.path / name;
    const sc_status status = save_status(projects, path, pictures);
    INFO(projects.front()->engine.error.message());
    REQUIRE(status == SC_OK);
    return path;
}

// The numbers and times that differ each time.
static json without_ids(json objects)
{
    const auto round = [](json &placed) {
        for (const char *key : {"position", "rotation", "scale", "size", "matrix"})
            for (json &number : placed[key])
                number = std::round(number.get<double>() * 1e3) / 1e3 + 0.;
    };
    for (json &object : objects) {
        object.erase("id");
        object.erase("file");
        round(object);
        for (json &part : object["parts"]) {
            part.erase("id");
            round(part);
        }
        for (json &range : object["layerRanges"])
            range.erase("id");
    }
    return objects;
}

// --- Settings --------------------------------------------------------------------------------------------------------

TEST_CASE("A plate follows the process until it has a setting of its own", "[plates]")
{
    Engine  engine;
    Project project(engine, {CUBE}), other(engine, {CUBE});
    Plate   plate(project);
    REQUIRE(engine.set(SC_PRESET_PROCESS, "skirt_start_angle", "20") == SC_OK);
    REQUIRE(sc_plate_type_select(engine.handle, "Textured PEI Plate", engine.error.out()) == SC_OK);

    json settings = plate.settings();
    CHECK(settings["values"] == json::parse(R"({"print_sequence": "by layer", "spiral_mode": "0", "skirt_start_angle": "20", "curr_bed_type": "Textured PEI Plate",
        "first_layer_print_sequence": [], "other_layers_print_sequence": []})"));
    CHECK(settings["changed"].empty());
    CHECK(settings["variants"] == engine.settings(SC_PRESET_PROCESS)["variants"]);

    REQUIRE(plate.set("print_sequence", "by object") == SC_OK);
    REQUIRE(plate.set("skirt_start_angle", "-90.50") == SC_OK);
    REQUIRE(plate.set("spiral_mode", "0") == SC_OK); // no longer follows, even with the same value
    REQUIRE(plate.set("curr_bed_type", "Engineering Plate") == SC_OK);
    REQUIRE(plate.set("first_layer_print_sequence", {"1"}) == SC_OK);
    REQUIRE(plate.set("other_layers_print_sequence", {"2", "5", "1", "9", TOP, "1"}) == SC_OK);
    REQUIRE(engine.set(SC_PRESET_PROCESS, "spiral_mode", "1") == SC_OK);
    REQUIRE(engine.set(SC_PRESET_PROCESS, "skirt_start_angle", "33") == SC_OK);
    settings = plate.settings();
    CHECK(settings["values"] == json::parse(R"({"print_sequence": "by object", "spiral_mode": "0", "skirt_start_angle": "-90.5", "curr_bed_type": "Engineering Plate",
        "first_layer_print_sequence": ["1"], "other_layers_print_sequence": ["2", "5", "1", "9", "2147483646", "1"]})"));
    CHECK(settings["changed"] == json::parse(R"({"print_sequence": "by layer", "spiral_mode": "1", "skirt_start_angle": "33", "curr_bed_type": "Textured PEI Plate",
        "first_layer_print_sequence": [], "other_layers_print_sequence": []})"));
    // Neither the presets nor the other plates have them.
    CHECK(engine.settings(SC_PRESET_PROCESS)["values"]["print_sequence"] == "by layer");
    CHECK(engine.plate()["type"] == "Textured PEI Plate");
    CHECK(Plate(other).changed().empty());
    CHECK(project.objects()[0]["changed"].empty());

    REQUIRE(plate.reset("print_sequence") == SC_OK);
    CHECK(plate.value("print_sequence") == "by layer");
    REQUIRE(plate.reset("other_layers_print_sequence") == SC_OK);
    REQUIRE(plate.set("first_layer_print_sequence", json::array()) == SC_OK); // the same as a reset
    CHECK_FALSE(project.handle->plate.config.has("other_layers_print_sequence_nums")); // the engine's number of ranges
    CHECK(plate.changed().size() == 3);
    REQUIRE(plate.reset() == SC_OK);
    CHECK(plate.changed().empty());
    CHECK(plate.reset() == SC_OK);
}

TEST_CASE("Values a plate cannot have", "[plates]")
{
    Engine engine;
    add_filaments(engine, 3);
    Project project(engine);
    Plate   plate(project);
    REQUIRE(plate.set("first_layer_print_sequence", {"3", "1", "2"}) == SC_OK);
    REQUIRE(plate.set("other_layers_print_sequence", {"2", "4", "3", "1", "2"}) == SC_OK);
    REQUIRE(plate.set("skirt_start_angle", "10") == SC_OK);
    const json before = plate.settings();

    const auto [key, value, status, message] = GENERATE(table<std::string, json, sc_status, std::string>({
        {"first_layer_print_sequence", {"1", "2"}, SC_VALIDATION_ERROR, "First layer filament sequence: name each of the 3 filaments once."},
        {"first_layer_print_sequence", {"1", "2", "2"}, SC_VALIDATION_ERROR, "once"},
        {"first_layer_print_sequence", {"1", "2", "4"}, SC_VALIDATION_ERROR, "once"},
        {"first_layer_print_sequence", {"0", "1", "2"}, SC_VALIDATION_ERROR, "once"},
        {"first_layer_print_sequence", {"1", "2", "3", "4"}, SC_VALIDATION_ERROR, "once"},
        {"first_layer_print_sequence", {"1", "2", "3x"}, SC_VALIDATION_ERROR, "\"3x\" is not a whole number"},
        {"first_layer_print_sequence", {"1", "2", ""}, SC_VALIDATION_ERROR, "is not a whole number"},
        {"first_layer_print_sequence", {1, 2, 3}, SC_INVALID_ARGUMENT, "needs an array of texts"},
        {"first_layer_print_sequence", "1", SC_INVALID_ARGUMENT, "needs an array of texts"},
        {"other_layers_print_sequence", {"1", "4", "3", "1", "2"}, SC_VALIDATION_ERROR, "layers 1 to 4 cannot be used"},
        {"other_layers_print_sequence", {"5", "4", "3", "1", "2"}, SC_VALIDATION_ERROR, "layers 5 to 4 cannot be used"},
        {"other_layers_print_sequence", {"2", "4", "3", "1"}, SC_VALIDATION_ERROR, "a range needs its first and last layer"},
        {"other_layers_print_sequence", {"2", "4", "3", "1", "1"}, SC_VALIDATION_ERROR, "once in a range"},
        {"other_layers_print_sequence", {"2", "4", "3", "1", "2", "5", "9", "1", "2", "4"}, SC_VALIDATION_ERROR, "once in a range"},
        {"other_layers_print_sequence", {"2", "2147483648", "3", "1", "2"}, SC_VALIDATION_ERROR, "is not a whole number"},
        {"other_layers_print_sequence", {"2", "2147483647", "3", "1", "2"}, SC_VALIDATION_ERROR, "ends at 2147483646 at most"},
        {"print_sequence", "by chance", SC_VALIDATION_ERROR, "there is no choice"},
        {"spiral_mode", "yes", SC_VALIDATION_ERROR, "neither 0 nor 1"},
        {"spiral_mode", {"1"}, SC_INVALID_ARGUMENT, "needs a text"},
        {"skirt_start_angle", "181", SC_VALIDATION_ERROR, "out of range"},
        {"curr_bed_type", "Glass", SC_VALIDATION_ERROR, "there is no choice"},
        {"curr_bed_type", "Default Plate", SC_VALIDATION_ERROR, "This printer has no plate type \"Default Plate\" to choose."},
        {"wall_loops", "3", SC_INVALID_ARGUMENT, "A plate has no setting \"wall_loops\"."},
        {"other_layers_print_sequence_nums", "1", SC_INVALID_ARGUMENT, "A plate has no setting"},
        {"wipe_tower_x", "1", SC_INVALID_ARGUMENT, "A plate has no setting"},
    }));
    CAPTURE(key, value);
    CHECK(plate.set(key, value) == status);
    CHECK(engine.error.message().find(message) != std::string::npos);
    CAPTURE(engine.error.message());
    CHECK(engine.error.raw.setting_key == key);
    CHECK(plate.settings() == before);
}

TEST_CASE("The plate has the ID 0", "[plates]")
{
    Engine         engine;
    Project        project(engine, {CUBE});
    sc_error      *e    = nullptr;
    char          *text = nullptr;
    const uint64_t part = project.objects()[0]["parts"][0]["id"];
    CHECK(sc_project_settings_json(project.handle, 0, part, &text, e) == SC_INVALID_ARGUMENT);
    CHECK(sc_project_setting_rules_json(project.handle, 0, part, &text, e) == SC_INVALID_ARGUMENT);
    CHECK(sc_project_setting_set(project.handle, 0, part, "spiral_mode", "\"1\"", e) == SC_INVALID_ARGUMENT);
    CHECK(sc_project_setting_reset(project.handle, 0, part, nullptr, e) == SC_INVALID_ARGUMENT);
    CHECK(sc_project_filament_set(project.handle, 0, 0, 0, e) == SC_INVALID_ARGUMENT);
    CHECK(sc_project_setting_reset(project.handle, 0, 0, "wall_loops", e) == SC_INVALID_ARGUMENT);
    CHECK(text == nullptr);

    // What the header says about the definitions.
    std::set<std::string> described;
    for (const json &item : engine.json([&](char **out, sc_error *error) { return sc_setting_definitions_json(engine.handle, out, error); }))
        described.insert(item["key"].get<std::string>());
    std::set<std::string> missing;
    const json values = Plate(project).settings()["values"];
    for (const auto &item : values.items())
        if (described.count(item.key()) == 0)
            missing.insert(item.key());
    CHECK(missing == std::set<std::string>{"curr_bed_type", "first_layer_print_sequence", "other_layers_print_sequence"});
}

TEST_CASE("A plate without a printer", "[plates]")
{
    Engine  engine(nullptr);
    Project project(engine);
    Plate   plate(project);
    char   *text = nullptr;
    CHECK(sc_project_settings_json(project.handle, 0, 0, &text, engine.error.out()) == SC_PRESET_ERROR);
    CHECK(plate.set("spiral_mode", "1") == SC_PRESET_ERROR);
    CHECK(plate.reset() == SC_OK);
    CHECK(plate.rename("Lids") == SC_OK);
    CHECK(save_status({&project}, engine.folder.path / "plates.3mf") == SC_PRESET_ERROR);
    CHECK(text == nullptr);
}

static json rule_for(const json &rules, const std::string &key)
{
    for (const json &rule : rules)
        if (rule["key"] == key)
            return rule;
    return nullptr;
}

TEST_CASE("Rules for the settings of a plate", "[plates][rules]")
{
    Engine  engine;
    Project project(engine, {CUBE});
    Plate   plate(project);
    CHECK(rule_for(plate.rules(), "curr_bed_type") == nullptr);
    CHECK(rule_for(plate.rules(), "first_layer_print_sequence") == nullptr);
    const json keys = plate.settings()["values"];
    for (const json &rule : plate.rules())
        CHECK(keys.contains(rule["key"].get<std::string>()));

    // They go by the values of the plate, and so do those of its objects.
    const auto with = [&](const char *key, const char *value) {
        std::pair<json, json> rules;
        REQUIRE(engine.set(SC_PRESET_PROCESS, key, value) == SC_OK);
        rules.first = {plate.rules(), Settings(project).rules()};
        REQUIRE(engine.reset(SC_PRESET_PROCESS, key) == SC_OK);
        REQUIRE(plate.set(key, value) == SC_OK);
        rules.second = {plate.rules(), Settings(project).rules()};
        REQUIRE(plate.reset(key) == SC_OK);
        return rules;
    };
    const json without  = {plate.rules(), Settings(project).rules()};
    const auto by_spiral = with("spiral_mode", "1");
    CHECK(by_spiral.first == by_spiral.second);
    CHECK(by_spiral.second != without);

    engine.handle->presets.project_config.option<Slic3r::ConfigOptionBools>("filament_is_mixed", true)->values = {1};
    for (const char *key : {"first_layer_print_sequence", "other_layers_print_sequence"}) {
        CHECK(rule_for(plate.rules(), key)["enabled"] == false);
        CHECK(rule_for(plate.rules(), key)["reason"].get<std::string>().find("mixed-color") != std::string::npos);
    }
}

TEST_CASE("Plate types depend on the printer", "[plates]")
{
    Engine  engine;
    Project project(engine, {CUBE});
    Plate   plate(project);
    REQUIRE(plate.set("curr_bed_type", "Engineering Plate") == SC_OK);

    // This one has two other types.
    REQUIRE(engine.select(SC_PRESET_PRINTER, A1_MINI) == SC_OK);
    std::set<std::string> types;
    const json            described = engine.plate();
    for (const json &type : described["types"])
        types.insert(type["type"].get<std::string>());
    REQUIRE(types.count("Engineering Plate") == 0);
    CHECK(plate.value("curr_bed_type") == described["type"]);
    CHECK(plate.changed().empty());
    CHECK(used_setting(slice_cube(engine), "curr_bed_type") == used_setting(Sliced(project).gcode, "curr_bed_type"));
    CHECK(plates_of(engine, save({&project}))[0]["settings"].empty());
    CHECK(plate.set("curr_bed_type", "Engineering Plate") == SC_VALIDATION_ERROR);

    REQUIRE(engine.select(SC_PRESET_PRINTER, X1C) == SC_OK);
    CHECK(plate.value("curr_bed_type") == "Engineering Plate");

    // And this one has none to choose.
    REQUIRE(sc_vendor_install(engine.handle, "Prusa", engine.error.out()) == SC_OK);
    REQUIRE(engine.select(SC_PRESET_PRINTER, MK4) == SC_OK);
    CHECK(plate.changed().empty());
    const json rule = rule_for(plate.rules(), "curr_bed_type");
    CHECK(rule["enabled"] == false);
    CHECK(rule["visible"] == true);
    CHECK(rule["reason"] == "The selected printer does not support multiple bed types.");
}

// --- Slicing ---------------------------------------------------------------------------------------------------------

TEST_CASE("Slices have the settings of their plate", "[plates][slicing]")
{
    Engine     engine;
    Project    project(engine, {CUBE}), other(engine, {CUBE});
    Plate      plate(project);
    const auto toolpaths = [](const std::string &gcode) {
        return gcode.substr(0, gcode.find("; CONFIG_BLOCK_START")).substr(gcode.find("; HEADER_BLOCK_END"));
    };
    const Sliced      before(project);
    const std::string usual = engine.plate()["type"];

    SECTION("a vase")
    {
        REQUIRE(plate.set("spiral_mode", "1") == SC_OK);
        const Sliced vase(project);
        CHECK(before.count(SC_ROLE_SPARSE_INFILL) > 0);
        CHECK(vase.count(SC_ROLE_SPARSE_INFILL) == 0);
        CHECK(vase.count(SC_ROLE_INNER_WALL) == 0);
        for (size_t layer = 20; layer < 90; ++layer)
            CHECK(vase.moves.layers[layer].move_count < before.moves.layers[layer].move_count);
        CHECK(used_setting(vase.gcode, "spiral_mode") == "1");
        // The same as with the setting in the process.
        REQUIRE(engine.set(SC_PRESET_PROCESS, "spiral_mode", "1") == SC_OK);
        CHECK((toolpaths(Sliced(other).gcode) == toolpaths(vase.gcode)));
        // Which a plate can switch off.
        REQUIRE(plate.set("spiral_mode", "0") == SC_OK);
        CHECK((toolpaths(Sliced(project).gcode) == toolpaths(before.gcode)));
    }
    SECTION("the type of plate")
    {
        REQUIRE(sc_plate_type_select(engine.handle, "High Temp Plate", engine.error.out()) == SC_OK);
        REQUIRE(plate.set("curr_bed_type", "Cool Plate") == SC_OK);
        const std::string cool = Sliced(project).gcode, hot = Sliced(other).gcode;
        CHECK(used_setting(cool, "curr_bed_type") == "Cool Plate");
        CHECK(used_setting(hot, "curr_bed_type") == "High Temp Plate");
        CHECK(cool.find("M190 S35") != std::string::npos);
        CHECK(cool.find("M190 S55") == std::string::npos);
        CHECK(hot.find("M190 S55") != std::string::npos);

        REQUIRE(plate.set("curr_bed_type", "Engineering Plate") == SC_OK);
        Slice refused(project);
        CHECK(refused.wait() == SC_VALIDATION_ERROR);
        CHECK(engine.error.message().find("Engineering Plate does not support filament 1") != std::string::npos);
        REQUIRE(sc_plate_type_select(engine.handle, usual.c_str(), engine.error.out()) == SC_OK);
    }
    SECTION("the start of the skirt")
    {
        REQUIRE(engine.set(SC_PRESET_PROCESS, "skirt_loops", "1") == SC_OK);
        const auto start = [&project] {
            const Sliced slice(project);
            for (size_t i = 1; i < slice.moves.move_count; ++i)
                if (const sc_preview_move &move = slice.moves.moves[i]; move.move == SC_MOVE_EXTRUDE && move.role == SC_ROLE_SKIRT)
                    return std::atan2(slice.moves.moves[i - 1].y - 128, slice.moves.moves[i - 1].x - 128) * 180 / M_PI;
            return 1000.;
        };
        CHECK(start() == Approx(-135).margin(15));
        REQUIRE(plate.set("skirt_start_angle", "45") == SC_OK);
        CHECK(start() == Approx(45).margin(15));
    }
    // The plate beside it is as it was.
    REQUIRE(engine.reset(SC_PRESET_PROCESS) == SC_OK);
    CHECK((toolpaths(Sliced(other).gcode) == toolpaths(before.gcode)));
}

TEST_CASE("One plate prints object by object", "[plates][slicing][arrange]")
{
    Engine  engine;
    Project project(engine, {CUBE, CUBE}), other(engine, {CUBE, CUBE});
    for (Project *each : {&project, &other}) {
        stand(*each, 0, 100, 100);
        stand(*each, 1, 130, 100); // 10 mm apart
    }
    REQUIRE(Plate(project).set("print_sequence", "by object") == SC_OK);
    const auto falls = [](const Sliced &slice) { // how often the nozzle goes down to a lower layer
        int count = 0;
        for (size_t i = 1; i < slice.moves.layer_count; ++i)
            count += slice.moves.layers[i].z < slice.moves.layers[i - 1].z - 1;
        return count;
    };
    CHECK(falls(Sliced(other)) == 0);
    {
        Slice slice(project);
        CHECK(slice.wait() == SC_VALIDATION_ERROR); // the toolhead would hit the first one
    }
    // Arranging makes room for it.
    const auto arrange = [&engine](Project &each) {
        CHECK(engine.json([&](char **out, sc_error *e) { return sc_project_arrange(each.handle, nullptr, 0, nullptr, out, e); })["outside"].empty());
        const Box a = each.box(0), b = each.box(1);
        return std::max({a.min[0] - b.max[0], b.min[0] - a.max[0], a.min[1] - b.max[1], b.min[1] - a.max[1]});
    };
    CHECK(arrange(project) > 30);
    CHECK(arrange(other) < 30);
    CHECK(falls(Sliced(project)) == 1);
}

TEST_CASE("A vase takes one object", "[plates][slicing]")
{
    Engine  engine;
    Project project(engine, {CUBE, CUBE});
    stand(project, 0, 60, 60);
    REQUIRE(Plate(project).set("spiral_mode", "1") == SC_OK);
    Slice slice(project);
    CHECK(slice.wait() == SC_VALIDATION_ERROR);
    CHECK(engine.error.message().find("piral") != std::string::npos);
}

TEST_CASE("The order of the filaments", "[plates][slicing]")
{
    Engine engine;
    add_filaments(engine, 3);
    Project project(engine);
    add_cubes(project, 3);
    Plate plate(project);
    REQUIRE(plate.set("first_layer_print_sequence", {"2", "3", "1"}) == SC_OK);
    // The last range that has a layer counts. Layers 5 and 6 have none.
    REQUIRE(plate.set("other_layers_print_sequence", {"2", "4", "3", "1", "2", /**/ "7", TOP, "1", "3", "2", /**/ "10", "12", "3", "2", "1"}) == SC_OK);
    const Sliced slice(project);
    CHECK(slice.filaments(1) == Order{2, 3, 1});
    for (size_t layer : {2, 3, 4})
        CHECK(slice.filaments(layer) == Order{3, 1, 2});
    for (size_t layer : {7, 9, 13, 50, 100})
        CHECK(slice.filaments(layer) == Order{1, 3, 2});
    for (size_t layer : {10, 11, 12})
        CHECK(slice.filaments(layer) == Order{3, 2, 1});
}

TEST_CASE("The orders follow the filament slots", "[plates]")
{
    Engine engine;
    add_filaments(engine, 4);
    Project project(engine);
    Plate   plate(project);
    REQUIRE(plate.set("first_layer_print_sequence", {"4", "2", "1", "3"}) == SC_OK);
    REQUIRE(plate.set("other_layers_print_sequence", {"2", "9", "3", "4", "1", "2", "10", TOP, "2", "1", "4", "3"}) == SC_OK);

    SECTION("when one is removed")
    {
        REQUIRE(sc_filament_remove(engine.handle, 1, engine.error.out()) == SC_OK);
        CHECK(plate.value("first_layer_print_sequence") == json({"3", "1", "2"}));
        CHECK(plate.value("other_layers_print_sequence") == json({"2", "9", "2", "3", "1", "10", TOP, "1", "3", "2"}));
        add_cubes(project, 3);
        const Sliced slice(project);
        CHECK(slice.filaments(1) == Order{3, 1, 2});
        CHECK(slice.filaments(5) == Order{2, 3, 1});
        CHECK(slice.filaments(60) == Order{1, 3, 2});
        for (int i = 0; i < 2; ++i)
            REQUIRE(sc_filament_remove(engine.handle, 0, engine.error.out()) == SC_OK);
        CHECK(plate.value("first_layer_print_sequence") == json({"1"}));
        CHECK(plate.value("other_layers_print_sequence") == json({"2", "9", "1", "10", TOP, "1"}));
    }
    SECTION("when one is added")
    {
        REQUIRE(engine.select(SC_PRESET_FILAMENT, X1C_PLA, 4) == SC_OK);
        CHECK(plate.value("first_layer_print_sequence") == json({"4", "2", "1", "3", "5"}));
        CHECK(plate.value("other_layers_print_sequence") == json({"2", "9", "3", "4", "1", "2", "5", "10", TOP, "2", "1", "4", "3", "5"}));
    }
    SECTION("when a project brings others")
    {
        const fs::path file = [&] {
            Engine *same = &engine;
            REQUIRE(sc_filament_remove(same->handle, 3, engine.error.out()) == SC_OK);
            REQUIRE(sc_filament_remove(same->handle, 2, engine.error.out()) == SC_OK);
            Project small(engine, {CUBE});
            return save({&small}, "two-filaments.3mf");
        }();
        add_filaments(engine, 4);
        CHECK(plate.value("first_layer_print_sequence") == json({"2", "1", "3", "4"}));
        REQUIRE(plate.set("first_layer_print_sequence", {"4", "2", "3", "1"}) == SC_OK);
        apply_settings(engine, file);
        CHECK(plate.value("first_layer_print_sequence") == json({"2", "1"}));
    }
    SECTION("and a plate without one keeps none")
    {
        REQUIRE(plate.reset() == SC_OK);
        REQUIRE(sc_filament_remove(engine.handle, 1, engine.error.out()) == SC_OK);
        REQUIRE(engine.select(SC_PRESET_FILAMENT, X1C_PLA, 3) == SC_OK);
        CHECK(plate.changed().empty());
    }
}

// --- Name ------------------------------------------------------------------------------------------------------------

TEST_CASE("The name of a plate", "[plates]")
{
    Engine  engine;
    Project project(engine, {CUBE});
    Plate   plate(project);
    CHECK(plate.name().empty());
    const std::string name = "Zażółć & <Lids> \"1/2\" 🦕";
    REQUIRE(plate.rename(name) == SC_OK);
    CHECK(plate.name() == name);

    std::string longest;
    for (int i = 0; i < 250; ++i)
        longest += "ż";
    for (const std::string &bad : {std::string("two\nlines"), std::string("tab\t"), std::string("\x7f"), longest + "x"})
        CHECK(plate.rename(bad) == SC_VALIDATION_ERROR);
    CHECK(plate.rename("\xff\xfe") == SC_INVALID_ARGUMENT);
    CHECK(sc_project_name_set(project.handle, nullptr, engine.error.out()) == SC_INVALID_ARGUMENT);
    CHECK(plate.name() == name);
    CHECK(plate.rename(longest) == SC_OK);
    CHECK(plate.rename("") == SC_OK);
    CHECK(plate.name().empty());

    // A preset can name it.
    REQUIRE(plate.rename("Lids 1/2") == SC_OK);
    REQUIRE(engine.set(SC_PRESET_PROCESS, "filename_format", "{plate_name}-{input_filename_base}.gcode") == SC_OK);
    REQUIRE(engine.set(SC_PRESET_PRINTER, "machine_end_gcode", "; this was {plate_name}") == SC_OK);
    Slice slice(project);
    REQUIRE(slice.wait() == SC_OK);
    CHECK(slice.gcode().find("; this was Lids 1/2\n") != std::string::npos);
    CHECK(slice.summary()["filename"] == "Lids 1_2-20mm_cube.gcode");
}

// --- Undo ------------------------------------------------------------------------------------------------------------

TEST_CASE("Snapshots have the name and the settings of the plate", "[plates][snapshot]")
{
    Engine engine;
    add_filaments(engine, 3);
    Project project(engine, {CUBE});
    Plate   plate(project);
    REQUIRE(plate.rename("before") == SC_OK);
    REQUIRE(plate.set("first_layer_print_sequence", {"3", "1", "2"}) == SC_OK);
    REQUIRE(plate.set("spiral_mode", "1") == SC_OK);
    const json   settings = plate.settings();
    sc_snapshot *snapshot = nullptr;
    REQUIRE(sc_project_snapshot_take(project.handle, &snapshot, engine.error.out()) == SC_OK);

    REQUIRE(plate.rename("after") == SC_OK);
    REQUIRE(plate.reset() == SC_OK);
    REQUIRE(plate.set("print_sequence", "by object") == SC_OK);
    REQUIRE(sc_project_snapshot_restore(project.handle, snapshot, engine.error.out()) == SC_OK);
    CHECK(plate.name() == "before");
    CHECK(plate.settings() == settings);

    // What is restored follows the slots that were removed and added since then.
    REQUIRE(plate.reset() == SC_OK);
    REQUIRE(sc_filament_remove(engine.handle, 0, engine.error.out()) == SC_OK);
    REQUIRE(sc_project_snapshot_restore(project.handle, snapshot, engine.error.out()) == SC_OK);
    CHECK(plate.value("first_layer_print_sequence") == json({"2", "1"}));
    for (int slot : {2, 3})
        REQUIRE(engine.select(SC_PRESET_FILAMENT, X1C_PLA, slot) == SC_OK);
    REQUIRE(sc_project_snapshot_restore(project.handle, snapshot, engine.error.out()) == SC_OK);
    CHECK(plate.value("first_layer_print_sequence") == json({"2", "1", "3", "4"}));
    sc_snapshot_destroy(snapshot);
}

// --- Objects that change the plate -----------------------------------------------------------------------------------

static uint64_t move(Project &from, uint64_t object, Project &to)
{
    uint64_t id = 0;
    REQUIRE(sc_project_object_move(from.handle, object, to.handle, &id, from.engine.error.out()) == SC_OK);
    return id;
}

static std::vector<std::string> painting(Project &project, size_t index)
{
    std::vector<std::string> texts;
    for (const ModelVolume *part : model_of(project, index).volumes)
        for (const auto facets : {&ModelVolume::supported_facets, &ModelVolume::seam_facets, &ModelVolume::mmu_segmentation_facets, &ModelVolume::fuzzy_skin_facets})
            for (int i = 0; i < int(part->mesh().facets_count()); ++i)
                texts.push_back((part->*facets).get_triangle_as_string(i));
    return texts;
}

// An object with everything it can have, as the second of two.
static void add_everything(Project &project)
{
    REQUIRE(project.add(model("pyramid.obj")) == SC_OK);
    REQUIRE(project.add(CUBE) == SC_OK);
    stand(project, 0, 200, 200);
    ModelObject &cube = model_of(project, 1);
    add_box(cube, ModelVolumeType::MODEL_PART, {20, 20, 20}, {20, 0, 0}).name = "second half";
    add_box(cube, ModelVolumeType::PARAMETER_MODIFIER, {60, 30, 6}, {0, 0, 0});
    REQUIRE(Settings(project, 1).set("wall_loops", "4") == SC_OK);
    REQUIRE(Settings(project, 1).filament(1) == SC_OK);
    REQUIRE(Settings(project, 1, 1).filament(2) == SC_OK);
    REQUIRE(Settings(project, 1, 2).set("sparse_infill_pattern", "gyroid") == SC_OK);
    paint(*cube.volumes[0], &ModelVolume::supported_facets, {int(EnforcerBlockerType::ENFORCER), int(EnforcerBlockerType::BLOCKER)});
    paint(*cube.volumes[1], &ModelVolume::mmu_segmentation_facets, {1, 3});
    auto &layers = cube.layer_config_ranges[{2., 6.}];
    layers.set_key_value("layer_height", new Slic3r::ConfigOptionFloat(0.12));
    layers.set_key_value("extruder", new Slic3r::ConfigOptionInt(3));
    REQUIRE(project.place({{90, 110, -1}, {10, 0, 30}, {1, 1, 1.2}}, 1) == SC_OK);
}

TEST_CASE("An object moves to another plate", "[plates][move]")
{
    Engine engine;
    add_filaments(engine, 3);
    Project project(engine), target(engine, {CUBE});
    add_everything(project);
    const json     before = project.objects(), there = target.objects();
    const uint64_t id = before[1]["id"];
    const auto     painted = painting(project, 1);

    REQUIRE(move(project, id, target) == id);
    CHECK(project.objects() == json::array({before[0]}));
    CHECK(target.objects() == json::array({there[0], before[1]})); // in the same place, with the same IDs
    CHECK((painting(target, 1) == painted));
    CHECK(model_of(target, 1).get_model() == &target.handle->model);

    // It lives on with its new plate. Ranges of layers do not go with a prime tower.
    REQUIRE(engine.set(SC_PRESET_PROCESS, "enable_prime_tower", "0") == SC_OK);
    REQUIRE(Settings(target, 1).set("wall_loops", "5") == SC_OK);
    stand(target, 0, 200, 40);
    CHECK(used_slots(slice_summary(target)) == std::vector<int>{0, 1, 2});
    CHECK(used_slots(slice_summary(project)) == std::vector<int>{0});
    REQUIRE(sc_filament_remove(engine.handle, 0, engine.error.out()) == SC_OK);
    CHECK(target.objects()[1]["filament"] == 0);

    // And moves back.
    REQUIRE(move(target, id, project) == id);
    CHECK(target.objects().size() == 1);
    CHECK(project.objects()[1]["parts"][0]["id"] == before[1]["parts"][0]["id"]);
    uint64_t unused = 77;
    for (const auto &[from, object, to] : {std::tuple(&project, id, &project), std::tuple(&project, uint64_t(1), &target), std::tuple(&target, id, &project), std::tuple(&project, uint64_t(0), &target)})
        CHECK(sc_project_object_move(from->handle, object, to->handle, &unused, engine.error.out()) == SC_INVALID_ARGUMENT);
    CHECK(sc_project_object_move(project.handle, id, nullptr, &unused, engine.error.out()) == SC_INVALID_ARGUMENT);
    CHECK(unused == 77);
    CHECK(project.objects().size() == 2);
}

TEST_CASE("A copy of an object", "[plates][move]")
{
    Engine engine;
    add_filaments(engine, 3);
    Project project(engine), target(engine);
    add_everything(project);
    const json before = project.objects();
    uint64_t   id     = 0;
    Project   &to     = GENERATE(true, false) ? target : project;
    REQUIRE(sc_project_object_copy(project.handle, before[1]["id"], to.handle, &id, engine.error.out()) == SC_OK);
    const json after = to.objects();
    CHECK(after.back()["id"] == id);
    CHECK(project.objects()[1] == before[1]);
    std::set<uint64_t> ids;
    for (const json *object : {&before[1], &after.back()}) {
        ids.insert((*object)["id"].get<uint64_t>());
        for (const char *key : {"parts", "layerRanges"})
            for (const json &item : (*object)[key])
                ids.insert(item["id"].get<uint64_t>());
    }
    CHECK(ids.size() == 10);
    CHECK(without_ids({after.back()}) == without_ids({before[1]}));
    CHECK((painting(to, after.size() - 1) == painting(project, 1)));

    // The two do not share anything that can change.
    REQUIRE(Settings(to, after.size() - 1).set("wall_loops", "7") == SC_OK);
    stand(to, after.size() - 1, 40, 40);
    CHECK(project.objects()[1] == before[1]);
    CHECK(Settings(project, 1).value("wall_loops") == "4");
    CHECK(sc_project_object_copy(project.handle, 1, to.handle, &id, engine.error.out()) == SC_INVALID_ARGUMENT);
}

TEST_CASE("What a file says about an object moves along", "[plates][move]")
{
    Engine engine;
    add_filaments(engine, 3);
    fs::path file;
    json     saved;
    {
        Project project(engine);
        add_everything(project);
        saved = project.objects();
        file  = save({&project});
    }
    Project project(engine, {file.string()}), target(engine);
    const uint64_t id = project.objects()[1]["id"];
    uint64_t       copy = 0;
    REQUIRE(sc_project_object_copy(project.handle, id, target.handle, &copy, engine.error.out()) == SC_OK);
    REQUIRE(move(project, id, target) == id);
    CHECK(project.handle->files.size() == 1);
    CHECK(target.handle->files.size() == 2);
    CHECK(target.objects()[1]["file"] == json({"settings", "painting", "places"}));
    take_over_objects(target);
    CHECK(without_ids(target.objects()) == without_ids({saved[1], saved[1]}));
}

TEST_CASE("Undo of a move", "[plates][move][snapshot]")
{
    Engine  engine;
    Project project(engine, {CUBE}), target(engine);
    const auto snapshot = [&engine](Project &each) {
        sc_snapshot *taken = nullptr;
        REQUIRE(sc_project_snapshot_take(each.handle, &taken, engine.error.out()) == SC_OK);
        return taken;
    };
    const auto restore = [&engine](Project &each, const sc_snapshot *taken) {
        REQUIRE(sc_project_snapshot_restore(each.handle, taken, engine.error.out()) == SC_OK);
    };
    const json     before = project.objects();
    const uint64_t id     = before[0]["id"];
    sc_snapshot   *first = snapshot(project), *second = snapshot(target);
    move(project, id, target);

    SECTION("with both projects")
    {
        restore(project, first);
        restore(target, second);
        CHECK(project.objects() == before);
        CHECK(target.objects().empty());
        CHECK(move(project, id, target) == id);
    }
    SECTION("with only one of them, there are two, and the second gets another ID")
    {
        restore(project, first);
        const uint64_t other = move(project, id, target);
        CHECK(other != id);
        const json objects = target.objects();
        REQUIRE(objects.size() == 2);
        CHECK(objects[0] == before[0]);
        CHECK(objects[1]["id"] == other);
        CHECK(objects[1]["parts"][0]["id"] != objects[0]["parts"][0]["id"]);
        CHECK(without_ids(objects)[1] == without_ids(before)[0]);
        CHECK(project.objects().empty());
        stand(target, 0, 50, 50);
        CHECK(slice_summary(target)["warnings"].empty());
    }
    sc_snapshot_destroy(first);
    sc_snapshot_destroy(second);
}

TEST_CASE("A painting stays with the plate it was opened on", "[plates][move][painting]")
{
    Engine         engine;
    Project        project(engine, {CUBE}), target(engine);
    const uint64_t id       = project.objects()[0]["id"];
    sc_painting   *painting = nullptr;
    REQUIRE(sc_painting_open(project.handle, id, SC_PAINT_SUPPORTS, &painting, engine.error.out()) == SC_OK);
    move(project, id, target);
    bool changed = false;
    CHECK(sc_painting_apply(painting, &changed, engine.error.out()) == SC_INVALID_ARGUMENT);
    sc_painting_destroy(painting);
    REQUIRE(sc_painting_open(target.handle, id, SC_PAINT_SUPPORTS, &painting, engine.error.out()) == SC_OK);
    CHECK(sc_painting_apply(painting, &changed, engine.error.out()) == SC_OK);
    sc_painting_destroy(painting);
}

// --- Files with several plates ---------------------------------------------------------------------------------------

namespace {

// Draws a picture in one colour and remembers what was asked.
struct Painter
{
    explicit Painter(const Color &color) : color(color) {}
    Color                                                   color;
    std::vector<std::pair<uint64_t, std::array<double, 2>>> objects; // and where they stand
    sc_picture_source                                       source{this, [](void *context, const sc_picture *picture, uint8_t *rgba) {
        Painter &painter = *static_cast<Painter *>(context);
        for (size_t i = 0; i < picture->object_count; ++i)
            painter.objects.push_back({picture->objects[i].object_id, {picture->objects[i].matrix[12], picture->objects[i].matrix[13]}});
        for (int i = 0; i < picture->width * picture->height; ++i)
            std::copy(painter.color.begin(), painter.color.end(), rgba + i * 4);
        return true;
    }};
};

} // namespace

static constexpr double PITCH = 256 * 1.2; // between the plates of an X1 Carbon

TEST_CASE("Several plates in one file", "[plates][3mf]")
{
    Engine engine;
    add_filaments(engine, 3);
    Project first(engine), second(engine, {CUBE, CUBE}), third(engine), fourth(engine, {model("pyramid.obj")});
    add_everything(first);
    stand(second, 0, 60, 60);
    stand(second, 1, 60, 190);
    stand(fourth, 0, 20, 30);
    REQUIRE(Plate(first).rename("Lids & more") == SC_OK);
    REQUIRE(Plate(first).set("first_layer_print_sequence", {"3", "1", "2"}) == SC_OK);
    REQUIRE(Plate(first).set("other_layers_print_sequence", {"2", "9", "3", "2", "1", "10", TOP, "2", "1", "3"}) == SC_OK);
    REQUIRE(Plate(second).set("print_sequence", "by object") == SC_OK);
    REQUIRE(Plate(second).set("curr_bed_type", "High Temp Plate") == SC_OK);
    REQUIRE(Plate(third).rename("Nothing <yet>") == SC_OK);
    REQUIRE(Plate(third).set("spiral_mode", "0") == SC_OK);
    REQUIRE(Plate(fourth).set("spiral_mode", "1") == SC_OK);
    REQUIRE(Plate(fourth).set("skirt_start_angle", "-12.5") == SC_OK);
    const std::vector<Project *> projects = {&first, &second, &third, &fourth};
    std::vector<json>            objects, settings, sliced;
    for (Project *project : projects) {
        objects.push_back(project->objects());
        settings.push_back(Plate(*project).settings());
    }
    Painter                        red({200, 0, 0, 255}), green({0, 200, 0, 255}), blue({0, 0, 200, 255}), grey({99, 99, 99, 255});
    std::vector<sc_picture_source> pictures = {red.source, green.source, blue.source, grey.source};
    const fs::path                 file     = save(projects, "plates.3mf", pictures.data());

    SECTION("the file says what is on each")
    {
        CHECK(plates_of(engine, file) == json::parse(R"([
            {"number": 1, "name": "Lids & more", "objects": ["pyramid.obj", "20mm_cube.obj"], "settings": ["first_layer_print_sequence", "other_layers_print_sequence"]},
            {"number": 2, "name": "", "objects": ["20mm_cube.obj", "20mm_cube.obj"], "settings": ["curr_bed_type", "print_sequence"]},
            {"number": 3, "name": "Nothing <yet>", "objects": [], "settings": ["spiral_mode"]},
            {"number": 4, "name": "", "objects": ["pyramid.obj"], "settings": ["skirt_start_angle", "spiral_mode"]}])"));
        // Saving changes nothing here.
        for (size_t i = 0; i < 4; ++i)
            CHECK(projects[i]->objects() == objects[i]);
        // The general settings are those of the process.
        CHECK(saved_settings(file)["spiral_mode"] == "0");
        CHECK(saved_settings(file)["print_sequence"] == "by layer");
        CHECK(saved_settings(file)["wipe_tower_x"].size() == 4);
    }
    SECTION("the pictures show the plate alone")
    {
        for (const auto &[painter, number, count] : {std::tuple(&red, 1, 2), std::tuple(&green, 2, 2), std::tuple(&grey, 4, 1)}) {
            CHECK(Image(read_zip_entry(file, "Metadata/plate_" + std::to_string(number) + ".png")).at(100, 100) == painter->color);
            REQUIRE(painter->objects.size() == size_t(count));
            for (int i = 0; i < count; ++i) {
                const json &object = objects[size_t(number - 1)][size_t(i)];
                CHECK(painter->objects[size_t(i)].first == object["id"]);
                CHECK(painter->objects[size_t(i)].second[0] == object["matrix"][12]); // on its own plate, not in the grid
                CHECK(painter->objects[size_t(i)].second[1] == object["matrix"][13]);
            }
        }
        CHECK(blue.objects.empty());
    }
    SECTION("the plates stand next to each other as in the desktop app")
    {
        Project all(engine, {file.string()});
        take_over_objects(all);
        const json placed = all.objects();
        REQUIRE(placed.size() == 5);
        const auto check = [&placed](size_t index, const json &object, double x, double y) {
            CHECK(placed[index]["position"][0].get<double>() == Approx(object["position"][0].get<double>() + x).margin(1e-3));
            CHECK(placed[index]["position"][1].get<double>() == Approx(object["position"][1].get<double>() + y).margin(1e-3));
        };
        // Two in a row, the second row in front of the first one.
        check(0, objects[0][0], 0, 0);
        check(1, objects[0][1], 0, 0);
        check(2, objects[1][0], PITCH, 0);
        check(3, objects[1][1], PITCH, 0);
        check(4, objects[3][0], PITCH, -PITCH);
    }
    SECTION("they open as the same plates")
    {
        while (engine.selection()["filaments"].size() > 1)
            REQUIRE(sc_filament_remove(engine.handle, 0, engine.error.out()) == SC_OK);
        apply_settings(engine, file);
        for (int number = 1; number <= 4; ++number) {
            CAPTURE(number);
            Project project(engine);
            Plate   plate(project);
            REQUIRE(project.add(file.string(), number) == (number == 3 ? SC_FILE_ERROR : SC_OK)); // nothing is on it
            // Nothing of the plate is used until the app asks for it.
            CHECK(plate.name().empty());
            CHECK(plate.changed().empty());
            take_over_objects(project);
            CHECK(plate.take_over(file, number).empty());
            CHECK(without_ids(project.objects()) == without_ids(objects[size_t(number - 1)]));
            CHECK(plate.name() == (number == 1 ? "Lids & more" : number == 3 ? "Nothing <yet>" : ""));
            CHECK(plate.settings() == settings[size_t(number - 1)]);
        }
    }
}

TEST_CASE("One plate has its name and settings in a file too", "[plates][3mf]")
{
    Engine  engine;
    Project project(engine, {CUBE});
    Plate   plate(project);
    REQUIRE(plate.rename("Alone") == SC_OK);
    REQUIRE(plate.set("spiral_mode", "1") == SC_OK);
    const json     settings = plate.settings();
    const fs::path path     = engine.folder.path / "one.3mf";
    REQUIRE(sc_project_export_3mf(project.handle, path.c_str(), nullptr, engine.error.out()) == SC_OK);
    CHECK(plates_of(engine, path) == json::parse(R"([{"number": 1, "name": "Alone", "objects": ["20mm_cube.obj"], "settings": ["spiral_mode"]}])"));

    // It replaces what the other plate has.
    Project other(engine);
    REQUIRE(Plate(other).rename("Other") == SC_OK);
    REQUIRE(Plate(other).set("print_sequence", "by object") == SC_OK);
    CHECK(Plate(other).take_over(path, 1).empty());
    CHECK(Plate(other).name() == "Alone");
    CHECK(Plate(other).settings() == settings);
}

TEST_CASE("Files that cannot be written with several plates", "[plates][3mf]")
{
    Engine                   engine;
    Project                  project(engine, {CUBE}), other(engine);
    const fs::path           path = engine.folder.path / "plates.3mf";
    std::vector<sc_project *> none;
    CHECK(save_status({&project, &other, &project}, path) == SC_INVALID_ARGUMENT);
    CHECK(sc_projects_export_3mf(&project.handle, 0, path.c_str(), nullptr, engine.error.out()) == SC_INVALID_ARGUMENT);
    CHECK(sc_projects_export_3mf(nullptr, 1, path.c_str(), nullptr, engine.error.out()) == SC_INVALID_ARGUMENT);
    sc_project *with_null[] = {project.handle, nullptr};
    CHECK(sc_projects_export_3mf(with_null, 2, path.c_str(), nullptr, engine.error.out()) == SC_INVALID_ARGUMENT);
    CHECK(save_status({&project, &other}, engine.folder.path / "no-such-folder" / "plates.3mf") == SC_FILE_ERROR);
    CHECK_FALSE(fs::exists(path));

    std::vector<std::unique_ptr<Project>> many;
    std::vector<Project *>                projects;
    for (int i = 0; i < 37; ++i)
        projects.push_back(many.emplace_back(std::make_unique<Project>(engine)).get());
    CHECK(save_status(projects, path) == SC_VALIDATION_ERROR);
    CHECK(engine.error.message() == "A file can have at most 36 plates.");
    projects.pop_back();
    CHECK(save_status(projects, path) == SC_OK);
    CHECK(plates_of(engine, path).size() == 36);
}

// Changes what a 3MF project says about its first plate.
static void edit_plate(const fs::path &file, const std::map<std::string, std::string> &metadata)
{
    std::string text = read_zip_entry(file, "Metadata/model_settings.config"), lines;
    for (const auto &[key, value] : metadata)
        lines += "    <metadata key=\"" + key + "\" value=\"" + value + "\"/>\n";
    boost::replace_first(text, "<plate>\n", "<plate>\n" + lines);
    write_zip_entry(file, "Metadata/model_settings.config", text);
}

TEST_CASE("Settings of a plate that cannot be taken over", "[plates][3mf]")
{
    Engine engine;
    add_filaments(engine, 2);
    Project project(engine, {CUBE});
    Plate   plate(project);
    const fs::path file = save({&project});
    const auto     check = [&](const std::map<std::string, std::string> &metadata, const std::string &key, const std::string &message, const json &changed) {
        const fs::path copy = engine.folder.path / "edited.3mf";
        fs::remove(copy);
        fs::copy_file(file, copy);
        edit_plate(copy, metadata);
        const json warnings = plate.take_over(copy, 1);
        CAPTURE(metadata, warnings);
        if (message.empty()) {
            CHECK(warnings.empty());
        } else {
            REQUIRE(warnings.size() == 1);
            CHECK(warnings[0]["setting"] == (key.empty() ? json(nullptr) : json(key)));
            CHECK(warnings[0]["text"].get<std::string>().find(message) != std::string::npos);
        }
        json       own  = json::object();
        const json keys = plate.changed();
        for (const auto &item : keys.items())
            own[item.key()] = plate.value(item.key());
        CHECK(own == changed);
    };
    const json none = json::object();
    check({{"bed_type", "Glass"}}, "curr_bed_type", "The selected type is used.", none);
    check({{"bed_type", "SuperTack Plate"}}, "", "", {{"curr_bed_type", "Supertack Plate"}}); // its old name
    check({{"print_sequence", "by chance"}}, "print_sequence", "The value of the process is used.", none);
    check({{"spiral_mode", "true"}}, "", "", {{"spiral_mode", "1"}});
    check({{"spiral_mode", "0"}}, "", "", {{"spiral_mode", "0"}});
    check({{"skirt_start_angle", "400"}}, "skirt_start_angle", "out of range", none);

    check({{"first_layer_print_sequence", "0"}}, "", "", none); // automatic
    check({{"first_layer_print_sequence", ""}}, "", "", none);
    check({{"first_layer_print_sequence", "2 1"}}, "", "", {{"first_layer_print_sequence", {"2", "1"}}});
    check({{"first_layer_print_sequence", "1"}}, "", "", {{"first_layer_print_sequence", {"1", "2"}}}); // from before the second filament
    check({{"first_layer_print_sequence", "3 2 1"}}, "first_layer_print_sequence", "3 filaments", {{"first_layer_print_sequence", {"2", "1"}}});
    check({{"first_layer_print_sequence", "2 2"}}, "first_layer_print_sequence", "The order is chosen when slicing.", none);
    check({{"first_layer_print_sequence", "2 a"}}, "first_layer_print_sequence", "not a whole number", none);

    const auto others = [](const char *numbers, const char *count) {
        return std::map<std::string, std::string>{{"other_layers_print_sequence", numbers}, {"other_layers_print_sequence_nums", count}};
    };
    check(others("2 2147483646 2 1", "1"), "", "", {{"other_layers_print_sequence", {"2", TOP, "2", "1"}}});
    check(others("1 5 2 1 6 9 1 2", "2"), "", "", {{"other_layers_print_sequence", {"2", "5", "2", "1", "6", "9", "1", "2"}}});
    check(others("2 5 2 3 1 6 9 1 2 3", "2"), "other_layers_print_sequence", "3 filaments", {{"other_layers_print_sequence", {"2", "5", "2", "1", "6", "9", "1", "2"}}});
    check(others("2 5 2 1", "0"), "other_layers_print_sequence", "cannot be read", none);
    check(others("2 5 2 1", "3"), "other_layers_print_sequence", "cannot be read", none);
    check(others("2 5 2 1", "2"), "other_layers_print_sequence", "cannot be read", none);
    check(others("9 5 2 1", "1"), "other_layers_print_sequence", "cannot be used", none);

    check({{"imex_parallel_mode", "copy"}}, "imex_parallel_mode", "several heads", none);
    check({{"filament_map_mode", "Manual"}}, "", "", none); // this printer has one nozzle
    check({{"locked", "true"}, {"unknown", "1"}}, "", "", none);

    // A name that nobody can type here.
    fs::path odd = engine.folder.path / "odd.3mf";
    fs::copy_file(file, odd);
    std::string text = read_zip_entry(odd, "Metadata/model_settings.config");
    boost::replace_first(text, "key=\"plater_name\" value=\"\"", "key=\"plater_name\" value=\"two&#10;lines\"");
    write_zip_entry(odd, "Metadata/model_settings.config", text);
    REQUIRE(plate.take_over(odd, 1).size() == 1);
    CHECK(plate.name().empty());

    REQUIRE(plate.rename("stays") == SC_OK);
    REQUIRE(plate.set("spiral_mode", "1") == SC_OK);
    char *report = nullptr;
    for (const auto &[path, number, status] : {std::tuple(file.string(), 2, SC_INVALID_ARGUMENT), std::tuple(file.string(), 0, SC_INVALID_ARGUMENT), std::tuple(CUBE, 1, SC_INVALID_ARGUMENT),
                                               std::tuple(std::string("/no/such/file.3mf"), 1, SC_FILE_ERROR)})
        CHECK(sc_project_plate_take_over(project.handle, path.c_str(), number, &report, engine.error.out()) == status);
    write_zip_entry(odd, "Metadata/custom_gcode_per_layer.xml", "<custom_gcodes_per_layer>");
    CHECK(sc_project_plate_take_over(project.handle, odd.c_str(), 1, &report, engine.error.out()) == SC_FILE_ERROR);
    CHECK(report == nullptr);
    CHECK(plate.name() == "stays");
    CHECK(plate.value("spiral_mode") == "1");
}

TEST_CASE("Plates in files with pauses", "[plates][3mf]")
{
    Engine   engine;
    Project  project(engine, {CUBE}), other(engine, {CUBE});
    fs::path file = save({&project, &other});
    write_zip_entry(file, "Metadata/custom_gcode_per_layer.xml", R"(<?xml version="1.0" encoding="utf-8"?>
<custom_gcodes_per_layer>
<plate><plate_info id="1"/><mode value="MultiAsSingle"/></plate>
<plate><plate_info id="2"/><layer top_z="6" type="1" extruder="1" color="" extra="" gcode="M400 U1"/><mode value="MultiAsSingle"/></plate>
</custom_gcodes_per_layer>)");
    CHECK(Plate(project).take_over(file, 1).empty());
    const json warnings = Plate(other).take_over(file, 2);
    REQUIRE(warnings.size() == 1);
    CHECK(warnings[0]["text"].get<std::string>().find("pauses") != std::string::npos);
    CHECK(warnings[0]["setting"] == nullptr);
}

TEST_CASE("Nozzles that a person chose for the filaments of a plate", "[plates][3mf]")
{
    Engine         engine(H2D);
    Project        project(engine, {CUBE});
    const fs::path file = save({&project});
    edit_plate(file, {{"filament_map_mode", "Manual"}, {"filament_maps", "2"}});
    const json warnings = Plate(project).take_over(file, 1);
    REQUIRE(warnings.size() == 1);
    CHECK(warnings[0]["setting"] == "filament_map_mode");
}

// --- Prime tower -----------------------------------------------------------------------------------------------------

static std::pair<double, double> tower_in(const std::string &gcode)
{
    return {std::stod(used_setting(gcode, "wipe_tower_x")), std::stod(used_setting(gcode, "wipe_tower_y"))};
}

TEST_CASE("Each plate of a file has its own place for the prime tower", "[plates][3mf][tower]")
{
    Engine engine;
    add_filaments(engine, 2);
    Project first(engine), second(engine);
    add_cubes(first, 2);
    add_cubes(second, 2);
    fs::path   file     = save({&first, &second});
    json       settings = saved_settings(file);
    const json usual    = {settings["wipe_tower_x"][0], settings["wipe_tower_y"][0]};
    CHECK(settings["wipe_tower_x"] == json({usual[0], usual[0]}));
    settings["wipe_tower_x"] = {"30", "150"};
    settings["wipe_tower_y"] = {"170", "180"};
    write_zip_entry(file, "Metadata/project_settings.config", settings.dump());

    apply_settings(engine, file);
    CHECK(Plate(first).take_over(file, 1).empty());
    CHECK(Plate(second).take_over(file, 2).empty());
    CHECK(tower_in(Sliced(first).gcode) == std::pair(30., 170.));
    CHECK(tower_in(Sliced(second).gcode) == std::pair(150., 180.));
    CHECK(Plate(second).changed().empty()); // nothing the app could show
    const json again = saved_settings(save({&first, &second}, "again.3mf"));
    CHECK(again["wipe_tower_x"] == json({"30", "150"}));
    CHECK(again["wipe_tower_y"] == json({"170", "180"}));
    CHECK(saved_settings(save({&second, &first}, "turned.3mf"))["wipe_tower_x"] == json({"150", "30"}));

    SECTION("until another printer is selected")
    {
        REQUIRE(engine.select(SC_PRESET_PRINTER, X1C) == SC_OK);
        CHECK(tower_in(Sliced(second).gcode).first == Approx(std::stod(usual[0].get<std::string>())).margin(0.001));
    }
    SECTION("or the settings of another file are used")
    {
        settings["wipe_tower_x"] = {"40"};
        settings["wipe_tower_y"] = {"175"};
        write_zip_entry(file, "Metadata/project_settings.config", settings.dump());
        apply_settings(engine, file);
        CHECK(tower_in(Sliced(second).gcode) == std::pair(40., 175.));
    }
    SECTION("but not for a printer with another plate")
    {
        REQUIRE(engine.select(SC_PRESET_PRINTER, A1_MINI) == SC_OK);
        const json expected = saved_settings(save({&first}, "mini.3mf"))["wipe_tower_x"];
        Plate(second).take_over(file, 2);
        CHECK(saved_settings(save({&second}, "mini.3mf"))["wipe_tower_x"] == expected);
    }
    SECTION("and it moves when it does not fit there")
    {
        settings["wipe_tower_x"] = {"30", "150"};
        settings["wipe_tower_y"] = {"170", "255"};
        write_zip_entry(file, "Metadata/project_settings.config", settings.dump());
        CHECK(Plate(second).take_over(file, 2).empty());
        Sliced     slice(second);
        const auto place = tower_in(slice.gcode);
        CHECK(slice.slice.summary()["warnings"].empty());
        CHECK(place.first == Approx(150));
        CHECK(place.second < 240);
        CHECK(std::stod(saved_settings(save({&first, &second}, "moved.3mf"))["wipe_tower_y"][1].get<std::string>()) == Approx(place.second));
    }
}

// --- For printers ----------------------------------------------------------------------------------------------------

TEST_CASE("The file for a printer has the name and the settings of the plate", "[plates][sliced 3mf]")
{
    Engine engine;
    add_filaments(engine, 2);
    Project project(engine);
    add_cubes(project, 2);
    Plate plate(project);
    REQUIRE(plate.rename("Lids & more") == SC_OK);
    REQUIRE(plate.set("curr_bed_type", "High Temp Plate") == SC_OK);
    REQUIRE(plate.set("first_layer_print_sequence", {"2", "1"}) == SC_OK);
    REQUIRE(plate.set("skirt_start_angle", "30") == SC_OK);
    Slice slice(project);
    REQUIRE(slice.started == SC_OK);
    REQUIRE(plate.rename("changed meanwhile") == SC_OK);
    REQUIRE(plate.reset() == SC_OK);
    REQUIRE(slice.wait() == SC_OK);
    const fs::path path = engine.folder.path / "plate.gcode.3mf";
    REQUIRE(sc_result_export_3mf(slice.result, path.c_str(), engine.error.out()) == SC_OK);

    const json plates = plates_of(engine, path);
    REQUIRE(plates.size() == 1);
    CHECK(plates[0]["name"] == "Lids & more");
    CHECK(plates[0]["settings"] == json({"curr_bed_type", "first_layer_print_sequence", "skirt_start_angle"}));
    CHECK(json::parse(read_zip_entry(path, "Metadata/plate_1.json"))["bed_type"] == "hot_plate");
}
