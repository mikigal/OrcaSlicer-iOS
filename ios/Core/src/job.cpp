// Slicing in the background. Follows what the desktop app does in Plater::priv::update_background_process() and
// BackgroundSlicingProcess::process_fff().
#include "calibration.hpp"
#include "engine.hpp"
#include "layer_ranges.hpp"
#include "picture.hpp"
#include "prime_tower.hpp"
#include "project.hpp"
#include "result.hpp"
#include "sliced_3mf.hpp"

#include <libslic3r/BuildVolume.hpp>
#include <libslic3r/GCode/Thumbnails.hpp>
#include <libslic3r/Print.hpp>
#include <libslic3r/Thread.hpp>

#include <boost/filesystem/operations.hpp>

#include <algorithm>
#include <atomic>
#include <cmath>
#include <memory>
#include <mutex>

using namespace Slic3r;
namespace fs = boost::filesystem;
using core::Error;
using core::Failure;
using core::guard;
using core::require;
using nlohmann::json;

namespace Slic3r {
void release_layers_of(const Print *print); // in compat/release_layers.cpp
}

static const char *const OUT_OF_REACH = "Some of the G-code is outside the area this printer can reach.";

struct sc_job
{
    sc_job(sc_engine &engine, const sc_project &project, const sc_job_callbacks &callbacks, const sc_picture_source *source)
        : engine(engine)
        , callbacks(callbacks)
        , model(project.model)
        , config(core::slicing_config(project))
        , plate_name(project.plate.name)
        , calibration(project.plate.calibration)
        , layer_actions(project.plate.layer_actions)
        , is_bbl_printer(engine.presets.is_bbl_vendor())
        , print(std::make_unique<Print>())
    {
        // The engine writes the settings into the G-code, without addresses and passwords of printers. It forgets this one.
        config.option<ConfigOptionString>("flashforge_serial_number", true)->value.clear();
        find_places();
        // The app can be in the background when the files are written, and cannot draw there.
        const core::PlatePictures app(source, model, config, core::Shown::Printed);
        draw_pictures(app);
        printer_file = std::make_unique<core::Sliced3mf>(project, app);
    }

    void           find_places();
    void           draw_pictures(const core::PlatePictures &app);
    ThumbnailsList find_pictures(const Vec2ds &sizes) const;

    void run();
    void check_plate();
    void process_and_export();
    void prepare_printer_file(sc_result &sliced, GCodeProcessorResult &gcode);
    void release_print();
    void report(int percent, const std::string &stage);
    void warn(const std::string &text, const std::string &setting = {}, bool blocking = false);
    void throw_if_canceled() const
    {
        if (canceled)
            throw CanceledException();
    }

    sc_engine             &engine;
    const sc_job_callbacks callbacks;
    Model                  model;
    DynamicPrintConfig     config;
    std::string            plate_name;
    const std::shared_ptr<const core::Calibration> calibration; // NULL for everything else
    const core::LayerActions layer_actions;
    const bool             is_bbl_printer;
    ThumbnailsList         pictures; // in the G-code

    std::unique_ptr<core::Sliced3mf> printer_file;

    std::atomic<bool>      canceled{false};
    std::mutex             print_mutex; // guards the pointer, which sc_job_cancel() uses from another thread
    std::unique_ptr<Print> print;

    std::mutex             report_mutex; // the engine reports from its worker threads too
    int                    percent = 0;
    json                   warnings = json::array();

    boost::thread              thread;
    Failure                    failure;
    std::unique_ptr<sc_result> result;
};

// Sets the print_volume_state of the instances.
void sc_job::find_places()
{
    const BuildVolume volume(config.option<ConfigOptionPoints>("printable_area")->values, config.opt_float("printable_height"),
                             config.option<ConfigOptionPointsGroups>("extruder_printable_area")->values,
                             config.option<ConfigOptionFloatsNullable>("extruder_printable_height")->values);
    model.update_print_volume_state(volume);
}

void sc_job::draw_pictures(const core::PlatePictures &app)
{
    if (is_bbl_printer && !config.opt_bool("gcode_skip_config_block")) // as in GCode::_do_export()
        return;
    for (const auto &[format, size] : GCodeThumbnails::make_and_check_thumbnail_list(config).first) {
        if (!find_pictures({size}).empty())
            continue; // the same size in another format
        ThumbnailData picture = app.draw(SC_PICTURE_FRONT, int(size.x()), int(size.y()));
        if (picture.is_valid())
            pictures.push_back(std::move(picture));
    }
}

ThumbnailsList sc_job::find_pictures(const Vec2ds &sizes) const
{
    ThumbnailsList found;
    for (const Vec2d &size : sizes)
        for (const ThumbnailData &picture : pictures)
            if (int(picture.width) == int(size.x()) && int(picture.height) == int(size.y()))
                found.push_back(picture);
    return found;
}

void sc_job::report(int new_percent, const std::string &stage)
{
    if (callbacks.progress == nullptr)
        return;
    std::scoped_lock lock(report_mutex);
    percent = std::clamp(new_percent, percent, 100);
    callbacks.progress(callbacks.context, percent, stage.c_str());
}

