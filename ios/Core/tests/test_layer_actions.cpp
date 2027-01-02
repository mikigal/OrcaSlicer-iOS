// What happens at single layers of a plate: pauses, G-code and changes of the filament, which come from 3MF projects.
#include "parts.hpp"
#include "support.hpp"

#include <libslic3r/Model.hpp>

#include <catch2/catch_approx.hpp>
#include <catch2/catch_test_macros.hpp>

#include <boost/algorithm/string/predicate.hpp>
#include <boost/algorithm/string/replace.hpp>

#include <algorithm>
#include <map>
#include <sstream>

using Catch::Approx;
using nlohmann::json;
namespace fs = boost::filesystem;

static constexpr const char *MK4 = "Prusa MK4 0.4 nozzle", *ENTRY = "Metadata/custom_gcode_per_layer.xml";

static const std::string CUBE = model("20mm_cube.obj"); // 100 layers of 0.2 mm

// Lines as the desktop app writes them.
static const std::string PAUSE  = R"(<layer top_z="6" type="1" extruder="1" color="" extra="Put in the &quot;magnet&quot;" gcode="M400 U1"/>)";
static const std::string CHANGE = R"(<layer top_z="10" type="2" extruder="2" color="#FF0000" extra="" gcode="tool_change"/>)";
static const std::string CUSTOM = "<layer top_z=\"12.4\" type=\"4\" extruder=\"1\" color=\"\" extra=\"M117 half &lt;way&gt;\nM300\" gcode=\"M117\"/>";

static std::string plate_entry(int number, const std::string &layers, const std::string &mode = "MultiAsSingle")
{
    return "<plate>\n<plate_info id=\"" + std::to_string(number) + "\"/>\n" + layers + "\n<mode value=\"" + mode + "\"/>\n</plate>\n";
}

static std::string document(const std::string &plates)
{
    return "<?xml version=\"1.0\" encoding=\"utf-8\"?>\n<custom_gcodes_per_layer>\n" + plates + "</custom_gcodes_per_layer>";
}

static fs::path save(const std::vector<Project *> &projects, const std::string &name = "plates.3mf")
{
    Engine                   &engine = projects.front()->engine;
    const fs::path            path   = engine.folder.path / name;
    std::vector<sc_project *> handles;
    for (Project *project : projects)
        handles.push_back(project->handle);
    const sc_status status = sc_projects_export_3mf(handles.data(), handles.size(), path.c_str(), nullptr, engine.error.out());
    INFO(engine.error.message());
    REQUIRE(status == SC_OK);
    return path;
}

static json take_over(Project &project, const fs::path &file, int plate = 1)
{
    return project.engine.json([&](char **out, sc_error *e) { return sc_project_plate_take_over(project.handle, file.c_str(), plate, out, e); })["warnings"];
}

static json actions(Project &project)
{
    return project.engine.json([&](char **out, sc_error *e) { return sc_project_layer_actions_json(project.handle, out, e); });
}

static sc_status remove_action(Project &project, int32_t index)
{
    return sc_project_layer_action_remove(project.handle, index, project.engine.error.out());
}

// Gives the plate these lines, as from a file. Returns the warnings.
static json give(Project &project, const std::string &layers)
{
    const fs::path file = save({&project}, "given.3mf");
    write_zip_entry(file, ENTRY, document(plate_entry(1, layers)));
    return take_over(project, file);
}

static void add_filament(Engine &engine, int32_t slot = 1)
{
    REQUIRE(engine.select(SC_PRESET_FILAMENT, X1C_PLA, slot) == SC_OK);
}

static std::vector<double> heights(const json &list)
{
    std::vector<double> found;
    for (const json &action : list)
        found.push_back(action["height"]);
    return found;
}

static std::string text_of(const json &warnings)
{
    std::string all;
    for (const json &warning : warnings)
        all += warning["text"].get<std::string>() + "\n";
    return all;
}

static size_t count(const std::string &text, const std::string &part)
{
    size_t found = 0;
    for (size_t at = text.find(part); at != std::string::npos; at = text.find(part, at + part.size()))
        ++found;
    return found;
}

