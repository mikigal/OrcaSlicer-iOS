// Test prints that show which value of a setting is best, like the menu "Calibration" of the desktop app.
//
// The desktop app writes what a test needs into the selected presets, where a person can save it by mistake. Here it stays with
// the project: CalibrationSettings puts it into the presets only while the settings for this project are put together.
#pragma once

#include "common.hpp"

#include <libslic3r/Preset.hpp>
#include <libslic3r/PrintConfig.hpp>
#include <libslic3r/calib.hpp>

#include <array>
#include <string>
#include <utility>
#include <vector>

struct sc_engine;
struct sc_project;

namespace core {

enum class CalibrationKind {
    Temperature,
    MaxFlowrate,
    PressureAdvanceTower,
    PressureAdvanceLine,
    PressureAdvancePattern,
    FlowRatio,
    Retraction,
    Cornering,
    InputShapingFrequency,
    InputShapingDamping,
    Vfa,
};

// What a project has that was made as a calibration. Nobody changes it afterwards.
struct Calibration
{
    Slic3r::Calib_Params                      params;      // which value the engine changes with the height; none for the flow ratio
    std::array<Slic3r::DynamicPrintConfig, 3> settings;    // in place of those of the presets, by sc_preset_kind; the filament is the first
    nlohmann::json                            description; // what sc_project_calibration_json() tells, without "problem"
};

// The values a person chose, checked and as the engine takes them.
struct CalibrationChoice
{
    CalibrationKind          kind;
    nlohmann::json           values;  // all fields of the kind, as they will be used
    std::string              problem; // empty when the test can be made
    std::vector<std::string> notes;
    Slic3r::Calib_Params     params;
    std::string              flow_type; // only for the flow ratio, as the two after it
    Slic3r::InfillPattern    flow_pattern = Slic3r::ipArchimedeanChords;
};

// The selected presets with the changes of a person. The filament is the one in the first slot.
struct CurrentPresets
{
    explicit CurrentPresets(sc_engine &engine);

    Slic3r::DynamicPrintConfig printer, filament, process;
    std::vector<int>           nozzle_volume_types; // of each extruder
};

// Check if the machine supports junction deviation, as in Plater.cpp: Marlin 2 with a limit for it.
bool has_junction_deviation(const Slic3r::DynamicPrintConfig &printer);

// Where a list with a value for each variant of an extruder and nozzle has the one for the first extruder.
int index_for_first_extruder(const CurrentPresets &presets, const Slic3r::DynamicPrintConfig &config, const std::string &key);

// What the print of a calibration has to be read with: heights, steps, and values of the presets from before.
struct CalibrationPrint
{
    Slic3r::Calib_Params params; // as the engine gets them
    double               height = 0.;
    std::vector<double>  flow_changes; // one for each block
};

// Fills an empty project, and the parameters and settings of its calibration. Follows Plater::calib_*() in the desktop app.
CalibrationPrint make_calibration(sc_project &project, const CalibrationChoice &choice, Calibration &calibration);

// The PA pattern is no model: the engine gets it as G-code for the layers. Call it for a model that is about to be sliced or saved,
// with the settings for it. Does nothing for other calibrations.
void draw_pattern(const Calibration &calibration, Slic3r::Model &model, const Slic3r::DynamicPrintConfig &config, bool is_bbl_printer);

// While it lives, the selected presets have the settings of a calibration. Does nothing for a project that is none.
class CalibrationSettings
{
public:
    // Fails when the printer or the filament is not the one the calibration was made for.
    explicit CalibrationSettings(const sc_project &project);
    CalibrationSettings(sc_engine &engine, const Calibration &calibration);
    ~CalibrationSettings();
    CalibrationSettings(const CalibrationSettings &)            = delete;
    CalibrationSettings &operator=(const CalibrationSettings &) = delete;

private:
    void apply(sc_engine &engine, const Calibration &calibration);

    std::vector<std::pair<Slic3r::Preset *, Slic3r::DynamicPrintConfig>> m_stored;
};

// The selected process with its changes, and with the settings of the project's calibration.
Slic3r::DynamicPrintConfig current_process(const sc_project &project);

// Fails for a calibration. `what` is the end of the sentence "... a calibration.", for example "Nothing can be added to".
void refuse_calibration(const sc_project &project, const char *what);

} // namespace core
