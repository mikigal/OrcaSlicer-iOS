// Test prints: what can be chosen, what the G-code does with the height, where their settings count, and what a result means.
#include "emboss.hpp"
#include "support.hpp"

#include <catch2/catch_approx.hpp>
#include <catch2/catch_test_macros.hpp>
#include <catch2/generators/catch_generators.hpp>

#include <boost/algorithm/string/predicate.hpp>
#include <boost/filesystem/operations.hpp>

#include <algorithm>
#include <cmath>
#include <map>
#include <optional>
#include <regex>
#include <set>
#include <sstream>

using Catch::Approx;
using nlohmann::json;
namespace fs = boost::filesystem;

static constexpr const char *MK4 = "Prusa MK4 0.4 nozzle", *H2D = "Bambu Lab H2D 0.4 nozzle", *KLIPPER = "MyKlipper 0.4 nozzle", *REPRAP = "MyRRF 0.4 nozzle",
                            *REPETIER = "MyRepetier 0.4 nozzle", *BELT = "MyBeltPrinter 0.4 nozzle";


static const std::vector<std::string> KINDS = {"temperature", "maxFlowrate", "pressureAdvanceTower", "pressureAdvanceLine", "pressureAdvancePattern", "flowRatio",
                                               "retraction", "cornering", "inputShapingFrequency", "inputShapingDamping", "vfa"};

static constexpr const char *NO_PA = "Please input valid values:\nStart PA: >= 0.0\nEnd PA: > Start PA\nPA step: >= 0.001";
static constexpr const char *NO_TEMPERATURE = "Please input valid values:\nStart temp: <= 500\nEnd temp: >= 155\nStart temp >= End temp + 5";
static constexpr const char *NO_RANGE = "Please input valid values:\nstart > 0\nstep >= 0\nend > start + step";

static void use_printer(Engine &engine, const char *vendor, const char *printer)
{
    const sc_status installed = sc_vendor_install(engine.handle, vendor, engine.error.out());
    INFO(engine.error.message());
    REQUIRE(installed == SC_OK);
    REQUIRE(engine.select(SC_PRESET_PRINTER, printer) == SC_OK);
}

static json calibrations(Engine &engine)
{
    return engine.json([&](char **out, sc_error *e) { return sc_calibrations_json(engine.handle, out, e); });
}

static json calibration(Engine &engine, const std::string &kind)
{
    for (const json &item : calibrations(engine))
        if (item["kind"] == kind)
            return item;
    FAIL("There is no " << kind);
    return {};
}

static json with_key(const json &list, const char *key, const std::string &value)
{
    const auto found = std::find_if(list.begin(), list.end(), [&](const json &item) { return item[key] == value; });
    INFO(list.dump() << " needs " << value);
    REQUIRE(found != list.end());
    return *found;
}

static json field(const json &calibration, const std::string &key) { return with_key(calibration["fields"], "key", key); }

static json checked(Engine &engine, const std::string &kind, const json &values = json::object())
{
    return engine.json([&](char **out, sc_error *e) { return sc_calibration_check_json(engine.handle, kind.c_str(), values.dump().c_str(), out, e); });
}

// A project that is a calibration.
struct Test : Project
{
    Test(Engine &engine, const std::string &kind, const json &values = json::object()) : Project(engine)
    {
        sc_project *made = nullptr;
        const sc_status status = sc_calibration_create(engine.handle, kind.c_str(), values.dump().c_str(), &made, engine.error.out());
        INFO(engine.error.message());
        REQUIRE(status == SC_OK);
        sc_project_destroy(handle);
        handle = made;
    }
    json info()
    {
        return engine.json([this](char **out, sc_error *e) { return sc_project_calibration_json(handle, out, e); });
    }
    std::string gcode()
    {
        Slice           slice(*this);
        const sc_status status = slice.started == SC_OK ? slice.wait() : slice.started;
        INFO(engine.error.message());
        REQUIRE(status == SC_OK);
        return slice.gcode();
    }
};

static json result(Engine &engine, const json &calibration, const json &reading)
{
    return engine.json([&](char **out, sc_error *e) { return sc_calibration_result_json(engine.handle, calibration.dump().c_str(), reading.dump().c_str(), out, e); });
}

// The new value of a setting, or null when the result does not change it.
static json new_value(const json &result, const std::string &key)
{
    for (const json &change : result)
        if (change["key"] == key)
            return change["value"];
    return nullptr;
}

// --- Reading the G-code ----------------------------------------------------------------------------------------------

struct Command
{
    double      z; // the top of its layer, 0 before the first one
    std::string line;
};

// The commands that begin with `start`, without what the printer does after the last layer. Before the first one, only `from` 0 gives them.
static std::vector<Command> commands(const std::string &gcode, const std::string &start, double from = 0.01)
{
    std::vector<Command> found;
    std::istringstream   lines(gcode);
    std::string          line;
    double               z    = 0;
    while (std::getline(lines, line)) {
        for (const char *comment : {"; Z_HEIGHT: ", ";Z:"})
            if (boost::algorithm::starts_with(line, comment))
                z = std::stod(line.substr(std::string(comment).size()));
        if (boost::algorithm::starts_with(line, "; filament end gcode") || boost::algorithm::starts_with(line, "; MACHINE_END_GCODE_START"))
            break;
        if (z >= from && boost::algorithm::starts_with(line, start))
            found.push_back({z, line});
    }
    return found;
}

// The number after `word`, for each layer that has such a command. The last one counts.
static std::map<double, double> values_by_height(const std::string &gcode, const std::string &start, const std::string &word)
{
    std::map<double, double> values;
    for (const Command &command : commands(gcode, start))
        if (const size_t at = command.line.find(word); at != std::string::npos)
            values[command.z] = std::stod(command.line.substr(at + word.size()));
    return values;
}

// What was set last at this height.
static double value_at(const std::map<double, double> &values, double z)
{
    auto found = values.upper_bound(z + 1e-6);
    REQUIRE(found != values.begin());
    return std::prev(found)->second;
}

// The highest value in each layer, of the lines of these types.
static std::map<double, double> highest(Slice &slice, const Roles &roles, std::optional<sc_preview_value> value)
{
    const sc_preview   preview = slice.preview();
    std::vector<float> values(preview.move_count);
    if (value)
        REQUIRE(sc_result_preview_values(slice.result, *value, values.data(), values.size(), slice.engine.error.out()) == SC_OK);
    std::map<double, double> found;
    for (size_t i = 0; i < preview.move_count; ++i) {
        const sc_preview_move &move = preview.moves[i];
        if (move.move != SC_MOVE_EXTRUDE || roles.count(move.role) == 0)
            continue;
        double &most = found[preview.layers[move.layer].z];
        most         = std::max<double>(most, value ? values[i] : move.feedrate);
    }
    return found;
}

// --- What there is to choose -----------------------------------------------------------------------------------------

TEST_CASE("The calibrations follow the printer", "[calibration]")
{
    Engine engine;
    json   list = calibrations(engine);
    std::vector<std::string> kinds;
    for (const json &item : list) {
        kinds.push_back(item["kind"]);
        CAPTURE(item["kind"]);
        CHECK(boost::algorithm::starts_with(item["guide"].get<std::string>(), "https://www.orcaslicer.com/wiki/"));
        CHECK(item["fields"].empty() == !item["problem"].is_null());
        // The usual values can always be printed, and every value of a choice belongs to a field.
        if (item["problem"].is_null())
            CHECK(checked(engine, item["kind"])["problem"].is_null());
        std::set<std::string> keys;
        for (const json &field : item["fields"])
            CHECK(keys.insert(field["key"].get<std::string>()).second);
        for (const json &field : item["fields"])
            if (field["type"] == "choice") {
                with_key(field["choices"], "value", field["value"]);
                for (const json &choice : field["choices"]) {
                    const json usual = choice.value("values", json::object());
                    for (const auto &[key, value] : usual.items())
                        CHECK(keys.count(key) == 1);
                }
            }
    }
    CHECK(kinds == KINDS);

    // Bambu Lab's firmware has no command for input shaping.
    CHECK(calibration(engine, "inputShapingFrequency")["problem"] ==
          "Input shaping is not supported by Marlin < 2.1.2.\nCheck your firmware version and update your G-code flavor to ´Marlin 2´.");
    CHECK(calibration(engine, "inputShapingDamping")["problem"] == calibration(engine, "inputShapingFrequency")["problem"]);
    CHECK(field(calibration(engine, "cornering"), "end")["unit"] == "mm/s");
    CHECK(calibration(engine, "pressureAdvanceLine")["group"] == "Pressure advance");
    CHECK(calibration(engine, "vfa")["group"].is_null());

    use_printer(engine, "Custom", KLIPPER);
    json shaping = calibration(engine, "inputShapingFrequency");
    CHECK(shaping["problem"].is_null());
    std::vector<std::string> shapers;
    const json               shaper = field(shaping, "shaper");
    for (const json &choice : shaper["choices"])
        shapers.push_back(choice["value"]);
    CHECK(shapers == std::vector<std::string>{"Default", "ZV", "MZV", "ZVD", "EI", "2HUMP_EI", "3HUMP_EI"});
    field(shaping, "endY");

    REQUIRE(engine.select(SC_PRESET_PRINTER, REPRAP) == SC_OK);
    shaping = calibration(engine, "inputShapingFrequency");
    CHECK(shaping["problem"].is_null());
    CHECK(shaping["fields"].size() == 5); // one range for both axes
    CHECK(calibration(engine, "inputShapingDamping")["fields"].size() == 5);
    CHECK(shaping.dump().find("RepRapFirmware version => 3.4.0") != std::string::npos);

    REQUIRE(engine.select(SC_PRESET_PRINTER, REPETIER) == SC_OK);
    CHECK(calibration(engine, "cornering")["problem"] == "This calibration needs Klipper, RepRapFirmware or Marlin.");
    CHECK(calibration(engine, "inputShapingDamping")["problem"] == "Input shaping is only supported by Klipper, RepRapFirmware and Marlin 2.");
    CHECK(calibration(engine, "vfa")["problem"].is_null());

    REQUIRE(engine.select(SC_PRESET_PRINTER, BELT) == SC_OK);
    const std::string belt = "Calibrations are not available for belt printers in this app.";
    list = calibrations(engine);
    CHECK(list.size() == KINDS.size());
    for (const json &item : list)
        CHECK(item["problem"] == belt);
    CHECK(checked(engine, "temperature")["problem"] == belt);
    sc_project *made = nullptr;
    CHECK(sc_calibration_create(engine.handle, "temperature", nullptr, &made, engine.error.out()) == SC_UNSUPPORTED);
    CHECK(engine.error.message() == belt);
    CHECK(made == nullptr);
}

