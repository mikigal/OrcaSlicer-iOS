// The models and settings of test prints. Follows Plater::calib_*() in Plater.cpp and the helpers in CalibUtils.cpp of the desktop app,
// without their code for belt printers.
#include "calibration.hpp"
#include "engine.hpp"
#include "file_objects.hpp"
#include "project.hpp"
#include "settings.hpp"

#include <libslic3r/Arrange.hpp>
#include <libslic3r/CutUtils.hpp>
#include <libslic3r/Flow.hpp>
#include <libslic3r/LocalesUtils.hpp>
#include <libslic3r/Model.hpp>
#include <libslic3r/ParameterUtils.hpp>
#include <libslic3r/TriangleMesh.hpp>

#include <boost/algorithm/string/predicate.hpp>
#include <boost/filesystem/path.hpp>

#include <algorithm>
#include <cmath>
#include <initializer_list>
#include <memory>

using namespace Slic3r;
using core::Calibration;
using core::CalibrationKind;
using core::CalibrationSettings;
using core::CurrentPresets;
using core::Error;

// --- Settings during a slice -----------------------------------------------------------------------------------------

core::CalibrationSettings::CalibrationSettings(const sc_project &project)
{
    const Calibration *calibration = project.plate.calibration.get();
    if (calibration == nullptr)
        return;
    sc_engine &engine = project.engine;
    core::require_printer(engine);
    for (const auto &[kind, name] : {std::pair(SC_PRESET_PRINTER, "printer"), std::pair(SC_PRESET_FILAMENT, "filament")})
        if (const std::string made_for = calibration->description.at(name); selected_name(engine, kind, 0) != made_for)
            throw Error(SC_PRESET_ERROR, std::string("This calibration was made for the ") + name + " \"" + made_for +
                                             "\". Select it again, or make a new calibration.");
    apply(engine, *calibration);
}

core::CalibrationSettings::CalibrationSettings(sc_engine &engine, const Calibration &calibration)
{
    apply(engine, calibration);
}

void core::CalibrationSettings::apply(sc_engine &engine, const Calibration &calibration)
{
    std::vector<std::pair<Preset *, DynamicPrintConfig>> changed;
    for (const sc_preset_kind kind : {SC_PRESET_PRINTER, SC_PRESET_FILAMENT, SC_PRESET_PROCESS}) {
        Preset            &preset = collection(engine, kind).get_edited_preset();
        DynamicPrintConfig config = preset.config;
        config.apply(calibration.settings[kind]);
        if (kind == SC_PRESET_PROCESS) // another process can be selected by now, with more or fewer variants of nozzles
            for (const std::string &key : calibration.settings[kind].keys())
                if (const ConfigOption *own = preset.config.option(key); own != nullptr && print_options_with_variant.count(key))
                    static_cast<ConfigOptionVectorBase *>(config.option(key))->resize(static_cast<const ConfigOptionVectorBase *>(own)->size());
        changed.emplace_back(&preset, std::move(config));
    }
    for (auto &[preset, config] : changed) // from here on, nothing fails
        std::swap(preset->config, config);
    m_stored = std::move(changed);
}

core::CalibrationSettings::~CalibrationSettings()
{
    for (auto &[preset, config] : m_stored)
        std::swap(preset->config, config);
}

DynamicPrintConfig core::current_process(const sc_project &project)
{
    DynamicPrintConfig config = current_config(project.engine, SC_PRESET_PROCESS, 0);
    if (project.plate.calibration)
        config.apply(project.plate.calibration->settings[SC_PRESET_PROCESS]);
    return config;
}

void core::refuse_calibration(const sc_project &project, const char *what)
{
    if (project.plate.calibration)
        throw Error(SC_UNSUPPORTED, std::string(what) + " a calibration.");
}

// --- The selected presets --------------------------------------------------------------------------------------------

core::CurrentPresets::CurrentPresets(sc_engine &engine)
    : printer(current_config(engine, SC_PRESET_PRINTER, 0))
    , filament(current_config(engine, SC_PRESET_FILAMENT, 0))
    , process(current_config(engine, SC_PRESET_PROCESS, 0))
    , nozzle_volume_types(engine.presets.project_config.option<ConfigOptionEnumsGeneric>("nozzle_volume_type")->values)
{}

bool core::has_junction_deviation(const DynamicPrintConfig &printer)
{
    const auto *deviation = printer.option<ConfigOptionFloats>("machine_max_junction_deviation");
    return printer.opt_enum<GCodeFlavor>("gcode_flavor") == gcfMarlinFirmware && deviation != nullptr && !deviation->values.empty() &&
           deviation->values.front() > 0.;
}

static int index_for_extruder(const CurrentPresets &presets, const DynamicPrintConfig &config, const std::string &key, size_t extruder)
{
    const std::vector<int> &types   = presets.printer.option<ConfigOptionEnumsGeneric>("extruder_type")->values;
    const std::vector<int> &volumes = presets.nozzle_volume_types;
    const auto              at      = [extruder](const std::vector<int> &values) { return values.empty() ? 0 : values[std::min(extruder, values.size() - 1)]; };
    const int               index   = get_index_for_extruder_parameter(config, key, int(extruder), ExtruderType(at(types)), NozzleVolumeType(at(volumes)));
    const auto             *values  = dynamic_cast<const ConfigOptionVectorBase *>(config.option(key));
    return values == nullptr || size_t(index) >= values->size() ? 0 : index;
}

int core::index_for_first_extruder(const CurrentPresets &presets, const DynamicPrintConfig &config, const std::string &key)
{
    return index_for_extruder(presets, config, key, 0);
}

// --- Making a test print ---------------------------------------------------------------------------------------------