namespace {

struct Sliced
{
    explicit Sliced(Project &project) : slice(project)
    {
        const sc_status status = slice.started == SC_OK ? slice.wait() : slice.started;
        INFO(project.engine.error.message());
        REQUIRE(status == SC_OK);
        gcode    = slice.gcode();
        moves    = slice.preview();
        summary  = slice.summary();
        warnings = summary["warnings"];
    }

    // The tops of the layers that begin last before each of these lines.
    std::vector<double> layers_with(const std::string &line) const
    {
        std::vector<double> found;
        std::istringstream  stream(gcode);
        double              top = 0;
        for (std::string text; std::getline(stream, text);)
            if (boost::starts_with(text, "; Z_HEIGHT: "))
                top = std::stod(text.substr(12));
            else if (text == line)
                found.push_back(top);
        return found;
    }

    // The slots that print the walls of a layer that starts with 1.
    std::vector<int> filaments(size_t layer) const
    {
        std::vector<int>        used;
        const sc_preview_layer &found = moves.layers[layer - 1];
        for (size_t i = found.first_move; i < found.first_move + found.move_count; ++i)
            if (const sc_preview_move &move = moves.moves[i]; move.move == SC_MOVE_EXTRUDE && move.role == SC_ROLE_OUTER_WALL &&
                                                              std::find(used.begin(), used.end(), int(move.filament)) == used.end())
                used.push_back(move.filament);
        return used;
    }

    Slice       slice;
    std::string gcode;
    sc_preview  moves;
    json        summary, warnings;
};

} // namespace

TEST_CASE("Pauses, G-code and changes of the filament come with the plate of a file", "[layer actions][3mf]")
{
    Engine engine;
    add_filament(engine);
    Project first(engine, {CUBE}), second(engine, {CUBE});
    CHECK(actions(first) == json::array());
    const fs::path file = save({&first, &second});
    write_zip_entry(file, ENTRY, document(plate_entry(1, "") + plate_entry(2, PAUSE + "\n" + CHANGE + "\n" + CUSTOM + R"(<layer top_z="15" type="3" extruder="1" color="" extra="" gcode=""/>)")));

    CHECK(take_over(first, file, 1).empty());
    CHECK(actions(first) == json::array());
    const json warnings = take_over(second, file, 2);
    REQUIRE(warnings.size() == 1); // the G-code can come from a stranger
    CHECK(warnings[0]["text"].get<std::string>().find("G-code of its own") != std::string::npos);
    CHECK(warnings[0]["setting"] == nullptr);
    CHECK(actions(second) == json::parse(R"([
        {"height": 6, "type": "pause", "filament": null, "text": "Put in the \"magnet\""},
        {"height": 10, "type": "filament", "filament": 1, "text": null},
        {"height": 12.4, "type": "gcode", "filament": null, "text": "M117 half <way>\nM300"},
        {"height": 15, "type": "template", "filament": null, "text": null}])"));

    // The engine reads the same. Saving and opening again changes nothing.
    const fs::path again  = save({&second, &first}, "again.3mf");
    const auto     loaded = [](const fs::path &path) {
        Slic3r::ConfigSubstitutionContext replaced(Slic3r::ForwardCompatibilitySubstitutionRule::Enable);
        Slic3r::DynamicPrintConfig        settings; // without it, the engine does not read them
        return Slic3r::Model::read_from_file(path.string(), &settings, &replaced, Slic3r::LoadStrategy::LoadModel | Slic3r::LoadStrategy::LoadConfig).plates_custom_gcodes;
    };
    const auto before = loaded(file), after = loaded(again);
    REQUIRE(before.at(1).gcodes.size() == 4);
    CHECK(after.at(0) == before.at(1));
    CHECK(after.count(1) == 0);
    const json list = actions(second);
    take_over(first, again, 1);
    CHECK(actions(first) == list);

    // Another plate replaces them.
    CHECK(take_over(first, again, 2).empty());
    CHECK(actions(first) == json::array());
    CHECK(save({&first}, "plain.3mf") == engine.folder.path / "plain.3mf");
    CHECK(loaded(engine.folder.path / "plain.3mf").empty());
}

