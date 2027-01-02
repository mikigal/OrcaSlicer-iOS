// What a person can choose for a test print, and what its result means. The choices, their usual values, limits and messages are those
// of calib_dlg.cpp in the desktop app.
#include "calibration.hpp"
#include "engine.hpp"
#include "project.hpp"
#include "settings.hpp"
#include "upstream_rules.hpp"

#include <libslic3r/BoundingBox.hpp>
#include <libslic3r/Flow.hpp>
#include <libslic3r/LocalesUtils.hpp>
#include <libslic3r/PresetBundle.hpp>

#include <boost/algorithm/string/predicate.hpp>

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <functional>
#include <memory>
#include <optional>
#include <regex>

using namespace Slic3r;
using core::Calibration;
using core::CalibrationChoice;
using core::CalibrationKind;
using core::CurrentPresets;
using core::Error;
using core::guard;
using core::require;
using nlohmann::json;

namespace {

struct Kind
{
    CalibrationKind kind;
    const char     *id, *name, *group, *title; // the title is the name the desktop app gives the project
    const char     *guide;                      // a page of the desktop app's manual
};

const Kind KINDS[] = {
    {CalibrationKind::Temperature, "temperature", "Temperature", nullptr, "Nozzle temperature test", "temp_calib"},
    {CalibrationKind::MaxFlowrate, "maxFlowrate", "Max flowrate", nullptr, "Max volumetric speed test", "volumetric_speed_calib"},
    {CalibrationKind::PressureAdvanceTower, "pressureAdvanceTower", "PA Tower", "Pressure advance", "Pressure Advance Test", "pressure_advance_calib"},
    {CalibrationKind::PressureAdvanceLine, "pressureAdvanceLine", "PA Line", "Pressure advance", "Pressure Advance Test", "pressure_advance_calib"},
    {CalibrationKind::PressureAdvancePattern, "pressureAdvancePattern", "PA Pattern", "Pressure advance", "Pressure Advance Test", "pressure_advance_calib"},
    {CalibrationKind::FlowRatio, "flowRatio", "Flow ratio", nullptr, nullptr, "flow_ratio_calib"},
    {CalibrationKind::Retraction, "retraction", "Retraction", nullptr, "Retraction", "retraction_calib"},
    {CalibrationKind::Cornering, "cornering", "Cornering", nullptr, "Cornering test", "cornering_calib"},
    {CalibrationKind::InputShapingFrequency, "inputShapingFrequency", "Input Shaping Frequency", "Input Shaping", "Input shaping Frequency test", "input_shaping_calib"},
    {CalibrationKind::InputShapingDamping, "inputShapingDamping", "Input Shaping Damping/zeta factor", "Input Shaping", "Input shaping Damping test", "input_shaping_calib"},
    {CalibrationKind::Vfa, "vfa", "VFA", nullptr, "VFA test", "vfa_calib"},
};

// More would overflow somewhere in the engine, and nobody can print them.
constexpr double MOST_STEPS = 10000;

const Kind &find_kind(const std::string &id)
{
    for (const Kind &kind : KINDS)
        if (kind.id == id)
            return kind;
    throw Error(SC_INVALID_ARGUMENT, "There is no calibration \"" + id + "\".");
}

// --- Numbers and fields ----------------------------------------------------------------------------------------------

std::string number_text(double number)
{
    return float_to_string_decimal_point(std::round(number * 1e6) / 1e6 + 0.); // no rounding errors, and no "-0"
}

template<class... Arguments> std::string format_text(const char *format, Arguments... arguments)
{
    std::string text(size_t(std::snprintf(nullptr, 0, format, arguments...)) + 1, '\0');
    std::snprintf(text.data(), text.size(), format, arguments...);
    text.pop_back();
    return text;
}

std::optional<double> read_number(const std::string &text)
{
    static const std::regex NUMBER("[+-]?([0-9]+\\.?[0-9]*|\\.[0-9]+)");
    if (text.size() > 30 || !std::regex_match(text, NUMBER))
        return std::nullopt;
    return string_to_double_decimal_point(text[0] == '+' ? text.substr(1) : text);
}

json field(const char *key, const char *label, const char *type, json value)
{
    return {{"key", key}, {"label", label}, {"type", type}, {"value", std::move(value)}};
}

json number(const char *key, const char *label, const char *unit, double value, std::optional<double> min = {}, std::optional<double> max = {})
{
    json item = field(key, label, "number", number_text(value));
    if (*unit != 0)
        item["unit"] = unit;
    if (min)
        item["min"] = *min;
    if (max)
        item["max"] = *max;
    return item;
}

json choice(const char *key, const char *label, const std::string &value, json choices)
{
    json item       = field(key, label, "choice", value);
    item["choices"] = std::move(choices);
    return item;
}

json with_note(json field, const char *note)
{
    field["note"] = note;
    return field;
}

// --- What there is to choose -----------------------------------------------------------------------------------------

struct Dialog
{
    explicit Dialog(sc_engine &engine) : engine(engine), presets((core::require_printer(engine), engine)) {}

    GCodeFlavor flavor() const { return presets.printer.opt_enum<GCodeFlavor>("gcode_flavor"); }
    bool        has_one_shaper() const { return flavor() == gcfRepRapFirmware; } // for both axes
    double      at(const DynamicPrintConfig &config, const char *key) const
    {
        return config.option<ConfigOptionFloats>(key)->get_at(core::index_for_first_extruder(presets, config, key));
    }

    json        fields(CalibrationKind kind) const;
    json        notes(CalibrationKind kind) const;
    std::string problem(CalibrationKind kind) const;

    json plain_fields(CalibrationKind kind) const;
    json material() const;
    json extruder_type(double end, double step, double bowden_step) const;
    json shaper() const;
    json model(bool with_scv) const;