TEST_CASE("Calibrations need a printer", "[calibration]")
{
    Engine engine(nullptr);
    char  *text = nullptr;
    CHECK(sc_calibrations_json(engine.handle, &text, engine.error.out()) != SC_OK);
    CHECK(sc_calibration_check_json(engine.handle, "vfa", nullptr, &text, engine.error.out()) != SC_OK);
    CHECK(text == nullptr);
}

TEST_CASE("Marlin 2 has a test for junction deviation or for jerk", "[calibration]")
{
    Engine engine(nullptr);
    use_printer(engine, "Prusa", MK4);
    REQUIRE(engine.set(SC_PRESET_PRINTER, "machine_max_junction_deviation", {"0", "0"}) == SC_OK);
    CHECK(field(calibration(engine, "cornering"), "end")["value"] == "15");
    CHECK(calibration(engine, "cornering").dump().find("Marlin 2 Classic Jerk detected") != std::string::npos);

    REQUIRE(engine.set(SC_PRESET_PRINTER, "machine_max_junction_deviation", {"0.01", "0.01"}) == SC_OK);
    const json cornering = calibration(engine, "cornering");
    CHECK(field(cornering, "start")["value"] == "0");
    CHECK(field(cornering, "end")["value"] == "0.25");
    CHECK(field(cornering, "end")["unit"] == "mm");
    CHECK(cornering.dump().find("Marlin 2 Junction Deviation detected") != std::string::npos);
    CHECK(checked(engine, "cornering", {{"end", "0.3"}})["notes"] == json{"NOTE: High values may cause Layer shift (>0.250)"});
    CHECK(checked(engine, "cornering", {{"end", "0.31"}})["problem"] == "Please input valid values:\n(0 <= Cornering <= 0.300)");

    Test       test(engine, "cornering", {{"start", "0.05"}, {"end", "0.2"}});
    const auto deviations = values_by_height(test.gcode(), "M205 J", "J");
    CHECK(value_at(deviations, 0.2) == Approx(0.05).margin(0.001));
    CHECK(value_at(deviations, 60) == Approx(0.2).margin(0.001));
    CHECK(value_at(deviations, 30) == Approx(0.125).margin(0.002));

    json found = result(engine, test.info(), {{"height", "30"}});
    REQUIRE(found.size() == 1);
    CHECK(found[0]["preset"] == MK4);
    CHECK(found[0]["before"] == json{"0.01", "0.01"});
    CHECK(new_value(found, "machine_max_junction_deviation") == json{"0.125", "0.125"});
}

TEST_CASE("The usual values follow the filament and the extruder", "[calibration]")
{
    Engine     engine;
    const auto usual = [&](const char *kind, const char *key) { return field(calibration(engine, kind), key)["value"].get<std::string>(); };
    CHECK(usual("temperature", "material") == "pla");
    CHECK(usual("temperature", "start") == "230");
    CHECK(usual("temperature", "end") == "190");
    CHECK(usual("pressureAdvanceTower", "extruderType") == "direct");
    CHECK(usual("pressureAdvanceTower", "end") == "0.1");
    CHECK(usual("pressureAdvancePattern", "step") == "0.005");

    REQUIRE(engine.select(SC_PRESET_FILAMENT, X1C_PETG) == SC_OK);
    CHECK(usual("temperature", "material") == "petg");
    CHECK(usual("temperature", "start") == "250");
    CHECK(usual("temperature", "end") == "230");
    for (const auto &[type, material] : std::map<std::string, std::string>{{"ASA", "abs"}, {"ABS", "abs"}, {"TPU-AMS", "tpu"}, {"PET-CF", "petCf"}, {"PA-CF", "paCf"}, {"PVA", "custom"}}) {
        REQUIRE(engine.set(SC_PRESET_FILAMENT, "filament_type", {type}) == SC_OK);
        CHECK(usual("temperature", "material") == material);
    }
    REQUIRE(engine.set(SC_PRESET_FILAMENT, "filament_type", {"PVA"}) == SC_OK);
    REQUIRE(engine.set(SC_PRESET_FILAMENT, "nozzle_temperature_range_low", {"203", "203"}) == SC_OK);
    REQUIRE(engine.set(SC_PRESET_FILAMENT, "nozzle_temperature_range_high", {"248", "248"}) == SC_OK);
    CHECK(usual("temperature", "start") == "245");
    CHECK(usual("temperature", "end") == "205");

    REQUIRE(engine.set(SC_PRESET_PRINTER, "extruder_type", {"Bowden"}) == SC_OK);
    CHECK(usual("pressureAdvanceTower", "extruderType") == "bowden");
    CHECK(usual("pressureAdvanceTower", "end") == "1");
    CHECK(usual("pressureAdvanceTower", "step") == "0.02");
    CHECK(usual("pressureAdvancePattern", "step") == "0.05");

    // Without a value of a person, that of the choice counts.
    json values = checked(engine, "temperature", {{"material", "abs"}, {"end", "220"}})["values"];
    CHECK(values == json{{"material", "abs"}, {"start", "270"}, {"end", "220"}, {"scale", "1"}});
    values = checked(engine, "pressureAdvanceLine", {{"extruderType", "direct"}})["values"];
    CHECK(values == json{{"extruderType", "direct"}, {"start", "0"}, {"end", "0.1"}, {"step", "0.002"}, {"numbers", "1"}});
}