namespace {

// A preset with its changes, and with what the calibration needs. That is also kept by itself.
struct PresetCopy
{
    DynamicPrintConfig &config;
    DynamicPrintConfig &replaced;

    void set(const std::string &key, ConfigOption *option)
    {
        replaced.set_key_value(key, option);
        config.set_key_value(key, option->clone());
    }
    // As set_config_values() in Plater.cpp: the same value for every variant.
    template<class T> void fill(const std::string &key, T value)
    {
        const ConfigOption *current = config.option(key);
        if (current == nullptr)
            return;
        std::unique_ptr<ConfigOption> option(current->clone());
        auto                         &list = dynamic_cast<ConfigOptionVector<T> &>(*option);
        std::fill(list.values.begin(), list.values.end(), value);
        set(key, option.release());
    }
    void fill(const std::string &key, bool value) { fill<unsigned char>(key, value); }
    void fill(const std::string &key, int value) { fill<int>(key, value); }
    void fill(const std::string &key, double value) { fill<double>(key, value); }
};

// Everything that Plater::calib_*() works with. The engine's numbers are kept as they are there, also where it mixes float and double.
struct Maker
{
    Maker(sc_project &project, Calibration &calibration)
        : project(project)
        , engine(project.engine)
        , model(project.model)
        , calibration(calibration)
        , current(engine)
        , printer{current.printer, calibration.settings[SC_PRESET_PRINTER]}
        , filament{current.filament, calibration.settings[SC_PRESET_FILAMENT]}
        , process{current.process, calibration.settings[SC_PRESET_PROCESS]}
        , nozzle(current.printer.option<ConfigOptionFloats>("nozzle_diameter")->get_at(0))
    {}

    ModelObject &object() { return *model.objects.front(); }
    void         set(const std::string &key, ConfigOption *option) { object().config.set_key_value(key, option); }
    double       value(const PresetCopy &preset, const char *key) { return preset.config.option<ConfigOptionFloats>(key)->get_at(0); }
    Vec2d        plate_center() { return core::plate_center(printer.config.option<ConfigOptionPoints>("printable_area")->values); }
    double       height();

    DynamicPrintConfig full_config() const;
    void               load(const char *path);
    void               cut(double height, ModelObjectCutAttribute keep);
    void               let_layers_be(double height);
    void               speed_up_to_flow_limit(const std::string &key);
    std::vector<double> speeds_for_flow_ratio(const std::string &key, float line_width, float layer_height, bool linear, int pass);
    void               zero_pressure_advance_where_disabled();
    void               print_corners_fast();
    void               add_brim(double width);

    void temperature(Calib_Params &params);
    void max_flowrate(Calib_Params &params);
    void pressure_advance_tower(Calib_Params &params);
    void pressure_advance_line();
    void pressure_advance_pattern(Calib_Params &params);
    void flow_ratio(const core::CalibrationChoice &choice, std::vector<double> &changes);
    void retraction(Calib_Params &params);
    void cornering(Calib_Params &params);
    void input_shaping(Calib_Params &params);
    void vfa(Calib_Params &params);