void sc_job::warn(const std::string &text, const std::string &setting, bool blocking)
{
    if (text.empty())
        return;
    json warning = {{"text", text}, {"setting", setting.empty() ? json(nullptr) : json(setting)}, {"blocking", blocking}};
    std::scoped_lock lock(report_mutex);
    if (std::find(warnings.begin(), warnings.end(), warning) == warnings.end())
        warnings.push_back(std::move(warning));
}

void sc_job::check_plate()
{
    if (model.objects.empty())
        throw Error(SC_VALIDATION_ERROR, "There is nothing on the plate.");

    size_t printed = 0;
    bool   off     = false;
    for (const ModelObject *object : model.objects)
        for (size_t i = 0; i < object->instances.size(); ++i) {
            if (!object->printable || !object->instances[i]->printable) { // a person can switch it off in the desktop app
                warn("\"" + object->name + "\" is switched off in its file and will not be printed.");
                off = true;
                continue;
            }
            const ModelInstanceEPrintVolumeState state = object->instances[i]->print_volume_state;
            if (state == ModelInstancePVS_Partly_Outside)
                throw Error(SC_VALIDATION_ERROR, "\"" + object->name + "\" does not fit on the plate.");
            if (object->get_instance_max_z(i) <= 0.) // the engine takes it for printable
                warn("\"" + object->name + "\" is below the plate and will not be printed.");
            else if (state == ModelInstancePVS_Fully_Outside)
                warn("\"" + object->name + "\" is outside the plate and will not be printed.");
            else
                ++printed;
        }
    if (printed == 0)
        throw Error(SC_VALIDATION_ERROR, off ? "Everything is switched off or outside the plate." : "Everything is outside the plate.");
}

// The engine never finishes with these, and takes all memory. The desktop app corrects them where they are entered.
static void check_layer_heights(const Print &print)
{
    for (const PrintObject *object : print.objects())
        if (object->config().layer_height.value < EPSILON)
            throw Error(SC_VALIDATION_ERROR, "The layer height of \"" + object->model_object()->name + "\" is too small.", "layer_height");
}

void sc_job::process_and_export()
{
    print->set_status_callback([this](const PrintBase::SlicingStatus &status) {
        if (status.warning_step != -1 && status.message_type != PrintStateBase::SlicingDefaultNotification)
            warn(status.text);
        if (status.percent >= 0)
            report(status.percent, status.text);
    });
    print->is_BBL_printer() = is_bbl_printer; // validate() depends on it
    print->set_plate_name(plate_name);
    print->set_check_multi_filaments_compatibility(true);
    if (calibration) {
        print->set_calib_params(calibration->params);
        core::draw_pattern(*calibration, model, config, is_bbl_printer);
    }

    const size_t filament_count = config.option<ConfigOptionStrings>("filament_type")->values.size();
    const auto   warn_about_layers = [this](const std::string &text, const std::string &setting) { warn(text, setting); };
    core::apply_with_layer_actions(*print, model, config, layer_actions, warn_about_layers);
    check_layer_heights(*print);
    for (const PrintObject *object : print->objects())
        for (const std::string &text : core::describe_unprintable_ranges(config, *object->model_object()))
            warn(text, "layer_height");
    if (core::fit_prime_tower(*print, config, core::all_instances(model)))
        print->apply(model, config);
    Model::setExtruderParams(config, int(filament_count));
    Model::setPrintSpeedTable(config, print->config());

    std::vector<StringObjectException> found;
    const StringObjectException        problem = print->validate(&found);
    if (!problem.string.empty())
        throw Error(SC_VALIDATION_ERROR, problem.string, problem.opt_key);
    for (const StringObjectException &warning : found)
        warn(warning.string, warning.opt_key);

    // The engine only carries these out in the desktop app.
    const auto *scripts = config.option<ConfigOptionStrings>("post_process");
    if (scripts != nullptr && std::any_of(scripts->values.begin(), scripts->values.end(), [](const std::string &s) { return !s.empty(); }))
        warn("This preset has post-processing scripts. They do not run on this device.", "post_process");

    throw_if_canceled();
    print->process();
    if (!layer_actions.gcodes.empty() && core::forget_missing_layers(*print, model, warn_about_layers)) {
        print->apply(model, config); // what is sliced already stays
        print->process();
    }
    warn(print->get_conflict_string(), {}, true);

    auto                 sliced = std::make_unique<sc_result>(engine.temp_dir / fs::unique_path("slice-%%%%%%%%.gcode"));
    GCodeProcessorResult gcode;
    release_layers_of(print.get()); // each one as soon as it is in the G-code
    print->export_gcode(sliced->gcode.string(), &gcode, [this](const ThumbnailsParams &params) { return find_pictures(params.sizes); });
    throw_if_canceled();

    if (gcode.gcode_check_result.error_code != 0)
        warn(OUT_OF_REACH, {}, true);

    json filaments = json::array();
    for (const auto &[slot, volume] : gcode.print_statistics.total_volumes_per_extruder) {
        const double diameter = slot < gcode.filament_diameters.size() ? gcode.filament_diameters[slot] : 1.75;
        const double density  = slot < gcode.filament_densities.size() ? gcode.filament_densities[slot] : 0.;
        filaments.push_back({{"slot", slot}, {"length", volume / (M_PI * diameter * diameter / 4.)}, {"weight", volume * density / 1000.}});
    }
    std::replace(plate_name.begin(), plate_name.end(), '/', '_'); // it can be in the name of the file
    print->set_plate_name(plate_name);
    const std::string filename = print->print_statistics().finalize_output_path(print->output_filename());
    prepare_printer_file(*sliced, gcode);
    release_print(); // the moves exist twice for a moment
    sliced->set_moves(gcode.moves);
    sliced->summary = {{"time", gcode.print_statistics.modes[size_t(PrintEstimatedStatistics::ETimeMode::Normal)].time},
                       {"layers", sliced->layers.size()},
                       {"filaments", std::move(filaments)},
                       {"warnings", warnings},
                       {"filename", filename}};
    result = std::move(sliced);
}