TEST_CASE("Values are checked as in the desktop app", "[calibration]")
{
    Engine engine;
    struct Wrong { const char *kind; json values; std::string problem; };
    const std::vector<Wrong> wrong = {
        {"temperature", {{"start", "200"}, {"end", "200"}}, NO_TEMPERATURE},
        {"temperature", {{"start", "warm"}}, NO_TEMPERATURE},
        {"temperature", {{"start", ""}}, NO_TEMPERATURE},
        {"temperature", {{"start", "0x10"}}, NO_TEMPERATURE},
        {"temperature", {{"start", "nan"}}, NO_TEMPERATURE},
        {"temperature", {{"start", "1e3"}}, NO_TEMPERATURE},
        {"temperature", {{"start", "230,5"}}, NO_TEMPERATURE},
        {"temperature", {{"material", "wood"}}, "Filament type: there is no choice \"wood\"."},
        {"maxFlowrate", {{"start", "0"}}, NO_RANGE},
        {"maxFlowrate", {{"step", "0"}}, NO_RANGE},
        {"maxFlowrate", {{"step", "15.1"}}, NO_RANGE},
        {"maxFlowrate", {{"step", "0.001"}}, "These are too many steps. Use a larger step."},
        {"retraction", {{"start", "-0.1"}}, NO_RANGE},
        {"retraction", {{"end", "0.05"}}, NO_RANGE},
        {"pressureAdvanceTower", {{"start", "-0.001"}}, NO_PA},
        {"pressureAdvanceTower", {{"step", "0.0009"}}, NO_PA},
        {"pressureAdvanceLine", {{"end", "0.001"}}, NO_PA},
        {"pressureAdvancePattern", {{"start", "0.08"}}, NO_PA},
        {"pressureAdvancePattern", {{"speeds", {"100", "50.5"}}}, "Accelerations and speeds are whole numbers above 0."},
        {"pressureAdvancePattern", {{"accelerations", {"0"}}}, "Accelerations and speeds are whole numbers above 0."},
        {"pressureAdvancePattern", {{"accelerations", {"fast"}}}, "Accelerations and speeds are whole numbers above 0."},
        {"pressureAdvancePattern", {{"accelerations", {"1000", "200"}}, {"speeds", {"50", "200"}}}, "Acceleration values must be greater than speed values.\nPlease verify the inputs."},
        {"cornering", {{"start", "15"}}, "Please input valid values:\n(0 <= Cornering <= 100.000)"},
        {"cornering", {{"end", "101"}}, "Please input valid values:\n(0 <= Cornering <= 100.000)"},
        {"flowRatio", {{"type", "pass3"}}, "Calibration Test Type: there is no choice \"pass3\"."},
        {"vfa", {{"start", "10"}}, "Please input valid values:\nstart > 10\nstep >= 0\nend > start + step"},
        {"vfa", {{"end", "45"}}, "Please input valid values:\nstart > 10\nstep >= 0\nend > start + step"},
    };
    for (const auto &[kind, values, problem] : wrong) {
        CAPTURE(kind, values.dump());
        CHECK(checked(engine, kind, values)["problem"] == problem);
        sc_project *made = nullptr;
        CHECK(sc_calibration_create(engine.handle, kind, values.dump().c_str(), &made, engine.error.out()) == SC_VALIDATION_ERROR);
        CHECK(engine.error.message() == problem);
        CHECK(made == nullptr);
    }

    use_printer(engine, "Custom", KLIPPER);
    const std::string frequency = "Please input valid values:\n(0 < FreqStart < FreqEnd < 500)", factor = "Please input a valid damping factor (0 < Damping/zeta factor <= 1)";
    CHECK(checked(engine, "inputShapingFrequency", {{"startY", "110"}})["problem"] == frequency);
    CHECK(checked(engine, "inputShapingFrequency", {{"endX", "501"}})["problem"] == frequency);
    CHECK(checked(engine, "inputShapingFrequency", {{"startX", "-1"}})["problem"] == frequency);
    CHECK(checked(engine, "inputShapingFrequency", {{"damping", "1"}})["problem"] == factor);
    CHECK(checked(engine, "inputShapingFrequency", {{"damping", "0"}})["problem"].is_null());
    CHECK(checked(engine, "inputShapingFrequency", {{"shaper", "DAA"}})["problem"] == "Input shaper type: there is no choice \"DAA\"."); // only RepRapFirmware has it
    CHECK(checked(engine, "inputShapingDamping", {{"frequencyY", "501"}})["problem"] == "Please input valid values:\n(0 < Freq < 500)");
    CHECK(checked(engine, "inputShapingDamping", {{"start", "0.4"}})["problem"] == "Please input a valid damping factor (0 <= DampingStart < DampingEnd <= 1)");

    // What an app never sends.
    char      *text = nullptr;
    const auto call = [&](const char *kind, const char *values) { return sc_calibration_check_json(engine.handle, kind, values, &text, engine.error.out()); };
    CHECK(call("colour", nullptr) == SC_INVALID_ARGUMENT);
    CHECK(engine.error.message() == "There is no calibration \"colour\".");
    CHECK(call("temperature", R"({"step": "5"})") == SC_INVALID_ARGUMENT);
    CHECK(engine.error.message() == "This calibration has no value \"step\".");
    CHECK(call("temperature", R"({"start": 230})") == SC_INVALID_ARGUMENT);
    CHECK(call("temperature", R"({"scale": "yes"})") == SC_INVALID_ARGUMENT);
    CHECK(call("pressureAdvancePattern", R"({"speeds": "100"})") == SC_INVALID_ARGUMENT);
    CHECK(call("pressureAdvancePattern", R"({"speeds": [100]})") == SC_INVALID_ARGUMENT);
    CHECK(call("temperature", "[]") == SC_INVALID_ARGUMENT);
    CHECK(call("temperature", "{") == SC_INVALID_ARGUMENT);
    CHECK(call(nullptr, "{}") == SC_INVALID_ARGUMENT);
    CHECK(text == nullptr);
}

TEST_CASE("Values are rounded and get notes", "[calibration]")
{
    Engine engine;
    json   found = checked(engine, "temperature", {{"start", "238"}, {"end", "100"}});
    CHECK(found["problem"].is_null());
    CHECK(found["values"]["start"] == "235");
    CHECK(found["values"]["end"] == "155");
    CHECK(checked(engine, "temperature", {{"start", "600"}})["values"]["start"] == "500");

    CHECK(checked(engine, "temperature")["notes"].empty());
    found = checked(engine, "temperature", {{"start", "290"}});
    REQUIRE(found["notes"].size() == 1);
    CHECK(boost::algorithm::starts_with(found["notes"][0].get<std::string>(), "The preset of this filament recommends "));

    CHECK(checked(engine, "cornering", {{"end", "20"}})["notes"].empty());
    CHECK(checked(engine, "cornering", {{"end", "21"}})["notes"] == json{"NOTE: High values may cause Layer shift (>20.000)"});

    // The plate has room for 70 lines.
    CHECK(checked(engine, "pressureAdvanceLine", {{"end", "0.138"}})["notes"].empty());
    found = checked(engine, "pressureAdvanceLine", {{"end", "0.2"}});
    CHECK(found["notes"] == json{"Only 70 of the 101 lines fit on the plate. The last one has a pressure advance of 0.138."});
    Test line(engine, "pressureAdvanceLine", {{"end", "0.2"}});
    CHECK(line.info()["reading"]["fields"][0]["max"].get<double>() == Approx(0.138));
    double most = 0;
    for (const auto &[z, value] : values_by_height(line.gcode(), "M900 ", "K"))
        most = std::max(most, value);
    CHECK(most <= 0.138 + 1e-6);
    CHECK(calibration(engine, "flowRatio")["notes"].empty());
}

TEST_CASE("With two nozzles, a test is for the first filament", "[calibration]")
{
    Engine engine(H2D);
    CHECK(calibration(engine, "flowRatio")["notes"].size() == 1);
    Test       test(engine, "flowRatio", {{"type", "pass1"}});
    const json found = result(engine, test.info(), {{"block", "5"}})[0];
    // Each kind of nozzle has its own value, and only that of the printed one changes.
    REQUIRE(found["before"].size() > 1);
    size_t changed = 0;
    for (size_t i = 0; i < found["before"].size(); ++i)
        if (found["before"][i] != found["value"][i]) {
            ++changed;
            CHECK(std::stod(found["value"][i].get<std::string>()) == Approx(std::stod(found["before"][i].get<std::string>()) * 1.05).margin(1e-4));
        }
    CHECK(changed == 1);
    print(test);
}

// --- What is printed -------------------------------------------------------------------------------------------------

TEST_CASE("A temperature tower gets cooler with each block", "[calibration]")
{
    Engine     engine;
    const json before = engine.settings(SC_PRESET_FILAMENT);
    Test       tower(engine, "temperature", {{"start", "220"}, {"end", "205"}});
    const json info = tower.info();
    CHECK(info["name"] == "Nozzle temperature test");
    CHECK(info["kind"] == "temperature");
    CHECK(info["printer"] == X1C);
    CHECK(info["filament"] == X1C_PLA);
    CHECK(info["problem"].is_null());
    CHECK(info["settings"]["filament"]["nozzle_temperature"][0] == "220");
    CHECK(info["reading"]["fields"][0]["max"] == 220);
    CHECK(info["reading"]["fields"][0]["min"] == 205);
    REQUIRE(tower.objects().size() == 1);
    const Box box = tower.box();
    CHECK(box.min[2] == Approx(0).margin(1e-3));
    CHECK(box.max[2] == Approx(40).margin(1e-3)); // four blocks
    CHECK((box.min[0] + box.max[0]) / 2 == Approx(128).margin(0.5));

    const std::string gcode        = tower.gcode();
    const auto        temperatures = values_by_height(gcode, "M104 S", "S");
    CHECK(value_at(temperatures, 0.2) == 220);
    CHECK(value_at(temperatures, 9.8) == 220);
    CHECK(value_at(temperatures, 10.2) == 215);
    CHECK(value_at(temperatures, 20.2) == 210);
    CHECK(value_at(temperatures, 30.2) == 205);
    CHECK(value_at(temperatures, 40) == 205);
    CHECK(used_setting(gcode, "nozzle_temperature_initial_layer") == "220");
    CHECK(engine.settings(SC_PRESET_FILAMENT) == before);

    // The preset has a second value for a nozzle with a high flow, which was not tested.
    json found = result(engine, info, {{"temperature", "210"}});
    REQUIRE(found.size() == 1);
    CHECK(found[0] == json{{"kind", "filament"}, {"preset", X1C_PLA}, {"key", "nozzle_temperature"}, {"value", {"210", "220"}}, {"before", {"220", "220"}}});
}

TEST_CASE("A temperature tower fits the nozzle", "[calibration]")
{
    Engine engine("Bambu Lab X1 Carbon 0.8 nozzle");
    Test   scaled(engine, "temperature", {{"start", "220"}, {"end", "215"}}), original(engine, "temperature", {{"start", "220"}, {"end", "215"}, {"scale", "0"}});
    CHECK(scaled.box().max[2] == Approx(40).margin(1e-3));
    CHECK(original.box().max[2] == Approx(20).margin(1e-3));
    CHECK(scaled.objects()[0]["changed"].dump().find("\"layer_height\"") != std::string::npos);
    CHECK(original.objects()[0]["changed"].dump().find("\"layer_height\"") == std::string::npos);
    CHECK(value_at(values_by_height(scaled.gcode(), "M104 S", "S"), 20.4) == 215);
}

