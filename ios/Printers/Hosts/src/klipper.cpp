#include "klipper.hpp"

#include <slic3r/Utils/Http.hpp>

#include <boost/algorithm/string.hpp>

#include <algorithm>
#include <cmath>

using nlohmann::json;

namespace hosts {

static json at(const json &object, const char *key)
{
    const auto found = object.is_object() ? object.find(key) : object.end();
    return object.is_object() && found != object.end() ? *found : json();
}

static double number(const json &value, double otherwise = 0)
{
    return value.is_number() ? value.get<double>() : otherwise;
}

static std::string text(const json &value)
{
    return value.is_string() ? value.get<std::string>() : std::string();
}

static json temperature(const json &heater)
{
    if (!at(heater, "temperature").is_number())
        return nullptr;
    const double target = number(at(heater, "target"));
    return {{"current", number(at(heater, "temperature"))}, {"target", target > 0 ? json(target) : json()}};
}

json Klipper::ask(Operation &operation, const char *method, const std::string &path) const
{
    auto http = std::string(method) == "GET" ? Slic3r::Http::get(m_host.url(path)) : Slic3r::Http::post(m_host.url(path));
    if (!m_host.printer().secret.empty())
        http.header("X-Api-Key", m_host.printer().secret);
    std::string body;
    http.on_complete([&](std::string text, unsigned) { body = std::move(text); }).perform_sync();
    if (std::optional<Error> error = m_host.error_of(operation)) {
        // Moonraker sends 400 when Klipper refuses, with Klipper's own words.
        const Exchange &last = operation.exchanges.back();
        const std::string why = reason(last.body);
        if (last.status == 400 && !why.empty())
            throw Error(PH_REJECTED, "The printer refused: " + why);
        throw *error;
    }
    const json answer = json::parse(body, nullptr, false);
    if (!answer.is_object() || !answer.contains("result"))
        throw Error(PH_REJECTED, "The host answers, but not like Moonraker. Check the address.");
    return answer["result"];
}

// Some printers have a heater in the chamber, some only a sensor, and the names are up to the person who wrote the configuration.
static std::string find_chamber(const json &objects)
{
    for (const char *kind : {"heater_generic ", "temperature_sensor ", "temperature_fan "})
        for (const json &object : objects) {
            const std::string name = text(object);
            if (boost::starts_with(name, kind) && boost::icontains(name, "chamber"))
                return name;
        }
    return {};
}

json Klipper::metadata(Operation &operation, const std::string &file)
{
    if (file.empty())
        return nullptr;
    if (file == m_file)
        return m_metadata;
    try {
        m_metadata = ask(operation, "GET", "server/files/metadata?filename=" + Slic3r::Http::url_encode(file));
    } catch (const Error &error) {
        if (error.status != PH_REJECTED) // it is only for the layers and the time, and not every file has it
            throw;
        m_metadata = nullptr;
    }
    m_file = file;
    return m_metadata;
}

json Klipper::read(Operation &operation)
{
    // Moonraker knows more about Klipper's state than Klipper itself when that does not run.
    const json        server = ask(operation, "GET", "server/info");
    const std::string state  = text(at(server, "klippy_state"));
    if (state != "ready") {
        m_has_objects = false;
        std::string message;
        try {
            message = text(at(ask(operation, "GET", "printer/info"), "state_message"));
        } catch (const Error &error) {
            if (error.status != PH_REJECTED && error.status != PH_BUSY) // it is what Moonraker answers when Klipper does not run
                throw;
        }
        boost::trim(message);
        message = message.substr(0, message.find('\n'));
        if (state == "startup")
            return {{"activity", "preparing"}, {"message", "Klipper is starting."}};
        if (state == "error" || state == "shutdown")
            return {{"activity", "failed"}, {"message", message.empty() ? "Klipper has stopped with an error." : message}};
        return {{"activity", "offline"}, {"message", "Klipper does not run on the printer."}};
    }
    if (!m_has_objects) {
        m_chamber     = find_chamber(at(ask(operation, "GET", "printer/objects/list"), "objects"));
        m_has_objects = true;
    }
    std::string query = "printer/objects/query?webhooks&print_stats&virtual_sdcard&display_status&pause_resume&gcode_move&extruder&heater_bed";
    if (!m_chamber.empty())
        query += "&" + Slic3r::Http::url_encode(m_chamber);
    const json        status = at(ask(operation, "GET", query), "status");
    const std::string job    = text(at(at(status, "print_stats"), "filename"));
    return describe_klipper(status, metadata(operation, job), m_chamber);
}

json describe_klipper(const json &status, const json &metadata, const std::string &chamber)
{
    const json        stats    = at(status, "print_stats");
    const json        card     = at(status, "virtual_sdcard");
    const std::string klipper  = text(at(stats, "state"));
    const std::string job      = text(at(stats, "filename"));
    const double      printed  = number(at(stats, "print_duration")); // without the time for heating and without pauses
    json              result   = {{"message", nullptr}, {"job", nullptr},   {"progress", nullptr}, {"remaining", nullptr},
                                  {"layer", nullptr},   {"layerCount", nullptr}};
    result["nozzle"]  = temperature(at(status, "extruder"));
    result["bed"]     = temperature(at(status, "heater_bed"));
    result["chamber"] = chamber.empty() ? json() : temperature(at(status, chamber.c_str()));

    std::string activity = "idle";
    if (klipper == "printing")
        activity = printed > 0 ? "printing" : "preparing";
    else if (klipper == "paused")
        activity = "paused";
    else if (klipper == "complete")
        activity = "finished";
    else if (klipper == "error")
        activity = "failed";
    result["activity"]        = activity;
    const std::string message = text(at(stats, "message"));
    if (activity == "failed")
        result["message"] = message.empty() ? "The print has failed." : message;
    else if (activity == "preparing")
        result["message"] = "Heating and preparing.";
    else if (activity == "paused" && !message.empty())
        result["message"] = message;
    if (activity == "idle" || activity == "failed")
        return result;
    if (!job.empty())
        result["job"] = job;
    if (activity == "finished") {
        result["progress"] = 1;
        return result;
    }

    // The part of the file that is done. The start and the end of a file have no print moves, so they do not count, as in
    // Moonraker's own web pages.
    double       progress = number(at(card, "progress"));
    const double start = number(at(metadata, "gcode_start_byte")), end = number(at(metadata, "gcode_end_byte"));
    const double position = number(at(card, "file_position"));
    if (end > start && position > 0)
        progress = (position - start) / (end - start);
    // The slicer's own progress, from M73 commands, knows how long each part takes.
    const double slicer = number(at(at(status, "display_status"), "progress"));
    if (slicer > 0 && std::abs(slicer - number(at(card, "progress"))) > 1e-6)
        progress = slicer;
    progress           = std::clamp(progress, 0., 1.);
    result["progress"] = progress;

    const double estimated = number(at(metadata, "estimated_time"));
    if (activity != "preparing") {
        if (estimated > printed)
            result["remaining"] = std::round(estimated - printed);
        else if (progress > 0.05)
            result["remaining"] = std::round(printed / progress - printed);
    } else if (estimated > 0) {
        result["remaining"] = std::round(estimated);
    }

    // The slicer can tell Klipper the layer. Otherwise the height does.
    const json info  = at(stats, "info");
    double     count = number(at(info, "total_layer"), number(at(metadata, "layer_count")));
    double     layer = number(at(info, "current_layer"), -1);
    const double height = number(at(metadata, "layer_height")), first = number(at(metadata, "first_layer_height"), height);
    if (count <= 0 && height > 0 && number(at(metadata, "object_height")) > 0)
        count = std::ceil((number(at(metadata, "object_height")) - first) / height - 1e-3) + 1;
    const json where = at(at(status, "gcode_move"), "gcode_position");
    if (layer < 0 && height > 0 && activity != "preparing" && where.is_array() && where.size() > 2)
        layer = std::ceil((number(where[2]) - first) / height - 1e-3) + 1;
    if (count > 0)
        result["layerCount"] = int(count);
    if (layer >= 0)
        result["layer"] = int(count > 0 ? std::clamp(layer, 0., count) : std::max(layer, 0.));
    return result;
}

json Klipper::state(const ph_canceler *canceler)
{
    std::lock_guard<std::mutex> lock(m_mutex);
    json                        state;
    m_host.run(canceler, [&](Operation &operation) { state = read(operation); });
    for (const char *key : {"message", "job", "progress", "remaining", "layer", "layerCount", "nozzle", "bed", "chamber"})
        if (!state.contains(key))
            state[key] = nullptr;
    return state;
}

void Klipper::control(ph_action action, const ph_canceler *canceler)
{
    m_host.run(canceler, [&](Operation &operation) {
        // Klipper also runs its macros when nothing is printing, and those can move the printer.
        const json        status = at(ask(operation, "GET", "printer/objects/query?print_stats"), "status");
        const std::string state  = text(at(at(status, "print_stats"), "state"));
        const bool        prints = state == "printing", pauses = state == "paused";
        if (action == PH_PAUSE && pauses)
            return;
        if (action == PH_RESUME && prints)
            return;
        if (!prints && !pauses)
            throw Error(PH_REJECTED, "The printer is not printing.");
        // The answer comes when the macro is done, and heating up again or parking takes long.
        operation.patience.answer = Operation::scaled(300);
        ask(operation, "POST", action == PH_PAUSE ? "printer/print/pause" : action == PH_RESUME ? "printer/print/resume" : "printer/print/cancel");
    });
}

} // namespace hosts