// Not every G-code may go into this file, and the slice is good without it. So a failure is for those who want the file.
void sc_job::prepare_printer_file(sc_result &sliced, GCodeProcessorResult &gcode)
{
    try {
        // As PartPlate::is_slice_result_ready_for_print() in the desktop app.
        if (gcode.toolpath_outside || gcode.gcode_check_result.error_code != 0)
            throw Error(SC_VALIDATION_ERROR, OUT_OF_REACH);
        if (gcode.filament_printable_reuslt.has_value()) {
            const std::vector<int> &filaments = gcode.filament_printable_reuslt.conflict_filament;
            std::string             numbers;
            for (int slot : filaments)
                numbers += (numbers.empty() ? "" : ", ") + std::to_string(slot + 1);
            throw Error(SC_VALIDATION_ERROR, (filaments.size() > 1 ? "Filaments " : "Filament ") + numbers +
                                                 " cannot be printed directly on the surface of this plate.");
        }
        sliced.printer_file = sliced.gcode.string() + ".3mf";
        printer_file->write_frame(sliced.printer_file, model, *print, gcode);
    } catch (...) {
        sliced.printer_file_failure = core::describe_exception(SC_INTERNAL_ERROR);
    }
}

// Gives the memory back, except for what has become the result.
void sc_job::release_print()
{
    release_layers_of(nullptr);
    {
        std::scoped_lock lock(print_mutex);
        print.reset();
    }
    model.clear_objects();
    printer_file.reset();
}

void sc_job::run()
{
    set_current_thread_name("slicing");
    sc_error        error = {};
    const sc_status status = guard(&error, SC_SLICING_ERROR, [this] {
        throw_if_canceled();
        report(0, "Preparing");
        check_plate();
        process_and_export();
    });
    failure = {status, error.message ? error.message : "", error.setting_key ? error.setting_key : ""};

    release_print(); // also after a failure, and before the app starts to draw the preview

    if (status == SC_OK)
        report(100, "Done");
    engine.slicing = false; // the app may start the next slice as soon as it hears of this one
    if (callbacks.finished != nullptr)
        callbacks.finished(callbacks.context, status, status == SC_OK ? nullptr : &error);
    sc_error_clear(&error);
}

sc_status sc_slice_start(sc_project *project, const sc_job_callbacks *callbacks, const sc_picture_source *pictures, sc_job **job,
                         sc_error *error)
{
    return guard(error, SC_INTERNAL_ERROR, [&] {
        require(__func__, project, job);
        sc_engine &engine = project->engine;
        if (engine.slicing.exchange(true))
            throw Error(SC_BUSY, "Another slice is still running.");
        try {
            auto    created = std::make_unique<sc_job>(engine, *project, callbacks ? *callbacks : sc_job_callbacks{}, pictures);
            sc_job *running = created.get();
            running->thread = create_thread([running] { running->run(); }); // 16 MB stack, which the engine needs
            *job = created.release();
        } catch (...) {
            engine.slicing = false;
            throw;
        }
    });
}

void sc_job_cancel(sc_job *job)
{
    if (job == nullptr)
        return;
    job->canceled = true;
    std::scoped_lock lock(job->print_mutex);
    if (job->print)
        job->print->cancel();
}

sc_status sc_job_take_result(sc_job *job, sc_result **result, sc_error *error)
{
    return guard(error, SC_INTERNAL_ERROR, [&] {
        require(__func__, job, result);
        if (job->thread.joinable())
            job->thread.join();
        if (job->failure.status != SC_OK)
            throw Error(job->failure.status, job->failure.message, job->failure.setting);
        if (!job->result)
            throw Error(SC_INVALID_ARGUMENT, "The result was taken already.");
        *result = job->result.release();
    });
}

void sc_job_destroy(sc_job *job)
{
    if (job == nullptr)
        return;
    sc_job_cancel(job);
    if (job->thread.joinable())
        job->thread.join();
    delete job;
}