TEST_CASE("The flow test gets faster with the height", "[calibration]")
{
    Engine     engine;
    Test       test(engine, "maxFlowrate", {{"start", "4"}, {"end", "14"}, {"step", "0.5"}});
    const json info = test.info();
    CHECK(test.box().max[2] == Approx(22).margin(1e-3)); // one step for each millimetre
    Slice slice(test);
    REQUIRE(slice.wait() == SC_OK);
    const auto flow = highest(slice, WALLS, SC_VALUE_FLOW);
    CHECK(flow.size() > 60);
    for (const auto &[z, value] : flow)
        if (z > 1) { // the first layers are slower
            CAPTURE(z);
            CHECK(value == Approx(4 + 0.5 * z).margin(0.3));
        }
    CHECK(used_setting(slice.gcode(), "spiral_mode") == "1");

    // Layers of 0.32 mm are above the limit of this printer.
    CHECK(engine.settings(SC_PRESET_PRINTER)["values"]["max_layer_height"] == json{"0.28"});
    CHECK(info["settings"]["printer"]["max_layer_height"] == json{"0.32"});
    REQUIRE(engine.set(SC_PRESET_PRINTER, "max_layer_height", json{"0.35"}) == SC_OK);
    CHECK(Test(engine, "maxFlowrate").info()["settings"]["printer"]["max_layer_height"] == json{"0.35"});

    // The preset has 21 mm³/s.
    const json found = result(engine, info, {{"height", "10.5"}});
    CHECK(new_value(found, "filament_max_volumetric_speed")[0] == "9.25");
    CHECK(new_value(found, "filament_max_volumetric_speed")[1] == found[0]["before"][1]);
}

TEST_CASE("Pressure advance grows with the height, or from line to line", "[calibration]")
{
    Engine engine;
    SECTION("Tower")
    {
        Test       tower(engine, "pressureAdvanceTower", {{"start", "0.01"}, {"end", "0.05"}, {"step", "0.01"}});
        const auto values = values_by_height(tower.gcode(), "M900 ", "K");
        CHECK(tower.box().max[2] == Approx(5).margin(1e-3));
        for (const auto &[z, value] : std::map<double, double>{{0.2, 0.01}, {1, 0.01}, {1.2, 0.02}, {3, 0.03}, {3.2, 0.04}, {4.2, 0.05}, {5, 0.05}})
            CHECK(value_at(values, z) == Approx(value));
        for (const auto &[height, value] : std::map<std::string, std::string>{{"0", "0.01"}, {"0.9", "0.01"}, {"1.1", "0.02"}, {"2.5", "0.03"}, {"5", "0.05"}}) {
            const json found = result(engine, tower.info(), {{"height", height}});
            CHECK(new_value(found, "pressure_advance")[0] == value);
            CHECK(new_value(found, "enable_pressure_advance")[0] == "1");
        }
    }
    SECTION("Lines")
    {
        Test              lines(engine, "pressureAdvanceLine", {{"start", "0.02"}, {"end", "0.04"}, {"step", "0.005"}}), plain(engine, "pressureAdvanceLine", {{"numbers", "0"}});
        const std::string gcode = lines.gcode();
        std::vector<std::string> values;
        for (const Command &command : commands(gcode, "M900 ", 0)) // the engine draws them before the first layer
            values.push_back(command.line.substr(0, command.line.find(" L")));
        for (const char *value : {"M900 K0.02", "M900 K0.025", "M900 K0.03", "M900 K0.035", "M900 K0.04"})
            CHECK(std::count(values.begin(), values.end(), value) >= 1);
        // The model is not printed, and the numbers are on a second layer.
        CHECK(print(plain).layers.size() < print(lines).layers.size());
        CHECK(new_value(result(engine, lines.info(), {{"value", "0.035"}}), "pressure_advance")[0] == "0.035");
    }
    SECTION("Patterns")
    {
        Test       one(engine, "pressureAdvancePattern"), four(engine, "pressureAdvancePattern", {{"speeds", {"90", "210"}}, {"accelerations", {"2000", "6000"}}, {"end", "0.06"}});
        const json objects = four.objects();
        REQUIRE(one.objects().size() == 1);
        REQUIRE(objects.size() == 4);
        CHECK(objects[1]["name"] == "pa_pattern_210_2000");
        CHECK(objects[2]["name"] == "pa_pattern_90_6000");
        const std::string gcode = four.gcode();
        std::map<std::string, int> values;
        for (const Command &command : commands(gcode, "M900 "))
            ++values[command.line.substr(5, command.line.find(" L") - 5)];
        // Each value in each pattern, in the two layers of a pattern or more.
        for (const char *value : {"K0.005", "K0.03", "K0.06"})
            CHECK(values[value] >= 8);
        CHECK(values["K0.06"] % 4 == 0);
        CHECK(values.count("K0.065") == 0);
        // Each is set once for a pattern in a layer, after one that is smaller by 1.
        const size_t patterns = commands(gcode, "M204 S1999").size();
        CHECK(patterns >= 4);
        CHECK(patterns == commands(gcode, "M204 S5999").size());
        const auto lines_at = [&gcode](const std::string &feedrate) { // mm/min
            size_t count = 0;
            for (size_t at = gcode.find(feedrate); at != std::string::npos; at = gcode.find(feedrate, at + 1))
                ++count;
            return count;
        };
        CHECK(lines_at(" F5400\n") > 100);
        CHECK(lines_at(" F5400\n") == lines_at(" F12600\n"));

        // Every pattern is drawn where its cube stands: a cube that moves takes its pattern along.
        const auto right_edge = [](Project &project) {
            double most = 0;
            for (const Line &line : print(project).lines)
                if (line.z > 0.5)
                    most = std::max(most, line.x);
            return most;
        };
        const double before = right_edge(one);
        sc_placement place  = one.placement();
        place.position[0] += 20;
        REQUIRE(one.place(place) == SC_OK);
        CHECK(right_edge(one) == Approx(before + 20).margin(0.01));

        sc_project *made = nullptr;
        CHECK(sc_calibration_create(engine.handle, "pressureAdvancePattern", R"({"end": "0.5"})", &made, engine.error.out()) == SC_VALIDATION_ERROR);
        CHECK(engine.error.message() == "The pattern does not fit on the plate. Use a larger step, or a smaller range of values.");
        CHECK(sc_calibration_create(engine.handle, "pressureAdvancePattern", R"({"speeds": ["50", "60", "70", "80"], "accelerations": ["1000", "2000", "3000"]})", &made,
                                    engine.error.out()) == SC_VALIDATION_ERROR);
        CHECK(engine.error.message().find(" of the 12 patterns fit on the plate. Use fewer accelerations or speeds.") != std::string::npos);
        CHECK(made == nullptr);
        CHECK(new_value(result(engine, one.info(), {{"value", "0.045"}}), "pressure_advance")[0] == "0.045");
    }
}

TEST_CASE("Each block of a flow test has its own flow", "[calibration]")
{
    Engine engine;
    struct Kind { const char *type; size_t blocks; double change; std::string block, result; };
    // The preset has a ratio of 0.98.
    const Kind kind = GENERATE(Kind{"pass1", 9, 0.2, "20", "1.176"}, Kind{"pass2", 10, -0.09, "-9", "0.8918"}, Kind{"yolo", 11, 0.05 / 0.98, "0.05", "1.03"},
                               Kind{"yoloFine", 16, -0.04 / 0.98, "-0.04", "0.94"});
    CAPTURE(kind.type);
    Test       test(engine, "flowRatio", {{"type", kind.type}});
    const json objects = test.objects(), info = test.info();
    REQUIRE(objects.size() == kind.blocks);
    CHECK(info["reading"]["fields"][0]["choices"].size() == kind.blocks);
    CHECK(info["name"].get<std::string>().find(std::string(kind.type).find("pass") == 0 ? "Flowrate Test - Pass" : "YOLO") != std::string::npos);

    // Blocks of the same size, so the top needs more or less filament.
    std::string name = "flowrate_" + kind.block;
    if (kind.change < 0)
        name.replace(9, 1, "m");
    std::map<std::string, double> top;
    const Printed                 printed = print(test);
    CHECK(printed.layers.size() == 10);
    for (size_t i = 0; i < objects.size(); ++i) {
        Box box = test.box(i);
        box.min[2] = 1.9;
        box.max[2] += 0.1;
        for (const Line &line : printed.lines)
            if (line.role == SC_ROLE_TOP_SURFACE && line.x > box.min[0] && line.x < box.max[0] && line.y > box.min[1] && line.y < box.max[1] && line.z > box.min[2])
                top[objects[i]["name"]] += line.volume();
    }
    REQUIRE(top.size() == kind.blocks);
    REQUIRE(top.count("flowrate_0") == 1);
    REQUIRE(top.count(name) == 1);
    CHECK(new_value(result(engine, info, {{"block", kind.block}}), "filament_flow_ratio")[0] == kind.result);
    CHECK(new_value(result(engine, info, {{"block", "0"}}), "filament_flow_ratio")[0] == "0.98");
    for (const json &object : objects)
        CHECK(object["changed"].dump().find("print_flow_ratio") != std::string::npos);
    const json settings = engine.json([&](char **out, sc_error *e) {
        return sc_project_settings_json(test.handle, with_key(objects, "name", name)["id"], 0, out, e);
    });
    CHECK(std::stod(settings["values"]["print_flow_ratio"].get<std::string>()) == Approx(1 + kind.change).margin(1e-5));
}