    sc_engine     &engine;
    CurrentPresets presets;
};

// Of the filament. The desktop app always starts with PLA.
json Dialog::material() const
{
    struct Material { const char *id, *label; int start, end; };
    static const Material MATERIALS[] = {{"pla", "PLA", 230, 190},       {"abs", "ABS/ASA", 270, 230},   {"petg", "PETG", 250, 230},
                                         {"pctg", "PCTG", 280, 240},     {"tpu", "TPU", 240, 210},       {"paCf", "PA-CF", 320, 280},
                                         {"petCf", "PET-CF", 320, 280}};
    const std::string type = presets.filament.option<ConfigOptionStrings>("filament_type")->get_at(0);
    const std::string id   = type == "PLA" || type == "PETG" || type == "PCTG" ? boost::algorithm::to_lower_copy(type) :
                             type == "ABS" || type == "ASA"                    ? "abs" :
                             type == "PA-CF"                                   ? "paCf" :
                             type == "PET-CF"                                  ? "petCf" :
                             boost::algorithm::starts_with(type, "TPU")        ? "tpu" :
                                                                                 "custom";
    const auto        item = [](const char *value, const char *label, int start, int end) {
        return json{{"value", value}, {"label", label}, {"values", {{"start", std::to_string(start)}, {"end", std::to_string(end)}}}};
    };
    json choices = json::array();
    for (const Material &material : MATERIALS)
        choices.push_back(item(material.id, material.label, material.start, material.end));
    // What its preset recommends, when that makes a test.
    const int high = presets.filament.option<ConfigOptionInts>("nozzle_temperature_range_high")->get_at(0) / 5 * 5,
              low  = (presets.filament.option<ConfigOptionInts>("nozzle_temperature_range_low")->get_at(0) + 4) / 5 * 5;
    const bool usable = high <= 500 && low >= 155 && high >= low + 5;
    choices.push_back(item("custom", "Custom", usable ? high : 230, usable ? low : 190));
    return choice("material", "Filament type", id, std::move(choices));
}

json Dialog::extruder_type(double end, double step, double bowden_step) const
{
    const auto *types  = presets.printer.option<ConfigOptionEnumsGeneric>("extruder_type");
    const bool  bowden = types != nullptr && !types->values.empty() && types->values.front() == int(etBowden);
    return choice("extruderType", "Extruder type", bowden ? "bowden" : "direct",
                  {{{"value", "direct"}, {"label", "DDE"}, {"values", {{"start", "0"}, {"end", number_text(end)}, {"step", number_text(step)}}}},
                   {{"value", "bowden"}, {"label", "Bowden"}, {"values", {{"start", "0"}, {"end", "1"}, {"step", number_text(bowden_step)}}}}});
}

// As get_shaper_type_values().
json Dialog::shaper() const
{
    json choices = json::array();
    for (const InputShaperType type : core::input_shaper_types(flavor()))
        if (type != InputShaperType::Disable) {
            const std::string name = ConfigOptionEnum<InputShaperType>(type).serialize();
            choices.push_back({{"value", name}, {"label", name}});
        }
    const std::string first = choices.front().at("value");
    return with_note(choice("shaper", "Input shaper type", first, std::move(choices)),
                     "Please ensure the selected type is compatible with your firmware version.");
}

json Dialog::model(bool with_scv) const
{
    json choices = {{{"value", "ringingTower"}, {"label", "Ringing Tower"}}, {{"value", "fastTower"}, {"label", "Fast Tower"}}};
    if (with_scv)
        choices.push_back({{"value", "scv"}, {"label", "SCV-V2"}});
    return choice("model", "Test model", "ringingTower", std::move(choices));
}

json scale_switch()
{
    return with_note(field("scale", "Auto-scale for nozzle", "switch", "1"),
                     "This model is designed around a 0.4 mm nozzle with a 0.2 mm layer height.\n"
                     "When the scaling option is enabled (recommended), it dynamically resizes to match your current nozzle diameter"
                     " and an appropriate layer height, making the test both accurate and easy to read.\n"
                     "Turn scaling off only if you wish to print the reference model exactly as-is.");
}

json Dialog::plain_fields(CalibrationKind kind) const
{
    switch (kind) {
    case CalibrationKind::Temperature: {
        json list = {material(), number("start", "Start temp", "°C", 230, 155, 500), number("end", "End temp", "°C", 190, 155, 500), scale_switch()};
        list[1]["step"] = list[2]["step"] = 5;
        return list;
    }
    case CalibrationKind::MaxFlowrate:
        return {number("start", "Start volumetric speed", "mm³/s", 5, 0), number("end", "End volumetric speed", "mm³/s", 20, 0), number("step", "Step", "mm³/s", 0.5, 0)};
    case CalibrationKind::PressureAdvanceTower:
    case CalibrationKind::PressureAdvanceLine:
    case CalibrationKind::PressureAdvancePattern: {
        const bool pattern = kind == CalibrationKind::PressureAdvancePattern;
        json       list    = {extruder_type(pattern ? 0.08 : 0.1, pattern ? 0.005 : 0.002, pattern ? 0.05 : 0.02),
                              number("start", "Start PA", "", 0, 0), number("end", "End PA", "", 0, 0), number("step", "PA step", "", 0, 0.001)};
        if (kind == CalibrationKind::PressureAdvanceLine)
            list.push_back(field("numbers", "Print numbers", "switch", "1"));
        if (pattern) {
            list.push_back(with_note(field("accelerations", "Accelerations", "numbers", json::array()), "Without any, the test uses the acceleration of outer walls."));
            list.push_back(with_note(field("speeds", "Speeds", "numbers", json::array()), "Without any, the test uses the best speed for it."));
            list[4]["unit"] = "mm/s²";
            list[5]["unit"] = "mm/s";
        }
        return list;
    }
    case CalibrationKind::FlowRatio:
        return {choice("type", "Calibration Test Type", "yolo",
                       {{{"value", "pass1"}, {"label", "Pass 1 (Coarse)"}}, {{"value", "pass2"}, {"label", "Pass 2 (Fine)"}},
                        {{"value", "yolo"}, {"label", "YOLO (Recommended)"}}, {{"value", "yoloFine"}, {"label", "YOLO (Perfectionist)"}}}),
                choice("pattern", "Top Surface Pattern", "archimedeanchords",
                       {{{"value", "archimedeanchords"}, {"label", "Archimedean Chords"}}, {{"value", "monotonic"}, {"label", "Monotonic"}}})};
    case CalibrationKind::Retraction:
        return {number("start", "Start retraction length", "mm", 0, 0), number("end", "End retraction length", "mm", 2, 0), number("step", "Step", "mm", 0.1, 0)};
    case CalibrationKind::Cornering: {
        const bool deviation = core::has_junction_deviation(presets.printer);
        return {model(true), number("start", "Start", deviation ? "mm" : "mm/s", deviation ? 0 : 1, 0, deviation ? 0.3 : 100),
                number("end", "End", deviation ? "mm" : "mm/s", deviation ? 0.25 : 15, 0, deviation ? 0.3 : 100)};
    }
    case CalibrationKind::InputShapingFrequency: {
        json list = {model(false), shaper()};
        if (has_one_shaper()) {
            list.push_back(with_note(number("startX", "Start frequency", "Hz", 15, 0, 500), "RepRapFirmware uses the same frequency range for both axes."));
            list.push_back(number("endX", "End frequency", "Hz", 110, 0, 500));
        } else {
            list.push_back(number("startX", "X start frequency", "Hz", 15, 0, 500));
            list.push_back(number("endX", "X end frequency", "Hz", 110, 0, 500));
            list.push_back(number("startY", "Y start frequency", "Hz", 15, 0, 500));
            list.push_back(number("endY", "Y end frequency", "Hz", 110, 0, 500));
        }
        list.push_back(with_note(number("damping", "Damp", "", 0.15, 0, 1), "Recommended: Set Damp to 0.\nThis will use the printer's default or saved value."));
        return list;
    }
    case CalibrationKind::InputShapingDamping: {
        json list = {model(false), shaper()};
        if (has_one_shaper()) {
            list.push_back(with_note(number("frequencyX", "Frequency", "Hz", 30, 0, 500), "RepRapFirmware uses the same frequency for both axes."));
        } else {
            list.push_back(number("frequencyX", "Frequency X", "Hz", 30, 0, 500));
            list.push_back(number("frequencyY", "Frequency Y", "Hz", 30, 0, 500));
        }
        list.push_back(number("start", "Start damping", "", 0, 0, 1));
        list.push_back(number("end", "End damping", "", 0.4, 0, 1));
        return list;
    }
    case CalibrationKind::Vfa:
        return {number("start", "Start speed", "mm/s", 40, 10), number("end", "End speed", "mm/s", 200, 10), number("step", "Step", "mm/s", 10, 0), scale_switch(),
                with_note(field("adjust", "Auto-adjust to max volumetric speed", "switch", "1"),
                          "If the end speed would exceed the filament's maximum volumetric speed, automatically lower the layer "
                          "height (keeping standard values and staying within the machine's limits) to reach it. If even the "
                          "minimum layer height is not enough, lower the end speed instead.")};
    }
    throw Error(SC_INTERNAL_ERROR, "Unknown calibration.");
}

// With the usual values that go with the choices.
json Dialog::fields(CalibrationKind kind) const
{
    json fields = plain_fields(kind);
    for (const json &field : json(fields))
        for (const json &choice : field.value("choices", json::array()))
            if (choice.at("value") == field.at("value") && choice.contains("values"))
                for (json &other : fields)
                    if (const auto value = choice.at("values").find(other.at("key").get<std::string>()); value != choice.at("values").end())
                        other["value"] = *value;
    return fields;
}

json Dialog::notes(CalibrationKind kind) const
{
    json notes = json::array();
    if (kind == CalibrationKind::Temperature)
        notes.push_back("The temperature falls by 5 °C with each block.");
    if (kind == CalibrationKind::InputShapingFrequency || kind == CalibrationKind::InputShapingDamping) {
        notes.push_back(flavor() == gcfMarlinFirmware ? "Marlin version => 2.1.2\nFixed-Time motion not yet implemented." :
                        flavor() == gcfKlipper        ? "Klipper version => 0.9.0" :
                                                        "RepRapFirmware version => 3.4.0\nCheck your firmware documentation for supported shaper types.");
        if (kind == CalibrationKind::InputShapingDamping)
            notes.push_back("Note: Use previously calculated frequencies.");
    }
    if (kind == CalibrationKind::Cornering) {
        notes.push_back("Note: Lower values = sharper corners but slower speeds.");
        if (flavor() == gcfMarlinFirmware)
            notes.push_back(core::has_junction_deviation(presets.printer) ?
                                "Marlin 2 Junction Deviation detected:\nTo test Classic Jerk, set 'Maximum Junction Deviation' in Motion ability to 0." :
                                "Marlin 2 Classic Jerk detected:\nTo test Junction Deviation, set 'Maximum Junction Deviation' in Motion ability to a value > 0.");
        if (flavor() == gcfRepRapFirmware)
            notes.push_back("RepRap detected: Jerk in mm/s.\nThe values are converted to mm/min when necessary.");
    }
    if (engine.presets.get_printer_extruder_count() > 1)
        notes.push_back("This printer has several nozzles. The test is for the first filament, and uses the size of the first nozzle.");
    return notes;
}

// Why the selected printer cannot do it at all. Empty when it can.
std::string Dialog::problem(CalibrationKind kind) const
{
    if (presets.printer.opt_bool("belt_printer"))
        return "Calibrations are not available for belt printers in this app.";
    const bool knows_shaping = flavor() == gcfKlipper || flavor() == gcfRepRapFirmware || flavor() == gcfMarlinFirmware;
    if (kind == CalibrationKind::InputShapingFrequency || kind == CalibrationKind::InputShapingDamping) {
        if (flavor() == gcfMarlinLegacy) // both as GCodeWriter::set_input_shaping()
            return "Input shaping is not supported by Marlin < 2.1.2.\nCheck your firmware version and update your G-code flavor to ´Marlin 2´.";
        if (!knows_shaping)
            return "Input shaping is only supported by Klipper, RepRapFirmware and Marlin 2.";
    }
    if (kind == CalibrationKind::Cornering && !knows_shaping && flavor() != gcfMarlinLegacy) // the test switches it off, and then the engine fails
        return "This calibration needs Klipper, RepRapFirmware or Marlin.";
    return {};
}

// --- Checking --------------------------------------------------------------------------------------------------------

// The values of a person, over the usual ones. Numbers that cannot be read are left out of `numbers`.
struct Values
{
    json                          all = json::object();
    std::map<std::string, double> numbers;
    bool                          readable = true;
    std::string                   problem; // about a single field