    sc_project          &project;
    sc_engine           &engine;
    Model               &model;
    Calibration         &calibration;
    CurrentPresets       current;
    PresetCopy           printer, filament, process;
    const double         nozzle;
};

double Maker::height()
{
    double top = 0.;
    for (const ModelObject *object : model.objects)
        top = std::max(top, object->bounding_box_exact().max.z());
    return top;
}

// With the settings that are set so far.
DynamicPrintConfig Maker::full_config() const
{
    const CalibrationSettings settings(engine, calibration);
    return core::slicing_config(engine);
}

// As Plater::add_model().
void Maker::load(const char *path)
{
    const std::string file = (engine.resources_dir / "calib" / path).string();
    Model             loaded;
    try {
        if (boost::algorithm::ends_with(path, ".3mf")) {
            ConfigSubstitutionContext replaced(ForwardCompatibilitySubstitutionRule::Enable);
            loaded = core::read_model(file, 0, replaced);
            core::split_off_settings(engine, file, 0, loaded, replaced);
        } else {
            loaded = Model::read_from_file(file, nullptr, nullptr, LoadStrategy::Default);
        }
    } catch (const std::exception &) { // the message would be about a file of the app, with its path
    }
    core::place(loaded, plate_center());
    for (ModelObject *object : loaded.objects) {
        object->input_file.clear(); // a path that is different after an update of the app
        if (object->name.empty())
            object->name = boost::filesystem::path(path).stem().string();
        model.add_object(*object);
    }
    if (model.objects.empty())
        throw Error(SC_FILE_ERROR, "The model for this calibration is missing or damaged.");
}

// As Plater::cut_horizontal(), for the only object and the first part of it that is left.
void Maker::cut(double height, ModelObjectCutAttribute keep)
{
    Cut                    cut(&object(), 0, Geometry::translation_transform(height * Vec3d::UnitZ() - object().instances.front()->get_offset()), keep);
    const ModelObjectPtrs &pieces = cut.perform_with_plane();
    if (pieces.empty())
        throw Error(SC_INTERNAL_ERROR, "The model of this calibration could not be cut.");
    model.clear_objects();
    for (const ModelObject *piece : pieces) {
        ModelObject &added = *model.add_object(*piece);
        added.invalidate_cut();
        added.sort_volumes(true);
        added.ensure_on_bed();
    }
}

// The printer's limit for the height of layers must not be in the way of the test.
void Maker::let_layers_be(double height)
{
    std::unique_ptr<ConfigOption> option(printer.config.option("max_layer_height")->clone());
    for (double &limit : static_cast<ConfigOptionFloats &>(*option).values)
        limit = std::max(limit, height);
    printer.set("max_layer_height", option.release());
}

// As update_speed_parameter(): as fast as the filament allows.
void Maker::speed_up_to_flow_limit(const std::string &key)
{
    const float nozzle_diameter = float(nozzle);
    const float layer_height    = process.config.option<ConfigOptionFloat>("layer_height")->value;
    float       line_width      = process.config.get_abs_value("line_width", nozzle_diameter);
    if (line_width <= 0.)
        line_width = Flow::auto_extrusion_width(frPerimeter, nozzle_diameter);
    const Flow flow(line_width, layer_height, nozzle_diameter);

    std::unique_ptr<ConfigOption> option(process.config.option(key)->clone());
    std::vector<double>          &speeds = dynamic_cast<ConfigOptionVector<double> &>(*option).values;
    for (size_t extruder = 0; extruder < size_t(engine.presets.get_printer_extruder_count()); ++extruder) {
        const int limit = index_for_extruder(current, filament.config, "filament_max_volumetric_speed", extruder);
        speeds.at(index_for_extruder(current, process.config, key, extruder)) =
            filament.config.option<ConfigOptionFloats>("filament_max_volumetric_speed")->get_at(limit) / flow.mm3_per_mm();
    }
    process.set(key, option.release());
}

// As generate_max_speed_parameter_value().
std::vector<double> Maker::speeds_for_flow_ratio(const std::string &key, const float line_width, const float layer_height, bool linear, int pass)
{
    const Flow          flow(line_width, layer_height, float(nozzle));
    std::vector<double> speeds;
    for (size_t extruder = 0; extruder < size_t(engine.presets.get_printer_extruder_count()); ++extruder) {
        const int    index = index_for_extruder(current, filament.config, "filament_max_volumetric_speed", extruder);
        const double limit = filament.config.option<ConfigOptionFloats>("filament_max_volumetric_speed")->get_at(index);
        const double ratio = filament.config.option<ConfigOptionFloats>("filament_flow_ratio")->get_at(index);
        const double most  = linear ? limit / (flow.mm3_per_mm() * (ratio + (pass == 2 ? 0.035 : 0.05)) / ratio) :
                                      limit / (flow.mm3_per_mm() * (pass == 1 ? 1.2 : 1));
        const double speed = process.config.option<ConfigOptionFloatsNullable>(key)->get_at(index_for_extruder(current, process.config, key, extruder));
        speeds.insert(speeds.end(), current.nozzle_volume_types.size(), std::floor(std::min(speed, most)));
    }
    return speeds;
}

// As the function of the same name in Plater.cpp. So the value stored in the printer does not skew the result.
void Maker::zero_pressure_advance_where_disabled()
{
    const auto *enabled_now  = filament.config.option<ConfigOptionBools>("enable_pressure_advance");
    const auto *values_now   = filament.config.option<ConfigOptionFloats>("pressure_advance");
    const auto *adaptive_now = filament.config.option<ConfigOptionBools>("adaptive_pressure_advance");
    if (!enabled_now || !values_now || !adaptive_now || values_now->empty() || adaptive_now->empty())
        return;
    auto enabled = std::make_unique<ConfigOptionBools>(*enabled_now);
    auto values = std::make_unique<ConfigOptionFloats>(*values_now);
    auto adaptive = std::make_unique<ConfigOptionBools>(*adaptive_now);
    if (values->size() < enabled->size())
        values->resize(enabled->size());
    if (adaptive->size() < enabled->size())
        adaptive->resize(enabled->size());
    for (size_t variant = 0; variant < enabled->size(); ++variant) {
        if (enabled->get_at(variant))
            continue;
        enabled->values[variant]  = true;
        values->values[variant]   = 0.;
        adaptive->values[variant] = false;
    }
    filament.set("enable_pressure_advance", enabled.release());
    filament.set("pressure_advance", values.release());
    filament.set("adaptive_pressure_advance", adaptive.release());
}

void Maker::add_brim(double width)
{
    set("brim_type", new ConfigOptionEnum<BrimType>(btOuterOnly));
    set("brim_width", new ConfigOptionFloat(width));
    set("brim_object_gap", new ConfigOptionFloat(0.));
}

// --- Each kind -------------------------------------------------------------------------------------------------------

void Maker::temperature(Calib_Params &params)
{
    static constexpr double NOZZLE = 0.4, BLOCK_HEIGHT = 10.;
    static constexpr int    STEP   = 5;
    load("temperature_tower/temperature_tower.drc");
    const double diameter = nozzle > 0. ? nozzle : NOZZLE, scale = diameter / NOZZLE;

    // The tower starts at 500 °C. EPSILON keeps the cuts out of the flat surfaces.
    long blocks = std::lround((500 - params.end) / STEP + 1);
    if (const double top = blocks * BLOCK_HEIGHT - EPSILON; blocks > 0 && top < object().bounding_box_exact().size().z())
        cut(top, ModelObjectCutAttribute::KeepLower);
    blocks = std::lround((500 - params.start) / STEP);
    if (const double bottom = blocks * BLOCK_HEIGHT + EPSILON; blocks > 0 && bottom < object().bounding_box_exact().size().z())
        cut(bottom, ModelObjectCutAttribute::KeepUpper);
    if (params.nozzle_based_resize && std::abs(scale - 1.) > EPSILON)
        object().scale(scale, scale, scale);
    object().ensure_on_bed();

    const int start = int(std::lround(params.start));
    printer.set("resonance_avoidance", new ConfigOptionBool(false));
    filament.fill("nozzle_temperature_initial_layer", start);
    filament.fill("nozzle_temperature", start);
    if (params.nozzle_based_resize)
        set("layer_height", new ConfigOptionFloat(diameter / 2));
    add_brim(5.);
    set("alternate_extra_wall", new ConfigOptionBool(false));
    set("seam_slope_type", new ConfigOptionEnum<SeamScarfType>(SeamScarfType::None));
    set("overhang_reverse", new ConfigOptionBool(false));
    set("precise_z_height", new ConfigOptionBool(false));
    process.set("enable_wrapping_detection", new ConfigOptionBool(false));
    if (params.nozzle_based_resize)
        process.set("initial_layer_print_height", new ConfigOptionFloat(diameter / 2));
}

void Maker::max_flowrate(Calib_Params &params)
{
    load("volumetric_speed/SpeedTestStructure.drc");
    const double plate = BoundingBoxf(printer.config.option<ConfigOptionPoints>("printable_area")->values).size().x();
    if (const double scale = (plate - 10) / object().bounding_box_exact().size().x(); scale < 1.)
        object().scale(scale, 1, 1);

    const double line_width = nozzle * 1.75, layer_height = nozzle * 0.8;
    let_layers_be(layer_height);
    filament.fill("filament_max_volumetric_speed", std::max(value(filament, "filament_max_volumetric_speed"), 200.));
    filament.set("slow_down_layer_time", new ConfigOptionFloats{0.});
    printer.set("resonance_avoidance", new ConfigOptionBool(false));
    set("enable_overhang_speed", new ConfigOptionBoolsNullable(1, false));
    set("wall_loops", new ConfigOptionInt(1));
    set("alternate_extra_wall", new ConfigOptionBool(false));
    set("top_shell_layers", new ConfigOptionInt(0));
    set("bottom_shell_layers", new ConfigOptionInt(0));
    set("sparse_infill_density", new ConfigOptionPercent(0));
    set("outer_wall_line_width", new ConfigOptionFloatOrPercent(line_width, false));
    set("layer_height", new ConfigOptionFloat(layer_height));
    add_brim(5.);
    set("brim_type", new ConfigOptionEnum<BrimType>(btOuterAndInner));
    set("precise_z_height", new ConfigOptionBool(false));
    process.set("timelapse_type", new ConfigOptionEnum<TimelapseType>(tlTraditional));
    process.set("spiral_mode", new ConfigOptionBool(true));
    process.set("spiral_starting_flow_ratio", new ConfigOptionFloat(1));
    process.set("max_volumetric_extrusion_rate_slope", new ConfigOptionFloat(0));
    process.set("enable_wrapping_detection", new ConfigOptionBool(false));

    if (const double top = (params.end - params.start + 1) / params.step; top < object().bounding_box_exact().size().z())
        cut(top, ModelObjectCutAttribute::KeepLower);

    // The engine changes the speed.
    const double area = Flow(line_width, layer_height, nozzle).mm3_per_mm() * filament.config.option<ConfigOptionFloatsNullable>("filament_flow_ratio")->get_at(0);
    params.end /= area;
    params.start /= area;
    params.step /= area;
}

void Maker::pressure_advance_line()
{
    load("pressure_advance/pressure_advance_test.drc"); // stands for the lines, which the engine draws itself
}

void Maker::pressure_advance_tower(Calib_Params &params)
{
    load("pressure_advance/tower_with_seam.drc");
    process.set("enable_wrapping_detection", new ConfigOptionBool(false));
    filament.set("slow_down_layer_time", new ConfigOptionFloats{1.});
    set("alternate_extra_wall", new ConfigOptionBool(false));
    speed_up_to_flow_limit("outer_wall_speed");
    speed_up_to_flow_limit("inner_wall_speed");
    set("seam_position", new ConfigOptionEnum<SeamPosition>(spRear));
    set("wall_loops", new ConfigOptionInt(2));
    set("top_shell_layers", new ConfigOptionInt(0));
    set("bottom_shell_layers", new ConfigOptionInt(0));
    set("sparse_infill_density", new ConfigOptionPercent(0));
    set("brim_type", new ConfigOptionEnum<BrimType>(btEar));
    set("brim_object_gap", new ConfigOptionFloat(0.));
    set("brim_ears_max_angle", new ConfigOptionFloat(135.));
    set("brim_width", new ConfigOptionFloat(6.));
    set("seam_slope_type", new ConfigOptionEnum<SeamScarfType>(SeamScarfType::None));
    process.set("max_volumetric_extrusion_rate_slope", new ConfigOptionFloat(0));

    if (const double top = std::ceil((params.end - params.start) / params.step) + 1; top < object().bounding_box_exact().size().z())
        cut(top, ModelObjectCutAttribute::KeepLower);
}

// The patterns are drawn by draw_pattern(). Each has a small cube as its handle.
void Maker::pressure_advance_pattern(Calib_Params &params)
{
    filament.fill("filament_retract_when_changing_layer", false);
    filament.fill("filament_wipe", false);
    printer.fill("wipe", false);
    printer.fill("retract_when_changing_layer", false);

    const auto first_set = [this](std::initializer_list<const char *> keys) {
        double found = 0.;
        for (const char *key : keys)
            if (found == 0.)
                found = process.config.get_abs_value_at(key, 0);
        return found;
    };
    std::vector<double> speeds = params.speeds, accelerations = params.accelerations;
    double              acceleration = first_set({"outer_wall_acceleration", "inner_wall_acceleration", "default_acceleration"});
    if (accelerations.empty())
        accelerations.assign({acceleration});
    else
        acceleration = *std::max_element(accelerations.begin(), accelerations.end()); // decides how large the pattern is
    process.fill("outer_wall_acceleration", acceleration);
    process.set("print_sequence", new ConfigOptionEnum<PrintSequence>(PrintSequence::ByLayer));

    const bool deviation = core::has_junction_deviation(printer.config);
    if (!deviation && process.config.get_abs_value_at("default_jerk", 0) > 0) {
        const double jerk = first_set({"outer_wall_jerk", "inner_wall_jerk", "default_jerk"});
        for (const char *key : {"default_jerk", "outer_wall_jerk", "inner_wall_jerk", "top_surface_jerk", "infill_jerk", "travel_jerk"})
            process.fill(key, jerk);
    }
    if (deviation)
        process.fill("default_junction_deviation", 0.);

    const SuggestedConfigCalibPAPattern suggested;
    for (const auto &[key, values] : suggested.floats_pairs)
        process.fill(key, values[0]);
    for (const auto &[key, percent] : suggested.nozzle_ratio_pairs)
        process.set(key, new ConfigOptionFloatOrPercent(nozzle * percent / 100, false));
    for (const auto &[key, number] : suggested.int_pairs)
        process.set(key, new ConfigOptionInt(number));
    process.set(suggested.brim_pair.first, new ConfigOptionEnum<BrimType>(suggested.brim_pair.second));
    process.set("enable_wrapping_detection", new ConfigOptionBool(false));

    if (speeds.empty())
        speeds.assign({CalibPressureAdvance::find_optimal_PA_speed(full_config(), process.config.get_abs_value("line_width", nozzle),
                                                                   process.config.get_abs_value("layer_height"), 0, 0)});
    if (speeds.size() == 1)
        process.fill("outer_wall_speed", speeds.front());

    const DynamicPrintConfig config = full_config();
    TriangleMesh             mesh(its_make_cube(1., 1., 1.));
    ModelObject             &cube = *model.add_object();
    cube.add_instance();
    cube.add_volume(mesh)->name = "Cube";
    cube.config.set_key_value("extruder", new ConfigOptionInt(1));
    cube.center_around_origin();

    CalibPressureAdvancePattern pattern(params, config, engine.presets.is_bbl_vendor(), cube, Vec3d::Zero());
    const auto                  resize = [&](double x, double y) {
        const Vec3d size = cube.raw_bounding_box().size();
        cube.scale(x / size.x(), y / size.y(), pattern.max_layer_z() / size.z());
    };
    // The cube stands for each pattern first, with some space between them.
    resize(pattern.print_size_x() + 4, pattern.print_size_y() + 4);
    arrangement::ArrangePolygons places;
    for (size_t i = 0; i < speeds.size() * accelerations.size(); ++i) {
        arrangement::ArrangePolygon &place = places.emplace_back();
        cube.instances.front()->get_arrange_polygon(&place);
        place.bed_idx = 0;
    }
    arrangement::ArrangeParams arrange_params;
    const Points               plate = arrangement::get_shrink_bedpts(&config, arrange_params);
    arrangement::arrange(places, plate, arrange_params);
    const size_t fitting = std::count_if(places.begin(), places.end(), [](const auto &place) { return place.bed_idx == 0; });
    if (fitting == 0)
        throw Error(SC_VALIDATION_ERROR, "The pattern does not fit on the plate. Use a larger step, or a smaller range of values.");
    if (fitting < places.size()) // the desktop app adds plates
        throw Error(SC_VALIDATION_ERROR, "Only " + std::to_string(fitting) + " of the " + std::to_string(places.size()) +
                                             " patterns fit on the plate. Use fewer accelerations or speeds.");

    resize(pattern.handle_xy_size(), pattern.handle_xy_size());
    for (size_t i = 0; i < places.size(); ++i) {
        const double speed = speeds[i % speeds.size()], pattern_acceleration = accelerations[i / speeds.size()];
        ModelObject &handle = i == 0 ? cube : *model.add_object(cube);
        handle.name         = "pa_pattern_" + std::to_string(int(speed)) + "_" + std::to_string(int(pattern_acceleration));
        if (speeds.size() > 1)
            handle.config.set_key_value("outer_wall_speed", new ConfigOptionFloatsNullable(1, speed));
        if (accelerations.size() > 1)
            handle.config.set_key_value("outer_wall_acceleration", new ConfigOptionFloatsNullable(1, pattern_acceleration));
        handle.instances.front()->set_offset(Vec3d(unscaled(places[i].translation.x()), unscaled(places[i].translation.y()), 0.) + pattern.handle_pos_offset());
        handle.ensure_on_bed();
    }
}

// As Plater::calib_flowrate() and adjust_settings_for_flowrate_calib(). In a "linear" test, the number of a block is added to the ratio,
// in the others it is a percentage of it.
void Maker::flow_ratio(const core::CalibrationChoice &choice, std::vector<double> &changes)
{
    const bool linear = choice.flow_type == "yolo" || choice.flow_type == "yoloFine";
    const int  pass   = choice.flow_type == "pass2" || choice.flow_type == "yoloFine" ? 2 : 1;
    load(linear ? pass == 1 ? "filament_flow/Orca-LinearFlow.3mf" : "filament_flow/Orca-LinearFlow_fine.3mf" :
                  pass == 1 ? "filament_flow/flowrate-test-pass1.3mf" : "filament_flow/flowrate-test-pass2.3mf");

    // 10 layers: 2 at the bottom, 3 with infill, 5 on top.
    const float  nozzle_diameter    = float(nozzle);
    const double layer_height       = nozzle_diameter / 2.;
    const double first_layer_height = std::max(process.config.option<ConfigOptionFloat>("initial_layer_print_height")->value, layer_height);
    const float  xy_scale = nozzle_diameter / 0.6, z_scale = (first_layer_height + 9 * layer_height) / 2;
    const Vec3d  scale = xy_scale > 1.2 ? Vec3d(xy_scale, xy_scale, z_scale) : Vec3d(1., 1., z_scale); // only enlarge
    BoundingBoxf3 all; // as Selection::scale(), around the centre of everything
    for (const ModelObject *object : model.objects)
        all.merge(object->bounding_box_exact());
    const Transform3d scaled = Geometry::translation_transform(all.center()) * Geometry::scale_transform(scale) * Geometry::translation_transform(-all.center());
    for (ModelObject *object : model.objects) {
        for (ModelInstance *instance : object->instances)
            instance->set_transformation(Geometry::Transformation(scaled * instance->get_matrix()));
        object->invalidate_bounding_box();
        object->ensure_on_bed();
    }

    const double              ratio             = filament.config.option<ConfigOptionFloats>("filament_flow_ratio")->get_at(0);
    const float               line_width        = nozzle_diameter * 1.2f;
    const std::vector<double> infill_speeds     = speeds_for_flow_ratio("internal_solid_infill_speed", line_width, layer_height, linear, pass);
    const std::vector<double> top_speeds        = speeds_for_flow_ratio("top_surface_speed", line_width, layer_height, linear, pass);
    static const std::string  PREFIX            = "flowrate_";
    for (ModelObject *object : model.objects) {
        ModelConfig &config = object->config;
        config.set_key_value("wall_loops", new ConfigOptionInt(1));
        config.set_key_value("only_one_wall_top", new ConfigOptionBool(true));
        config.set_key_value("thick_internal_bridges", new ConfigOptionBool(false));
        config.set_key_value("enable_extra_bridge_layer", new ConfigOptionEnum<EnableExtraBridgeLayer>(eblDisabled));
        config.set_key_value("internal_bridge_density", new ConfigOptionPercent(100));
        config.set_key_value("sparse_infill_density", new ConfigOptionPercent(35));
        config.set_key_value("min_width_top_surface", new ConfigOptionFloatOrPercent(100, true));
        config.set_key_value("bottom_shell_layers", new ConfigOptionInt(2));
        config.set_key_value("top_shell_layers", new ConfigOptionInt(5));
        config.set_key_value("top_shell_thickness", new ConfigOptionFloat(0));
        config.set_key_value("bottom_shell_thickness", new ConfigOptionFloat(0));
        config.set_key_value("detect_thin_wall", new ConfigOptionBool(true));
        config.set_key_value("filter_out_gap_fill", new ConfigOptionFloat(0));
        config.set_key_value("sparse_infill_pattern", new ConfigOptionEnum<InfillPattern>(ipRectilinear));
        config.set_key_value("fill_multiline", new ConfigOptionInt(1));
        config.set_key_value("top_surface_line_width", new ConfigOptionFloatOrPercent(line_width, false));
        config.set_key_value("internal_solid_infill_line_width", new ConfigOptionFloatOrPercent(line_width, false));
        config.set_key_value("top_surface_pattern", new ConfigOptionEnum<InfillPattern>(choice.flow_pattern));
        config.set_key_value("top_solid_infill_flow_ratio", new ConfigOptionFloatsNullable(1, 1.));
        config.set_key_value("infill_direction", new ConfigOptionFloat(45));
        config.set_key_value("solid_infill_direction", new ConfigOptionFloat(135));
        config.set_key_value("center_of_surface_pattern", new ConfigOptionEnum<CenterOfSurfacePattern>(CenterOfSurfacePattern::Each_Surface));
        config.set_key_value("separated_infills", new ConfigOptionBool(false));
        config.set_key_value("align_infill_direction_to_model", new ConfigOptionBool(true));
        config.set_key_value("ironing_type", new ConfigOptionEnum<IroningType>(IroningType::NoIroning));
        config.set_key_value("internal_solid_infill_speed", new ConfigOptionFloatsNullable(infill_speeds));
        config.set_key_value("top_surface_speed", new ConfigOptionFloatsNullable(top_speeds));
        config.set_key_value("seam_slope_type", new ConfigOptionEnum<SeamScarfType>(SeamScarfType::None));
        config.set_key_value("gap_fill_target", new ConfigOptionEnum<GapFillTarget>(GapFillTarget::gftNowhere));
        config.set_key_value("calib_flowrate_topinfill_special_order", new ConfigOptionBool(true)); // chords first, the spiral in the middle last
        config.set_key_value("top_surface_fill_order", new ConfigOptionEnum<SurfaceFillOrder>(SurfaceFillOrder::Default));

        // The block's name says its change: "flowrate_m5" is -5.
        std::string number = object->name.substr(std::min(PREFIX.size(), object->name.size()));
        if (!number.empty() && number.front() == 'm')
            number.front() = '-';
        size_t      read     = 0;
        const float modifier = float(string_to_double_decimal_point(number, &read));
        if (number.empty() || read != number.size() || object->name.compare(0, PREFIX.size(), PREFIX) != 0)
            throw Error(SC_FILE_ERROR, "The model for this calibration is damaged.");
        config.set_key_value("print_flow_ratio", new ConfigOptionFloat(linear ? (ratio + modifier) / ratio : double(1.f + modifier / 100.f)));
        changes.push_back(string_to_double_decimal_point(number));
    }
    std::sort(changes.begin(), changes.end());

    process.set("max_volumetric_extrusion_rate_slope", new ConfigOptionFloat(0));
    process.set("layer_height", new ConfigOptionFloat(layer_height));
    process.set("alternate_extra_wall", new ConfigOptionBool(false));
    process.set("initial_layer_print_height", new ConfigOptionFloat(first_layer_height));
    process.set("reduce_crossing_wall", new ConfigOptionBool(true));
    process.set("enable_wrapping_detection", new ConfigOptionBool(false));
    printer.set("resonance_avoidance", new ConfigOptionBool(false));
}

void Maker::retraction(Calib_Params &params)
{
    load("retraction/retraction_tower.drc");
    process.set("enable_wrapping_detection", new ConfigOptionBool(false));
    process.set("wipe_inward", new ConfigOptionBool(false));
    const float nozzle_diameter = float(nozzle);
    const float layer_height    = nozzle_diameter <= 0.1f ? 0.05f : nozzle_diameter <= 0.2f ? 0.1f : 0.2f;
    let_layers_be(layer_height);
    printer.set("resonance_avoidance", new ConfigOptionBool(false));
    printer.set("use_firmware_retraction", new ConfigOptionBool(false));
    set("wall_loops", new ConfigOptionInt(2));
    set("top_shell_layers", new ConfigOptionInt(0));
    set("bottom_shell_layers", new ConfigOptionInt(3));
    set("sparse_infill_density", new ConfigOptionPercent(0));
    process.set("initial_layer_print_height", new ConfigOptionFloat(layer_height));
    set("layer_height", new ConfigOptionFloat(layer_height));
    set("alternate_extra_wall", new ConfigOptionBool(false));
    set("seam_position", new ConfigOptionEnum<SeamPosition>(spAligned));
    set("wall_sequence", new ConfigOptionEnum<WallSequence>(WallSequence::InnerOuter));
    set("overhang_reverse", new ConfigOptionBool(false));
    set("precise_z_height", new ConfigOptionBool(false));
    set("seam_slope_type", new ConfigOptionEnum<SeamScarfType>(SeamScarfType::None));

    if (const double top = 1. + 0.4 + (params.end - params.start) / params.step - EPSILON; top < object().bounding_box_exact().size().z())
        cut(top, ModelObjectCutAttribute::KeepLower);
}

// What the tests for input shaping and cornering have in common: one thin wall, as fast as the printer can.
void Maker::print_corners_fast()
{
    zero_pressure_advance_where_disabled();
    printer.set("resonance_avoidance", new ConfigOptionBool(false));
    filament.set("slow_down_layer_time", new ConfigOptionFloats{0.});
    filament.set("slow_down_min_speed", new ConfigOptionFloats{0.});
    filament.set("slow_down_for_layer_cooling", new ConfigOptionBools{false});
    process.fill("enable_overhang_speed", false);
    process.set("timelapse_type", new ConfigOptionEnum<TimelapseType>(tlTraditional));
    process.set("wall_loops", new ConfigOptionInt(1));
    process.set("top_shell_layers", new ConfigOptionInt(0));
    process.set("bottom_shell_layers", new ConfigOptionInt(1));
    process.set("sparse_infill_density", new ConfigOptionPercent(0));
    process.set("detect_thin_wall", new ConfigOptionBool(false));
    process.set("spiral_mode", new ConfigOptionBool(true));
    process.set("spiral_mode_smooth", new ConfigOptionBool(false));
    process.set("bottom_surface_pattern", new ConfigOptionEnum<InfillPattern>(ipRectilinear));
    const double acceleration = value(printer, "machine_max_acceleration_extruding");
    process.fill("outer_wall_speed", std::min(value(printer, "machine_max_speed_x"), value(printer, "machine_max_speed_y")));
    process.fill("default_acceleration", acceleration);
    process.fill("outer_wall_acceleration", acceleration);
    process.set("precise_z_height", new ConfigOptionBool(false));
    add_brim(3.);
}

void Maker::input_shaping(Calib_Params &params)
{
    load(params.test_model < 1 ? "input_shaping/ringing_tower.drc" : "input_shaping/fast_tower_test.drc");
    if (core::has_junction_deviation(printer.config)) {
        printer.set("machine_max_junction_deviation", new ConfigOptionFloats{std::max(value(printer, "machine_max_junction_deviation"), 0.25)});
        process.fill("default_junction_deviation", 0.);
    } else {
        const double jerk = printer.config.opt_enum<GCodeFlavor>("gcode_flavor") == gcfKlipper ? 5. : 10.;
        for (const char *key : {"machine_max_jerk_x", "machine_max_jerk_y"})
            printer.set(key, new ConfigOptionFloats{std::max(value(printer, key), jerk)});
        process.fill("default_jerk", 0.);
    }
    printer.set("input_shaping_emit", new ConfigOptionBool(false)); // the test does it itself
    if (params.mode == CalibMode::Calib_Input_shaping_freq)
        process.set("layer_height", new ConfigOptionFloat(0.2));
    // 100% sends Klipper MINIMUM_CRUISE_RATIO=0 with every change of the acceleration.
    process.set("accel_to_decel_enable", new ConfigOptionBool(true));
    process.set("accel_to_decel_factor", new ConfigOptionPercent(100));
    print_corners_fast();
}

void Maker::cornering(Calib_Params &params)
{
    load(params.test_model == 0 ? "input_shaping/ringing_tower.drc" : params.test_model == 1 ? "input_shaping/fast_tower_test.drc" : "cornering/SCV-V2.drc");
    if (core::has_junction_deviation(printer.config)) {
        printer.set("machine_max_junction_deviation", new ConfigOptionFloats{params.end});
        process.fill("default_junction_deviation", 0.);
    } else {
        printer.set("machine_max_jerk_x", new ConfigOptionFloats{params.end});
        printer.set("machine_max_jerk_y", new ConfigOptionFloats{params.end});
        process.fill("default_jerk", 0.);
    }
    printer.set("input_shaping_emit", new ConfigOptionBool(true));
    printer.set("input_shaping_type", new ConfigOptionEnum<InputShaperType>(InputShaperType::Disable));
    filament.set("filament_max_volumetric_speed", new ConfigOptionFloats{std::max(value(filament, "filament_max_volumetric_speed"), 200.)});
    print_corners_fast();
}

void Maker::vfa(Calib_Params &params)
{
    load("vfa/vfa.drc");
    const double diameter     = nozzle > 0. ? nozzle : vfa_base_nozzle_diameter;
    const double layer_height = params.vfa_layer_height > 0. ? params.vfa_layer_height : diameter / 2.;
    if (const double top = vfa_base_block_height * ((params.end - params.start) / params.step + 1) - EPSILON; top < object().bounding_box_exact().size().z())
        cut(top, ModelObjectCutAttribute::KeepLower);
    if (params.nozzle_based_resize) { // each block gets vfa_layers_per_block layers
        const double xy_scale = diameter / vfa_base_nozzle_diameter, z_scale = (vfa_layers_per_block * layer_height) / vfa_base_block_height;
        if (std::abs(xy_scale - 1.) > EPSILON || std::abs(z_scale - 1.) > EPSILON)
            object().scale(xy_scale, xy_scale, z_scale);
    }
    object().ensure_on_bed();

    printer.set("resonance_avoidance", new ConfigOptionBool(false));
    filament.set("slow_down_layer_time", new ConfigOptionFloats{0.});
    process.fill("enable_overhang_speed", false);
    process.set("timelapse_type", new ConfigOptionEnum<TimelapseType>(tlTraditional));
    process.set("wall_loops", new ConfigOptionInt(1));
    process.set("alternate_extra_wall", new ConfigOptionBool(false));
    process.set("top_shell_layers", new ConfigOptionInt(0));
    process.set("bottom_shell_layers", new ConfigOptionInt(1));
    process.set("sparse_infill_density", new ConfigOptionPercent(0));
    process.set("detect_thin_wall", new ConfigOptionBool(false));
    process.set("spiral_mode", new ConfigOptionBool(true));
    process.set("enable_wrapping_detection", new ConfigOptionBool(false));
    process.set("precise_z_height", new ConfigOptionBool(false));
    if (params.nozzle_based_resize) {
        process.set("initial_layer_print_height", new ConfigOptionFloat(layer_height));
        set("layer_height", new ConfigOptionFloat(layer_height));
    }
    add_brim(3.);
    params.vfa_layer_height = params.nozzle_based_resize ? layer_height : 0.;
}

} // namespace