TEST_CASE("The top of a flow test has the chosen pattern", "[calibration]")
{
    Engine engine;
    Test   chords(engine, "flowRatio"), lines(engine, "flowRatio", {{"pattern", "monotonic"}});
    const auto pattern = [&](Test &test) {
        return engine.json([&](char **out, sc_error *e) { return sc_project_settings_json(test.handle, test.objects()[0]["id"], 0, out, e); })["values"]["top_surface_pattern"];
    };
    CHECK(pattern(chords) == "archimedeanchords");
    CHECK(pattern(lines) == "monotonic");
    CHECK(print(chords).volume({SC_ROLE_TOP_SURFACE}) > 0);
}

TEST_CASE("Retraction gets longer with the height", "[calibration]")
{
    Engine engine;
    REQUIRE(engine.set(SC_PRESET_PRINTER, "wipe", {"0", "0"}) == SC_OK); // otherwise a part of it happens on the way
    REQUIRE(engine.set(SC_PRESET_PRINTER, "use_firmware_retraction", "1") == SC_OK); // would leave the length to the printer
    Test   tower(engine, "retraction", {{"start", "0.2"}, {"end", "1.2"}, {"step", "0.2"}});
    CHECK(tower.box().max[2] == Approx(6.4).margin(1e-3));
    const std::string gcode = tower.gcode();
    std::map<double, double> lengths;
    for (const Command &command : commands(gcode, "G1 E-"))
        lengths[command.z] = std::max(lengths[command.z], std::stod(command.line.substr(5)));
    // The command belongs to the layer that was printed before it.
    for (const auto &[height, length] : std::map<double, double>{{1.2, 0.2}, {2.2, 0.4}, {3.2, 0.6}, {6, 1.2}}) {
        CAPTURE(height);
        CHECK(value_at(lengths, height) == Approx(length));
        std::string text = std::to_string(height);
        CHECK(std::stod(new_value(result(engine, tower.info(), {{"height", text}}), "filament_retraction_length")[0].get<std::string>()) == Approx(length));
    }
    CHECK(used_setting(gcode, "use_firmware_retraction") == "0");
}

TEST_CASE("Jerk grows with the height", "[calibration]")
{
    SECTION("Bambu Lab")
    {
        Engine     engine;
        Test       tower(engine, "cornering", {{"start", "2"}, {"end", "14"}, {"model", "fastTower"}});
        const auto jerk = values_by_height(tower.gcode(), "M205 X", "X");
        const double top = tower.box().max[2];
        CHECK(value_at(jerk, 0.2) == Approx(2));
        CHECK(value_at(jerk, top / 2) == Approx(8).margin(0.2));
        CHECK(value_at(jerk, top) == Approx(14));
        const json found = result(engine, tower.info(), {{"height", std::to_string(top / 2)}});
        CHECK(found.size() == 2);
        CHECK(std::stod(new_value(found, "machine_max_jerk_x")[0].get<std::string>()) == Approx(8).margin(0.01));
        CHECK(new_value(found, "machine_max_jerk_y")[1] == found[1]["before"][1]); // the silent mode
        CHECK(new_value(found, "default_jerk").is_null());
    }
    SECTION("Klipper")
    {
        Engine engine(nullptr);
        use_printer(engine, "Custom", KLIPPER);
        CHECK(engine.settings(SC_PRESET_PROCESS)["values"]["default_jerk"] == json{"0", "0", "0"});
        Test       tower(engine, "cornering", {{"start", "2"}, {"end", "14"}, {"model", "scv"}});
        const auto jerk = values_by_height(tower.gcode(), "SET_VELOCITY_LIMIT SQUARE_CORNER_VELOCITY", "VELOCITY=");
        const double top = tower.box().max[2];
        CHECK(value_at(jerk, top / 2) == Approx(8).margin(0.2));
        CHECK(value_at(jerk, top) == Approx(14));
        // Only the process makes a slicer send this to Klipper.
        CHECK(!new_value(result(engine, tower.info(), {{"height", "1"}}), "default_jerk").is_null());
        REQUIRE(engine.set(SC_PRESET_PROCESS, "default_jerk", {"9", "9", "9"}) == SC_OK);
        CHECK(new_value(result(engine, tower.info(), {{"height", "1"}}), "default_jerk").is_null());
    }
}

TEST_CASE("Corners are tested without a pressure advance that the filament does not have", "[calibration]")
{
    // Otherwise the printer would use the one it remembers.
    Engine     engine;
    const auto settings = [&] { return Test(engine, "cornering").info()["settings"]["filament"]; };
    REQUIRE(engine.set(SC_PRESET_FILAMENT, "enable_pressure_advance", {"0", "0"}) == SC_OK);
    REQUIRE(engine.set(SC_PRESET_FILAMENT, "pressure_advance", {"0.04", "0.03"}) == SC_OK);
    json filament = settings();
    CHECK(filament["enable_pressure_advance"] == json{"1", "1"});
    CHECK(filament["pressure_advance"] == json{"0", "0"});
    CHECK(commands(Test(engine, "cornering").gcode(), "M900 K0.0", 0).empty());

    REQUIRE(engine.set(SC_PRESET_FILAMENT, "enable_pressure_advance", {"1", "0"}) == SC_OK);
    REQUIRE(engine.set(SC_PRESET_FILAMENT, "adaptive_pressure_advance", {"1", "1"}) == SC_OK);
    filament = settings();
    CHECK(filament["enable_pressure_advance"] == json{"1", "1"});
    CHECK(filament["pressure_advance"] == json{"0.04", "0"});
    CHECK(filament["adaptive_pressure_advance"] == json{"1", "0"});
}

TEST_CASE("Input shaping changes with the height", "[calibration]")
{
    Engine engine(nullptr);
    use_printer(engine, "Custom", KLIPPER);
    SECTION("Frequency of each axis")
    {
        Test tower(engine, "inputShapingFrequency", {{"shaper", "MZV"}, {"startX", "20"}, {"endX", "80"}, {"startY", "30"}, {"endY", "60"}, {"damping", "0.1"}});
        CHECK(tower.info()["name"] == "Input shaping Frequency test");
        const std::string gcode = tower.gcode();
        const auto        x = values_by_height(gcode, "SET_INPUT_SHAPER", "SHAPER_FREQ_X="), y = values_by_height(gcode, "SET_INPUT_SHAPER", "SHAPER_FREQ_Y=");
        const double      top = tower.box().max[2];
        CHECK(value_at(x, 0.2) == Approx(20));
        CHECK(value_at(x, top) == Approx(80));
        CHECK(value_at(x, top / 2) == Approx(50).margin(0.5));
        CHECK(value_at(y, top / 2) == Approx(45).margin(0.5));
        CHECK(gcode.find("SHAPER_TYPE=MZV") != std::string::npos);
        CHECK(gcode.find("DAMPING_RATIO_X=0.100") != std::string::npos);
        const json found = result(engine, tower.info(), {{"heightX", std::to_string(top / 2)}, {"heightY", std::to_string(top / 3)}});
        CHECK(new_value(found, "input_shaping_freq_x") == "50");
        CHECK(new_value(found, "input_shaping_freq_y") == "40");
        CHECK(new_value(found, "input_shaping_type") == "MZV");
        CHECK(new_value(found, "input_shaping_emit") == "1");
        CHECK(new_value(found, "input_shaping_damp_x").is_null());
    }
    SECTION("Damping")
    {
        Test              tower(engine, "inputShapingDamping", {{"shaper", "EI"}, {"frequencyX", "41.5"}, {"frequencyY", "52"}, {"start", "0.1"}, {"end", "0.3"}});
        const std::string gcode = tower.gcode();
        const double      top   = tower.box().max[2];
        CHECK(gcode.find("SHAPER_FREQ_X=41.50") != std::string::npos);
        CHECK(gcode.find("SHAPER_FREQ_Y=52.00") != std::string::npos);
        const auto damping = values_by_height(gcode, "SET_INPUT_SHAPER", "DAMPING_RATIO_X=");
        CHECK(value_at(damping, top) == Approx(0.3));
        CHECK(value_at(damping, top / 2) == Approx(0.2).margin(0.01));
        const json found = result(engine, tower.info(), {{"heightX", std::to_string(top / 4)}, {"heightY", std::to_string(top)}});
        CHECK(new_value(found, "input_shaping_freq_x") == "41.5");
        CHECK(new_value(found, "input_shaping_freq_y") == "52");
        CHECK(new_value(found, "input_shaping_damp_x") == "0.15");
        CHECK(new_value(found, "input_shaping_damp_y") == "0.3");
    }
    SECTION("RepRapFirmware has one shaper for both axes")
    {
        REQUIRE(engine.select(SC_PRESET_PRINTER, REPRAP) == SC_OK);
        Test       tower(engine, "inputShapingFrequency", {{"shaper", "EI2"}, {"startX", "20"}, {"endX", "80"}});
        const auto frequencies = values_by_height(tower.gcode(), "M593", "F");
        CHECK(value_at(frequencies, tower.box().max[2]) == Approx(80));
        const json info = tower.info();
        CHECK(info["reading"]["fields"].size() == 1);
        const json found = result(engine, info, {{"heightX", "0"}});
        CHECK(new_value(found, "input_shaping_freq_y") == new_value(found, "input_shaping_freq_x"));
    }
}