    bool        has(const char *key) const { return all.contains(key); }
    double      number(const char *key) const { return numbers.at(key); }
    std::string text(const char *key) const { return all.at(key).get<std::string>(); }
    bool        is_on(const char *key) const { return text(key) == "1"; }
    void        set(const char *key, double value)
    {
        numbers[key] = value;
        all[key]     = number_text(value);
    }
};

Values read_values(const json &fields, const json &given, bool all_needed)
{
    if (!given.is_object())
        throw Error(SC_INVALID_ARGUMENT, "The values of a calibration are not a JSON object.");
    for (const auto &[key, value] : given.items())
        if (std::none_of(fields.begin(), fields.end(), [&key = key](const json &field) { return field.at("key") == key; }))
            throw Error(SC_INVALID_ARGUMENT, "This calibration has no value \"" + key + "\".", key);

    Values     values;
    const auto refuse = [&values](const std::string &text) {
        values.readable = false;
        if (values.problem.empty())
            values.problem = text;
    };
    json usual = json::object();
    for (const json &field : fields)
        usual[field.at("key").get<std::string>()] = field.value("value", json(nullptr)); // what was kept can be without it
    for (const json &field : fields) {
        const std::string key = field.at("key"), type = field.at("type"), label = field.at("label");
        const json        value = given.contains(key) ? given.at(key) : usual.at(key);
        if (value.is_null() && all_needed) {
            refuse(label + ": enter a value.");
            continue;
        }
        const bool is_list = value.is_array() && std::all_of(value.begin(), value.end(), [](const json &item) { return item.is_string(); });
        if (type == "numbers" ? !is_list : !value.is_string())
            throw Error(SC_INVALID_ARGUMENT, "The value \"" + key + "\" needs " + (type == "numbers" ? "an array of texts." : "a text."), key);
        values.all[key] = value;
        if (type == "switch" && value != "0" && value != "1")
            throw Error(SC_INVALID_ARGUMENT, "The value \"" + key + "\" is neither 0 nor 1.", key);
        if (type == "choice") {
            const json &choices = field.at("choices");
            const auto  found   = std::find_if(choices.begin(), choices.end(), [&value](const json &choice) { return choice.at("value") == value; });
            if (found == choices.end())
                refuse(label + ": there is no choice \"" + value.get<std::string>() + "\".");
            else if (found->contains("values"))
                usual.update(found->at("values")); // for the fields that follow
        }
        if (type == "number") {
            if (const std::optional<double> number = read_number(value.get<std::string>()))
                values.set(key.c_str(), *number);
            else
                values.readable = false;
        }
    }
    return values;
}

// As ParseStringValues(), which leaves out what is no whole number.
std::optional<std::vector<double>> read_whole_numbers(const json &texts)
{
    std::vector<double> numbers;
    for (const json &text : texts) {
        const std::optional<double> number = read_number(text.get<std::string>());
        if (!number || *number < 1. || *number > 1e6 || *number != std::floor(*number))
            return std::nullopt;
        numbers.push_back(*number);
    }
    return numbers;
}

// Where CalibPressureAdvanceLine::generate_test() stops.
int lines_on_plate(const DynamicPrintConfig &printer)
{
    const Pointfs &shape = printer.option<ConfigOptionPoints>("printable_area")->values;
    const double   depth = BoundingBoxf(shape).size().y() / (shape.size() > 4 ? 1.41421 : 1.);
    return int((depth - 10) / 3.5);
}

// As VFA_Test_Dlg::on_start(). Where the desktop app asks whether to continue, this tells what will happen.
void fit_speeds_to_filament(const Dialog &dialog, Values &values, CalibrationChoice &choice)
{
    const CurrentPresets &presets    = dialog.presets;
    const bool            scale      = values.is_on("scale");
    const double          end        = values.number("end"), step = values.number("step");
    const double          nozzle     = presets.printer.option<ConfigOptionFloats>("nozzle_diameter")->get_at(0);
    const double          own_height = presets.process.opt_float("layer_height");
    const double          usual      = scale || own_height <= 0. ? nozzle / 2. : own_height;
    const double          flow_limit = presets.filament.option<ConfigOptionFloats>("filament_max_volumetric_speed")->get_at(0);
    const double          lowest     = presets.printer.option<ConfigOptionFloats>("min_layer_height")->get_at(0);
    const double          highest    = presets.printer.option<ConfigOptionFloats>("max_layer_height")->get_at(0);
    double                line_width = presets.process.get_abs_value("outer_wall_line_width", nozzle);
    if (line_width <= 0.)
        line_width = presets.process.get_abs_value("line_width", nozzle);
    if (line_width <= 0.)
        line_width = nozzle;
    const auto speed_limit = [&](double height) {
        const double area = Flow(line_width, height, nozzle).mm3_per_mm();
        return area > 0. ? flow_limit / area : 1e9;
    };
    if (flow_limit <= 0. || nozzle <= 0. || end <= speed_limit(usual))
        return;

    std::vector<double> heights; // that the printer's processes have
    if (scale && values.is_on("adjust"))
        for (const Preset &preset : dialog.engine.presets.prints.get_presets()) {
            const auto *option = preset.config.option<ConfigOptionFloat>("layer_height");
            if (preset.is_compatible && !preset.is_default && option != nullptr && option->value > 0. &&
                (lowest <= 0. || option->value >= lowest - 1e-6) && (highest <= 0. || option->value <= highest + 1e-6))
                heights.push_back(option->value);
        }
    std::sort(heights.rbegin(), heights.rend());
    if (heights.empty()) {
        choice.notes.push_back(format_text("The end speed (%.0f mm/s) exceeds the filament's maximum volumetric speed (%.1f mm³/s), which limits the outer "
                                           "wall to about %.0f mm/s at this line width and layer height.\nSpeeds above this will be clamped, so the upper "
                                           "blocks of the tower will not print at the requested speed.", end, flow_limit, speed_limit(usual)) +
                               (scale && values.is_on("adjust") ? "" :
                                scale ? "\n\nEnable \"Auto-adjust\" to fix this automatically." :
                                        "\n\nEnable \"Auto-scale for nozzle\" and \"Auto-adjust\" to fix this automatically."));
        return;
    }
    const auto found = std::find_if(heights.begin(), heights.end(), [&](double height) { return height <= usual + 1e-6 && speed_limit(height) >= end; });
    if (found != heights.end()) { // the highest that reaches the speed
        choice.params.vfa_layer_height = *found;
        choice.notes.push_back(format_text("The end speed (%.0f mm/s) exceeds the filament's maximum volumetric speed (%.1f mm³/s) at the default layer "
                                           "height (%.2f mm).\n\nThe layer height has been reduced to %.2f mm (a value used by this printer's profiles) "
                                           "so the tower can reach the requested speed.", end, flow_limit, usual, *found));
        return;
    }
    const double height = heights.back(), reached = std::max(std::floor(speed_limit(height) / step) * step, values.number("start") + step);
    choice.params.vfa_layer_height = height;
    choice.params.end              = reached;
    values.set("end", reached);
    choice.notes.push_back(format_text("Even at the smallest layer height used by this printer's profiles (%.2f mm) the end speed (%.0f mm/s) exceeds the "
                                       "filament's maximum volumetric speed (%.1f mm³/s).\n\nThe layer height will be set to %.2f mm and the end speed "
                                       "lowered to %.0f mm/s.", height, end, flow_limit, height, reached));
}

CalibrationChoice check(const Dialog &dialog, CalibrationKind kind, const json &given)
{
    Values            values = read_values(dialog.fields(kind), given, false);
    CalibrationChoice choice{kind};
    Calib_Params     &params = choice.params;
    const auto        refuse = [&](bool wrong, const std::string &text) {
        if (wrong && choice.problem.empty())
            choice.problem = text;
        return wrong;
    };
    const auto range = [&](const char *start, const char *end, const char *step) {
        if (!values.readable)
            return;
        params.start = values.number(start);
        params.end   = values.number(end);
        if (step != nullptr)
            params.step = values.number(step);
    };
    const auto too_many_steps = [&] { return refuse(values.readable && (params.end - params.start) / params.step > MOST_STEPS, "These are too many steps. Use a larger step."); };
    const auto models         = [&] { params.test_model = values.text("model") == "ringingTower" ? 0 : values.text("model") == "fastTower" ? 1 : 2; };
    refuse(!values.problem.empty(), values.problem);

    switch (kind) {
    case CalibrationKind::Temperature: {
        if (values.readable)
            for (const char *key : {"start", "end"})
                values.set(key, std::clamp(std::floor(values.number(key) / 5) * 5, 155., 500.));
        range("start", "end", nullptr);
        refuse(!values.readable || params.end > params.start - 5, "Please input valid values:\nStart temp: <= 500\nEnd temp: >= 155\nStart temp >= End temp + 5");
        params.mode                = CalibMode::Calib_Temp_Tower;
        params.nozzle_based_resize = values.is_on("scale");
        const int low = dialog.presets.filament.option<ConfigOptionInts>("nozzle_temperature_range_low")->get_at(0),
                  high = dialog.presets.filament.option<ConfigOptionInts>("nozzle_temperature_range_high")->get_at(0);
        if (choice.problem.empty() && low < high && (params.start > high || params.end < low))
            choice.notes.push_back("The preset of this filament recommends " + std::to_string(low) + " to " + std::to_string(high) +
                                   " °C. Make sure that the filament and the printer can take the other temperatures of this test.");
        break;
    }
    case CalibrationKind::MaxFlowrate:
    case CalibrationKind::Retraction: {
        const bool flow = kind == CalibrationKind::MaxFlowrate;
        range("start", "end", "step");
        refuse(!values.readable || (flow ? params.start <= 0 : params.start < 0) || params.step <= 0 || params.end < params.start + params.step,
               "Please input valid values:\nstart > 0\nstep >= 0\nend > start + step");
        too_many_steps();
        params.mode = flow ? CalibMode::Calib_Vol_speed_Tower : CalibMode::Calib_Retraction_tower;
        break;
    }
    case CalibrationKind::PressureAdvanceTower:
    case CalibrationKind::PressureAdvanceLine:
    case CalibrationKind::PressureAdvancePattern: {
        range("start", "end", "step");
        const bool wrong = refuse(!values.readable || params.start < 0 || params.step < 10 * EPSILON || params.end < params.start + params.step,
                                  "Please input valid values:\nStart PA: >= 0.0\nEnd PA: > Start PA\nPA step: >= 0.001");
        if (wrong || too_many_steps())
            break;
        params.mode          = kind == CalibrationKind::PressureAdvanceTower ? CalibMode::Calib_PA_Tower :
                               kind == CalibrationKind::PressureAdvanceLine  ? CalibMode::Calib_PA_Line :
                                                                               CalibMode::Calib_PA_Pattern;
        params.print_numbers = kind == CalibrationKind::PressureAdvancePattern || (values.has("numbers") && values.is_on("numbers"));
        if (kind == CalibrationKind::PressureAdvanceLine) {
            const int lines = int(std::ceil((params.end - params.start) / params.step)) + 1, room = lines_on_plate(dialog.presets.printer);
            if (refuse(room < 1, "The plate is too small for this test."))
                break;
            if (lines > room)
                choice.notes.push_back("Only " + std::to_string(room) + " of the " + std::to_string(lines) + " lines fit on the plate. The last one has a pressure advance of " +
                                       number_text(params.start + (room - 1) * params.step) + ".");
        }
        if (kind == CalibrationKind::PressureAdvancePattern) {
            const auto accelerations = read_whole_numbers(values.all.at("accelerations")), speeds = read_whole_numbers(values.all.at("speeds"));
            if (refuse(!accelerations || !speeds, "Accelerations and speeds are whole numbers above 0."))
                break;
            params.accelerations = *accelerations;
            params.speeds        = *speeds;
            refuse(!speeds->empty() && !accelerations->empty() && *std::min_element(accelerations->begin(), accelerations->end()) <= *std::max_element(speeds->begin(), speeds->end()),
                   "Acceleration values must be greater than speed values.\nPlease verify the inputs.");
            refuse(std::max<size_t>(speeds->size(), 1) * std::max<size_t>(accelerations->size(), 1) > 100, "These are too many patterns. Use fewer accelerations or speeds.");
        }
        break;
    }
    case CalibrationKind::FlowRatio:
        if (!values.readable)
            break;
        params.mode         = CalibMode::Calib_None; // the desktop app sets none either
        choice.flow_type    = values.text("type");
        choice.flow_pattern = values.text("pattern") == "monotonic" ? ipMonotonic : ipArchimedeanChords;
        break;
    case CalibrationKind::Cornering: {
        const bool   deviation = core::has_junction_deviation(dialog.presets.printer);
        const double most = deviation ? 0.3 : 100., risky = deviation ? 0.25 : 20.;
        range("start", "end", nullptr);
        if (!refuse(!values.readable || params.start < 0 || params.end > most || params.start >= params.end,
                    format_text("Please input valid values:\n(0 <= Cornering <= %.3f)", most)) && params.end > risky)
            choice.notes.push_back(format_text("NOTE: High values may cause Layer shift (>%.3f)", risky));
        params.mode = CalibMode::Calib_Cornering;
        models();
        break;
    }
    case CalibrationKind::InputShapingFrequency: {
        if (values.readable) {
            const bool one    = dialog.has_one_shaper();
            params.freqStartX = values.number("startX");
            params.freqEndX   = values.number("endX");
            params.freqStartY = values.number(one ? "startX" : "startY");
            params.freqEndY   = values.number(one ? "endX" : "endY");
            params.start      = values.number("damping");
        }
        refuse(!values.readable || params.freqStartX < 0 || params.freqEndX > 500 || params.freqStartY < 0 || params.freqEndY > 500 ||
                   params.freqStartX >= params.freqEndX || params.freqStartY >= params.freqEndY,
               "Please input valid values:\n(0 < FreqStart < FreqEnd < 500)");
        refuse(params.start < 0 || params.start >= 1, "Please input a valid damping factor (0 < Damping/zeta factor <= 1)");
        params.mode        = CalibMode::Calib_Input_shaping_freq;
        params.shaper_type = values.text("shaper");
        models();
        break;
    }
    case CalibrationKind::InputShapingDamping: {
        range("start", "end", nullptr);
        if (values.readable) {
            params.freqStartX = values.number("frequencyX");
            params.freqStartY = values.number(dialog.has_one_shaper() ? "frequencyX" : "frequencyY");
        }
        refuse(!values.readable || params.freqStartX < 0 || params.freqStartX > 500 || params.freqStartY < 0 || params.freqStartY > 500,
               "Please input valid values:\n(0 < Freq < 500)");
        refuse(params.start < 0 || params.end > 1 || params.start >= params.end, "Please input a valid damping factor (0 <= DampingStart < DampingEnd <= 1)");
        params.mode        = CalibMode::Calib_Input_shaping_damp;
        params.shaper_type = values.text("shaper");
        models();
        break;
    }
    case CalibrationKind::Vfa:
        range("start", "end", "step");
        if (refuse(!values.readable || params.start <= 10 || params.step <= 0 || params.end < params.start + params.step,
                   "Please input valid values:\nstart > 10\nstep >= 0\nend > start + step") || too_many_steps())
            break;
        params.mode                = CalibMode::Calib_VFA_Tower;
        params.nozzle_based_resize = values.is_on("scale");
        fit_speeds_to_filament(dialog, values, choice);
        break;
    }
    if (!choice.problem.empty())
        choice.notes.clear();
    choice.values = std::move(values.all);
    return choice;
}

// --- Reading the print -----------------------------------------------------------------------------------------------

// The text and the fields for what a person finds on the print.
json describe_reading(const Dialog &dialog, const CalibrationChoice &choice, const core::CalibrationPrint &print)
{
    const Calib_Params &wanted = choice.params;
    const auto          read   = [](json field) {
        field["value"] = nullptr; // a person has to enter it
        return field;
    };
    const auto height = [&](const char *key, const char *label) { return read(number(key, label, "mm", 0, 0, std::floor(print.height * 100) / 100)); };
    const auto value  = [&](const char *key, const char *label, const char *unit, double min, double max, double step) {
        json item    = read(number(key, label, unit, 0, min, max));
        item["step"] = step;
        return item;
    };
    switch (choice.kind) {
    case CalibrationKind::Temperature:
        return {{"text", "Each block of the tower was printed 5 °C cooler than the one below it. Find the block that looks best and does not break easily. Its temperature is on it."},
                {"fields", {value("temperature", "Temperature", "°C", wanted.end, wanted.start, 5)}}};
    case CalibrationKind::MaxFlowrate:
        return {{"text", "The flow grows with the height. Measure from the plate up to where the wall starts to get rough, thin or has gaps."}, {"fields", {height("height", "Height")}}};
    case CalibrationKind::PressureAdvanceTower:
        return {{"text", "Pressure advance grows with the height. Look at the corners: find the height where they are sharp, without bulges and gaps, and measure it from the plate."},
                {"fields", {height("height", "Height")}}};
    case CalibrationKind::PressureAdvanceLine: {
        const int count = std::min(int(std::ceil((wanted.end - wanted.start) / wanted.step)) + 1, lines_on_plate(dialog.presets.printer));
        return {{"text", "Find the line that is the most even where the speed changes, without thick or thin places. Every second line has its value next to it."},
                {"fields", {value("value", "Pressure advance", "", wanted.start, wanted.start + (count - 1) * wanted.step, wanted.step)}}};
    }
    case CalibrationKind::PressureAdvancePattern: {
        const int count = int(std::ceil((wanted.end - wanted.start) / wanted.step + 1));
        return {{"text", "Find the corner that is the sharpest, without bulges and gaps. Every second one has its value above it."},
                {"fields", {value("value", "Pressure advance", "", wanted.start, wanted.start + (count - 1) * wanted.step, wanted.step)}}};
    }
    case CalibrationKind::FlowRatio: {
        json blocks = json::array();
        for (const double change : print.flow_changes)
            blocks.push_back({{"value", number_text(change)}, {"label", (change > 0 ? "+" : "") + number_text(change)}});
        return {{"text", "Find the block with the smoothest top, without gaps between the lines and without ridges. Its number is on it."},
                {"fields", {read(::choice("block", "Block", "", std::move(blocks)))}}};
    }
    case CalibrationKind::Retraction:
        return {{"text", "The retraction grows with the height. Find the lowest place from which there are no strings any more, and measure it from the plate."},
                {"fields", {height("height", "Height")}}};
    case CalibrationKind::Cornering:
        return {{"text", "The value grows with the height. Look for rings behind the corners and for rounded corners. Measure from the plate up to the highest place that still looks good."},
                {"fields", {height("height", "Height")}}};
    case CalibrationKind::InputShapingFrequency:
    case CalibrationKind::InputShapingDamping: {
        const bool        frequency = choice.kind == CalibrationKind::InputShapingFrequency;
        const std::string text = std::string("The ") + (frequency ? "frequency" : "damping") +
                                 " grows with the height. Find the height with the fewest rings on the walls, and measure it from the plate.";
        if (dialog.has_one_shaper())
            return {{"text", text}, {"fields", {height("heightX", "Height")}}};
        return {{"text", text + " Do so for both axes."}, {"fields", {height("heightX", "Height for X"), height("heightY", "Height for Y")}}};
    }
    case CalibrationKind::Vfa:
        return {{"text", "The speed grows by " + number_text(wanted.step) + " mm/s with each block, from " + number_text(wanted.start) +
                             " mm/s at the plate. Find the blocks with fine vertical lines. Outer walls can avoid these speeds."},
                {"fields", {value("from", "First speed with lines", "mm/s", wanted.start, wanted.end, wanted.step),
                            value("to", "Last speed with lines", "mm/s", wanted.start, wanted.end, wanted.step)}}};
    }
    throw Error(SC_INTERNAL_ERROR, "Unknown calibration.");
}

// As GCode::interpolate_value_across_layers(), by the height instead of the layer.
double at_height(double start, double end, double step, double height, double total)
{
    const double part = total > 0. ? std::clamp(height / total, 0., 1.) : 0.;
    if (step <= 0.)
        return start + (end - start) * part;
    const int count = int(std::lround(std::abs(end - start) / step)) + 1;
    return start + (end < start ? -step : step) * std::min(count - 1, int(part * count));
}

// A list of settings to change, and what they are now.
struct Result
{
    sc_engine  &engine;
    const json &description;
    json        changes = json::array();