TEST_CASE("Slicing carries out what happens at layers", "[layer actions]")
{
    Engine engine;
    add_filament(engine);
    Project      project(engine, {CUBE});
    const Sliced plain(project);
    CHECK(plain.layers_with("M400 U1").empty());

    SECTION("Pauses and G-code")
    {
        give(project, PAUSE + CUSTOM);
        const Sliced sliced(project);
        CHECK(sliced.warnings.empty());
        CHECK(sliced.layers_with("M400 U1") == std::vector{6.});
        CHECK(sliced.layers_with("M117 half <way>") == std::vector{12.4});
        CHECK(sliced.layers_with("M300") == std::vector{12.4});
        CHECK(sliced.moves.layer_count == plain.moves.layer_count);
        CHECK(std::any_of(sliced.moves.moves, sliced.moves.moves + sliced.moves.move_count,
                          [](const sc_preview_move &move) { return move.move == SC_MOVE_OTHER && move.layer == 29; }));
    }
    SECTION("A change of the filament")
    {
        CHECK(give(project, CHANGE).empty());
        const Sliced sliced(project);
        CHECK(sliced.warnings.empty());
        CHECK(sliced.filaments(1) == std::vector{0});
        CHECK(sliced.filaments(49) == std::vector{0});
        CHECK(sliced.filaments(50) == std::vector{1}); // its top is at 10 mm
        CHECK(sliced.filaments(100) == std::vector{1});
        CHECK(used_slots(sliced.summary) == std::vector{0, 1});
    }
    SECTION("A pause and a change at the same layer")
    {
        std::string pause = PAUSE;
        boost::replace_first(pause, "top_z=\"6\"", "top_z=\"10\"");
        give(project, pause + CHANGE);
        const Sliced sliced(project);
        CHECK(sliced.warnings.empty());
        CHECK(sliced.layers_with("M400 U1") == std::vector{10.});
        CHECK(sliced.filaments(50) == std::vector{1});
    }
    SECTION("The list at the start of the slice counts")
    {
        give(project, PAUSE);
        Slice slice(project);
        REQUIRE(slice.started == SC_OK);
        REQUIRE(remove_action(project, 0) == SC_OK);
        REQUIRE(slice.wait() == SC_OK);
        CHECK(count(slice.gcode(), "\nM400 U1\n") == count(plain.gcode, "\nM400 U1\n") + 1);
        CHECK(Sliced(project).layers_with("M400 U1").empty());
    }
}