TEST_CASE("A VFA test gets faster with each block", "[calibration]")
{
    Engine engine;
    SECTION("As chosen")
    {
        Test  tower(engine, "vfa", {{"start", "50"}, {"end", "110"}, {"step", "20"}});
        Slice slice(tower);
        REQUIRE(slice.wait() == SC_OK);
        const auto speeds = highest(slice, {SC_ROLE_OUTER_WALL}, std::nullopt);
        CHECK(tower.box().max[2] == Approx(20).margin(1e-3));
        for (const auto &[z, speed] : std::map<double, double>{{1, 50}, {5, 50}, {5.4, 70}, {12, 90}, {19, 110}}) {
            CAPTURE(z);
            CHECK(value_at(speeds, z) == Approx(speed).margin(0.5));
        }
        const json info = tower.info();
        json       found = result(engine, info, {{"from", "70"}, {"to", "90"}});
        CHECK(new_value(found, "resonance_avoidance") == "1");
        CHECK(new_value(found, "min_resonance_avoidance_speed") == "70");
        CHECK(new_value(found, "max_resonance_avoidance_speed") == "90");
        char *text = nullptr;
        CHECK(sc_calibration_result_json(engine.handle, info.dump().c_str(), R"({"from": "90", "to": "70"})", &text, engine.error.out()) == SC_VALIDATION_ERROR);
    }
    SECTION("A filament that is too slow gets thinner layers, and then a lower speed")
    {
        REQUIRE(engine.set(SC_PRESET_FILAMENT, "filament_max_volumetric_speed", {"10", "10"}) == SC_OK);
        json found = checked(engine, "vfa", {{"end", "150"}});
        REQUIRE(found["notes"].size() == 1);
        CHECK(found["notes"][0].get<std::string>().find("The layer height has been reduced to 0.16 mm") != std::string::npos);
        CHECK(found["values"]["end"] == "150");
        Test thin(engine, "vfa", {{"end", "150"}});
        CHECK(print(thin).heights(1, 2) == std::set<int>{160});

        found = checked(engine, "vfa", {{"end", "400"}});
        CHECK(found["notes"][0].get<std::string>().find("Even at the smallest layer height used by this printer's profiles (0.08 mm)") != std::string::npos);
        const double end = std::stod(found["values"]["end"].get<std::string>());
        CHECK(end < 400);
        CHECK(end > 200);
        CHECK(Test(engine, "vfa", {{"end", "400"}}).info()["reading"]["fields"][0]["max"].get<double>() == Approx(end));

        found = checked(engine, "vfa", {{"end", "400"}, {"adjust", "0"}});
        CHECK(found["values"]["end"] == "400");
        CHECK(found["notes"][0].get<std::string>().find("Enable \"Auto-adjust\" to fix this automatically.") != std::string::npos);
        found = checked(engine, "vfa", {{"end", "400"}, {"scale", "0"}});
        CHECK(found["notes"][0].get<std::string>().find("Enable \"Auto-scale for nozzle\" and \"Auto-adjust\"") != std::string::npos);
    }
}

// --- Where the settings of a test count ------------------------------------------------------------------------------

TEST_CASE("A calibration changes no preset and no other project", "[calibration]")
{
    Engine      engine;
    REQUIRE(engine.set(SC_PRESET_PROCESS, "wall_loops", "3") == SC_OK);
    const auto state = [&] {
        json all = json::array({engine.selection()});
        for (const sc_preset_kind kind : {SC_PRESET_PRINTER, SC_PRESET_FILAMENT, SC_PRESET_PROCESS})
            all.push_back(engine.settings(kind));
        return all;
    };
    const json        before = state();
    const std::string cube   = slice_cube(engine);
    const std::string kind   = GENERATE("temperature", "maxFlowrate", "pressureAdvancePattern", "flowRatio", "cornering", "vfa");
    CAPTURE(kind);

    Test     test(engine, kind);
    CHECK(state() == before);
    Slice slice(test);
    CHECK(state() == before);
    REQUIRE(slice.wait() == SC_OK);
    REQUIRE(sc_project_export_3mf(test.handle, (engine.folder.path / "test.3mf").c_str(), nullptr, engine.error.out()) == SC_OK);
    REQUIRE(sc_result_export_3mf(slice.result, (engine.folder.path / "test.gcode.3mf").c_str(), engine.error.out()) == SC_OK);
    test.info();
    CHECK(state() == before);

    const auto without_labels = [](const std::string &gcode) {
        static const std::regex LABELS("(label id: |\nM62[45] ).*");
        return std::regex_replace(gcode.substr(gcode.find("EXECUTABLE_BLOCK_START")), LABELS, "$1");
    };
    const bool same = without_labels(slice_cube(engine)) == without_labels(cube); // too long to be printed
    CHECK(same);
    Project usual(engine, {CUBE});
    CHECK(engine.json([&](char **out, sc_error *e) { return sc_project_calibration_json(usual.handle, out, e); }).is_null());
}

TEST_CASE("The settings of a calibration are between the presets and the plate", "[calibration]")
{
    Engine     engine;
    Test       test(engine, "flowRatio");
    const auto setting = [&](Test &test, uint64_t object, const char *key) {
        const json settings = engine.json([&](char **out, sc_error *e) { return sc_project_settings_json(test.handle, object, 0, out, e); });
        return settings["values"].at(key);
    };
    // The preset says 0.
    CHECK(engine.settings(SC_PRESET_PROCESS)["values"]["reduce_crossing_wall"] == "0");
    CHECK(used_setting(test.gcode(), "reduce_crossing_wall") == "1");

    // Presets that change afterwards count, where the test does not need its own value.
    REQUIRE(engine.set(SC_PRESET_PROCESS, "skirt_loops", "2") == SC_OK);
    REQUIRE(engine.set(SC_PRESET_PROCESS, "layer_height", "0.28") == SC_OK);
    REQUIRE(engine.set(SC_PRESET_FILAMENT, "nozzle_temperature", {"207", "207"}) == SC_OK);
    std::string gcode = test.gcode();
    CHECK(used_setting(gcode, "skirt_loops") == "2");
    CHECK(used_setting(gcode, "layer_height") == "0.2");
    CHECK(commands(gcode, "M104 S207").size() + commands(gcode, "M109 S207").size() > 0);

    // So does another process.
    REQUIRE(engine.select(SC_PRESET_PROCESS, "0.12mm Fine @BBL X1C") == SC_OK);
    gcode = test.gcode();
    CHECK(used_setting(gcode, "layer_height") == "0.2");
    CHECK(print(test).layers.size() == 10);

    // What a person sets for the plate wins.
    Test vase(engine, "vfa", {{"end", "60"}});
    CHECK(setting(vase, 0, "spiral_mode") == "1");
    CHECK(setting(vase, vase.objects()[0]["id"], "detect_thin_wall") == "0"); // the preset says 1
    REQUIRE(sc_project_setting_set(vase.handle, 0, 0, "spiral_mode", "\"0\"", engine.error.out()) == SC_OK);
    CHECK(setting(vase, 0, "spiral_mode") == "0");
    CHECK(used_setting(vase.gcode(), "spiral_mode") == "0");
}

TEST_CASE("A calibration needs its printer and its filament", "[calibration]")
{
    Engine         engine;
    Test           test(engine, "pressureAdvanceTower");
    Slice          sliced(test);
    REQUIRE(sliced.wait() == SC_OK);
    const fs::path file = engine.folder.path / "saved.3mf";
    const auto     fails = [&](const std::string &message) {
        CHECK(Slice(test).started == SC_PRESET_ERROR);
        CHECK(engine.error.message() == message);
        CHECK(sc_project_export_3mf(test.handle, file.c_str(), nullptr, engine.error.out()) == SC_PRESET_ERROR);
        CHECK(engine.error.message() == message);
        CHECK(!fs::exists(file));
        CHECK(test.info()["problem"] == message);
        CHECK(test.objects().size() == 1);
    };
    REQUIRE(engine.select(SC_PRESET_FILAMENT, X1C_PETG) == SC_OK);
    fails(std::string("This calibration was made for the filament \"") + X1C_PLA + "\". Select it again, or make a new calibration.");
    REQUIRE(engine.select(SC_PRESET_FILAMENT, X1C_PLA) == SC_OK);
    REQUIRE(engine.select(SC_PRESET_PRINTER, "Bambu Lab X1 Carbon 0.6 nozzle") == SC_OK);
    fails(std::string("This calibration was made for the printer \"") + X1C + "\". Select it again, or make a new calibration.");

    // What was sliced before can still be written and sent.
    CHECK(sc_result_export_3mf(sliced.result, (engine.folder.path / "sliced.gcode.3mf").c_str(), engine.error.out()) == SC_OK);

    REQUIRE(engine.select(SC_PRESET_PRINTER, X1C) == SC_OK);
    REQUIRE(engine.select(SC_PRESET_FILAMENT, X1C_PLA) == SC_OK);
    CHECK(test.info()["problem"].is_null());
    CHECK(value_at(values_by_height(test.gcode(), "M900 ", "K"), 10.2) == Approx(0.02));

    // A second filament does not matter until the first one goes.
    REQUIRE(engine.select(SC_PRESET_FILAMENT, X1C_PETG, 1) == SC_OK);
    CHECK(value_at(values_by_height(test.gcode(), "M900 ", "K"), 10.2) == Approx(0.02));
    REQUIRE(sc_filament_remove(engine.handle, 0, engine.error.out()) == SC_OK);
    fails(std::string("This calibration was made for the filament \"") + X1C_PLA + "\". Select it again, or make a new calibration.");
}