    // A preset that the calibration was made for, with its changes. It does not have to be selected.
    DynamicPrintConfig preset(sc_preset_kind kind) const
    {
        const std::string  name   = description.at(key_of(kind));
        DynamicPrintConfig config = core::stored_preset(engine, kind, name).config;
        if (const auto found = engine.changes[kind].find(name); found != engine.changes[kind].end())
            config.apply(found->second);
        return config;
    }
    static const char *key_of(sc_preset_kind kind) { return kind == SC_PRESET_PRINTER ? "printer" : kind == SC_PRESET_FILAMENT ? "filament" : "process"; }

    // `replaces` says for each place of a list whether it gets the value.
    void add(sc_preset_kind kind, const std::string &key, const std::string &value, const std::function<bool(size_t)> &replaces)
    {
        const DynamicPrintConfig config = preset(kind);
        const json               before = core::value_json(*config.option(key));
        json                     after  = before;
        if (after.is_array()) {
            for (size_t i = 0; i < after.size(); ++i)
                if (replaces(i))
                    after[i] = value;
        } else {
            after = value;
        }
        changes.push_back({{"kind", key_of(kind)}, {"preset", description.at(key_of(kind))}, {"key", key}, {"value", std::move(after)}, {"before", before}});
    }
    void add(sc_preset_kind kind, const std::string &key, const std::string &value)
    {
        add(kind, key, value, [](size_t) { return true; });
    }
    // Some settings of a filament have a value for each kind of nozzle. Only that of the printed one is known now.
    void add_to_filament(const std::string &key, const std::string &value)
    {
        const size_t size = dynamic_cast<const ConfigOptionVectorBase &>(*preset(SC_PRESET_FILAMENT).option(key)).size();
        const size_t used = description.at("data").at("variant");
        add(SC_PRESET_FILAMENT, key, value, [&](size_t i) { return filament_options_with_variant.count(key) == 0 || i == (used < size ? used : 0); });
    }
};

json find_result(sc_engine &engine, const json &description, const json &given)
{
    const CalibrationKind kind    = find_kind(description.at("kind").get<std::string>()).kind;
    const json           &data    = description.at("data");
    const Values          reading = read_values(description.at("reading").at("fields"), given, true);
    if (!reading.problem.empty())
        throw Error(SC_VALIDATION_ERROR, reading.problem);
    for (const json &field : description.at("reading").at("fields")) {
        const std::string key = field.at("key"), label = field.at("label"), unit = field.value("unit", "");
        if (field.at("type") != "number")
            continue;
        const auto   found = reading.numbers.find(key);
        const double min = field.at("min"), max = field.at("max");
        if (found == reading.numbers.end() || found->second < min - 1e-6 || found->second > max + 1e-6)
            throw Error(SC_VALIDATION_ERROR, label + ": use " + number_text(min) + " to " + number_text(max) + (unit.empty() ? "" : " " + unit) + ".");
    }

    const auto   number = [&data](const char *key) { return data.at(key).get<double>(); };
    const auto   at     = [&](const char *height, const char *start, const char *end, double step) {
        return at_height(number(start), number(end), step, reading.number(height), number("height"));
    };
    const auto   round  = [](double value, double digits) { return number_text(std::round(value * digits) / digits); };
    Result       result{engine, description};
    switch (kind) {
    case CalibrationKind::Temperature: result.add_to_filament("nozzle_temperature", std::to_string(std::lround(reading.number("temperature")))); break;
    case CalibrationKind::MaxFlowrate:
        result.add_to_filament("filament_max_volumetric_speed", round(number("start") + reading.number("height") * number("step"), 100));
        break;
    case CalibrationKind::PressureAdvanceTower:
    case CalibrationKind::PressureAdvanceLine:
    case CalibrationKind::PressureAdvancePattern:
        result.add_to_filament("enable_pressure_advance", "1");
        result.add_to_filament("pressure_advance", number_text(kind == CalibrationKind::PressureAdvanceTower ? at("height", "start", "end", number("step")) : reading.number("value")));
        break;
    case CalibrationKind::FlowRatio: {
        const double change = *read_number(reading.text("block")), before = number("flowRatio");
        result.add_to_filament("filament_flow_ratio", round(data.at("linear").get<bool>() ? before + change : before * (100 + change) / 100, 10000));
        break;
    }
    case CalibrationKind::Retraction:
        result.add_to_filament("filament_retraction_length", number_text(number("start") + std::floor(std::max(0., reading.number("height") - 0.4)) * number("step")));
        break;
    case CalibrationKind::Cornering:
        if (data.at("junctionDeviation").get<bool>()) {
            result.add(SC_PRESET_PRINTER, "machine_max_junction_deviation", round(at("height", "start", "end", 0), 1000));
            break;
        }
        for (const char *key : {"machine_max_jerk_x", "machine_max_jerk_y"}) // the limit of the normal mode, which is before that of the silent one
            result.add(SC_PRESET_PRINTER, key, round(at("height", "start", "end", 0), 100), [](size_t i) { return i % 2 == 0; });
        // Klipper only gets what the process asks for.
        if (data.at("klipper").get<bool>() && result.preset(SC_PRESET_PROCESS).option<ConfigOptionFloatsNullable>("default_jerk")->get_at(0) <= 0)
            result.add(SC_PRESET_PROCESS, "default_jerk", round(at("height", "start", "end", 0), 100));
        break;
    case CalibrationKind::InputShapingFrequency:
    case CalibrationKind::InputShapingDamping: {
        const bool  frequency = kind == CalibrationKind::InputShapingFrequency;
        const char *other     = reading.has("heightY") ? "heightY" : "heightX";
        result.add(SC_PRESET_PRINTER, "input_shaping_emit", "1");
        result.add(SC_PRESET_PRINTER, "input_shaping_type", description.at("values").at("shaper"));
        result.add(SC_PRESET_PRINTER, "input_shaping_freq_x", frequency ? round(at("heightX", "startX", "endX", 0), 10) : number_text(number("startX")));
        result.add(SC_PRESET_PRINTER, "input_shaping_freq_y", frequency ? round(at(other, "startY", "endY", 0), 10) : number_text(number("startY")));
        if (!frequency) {
            result.add(SC_PRESET_PRINTER, "input_shaping_damp_x", round(at("heightX", "start", "end", 0), 1000));
            result.add(SC_PRESET_PRINTER, "input_shaping_damp_y", round(at(other, "start", "end", 0), 1000));
        }
        break;
    }
    case CalibrationKind::Vfa:
        if (reading.number("from") > reading.number("to"))
            throw Error(SC_VALIDATION_ERROR, "The first speed with lines is above the last one.");
        result.add(SC_PRESET_PRINTER, "resonance_avoidance", "1");
        result.add(SC_PRESET_PRINTER, "min_resonance_avoidance_speed", number_text(reading.number("from")));
        result.add(SC_PRESET_PRINTER, "max_resonance_avoidance_speed", number_text(reading.number("to")));
        break;
    }
    return std::move(result.changes);
}

// --- Project ---------------------------------------------------------------------------------------------------------

json settings_json(const DynamicPrintConfig &config)
{
    json values = json::object();
    for (const std::string &key : config.keys())
        values[key] = core::value_json(*config.option(key));
    return values;
}

std::string title_of(const Kind &kind, const CalibrationChoice &choice)
{
    if (kind.kind != CalibrationKind::FlowRatio)
        return kind.title;
    return choice.flow_type == "pass1" ? "Flowrate Test - Pass1" :
           choice.flow_type == "pass2" ? "Flowrate Test - Pass2" :
           choice.flow_type == "yolo"  ? "Orca YOLO Flow Calibration" :
                                         "Orca YOLO Flow Calibration - Perfectionist version";
}

// What find_result() needs, as it was when the test was made.
json result_data(const Dialog &dialog, const CalibrationChoice &choice, const core::CalibrationPrint &print)
{
    const Calib_Params &params = choice.params;
    return {{"height", print.height},
            {"start", params.start},
            {"end", params.end},
            {"step", params.step},
            {"startX", params.freqStartX},
            {"endX", params.freqEndX},
            {"startY", params.freqStartY},
            {"endY", params.freqEndY},
            {"flowRatio", dialog.at(dialog.presets.filament, "filament_flow_ratio")},
            {"linear", choice.flow_type == "yolo" || choice.flow_type == "yoloFine"},
            {"junctionDeviation", core::has_junction_deviation(dialog.presets.printer)},
            {"klipper", dialog.flavor() == gcfKlipper},
            {"variant", core::index_for_first_extruder(dialog.presets, dialog.presets.filament, "filament_max_volumetric_speed")}};
}

std::unique_ptr<sc_project> make_project(sc_engine &engine, const Kind &kind, const json &values)
{
    const Dialog dialog(engine);
    if (const std::string problem = dialog.problem(kind.kind); !problem.empty())
        throw Error(SC_UNSUPPORTED, problem);
    const CalibrationChoice choice = check(dialog, kind.kind, values);
    if (!choice.problem.empty())
        throw Error(SC_VALIDATION_ERROR, choice.problem);

    auto                         project     = std::make_unique<sc_project>(engine);
    auto                         calibration = std::make_shared<Calibration>();
    const core::CalibrationPrint print       = core::make_calibration(*project, choice, *calibration);
    const std::string            title       = title_of(kind, choice);
    calibration->description = {{"kind", kind.id},
                                {"name", title},
                                {"values", choice.values},
                                {"printer", core::selected_name(engine, SC_PRESET_PRINTER, 0)},
                                {"filament", core::selected_name(engine, SC_PRESET_FILAMENT, 0)},
                                {"process", core::selected_name(engine, SC_PRESET_PROCESS, 0)},
                                {"settings",
                                 {{"printer", settings_json(calibration->settings[SC_PRESET_PRINTER])},
                                  {"filament", settings_json(calibration->settings[SC_PRESET_FILAMENT])},
                                  {"process", settings_json(calibration->settings[SC_PRESET_PROCESS])}}},
                                {"reading", describe_reading(dialog, choice, print)},
                                {"data", result_data(dialog, choice, print)}};
    project->plate.name        = title;
    project->plate.calibration = std::move(calibration);
    return project;
}

json parse_json(const char *text, const char *what)
{
    json parsed = json::parse(text, nullptr, false);
    if (!parsed.is_object())
        throw Error(SC_INVALID_ARGUMENT, std::string(what) + " is not a JSON object.");
    return parsed;
}

json parse_values(const char *values)
{
    return values == nullptr ? json::object() : parse_json(values, "What was chosen for the calibration");
}

} // namespace