TEST_CASE("What cannot happen at a layer is left out with a warning", "[layer actions]")
{
    Engine engine;
    add_filament(engine);
    Project    project(engine, {CUBE});
    const auto moved = [](std::string line, const std::string &from, const std::string &to) {
        REQUIRE(line.find("top_z=\"" + from + "\"") != std::string::npos);
        boost::replace_first(line, "top_z=\"" + from + "\"", "top_z=\"" + to + "\"");
        return line;
    };
    const auto set_plate = [&](const char *key, const char *value) {
        REQUIRE(sc_project_setting_set(project.handle, 0, 0, key, value, engine.error.out()) == SC_OK);
    };

    SECTION("Above the last layer, and below the first")
    {
        give(project, moved(PAUSE, "6", "0.05") + PAUSE + moved(CHANGE, "10", "20.5") + moved(CUSTOM, "12.4", "30"));
        const Sliced sliced(project);
        REQUIRE(sliced.warnings.size() == 1);
        const std::string text = text_of(sliced.warnings);
        for (const char *part : {"pause at 0.05 mm", "filament 2 at 20.5 mm", "G-code at 30 mm"})
            CHECK(text.find(part) != std::string::npos);
        CHECK(text.find("6 mm") == std::string::npos);
        CHECK(sliced.warnings[0]["blocking"] == false);
        CHECK(sliced.layers_with("M400 U1") == std::vector{6.});
        CHECK(sliced.layers_with("M300").empty()); // the engine alone would do it before the last layer
        CHECK(used_slots(sliced.summary) == std::vector{0});
        CHECK(actions(project).size() == 4); // a taller model can have them again
    }
    SECTION("Two at the same layer")
    {
        give(project, PAUSE + moved(CUSTOM, "12.4", "6.05"));
        const Sliced sliced(project);
        REQUIRE(sliced.warnings.size() == 1);
        CHECK(text_of(sliced.warnings).find("pause at 6 mm") != std::string::npos);
        CHECK(sliced.layers_with("M400 U1").empty());
        CHECK(sliced.layers_with("M300") == std::vector{6.});
    }
    SECTION("Many at the same layer")
    {
        std::string layers;
        for (const char *height : {"6", "6.01", "6.02", "6.03", "6.04"})
            layers += "<layer top_z=\"" + std::string(height) + R"(" type="4" extruder="1" color="" extra="M118 )" + height + R"("/>)";
        give(project, moved(PAUSE, "6", "4") + layers);
        const Sliced sliced(project);
        REQUIRE(sliced.warnings.size() == 1);
        CHECK(text_of(sliced.warnings).find("G-code at 6 mm, G-code at 6.01 mm, G-code at 6.02 mm, G-code at 6.03 mm.") != std::string::npos);
        CHECK(sliced.layers_with("M118 6.04") == std::vector{6.}); // the last one, as in the engine
        CHECK(count(sliced.gcode, "\nM118 6") == 1);
        CHECK(sliced.layers_with("M400 U1") == std::vector{4.});
    }
    SECTION("Object by object")
    {
        give(project, PAUSE + CHANGE);
        set_plate("print_sequence", "\"by object\"");
        const Sliced sliced(project);
        REQUIRE(sliced.warnings.size() == 1);
        CHECK(sliced.warnings[0]["setting"] == "print_sequence");
        CHECK(text_of(sliced.warnings).find("pause at 6 mm, change to filament 2 at 10 mm") != std::string::npos);
        CHECK(sliced.layers_with("M400 U1").empty());
        CHECK(used_slots(sliced.summary) == std::vector{0});
    }
    SECTION("Objects with several filaments")
    {
        give(project, PAUSE + CHANGE);
        REQUIRE(project.add(CUBE) == SC_OK);
        REQUIRE(project.place({{60, 60, 0}, {0, 0, 0}, {1, 1, 1}}, 1) == SC_OK);
        REQUIRE(Settings(project, 1).filament(1) == SC_OK);
        const Sliced sliced(project);
        REQUIRE(sliced.warnings.size() == 1);
        CHECK(text_of(sliced.warnings).find("several filaments") != std::string::npos);
        CHECK(text_of(sliced.warnings).find("change to filament 2 at 10 mm") != std::string::npos);
        CHECK(sliced.layers_with("M400 U1") == std::vector{6.});
        CHECK(sliced.filaments(100).size() == 2);
    }
    SECTION("A spiral vase")
    {
        give(project, PAUSE + CHANGE);
        set_plate("spiral_mode", "\"1\"");
        const Sliced sliced(project);
        REQUIRE(sliced.warnings.size() == 1);
        CHECK(sliced.warnings[0]["setting"] == "spiral_mode");
        CHECK(sliced.layers_with("M400 U1") == std::vector{6.});
        CHECK(used_slots(sliced.summary) == std::vector{0});
    }
    SECTION("A printer without G-code for it")
    {
        give(project, PAUSE + R"(<layer top_z="8" type="3" extruder="1" color="" extra="" gcode=""/>)");
        REQUIRE(engine.set(SC_PRESET_PRINTER, "machine_pause_gcode", "") == SC_OK);
        REQUIRE(engine.set(SC_PRESET_PRINTER, "template_custom_gcode", "") == SC_OK);
        const Sliced sliced(project);
        REQUIRE(sliced.warnings.size() == 2);
        CHECK(sliced.warnings[0]["setting"] == "machine_pause_gcode");
        CHECK(sliced.warnings[1]["setting"] == "template_custom_gcode");
        REQUIRE(engine.set(SC_PRESET_PRINTER, "template_custom_gcode", "M118 from the template") == SC_OK);
        REQUIRE(engine.set(SC_PRESET_PRINTER, "machine_pause_gcode", "M25") == SC_OK);
        const Sliced other(project);
        CHECK(other.warnings.empty());
        CHECK(other.layers_with("M25") == std::vector{6.});
        CHECK(other.layers_with("M118 from the template") == std::vector{8.});
    }
    SECTION("Many of them")
    {
        std::string layers;
        for (int i = 0; i < 40; ++i)
            layers += moved(PAUSE, "6", std::to_string(30 + i));
        give(project, layers);
        const std::string text = text_of(Sliced(project).warnings);
        CHECK(count(text, "pause at") == 5);
        CHECK(text.find("35 more") != std::string::npos);
    }
}