TEST_CASE("Nothing else gets into a calibration", "[calibration]")
{
    Engine  engine;
    Test    test(engine, "pressureAdvancePattern");
    Project other(engine, {CUBE});
    uint64_t id = 0;
    const auto refused = [&](sc_status status, const std::string &message) {
        CHECK(status == SC_UNSUPPORTED);
        CHECK(engine.error.message() == message);
    };
    refused(test.add(CUBE), "Nothing can be added to a calibration.");
    Font        font(engine, NANUM);
    const Shape words(font, "Text");
    refused(try_emboss(test, &words, {}), "Nothing can be added to a calibration.");
    indexed_triangle_set preview;
    refused(try_preview(test, &words, {}, preview), "Nothing can be added to a calibration.");
    const uint64_t cube = other.objects()[0]["id"], handle = test.objects()[0]["id"];
    refused(sc_project_object_move(other.handle, cube, test.handle, &id, engine.error.out()), "Nothing can be added to a calibration.");
    refused(sc_project_object_copy(other.handle, cube, test.handle, &id, engine.error.out()), "Nothing can be added to a calibration.");
    CHECK(sc_project_object_move(test.handle, handle, other.handle, &id, engine.error.out()) == SC_UNSUPPORTED);
    CHECK(sc_project_object_copy(test.handle, handle, other.handle, &id, engine.error.out()) == SC_UNSUPPORTED);
    char *text = nullptr;
    refused(sc_project_arrange(test.handle, nullptr, 0, nullptr, &text, engine.error.out()), "The patterns already have their places. Nothing can be arranged in a calibration.");
    const fs::path file = engine.folder.path / "plates.3mf";
    sc_project    *both[] = {other.handle, test.handle};
    refused(sc_projects_export_3mf(both, 2, file.c_str(), nullptr, engine.error.out()), "Other plates cannot be in the same file as a calibration.");
    CHECK(!fs::exists(file));
    CHECK(sc_projects_export_3mf(both + 1, 1, file.c_str(), nullptr, engine.error.out()) == SC_OK);
    refused(sc_project_plate_take_over(test.handle, file.c_str(), 1, &text, engine.error.out()), "The settings of a file cannot be taken over for a calibration.");
    CHECK(test.objects().size() == 1);
    CHECK(other.objects().size() == 1);

    Test tower(engine, "temperature");
    CHECK(sc_project_arrange(tower.handle, nullptr, 0, nullptr, &text, engine.error.out()) == SC_OK);
    sc_string_free(text);
}

TEST_CASE("Snapshots and cutting keep a calibration", "[calibration]")
{
    Engine       engine;
    Test         test(engine, "temperature", {{"start", "220"}, {"end", "205"}});
    const json   info   = test.info();
    sc_snapshot *before = nullptr;
    REQUIRE(sc_project_snapshot_take(test.handle, &before, engine.error.out()) == SC_OK);
    REQUIRE(sc_project_remove_object(test.handle, test.objects()[0]["id"], engine.error.out()) == SC_OK);
    CHECK(test.info() == info);
    REQUIRE(sc_project_snapshot_restore(test.handle, before, engine.error.out()) == SC_OK);
    CHECK(test.info() == info);
    CHECK(value_at(values_by_height(test.gcode(), "M104 S", "S"), 30.2) == 205);

    // Another project becomes the calibration of the snapshot, and stops being one with its own.
    Project      other(engine, {CUBE});
    sc_snapshot *cube = nullptr;
    REQUIRE(sc_project_snapshot_take(other.handle, &cube, engine.error.out()) == SC_OK);
    REQUIRE(sc_project_snapshot_restore(other.handle, before, engine.error.out()) == SC_OK);
    const auto calibration_of = [&](Project &project) { return engine.json([&](char **out, sc_error *e) { return sc_project_calibration_json(project.handle, out, e); }); };
    CHECK(calibration_of(other) == info);
    REQUIRE(sc_project_snapshot_restore(other.handle, cube, engine.error.out()) == SC_OK);
    CHECK(calibration_of(other).is_null());
    REQUIRE(other.add(CUBE) == SC_OK);
    sc_snapshot_destroy(before);
    sc_snapshot_destroy(cube);

    // The temperatures go over what is left of the tower.
    char  *text = nullptr;
    sc_cut cut  = {};
    cut.point[0] = cut.point[1] = 128;
    cut.point[2]                = 20;
    cut.normal[2]               = 1;
    cut.lower                   = SC_CUT_KEEP;
    REQUIRE(sc_project_cut(test.handle, test.objects()[0]["id"], &cut, &text, engine.error.out()) == SC_OK);
    sc_string_free(text);
    CHECK(test.box().max[2] == Approx(20).margin(1e-3));
    const auto temperatures = values_by_height(test.gcode(), "M104 S", "S");
    CHECK(value_at(temperatures, 0.2) == 220);
    CHECK(value_at(temperatures, 20) == 205);
    CHECK(test.info() == info);
}

TEST_CASE("A calibration can be painted and split", "[calibration]")
{
    Engine     engine;
    Test       test(engine, "temperature", {{"start", "220"}, {"end", "205"}});
    const json info     = test.info();
    const auto supports = [&] {
        Slice slice(test);
        REQUIRE(slice.wait() == SC_OK);
        const sc_preview preview = slice.preview();
        CHECK(value_at(values_by_height(slice.gcode(), "M104 S", "S"), 30.2) == 205);
        return std::count_if(preview.moves, preview.moves + preview.move_count, [](const sc_preview_move &move) { return move.role == SC_ROLE_SUPPORT; });
    };
    REQUIRE(engine.set(SC_PRESET_PROCESS, "enable_support", "1") == SC_OK);
    REQUIRE(engine.set(SC_PRESET_PROCESS, "support_type", "normal(manual)") == SC_OK);
    CHECK(supports() == 0);

    // All around the second block
    const uint64_t id = test.objects()[0]["id"];
    sc_mesh        mesh{};
    REQUIRE(sc_project_object_mesh(test.handle, id, &mesh, engine.error.out()) == SC_OK);
    sc_surface_hit hit{};
    for (size_t i = 0; i < mesh.index_count; i += 3)
        if (const float *corner = mesh.positions + 3 * mesh.indices[i]; corner[2] > 10.5 && corner[2] < 11.5)
            hit = {uint32_t(i / 3), {corner[0], corner[1], corner[2]}};
    sc_mesh_clear(&mesh);
    REQUIRE(hit.point[2] > 0);
    sc_brush brush{};
    brush.shape           = SC_BRUSH_HEIGHT;
    brush.value           = 1;
    brush.height          = 8;
    sc_painting *painting = nullptr;
    REQUIRE(sc_painting_open(test.handle, id, SC_PAINT_SUPPORTS, &painting, engine.error.out()) == SC_OK);
    REQUIRE(sc_painting_stroke(painting, &brush, &hit, 1, engine.error.out()) == SC_OK);
    REQUIRE(sc_painting_apply(painting, nullptr, engine.error.out()) == SC_OK);
    sc_painting_destroy(painting);
    CHECK(supports() > 0);
    CHECK(test.info() == info);

    // Halves that were left as parts of the object come apart again. They are in the same project, so the test goes on.
    char  *text = nullptr;
    sc_cut cut  = {};
    cut.point[0] = cut.point[1] = 128;
    cut.point[2]                = 20;
    cut.normal[2]               = 1;
    cut.upper = cut.lower = SC_CUT_KEEP;
    REQUIRE(sc_project_cut(test.handle, id, &cut, &text, engine.error.out()) == SC_OK);
    sc_string_free(text);
    REQUIRE(test.objects().size() == 2);
    REQUIRE(sc_project_split_to_objects(test.handle, test.objects()[0]["id"], &text, engine.error.out()) == SC_OK);
    sc_string_free(text);
    CHECK(test.objects().size() >= 2);
    CHECK(test.info() == info);
}

// --- Files -----------------------------------------------------------------------------------------------------------

