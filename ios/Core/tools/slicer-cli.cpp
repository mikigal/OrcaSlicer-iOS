// Slices a model through the contract, the way the app does. Runs on the Mac and in the simulator.
#include <slicer_core.h>

#include <mach/mach.h>

#include <chrono>
#include <condition_variable>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <mutex>
#include <string>
#include <vector>

static const char *USAGE = R"(Usage: slicer-cli --resources DIR --data DIR --vendor ID --printer NAME [options] MODEL...

  --process NAME    process preset; the printer's default when left out
  --filament NAME   filament preset; repeat it for more slots
  --output FILE     where to write the G-code
  --list KIND       print the printer, filament or process presets and stop
  --quiet           do not print progress
)";

static void check(sc_status status, sc_error &error, const char *step)
{
    if (status == SC_OK)
        return;
    std::fprintf(stderr, "%s failed (%d): %s%s%s\n", step, status, error.message, error.setting_key ? " Setting: " : "",
                 error.setting_key ? error.setting_key : "");
    std::exit(1);
}

static std::string take(char *text)
{
    std::string copy = text;
    sc_string_free(text);
    return copy;
}

static double megabytes(uint64_t bytes)
{
    return double(bytes) / 1e6;
}

// The value iOS compares with its limit when it decides to end an app.
static uint64_t peak_memory()
{
    task_vm_info_data_t    info;
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    if (task_info(mach_task_self(), TASK_VM_INFO, reinterpret_cast<task_info_t>(&info), &count) != KERN_SUCCESS)
        return 0;
    return uint64_t(info.ledger_phys_footprint_peak);
}

struct Progress
{
    bool                    quiet = false;
    bool                    done  = false;
    std::mutex              mutex;
    std::condition_variable finished;
};

int main(int argc, char **argv)
{
    std::string              resources, data, vendor, printer, process, output, list;
    std::vector<std::string> filaments, models;
    Progress                 progress;
    for (int i = 1; i < argc; ++i) {
        const std::string option = argv[i];
        if (option == "--quiet") {
            progress.quiet = true;
            continue;
        }
        if (option.rfind("--", 0) != 0) {
            models.push_back(option);
            continue;
        }
        if (i + 1 == argc) {
            std::fputs(USAGE, stderr);
            return 2;
        }
        const std::string value = argv[++i];
        if (option == "--resources") resources = value;
        else if (option == "--data") data = value;
        else if (option == "--vendor") vendor = value;
        else if (option == "--printer") printer = value;
        else if (option == "--process") process = value;
        else if (option == "--filament") filaments.push_back(value);
        else if (option == "--output") output = value;
        else if (option == "--list") list = value;
        else {
            std::fprintf(stderr, "Unknown option %s\n%s", option.c_str(), USAGE);
            return 2;
        }
    }
    if (resources.empty() || data.empty() || vendor.empty() || printer.empty() || (models.empty() && list.empty())) {
        std::fputs(USAGE, stderr);
        return 2;
    }

    using Clock        = std::chrono::steady_clock;
    const auto seconds = [](Clock::time_point since) { return std::chrono::duration<double>(Clock::now() - since).count(); };

    sc_error          error   = {};
    const auto        start   = Clock::now();
    const std::string temp    = data + "/temp";
    sc_engine_options options = {resources.c_str(), data.c_str(), temp.c_str()};
    sc_engine        *engine  = nullptr;
    check(sc_engine_create(&options, &engine, &error), error, "Starting the engine");
    const double start_time = seconds(start);

    char *json = nullptr;
    check(sc_vendors_json(engine, &json, &error), error, "Reading vendors");
    const std::string vendors   = take(json);
    const size_t      entry     = vendors.find("\"id\":\"" + vendor + "\"");
    const bool        installed = entry != std::string::npos && vendors.compare(vendors.find("\"installed\":", entry), 16, "\"installed\":true") == 0;
    const auto        install   = Clock::now();
    if (!installed)
        check(sc_vendor_install(engine, vendor.c_str(), &error), error, "Installing presets");
    const double install_time = seconds(install);

    check(sc_preset_select(engine, SC_PRESET_PRINTER, 0, printer.c_str(), &error), error, "Selecting the printer");
    if (!process.empty())
        check(sc_preset_select(engine, SC_PRESET_PROCESS, 0, process.c_str(), &error), error, "Selecting the process");
    for (size_t slot = 0; slot < filaments.size(); ++slot)
        check(sc_preset_select(engine, SC_PRESET_FILAMENT, int32_t(slot), filaments[slot].c_str(), &error), error, "Selecting a filament");
    if (!list.empty()) {
        const sc_preset_kind kind = list == "printer" ? SC_PRESET_PRINTER : list == "filament" ? SC_PRESET_FILAMENT : SC_PRESET_PROCESS;
        check(sc_presets_json(engine, kind, &json, &error), error, "Listing presets");
        std::puts(take(json).c_str());
        sc_engine_destroy(engine);
        return 0;
    }
    check(sc_selection_json(engine, &json, &error), error, "Reading the selection");
    std::fprintf(stderr, "Selection: %s\n", take(json).c_str());

    const auto  load    = Clock::now();
    sc_project *project = nullptr;
    check(sc_project_create(engine, &project, &error), error, "Creating a project");
    for (const std::string &model : models)
        check(sc_project_add_file(project, model.c_str(), &error), error, "Loading the model");
    const double load_time = seconds(load);

    const auto       slice = Clock::now();
    sc_job_callbacks callbacks;
    callbacks.context  = &progress;
    callbacks.progress = [](void *context, int32_t percent, const char *stage) {
        if (!static_cast<Progress *>(context)->quiet)
            std::fprintf(stderr, "%3d%% %s\n", percent, stage);
    };
    callbacks.finished = [](void *context, sc_status, const sc_error *) {
        Progress        &progress = *static_cast<Progress *>(context);
        std::scoped_lock lock(progress.mutex);
        progress.done = true;
        progress.finished.notify_one();
    };
    sc_job *job = nullptr;
    check(sc_slice_start(project, &callbacks, &job, &error), error, "Starting the slice");
    {
        std::unique_lock lock(progress.mutex);
        progress.finished.wait(lock, [&progress] { return progress.done; });
    }
    sc_result *result = nullptr;
    check(sc_job_take_result(job, &result, &error), error, "Slicing");
    const double slice_time = seconds(slice);

    sc_preview preview;
    check(sc_result_preview(result, &preview, &error), error, "Reading the preview");
    check(sc_result_summary_json(result, &json, &error), error, "Reading the summary");
    std::puts(take(json).c_str());
    if (!output.empty())
        check(sc_result_export_gcode(result, output.c_str(), &error), error, "Writing the G-code");

    std::fprintf(stderr, "Engine %.2f s, install %.2f s, load %.2f s, slice %.2f s; %zu moves, %zu layers; peak memory %.0f MB\n",
                 start_time, install_time, load_time, slice_time, preview.move_count, preview.layer_count, megabytes(peak_memory()));

    sc_result_destroy(result);
    sc_job_destroy(job);
    sc_project_destroy(project);
    sc_engine_destroy(engine);
    return 0;
}