TEST_CASE("Changes of the filament follow the slots", "[layer actions]")
{
    Engine engine;
    add_filament(engine, 1);
    add_filament(engine, 2);
    Project           project(engine, {CUBE});
    const std::string to_first  = R"(<layer top_z="2" type="2" extruder="1" color="" extra=""/>)",
                      to_second = R"(<layer top_z="4" type="2" extruder="2" color="" extra=""/>)",
                      to_third  = R"(<layer top_z="6" type="2" extruder="3" color="" extra=""/>)",
                      to_fourth = R"(<layer top_z="8" type="2" extruder="4" color="" extra=""/>)";
    const auto filaments = [&] {
        std::map<double, int> found;
        for (const json &action : actions(project))
            found[action["height"]] = action["filament"];
        return found;
    };
    const json warnings = give(project, to_first + to_second + to_third + to_fourth);
    REQUIRE(warnings.size() == 1);
    CHECK(text_of(warnings).find("change to filament 4 at 8 mm") != std::string::npos);
    CHECK(filaments() == std::map<double, int>{{2, 0}, {4, 1}, {6, 2}});

    Snapshot before(project);
    REQUIRE(sc_filament_remove(engine.handle, 1, engine.error.out()) == SC_OK);
    CHECK(filaments() == std::map<double, int>{{2, 0}, {6, 1}});
    REQUIRE(remove_action(project, 0) == SC_OK);
    CHECK(filaments() == std::map<double, int>{{6, 1}});
    before.restore(); // follows the slot that was removed since
    CHECK(filaments() == std::map<double, int>{{2, 0}, {6, 1}});

    // Settings with fewer filaments
    const fs::path file = save({&project}, "two.3mf");
    REQUIRE(sc_filament_remove(engine.handle, 1, engine.error.out()) == SC_OK);
    CHECK(filaments() == std::map<double, int>{{2, 0}});
    CHECK(Sliced(project).warnings.empty()); // it has this filament anyway
    const fs::path one = save({&project}, "one.3mf");
    engine.json([&](char **out, sc_error *e) { return sc_file_settings_apply(engine.handle, file.c_str(), out, e); });
    CHECK(take_over(project, file).empty());
    CHECK(filaments() == std::map<double, int>{{2, 0}, {6, 1}});
    engine.json([&](char **out, sc_error *e) { return sc_file_settings_apply(engine.handle, one.c_str(), out, e); });
    CHECK(filaments() == std::map<double, int>{{2, 0}});
}