TEST_CASE("A saved calibration has its settings but not its steps", "[calibration]")
{
    Engine         engine;
    const fs::path file = engine.folder.path / "test.3mf";
    REQUIRE(engine.set(SC_PRESET_PROCESS, "skirt_loops", "2") == SC_OK);
    const json selected = engine.settings(SC_PRESET_PROCESS);
    const auto save     = [&](Test &test) {
        REQUIRE(sc_project_export_3mf(test.handle, file.c_str(), nullptr, engine.error.out()) == SC_OK);
        CHECK(read_zip_entry(file, "Metadata/model_settings.config").find("calib/") == std::string::npos); // no path of the app
    };
    const auto open     = [&](Project &project) {
        REQUIRE(project.add(file.string()) == SC_OK);
        for (const json &object : project.objects())
            engine.json([&](char **out, sc_error *e) { return sc_project_object_take_over(project.handle, object["id"], SC_FILE_SETTINGS | SC_FILE_PLACES, out, e); });
    };

    SECTION("Temperature")
    {
        Test test(engine, "temperature", {{"start", "235"}, {"end", "220"}});
        save(test);
        const json saved = saved_settings(file);
        CHECK(saved["nozzle_temperature"] == json{"235", "235"});
        CHECK(saved["resonance_avoidance"] == "0");
        CHECK(saved["skirt_loops"] == "2");
        CHECK(saved["filament_settings_id"][0] == X1C_PLA);
        // It opens with the settings of the test as changes of the presets.
        engine.json([&](char **out, sc_error *e) { return sc_file_settings_apply(engine.handle, file.c_str(), out, e); });
        CHECK(engine.settings(SC_PRESET_FILAMENT)["values"]["nozzle_temperature"] == json{"235", "235"});
        Project opened(engine);
        open(opened);
        CHECK(engine.json([&](char **out, sc_error *e) { return sc_project_calibration_json(opened.handle, out, e); }).is_null());
        Slice slice(opened);
        REQUIRE(slice.wait() == SC_OK);
        for (const auto &[z, temperature] : values_by_height(slice.gcode(), "M104 S", "S"))
            CHECK(temperature == 235);
    }
    SECTION("Flow ratio, which has everything in its objects")
    {
        Test         test(engine, "flowRatio");
        const double flow = print(test).volume(OBJECT);
        save(test);
        CHECK(engine.settings(SC_PRESET_PROCESS) == selected);
        engine.json([&](char **out, sc_error *e) { return sc_file_settings_apply(engine.handle, file.c_str(), out, e); });
        Project opened(engine);
        open(opened);
        REQUIRE(opened.objects().size() == 11);
        CHECK(print(opened).volume(OBJECT) == Approx(flow).epsilon(1e-4));
    }
    SECTION("The lines of a pattern, which the desktop app reads")
    {
        Test test(engine, "pressureAdvancePattern");
        save(test);
        const std::string layers = read_zip_entry(file, "Metadata/custom_gcode_per_layer.xml");
        CHECK(layers.find("K0.045") != std::string::npos);
        CHECK(layers.find("start pressure advance pattern for layer") != std::string::npos);
        // Nothing of it stays behind in the project.
        const std::string gcode = test.gcode();
        CHECK(values_by_height(gcode, "M900 ", "K") == values_by_height(Test(engine, "pressureAdvancePattern").gcode(), "M900 ", "K"));

        // The plate of the file has them too.
        engine.json([&](char **out, sc_error *e) { return sc_file_settings_apply(engine.handle, file.c_str(), out, e); });
        Project opened(engine);
        open(opened);
        engine.json([&](char **out, sc_error *e) { return sc_project_plate_take_over(opened.handle, file.c_str(), 1, out, e); });
        Slice slice(opened);
        REQUIRE(slice.wait() == SC_OK);
        const auto lines = [](const std::string &text) {
            std::vector<std::string> found;
            for (const Command &command : commands(text, "M900 "))
                found.push_back(command.line);
            return found;
        };
        CHECK(lines(gcode).size() > 20);
        CHECK(lines(slice.gcode()) == lines(gcode));
        CHECK(slice.summary()["warnings"].empty());
    }
}

TEST_CASE("The sliced file for the printer is a complete calibration", "[calibration]")
{
    Engine         engine;
    const fs::path file = engine.folder.path / "test.gcode.3mf";
    Test           test(engine, "temperature", {{"start", "235"}, {"end", "225"}});
    Slice          slice(test);
    REQUIRE(slice.wait() == SC_OK);
    REQUIRE(sc_result_export_3mf(slice.result, file.c_str(), engine.error.out()) == SC_OK);
    const auto temperatures = values_by_height(read_zip_entry(file, "Metadata/plate_1.gcode"), "M104 S", "S");
    CHECK(value_at(temperatures, 5) == 235);
    CHECK(value_at(temperatures, 15) == 230);
    CHECK(value_at(temperatures, 25) == 225);
    CHECK(saved_settings(file)["nozzle_temperature"] == json{"235", "235"});
    CHECK(read_zip_entry(file, "Metadata/model_settings.config").find("Nozzle temperature test") != std::string::npos);
}

TEST_CASE("A calibration without its model changes nothing", "[calibration]")
{
    // As in an app that was packed without the folder.
    Engine           engine;
    const TempFolder folder;
    const fs::path   resources = folder.path / "resources";
    fs::create_directories(resources);
    for (const fs::directory_entry &entry : fs::directory_iterator(RESOURCES_DIR))
        if (entry.path().filename() != "calib")
            fs::create_symlink(entry.path(), resources / entry.path().filename());
    sc_engine_destroy(engine.handle);
    engine.handle = nullptr;
    const std::string data = (engine.folder.path / "data").string(), temp = (engine.folder.path / "temp").string(), from = resources.string();
    sc_engine_options options = {from.c_str(), data.c_str(), temp.c_str()};
    REQUIRE(sc_engine_create(&options, &engine.handle, engine.error.out()) == SC_OK);
    REQUIRE(engine.select(SC_PRESET_PRINTER, X1C) == SC_OK);
    const json  before = engine.settings(SC_PRESET_FILAMENT);
    sc_project *made   = nullptr;
    CHECK(sc_calibration_create(engine.handle, "temperature", nullptr, &made, engine.error.out()) == SC_FILE_ERROR);
    CHECK(engine.error.message() == "The model for this calibration is missing or damaged.");
    CHECK(sc_calibration_create(engine.handle, "flowRatio", nullptr, &made, engine.error.out()) == SC_FILE_ERROR);
    CHECK(engine.error.message() == "The model for this calibration is missing or damaged.");
    CHECK(made == nullptr);
    CHECK(engine.settings(SC_PRESET_FILAMENT) == before);
}

// --- Results ---------------------------------------------------------------------------------------------------------

TEST_CASE("A result is for the presets of the calibration", "[calibration]")
{
    Engine     engine;
    const json info  = Test(engine, "pressureAdvanceTower").info(); // the project is gone
    const auto fails = [&](const json &calibration, const json &reading) {
        char           *text   = nullptr;
        const sc_status status = sc_calibration_result_json(engine.handle, calibration.dump().c_str(), reading.dump().c_str(), &text, engine.error.out());
        CHECK(text == nullptr);
        return status;
    };
    CHECK(fails(info, json::object()) == SC_VALIDATION_ERROR);
    CHECK(engine.error.message() == "Height: enter a value.");
    CHECK(fails(info, {{"height", "51.1"}}) == SC_VALIDATION_ERROR);
    CHECK(engine.error.message() == "Height: use 0 to 51 mm.");
    CHECK(fails(info, {{"height", "-1"}}) == SC_VALIDATION_ERROR);
    CHECK(fails(info, {{"height", "high"}}) == SC_VALIDATION_ERROR);
    CHECK(fails(info, {{"depth", "1"}}) == SC_INVALID_ARGUMENT);
    CHECK(fails({{"kind", "pressureAdvanceTower"}}, {{"height", "1"}}) == SC_INVALID_ARGUMENT);
    CHECK(fails(json::array(), {{"height", "1"}}) == SC_INVALID_ARGUMENT);

    // JSON that was kept can be without the keys that are null.
    json kept = info;
    kept["reading"]["fields"][0].erase("value");
    kept.erase("problem");
    CHECK(fails(kept, json::object()) == SC_VALIDATION_ERROR);
    CHECK(result(engine, kept, {{"height", "12.5"}}) == result(engine, info, {{"height", "12.5"}}));

    // The changes of the preset count, while it has them.
    REQUIRE(engine.set(SC_PRESET_FILAMENT, "pressure_advance", {"0.033", "0.03"}) == SC_OK);
    json found = result(engine, info, {{"height", "12.5"}});
    REQUIRE(found.size() == 2);
    CHECK(found[1] == json{{"kind", "filament"}, {"preset", X1C_PLA}, {"key", "pressure_advance"}, {"value", {"0.024", "0.03"}}, {"before", {"0.033", "0.03"}}});

    // Days later, something else is selected.
    REQUIRE(engine.select(SC_PRESET_FILAMENT, X1C_PETG) == SC_OK);
    found = result(engine, info, {{"height", "12.5"}});
    REQUIRE(found.size() == 2);
    CHECK(found[1] == json{{"kind", "filament"}, {"preset", X1C_PLA}, {"key", "pressure_advance"}, {"value", {"0.024", "0.02"}}, {"before", {"0.02", "0.02"}}});

    // It can be set and saved.
    REQUIRE(engine.select(SC_PRESET_FILAMENT, X1C_PLA) == SC_OK);
    for (const json &change : found)
        REQUIRE(engine.set(SC_PRESET_FILAMENT, change["key"], change["value"]) == SC_OK);
    CHECK(engine.settings(SC_PRESET_FILAMENT)["values"]["pressure_advance"] == json{"0.024", "0.02"});

    json gone = info;
    gone["filament"] = "My PLA";
    CHECK(fails(gone, {{"height", "1"}}) == SC_PRESET_ERROR);
}