// --- Contract --------------------------------------------------------------------------------------------------------

sc_status sc_calibrations_json(sc_engine *engine, char **out, sc_error *error)
{
    return guard(error, SC_INTERNAL_ERROR, [&] {
        require(__func__, engine, out);
        const Dialog dialog(*engine);
        json         list = json::array();
        for (const Kind &kind : KINDS) {
            const std::string problem = dialog.problem(kind.kind);
            list.push_back({{"kind", kind.id},
                            {"name", kind.name},
                            {"group", kind.group == nullptr ? json(nullptr) : json(kind.group)},
                            {"guide", std::string("https://www.orcaslicer.com/wiki/") + kind.guide},
                            {"problem", problem.empty() ? json(nullptr) : json(problem)},
                            {"notes", problem.empty() ? dialog.notes(kind.kind) : json::array()},
                            {"fields", problem.empty() ? dialog.fields(kind.kind) : json::array()}});
        }
        *out = core::to_c_json(list);
    });
}

sc_status sc_calibration_check_json(sc_engine *engine, const char *kind, const char *values, char **out, sc_error *error)
{
    return guard(error, SC_INTERNAL_ERROR, [&] {
        require(__func__, engine, kind, out);
        const Dialog    dialog(*engine);
        const Kind     &found   = find_kind(kind);
        std::string     problem = dialog.problem(found.kind);
        json            checked = parse_values(values), notes = json::array();
        if (problem.empty()) {
            CalibrationChoice choice = check(dialog, found.kind, checked);
            problem = choice.problem;
            notes   = choice.notes;
            checked = std::move(choice.values);
        }
        *out = core::to_c_json({{"values", std::move(checked)}, {"problem", problem.empty() ? json(nullptr) : json(problem)}, {"notes", std::move(notes)}});
    });
}