TEST_CASE("Removing what happens at a layer", "[layer actions]")
{
    Engine  engine;
    Project project(engine, {CUBE});
    give(project, PAUSE + CUSTOM);
    Snapshot before(project);
    for (const int32_t index : {-1, 2, 1000})
        CHECK(remove_action(project, index) == SC_INVALID_ARGUMENT);
    CHECK(heights(actions(project)) == std::vector{6., 12.4});
    REQUIRE(remove_action(project, 0) == SC_OK);
    CHECK(heights(actions(project)) == std::vector{12.4});
    REQUIRE(remove_action(project, 0) == SC_OK);
    CHECK(actions(project) == json::array());
    CHECK(remove_action(project, 0) == SC_INVALID_ARGUMENT);
    before.restore();
    CHECK(heights(actions(project)) == std::vector{6., 12.4});

    char *out = nullptr;
    CHECK(sc_project_layer_actions_json(nullptr, &out, engine.error.out()) == SC_INVALID_ARGUMENT);
    CHECK(sc_project_layer_actions_json(project.handle, nullptr, engine.error.out()) == SC_INVALID_ARGUMENT);
    CHECK(sc_project_layer_action_remove(nullptr, 0, engine.error.out()) == SC_INVALID_ARGUMENT);
}

TEST_CASE("The prime tower has a place when only a layer changes the filament", "[layer actions][tower]")
{
    Engine engine;
    add_filament(engine);
    Project project(engine, {CUBE});
    give(project, CHANGE);
    const Sliced sliced(project);
    const auto   place = [&](const char *key) { return std::stod(used_setting(sliced.gcode, key)); };
    const auto   tower = [&](const sc_preview_move &move) { return move.move == SC_MOVE_EXTRUDE && move.role == SC_ROLE_PRIME_TOWER; };
    REQUIRE(std::any_of(sliced.moves.moves, sliced.moves.moves + sliced.moves.move_count, tower));
    const json saved = saved_settings(save({&project}));
    CHECK(std::stod(saved["wipe_tower_x"][0].get<std::string>()) == Approx(place("wipe_tower_x")));
    CHECK(std::stod(saved["wipe_tower_y"][0].get<std::string>()) == Approx(place("wipe_tower_y")));

    // Arranging keeps models away from it.
    REQUIRE(project.place({{place("wipe_tower_x") + 10, place("wipe_tower_y") + 10, 0}, {0, 0, 0}, {1, 1, 1}}) == SC_OK);
    for (int i = 0; i < 40; ++i)
        REQUIRE(project.add(CUBE) == SC_OK);
    char *out = nullptr;
    REQUIRE(sc_project_arrange(project.handle, nullptr, 0, nullptr, &out, engine.error.out()) == SC_OK);
    sc_string_free(out);
    CHECK(Sliced(project).warnings.empty());
}