core::CalibrationPrint core::make_calibration(sc_project &project, const CalibrationChoice &choice, Calibration &calibration)
{
    Maker            maker(project, calibration);
    CalibrationPrint print{choice.params};
    switch (choice.kind) {
    case CalibrationKind::Temperature: maker.temperature(print.params); break;
    case CalibrationKind::MaxFlowrate: maker.max_flowrate(print.params); break;
    case CalibrationKind::FlowRatio: maker.flow_ratio(choice, print.flow_changes); break;
    case CalibrationKind::Retraction: maker.retraction(print.params); break;
    case CalibrationKind::Cornering: maker.cornering(print.params); break;
    case CalibrationKind::InputShapingFrequency:
    case CalibrationKind::InputShapingDamping: maker.input_shaping(print.params); break;
    case CalibrationKind::Vfa: maker.vfa(print.params); break;
    case CalibrationKind::PressureAdvanceTower:
    case CalibrationKind::PressureAdvanceLine:
    case CalibrationKind::PressureAdvancePattern: // Plater::calib_pa()
        maker.process.set("overhang_reverse", new ConfigOptionBool(false));
        maker.process.set("precise_z_height", new ConfigOptionBool(false));
        maker.process.set("wipe_inward", new ConfigOptionBool(false));
        maker.printer.set("resonance_avoidance", new ConfigOptionBool(false));
        if (choice.kind == CalibrationKind::PressureAdvanceTower)
            maker.pressure_advance_tower(print.params);
        else if (choice.kind == CalibrationKind::PressureAdvanceLine)
            maker.pressure_advance_line();
        else
            maker.pressure_advance_pattern(print.params);
        break;
    }
    print.height       = maker.height();
    calibration.params = print.params;
    return print;
}

// As Plater::_calib_pa_pattern_gen_gcode().
void core::draw_pattern(const Calibration &calibration, Model &model, const DynamicPrintConfig &config, bool is_bbl_printer)
{
    if (calibration.params.mode != CalibMode::Calib_PA_Pattern)
        return;
    std::vector<const ModelObject *> handles;
    for (const ModelObject *object : model.objects)
        if (std::any_of(object->instances.begin(), object->instances.end(), [](const ModelInstance *instance) { return instance->is_printable(); }))
            handles.push_back(object);
    CustomGCode::Info &all = model.plates_custom_gcodes[model.curr_plate_index];
    all.gcodes.clear();
    if (handles.empty())
        return;
    CalibPressureAdvancePattern pattern(calibration.params, config, is_bbl_printer, *handles.front(), Vec3d::Zero());
    for (const ModelObject *handle : handles) {
        CustomGCode::Info one = pattern.generate_custom_gcodes(config, is_bbl_printer, *handle, Vec3d::Zero());
        if (handle == handles.front()) {
            all = std::move(one);
            continue;
        }
        for (size_t layer = 0; layer < all.gcodes.size(); ++layer)
            all.gcodes[layer].extra += one.gcodes[layer].extra;
    }
}