sc_status sc_calibration_create(sc_engine *engine, const char *kind, const char *values, sc_project **project, sc_error *error)
{
    return guard(error, SC_INTERNAL_ERROR, [&] {
        require(__func__, engine, kind, project);
        *project = make_project(*engine, find_kind(kind), parse_values(values)).release();
    });
}

sc_status sc_project_calibration_json(sc_project *project, char **out, sc_error *error)
{
    return guard(error, SC_INTERNAL_ERROR, [&] {
        require(__func__, project, out);
        json description = nullptr;
        if (project->plate.calibration) {
            description            = project->plate.calibration->description;
            description["problem"] = nullptr;
            try {
                const core::CalibrationSettings selected(*project);
            } catch (const Error &problem) {
                description["problem"] = problem.what();
            }
        }
        *out = core::to_c_json(description);
    });
}

sc_status sc_calibration_result_json(sc_engine *engine, const char *calibration, const char *reading, char **out, sc_error *error)
{
    return guard(error, SC_INTERNAL_ERROR, [&] {
        require(__func__, engine, calibration, reading, out);
        const json description = parse_json(calibration, "The calibration"), found = parse_json(reading, "What was read off the print");
        try {
            *out = core::to_c_json(find_result(*engine, description, found));
        } catch (const json::exception &) {
            throw Error(SC_INVALID_ARGUMENT, "This is not what sc_project_calibration_json() told about a calibration.");
        }
    });
}