TEST_CASE("Lists of layers in strange files", "[layer actions][3mf]")
{
    Engine  engine;
    Project project(engine, {CUBE});
    const fs::path file = save({&project});
    const auto read = [&](const std::string &text) {
        write_zip_entry(file, ENTRY, text);
        return take_over(project, file);
    };

    SECTION("Old ones, without types and plates")
    {
        const json warnings = read(document(R"(<layer top_z="9" extruder="1" color="" gcode="M118 hello"/><layer top_z="3" extruder="1" color="Wait" gcode="M601"/>)"
                                            R"(<layer top_z="5" extruder="1" color="#FF0000" gcode="M600"/>)"));
        CHECK(actions(project) == json::parse(R"([{"height": 3, "type": "pause", "filament": null, "text": "Wait"},
                                                  {"height": 9, "type": "gcode", "filament": null, "text": "M118 hello"}])"));
        REQUIRE(warnings.size() == 2);
        CHECK(text_of(warnings).find("change of the colour by hand at 5 mm") != std::string::npos);
        CHECK(text_of(warnings).find("G-code of its own") != std::string::npos);
    }
    SECTION("With things this app does not know")
    {
        const json warnings = read(document(plate_entry(1, R"(<layer top_z="4" type="0" extruder="1" color="#FF0000" extra=""/><layer top_z="5" type="5" extruder="1" color="" extra=""/>)"
                                                           R"(<layer top_z="6" type="77" extruder="1" color="" extra=""/><layer top_z="-3" type="1" extruder="1" color="" extra=""/>)"
                                                           R"(<layer top_z="7" type="2" extruder="0" color="" extra=""/><layer top_z="8" type="2" extruder="-4" color="" extra=""/>)" + PAUSE)));
        CHECK(heights(actions(project)) == std::vector{6.});
        CHECK(warnings.size() == 2);
        const std::string text = text_of(warnings);
        for (const char *part : {"by hand at 4 mm", "something unknown at 5 mm", "something unknown at 6 mm", "pause at -3 mm", "change to filament 0 at 7 mm", "change to filament -4 at 8 mm"})
            CHECK(text.find(part) != std::string::npos);
    }
    SECTION("With heights that are no numbers")
    {
        // The library for C++ can read these, and then they cannot be sorted.
        for (const char *height : {"nan", "inf", "-inf", "1e999", "0"}) {
            CAPTURE(height);
            write_zip_entry(file, ENTRY, document(plate_entry(1, CUSTOM + R"(<layer top_z=")" + height + R"(" type="1" extruder="1" color="" extra=""/>)" + PAUSE)));
            char           *out    = nullptr;
            const sc_status status = sc_project_plate_take_over(project.handle, file.c_str(), 1, &out, engine.error.out());
            sc_string_free(out);
            CHECK((status == SC_OK || status == SC_FILE_ERROR));
            if (status == SC_OK)
                CHECK(heights(actions(project)) == std::vector{6., 12.4});
        }
    }
    SECTION("Damaged")
    {
        give(project, PAUSE);
        REQUIRE(sc_project_name_set(project.handle, "stays", engine.error.out()) == SC_OK);
        for (const std::string &text : {std::string("<custom_gcodes_per_layer>"), document(plate_entry(1, "<layer type=\"1\" extruder=\"1\"/>")), document(plate_entry(1, "<layer/>")),
                                        document(plate_entry(1, R"(<layer top_z="high" type="1" extruder="1" color="" extra=""/>)")),
                                        document(plate_entry(1, R"(<layer top_z="6" type="pause" extruder="1" color="" extra=""/>)")), std::string("no XML")}) {
            CAPTURE(text);
            write_zip_entry(file, ENTRY, text);
            char *out = nullptr;
            CHECK(sc_project_plate_take_over(project.handle, file.c_str(), 1, &out, engine.error.out()) == SC_FILE_ERROR);
            CHECK(out == nullptr);
        }
        CHECK(heights(actions(project)) == std::vector{6.});
        CHECK(read(document("")).empty());
        CHECK(actions(project) == json::array());
        CHECK(read("<other/>").empty());
    }
    SECTION("Not in order")
    {
        const json warnings = read(document(plate_entry(1, CUSTOM + PAUSE)));
        CHECK(heights(actions(project)) == std::vector{6., 12.4});
        const Sliced sliced(project);
        CHECK(sliced.layers_with("M400 U1") == std::vector{6.});
        CHECK(sliced.layers_with("M300") == std::vector{12.4});
    }
}

TEST_CASE("The file for a printer pauses too", "[layer actions][sliced 3mf]")
{
    Engine  engine;
    Project project(engine, {CUBE});
    give(project, PAUSE);
    Slice slice(project);
    REQUIRE(slice.wait() == SC_OK);
    const fs::path path = engine.folder.path / "plate.gcode.3mf";
    REQUIRE(sc_result_export_3mf(slice.result, path.c_str(), engine.error.out()) == SC_OK);
    CHECK(read_zip_entry(path, "Metadata/plate_1.gcode").find("\nM400 U1\n") != std::string::npos);
    CHECK(read_zip_entry(path, ENTRY).find("magnet") != std::string::npos);
}

TEST_CASE("Other printers pause with their own G-code", "[layer actions]")
{
    Engine engine;
    REQUIRE(sc_vendor_install(engine.handle, "Prusa", engine.error.out()) == SC_OK);
    REQUIRE(engine.select(SC_PRESET_PRINTER, MK4) == SC_OK);
    Project project(engine, {CUBE});
    give(project, PAUSE);
    const Sliced sliced(project);
    CHECK(sliced.warnings.empty());
    CHECK(count(sliced.gcode, "\nM601\n") == 1);
    CHECK(sliced.gcode.find("\nM400 U1\n") == std::string::npos);
}
