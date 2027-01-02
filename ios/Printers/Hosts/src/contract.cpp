// The functions of printer_hosts.h. Nothing thrown gets past them.
#include "klipper.hpp"

#include <nlohmann/json.hpp>

#include <boost/algorithm/string.hpp>

#include <cstdlib>
#include <cstring>

using nlohmann::json;
using namespace hosts;

struct ph_connection
{
    std::unique_ptr<Host>    host;
    std::unique_ptr<Klipper> klipper; // only for Moonraker
};

static ph_status describe(ph_error *error, ph_status status, const char *message, const std::string &fingerprint = {}) noexcept
{
    if (error != nullptr) {
        error->status      = status;
        error->message     = ::strdup(message);
        error->fingerprint = fingerprint.empty() ? nullptr : ::strdup(fingerprint.c_str());
    }
    return status;
}

template<class Body> static ph_status guard(ph_error *error, Body &&body) noexcept
{
    try {
        body();
        return PH_OK;
    } catch (const Error &e) {
        return describe(error, e.status, e.what(), e.fingerprint);
    } catch (const std::exception &e) {
        return describe(error, PH_INTERNAL_ERROR, e.what());
    } catch (...) {
        return describe(error, PH_INTERNAL_ERROR, "Unknown error.");
    }
}

template<class... Pointers> static void require(const char *function, const Pointers *...pointers)
{
    if (((pointers == nullptr) || ...))
        throw Error(PH_INVALID_ARGUMENT, std::string(function) + ": an argument is NULL");
}

static char *copied(const std::string &text)
{
    char *copy = ::strdup(text.c_str());
    if (copy == nullptr)
        throw std::bad_alloc();
    return copy;
}

static char *to_c(const json &value)
{
    // Names come from printers, so they are not always valid UTF-8.
    return copied(value.dump(-1, ' ', false, json::error_handler_t::replace));
}

static json or_null(const std::string &text)
{
    return text.empty() ? json() : json(text);
}

static std::string or_empty(const char *text)
{
    return text == nullptr ? std::string() : std::string(text);
}

void ph_error_clear(ph_error *error)
{
    if (error == nullptr)
        return;
    std::free(error->message);
    std::free(error->fingerprint);
    *error = {};
}

void ph_string_free(char *string)
{
    std::free(string);
}

ph_status ph_connection_create(const ph_printer *printer, ph_connection **connection, ph_error *error)
{
    return guard(error, [&] {
        require("ph_connection_create", printer, connection);
        require("ph_connection_create", printer->kind, printer->address);
        Printer data{printer->kind, printer->address, or_empty(printer->user), or_empty(printer->secret), or_empty(printer->serial),
                     or_empty(printer->model), or_empty(printer->certificate), or_empty(printer->unit), {}, 1, {}};
        for (const std::string *field : {&data.user, &data.secret, &data.serial, &data.unit})
            if (field->find_first_of("\r\n") != std::string::npos)
                throw Error(PH_INVALID_ARGUMENT, "The login cannot have a line break.");
        std::vector<std::string> options;
        const std::string        list = or_empty(printer->test);
        boost::split(options, list, boost::is_any_of(","));
        for (const std::string &option : options) {
            const size_t equals = option.find('=');
            if (equals == std::string::npos)
                continue;
            const std::string name = option.substr(0, equals), value = option.substr(equals + 1);
            if (name == "patience")
                data.patience = std::stod(value);
            else if (name == "approval")
                data.approval = std::stod(value);
            else
                data.ports[name] = value;
        }

        auto result  = std::make_unique<ph_connection>();
        result->host = Host::create(std::move(data));
        if (result->host->printer().kind == "moonraker")
            result->klipper = std::make_unique<Klipper>(*result->host);
        *connection = result.release();
    });
}

void ph_connection_destroy(ph_connection *connection)
{
    delete connection;
}

ph_canceler *ph_canceler_create(void)
{
    return new (std::nothrow) ph_canceler;
}

void ph_canceler_cancel(ph_canceler *canceler)
{
    if (canceler != nullptr)
        canceler->canceled = true;
}

void ph_canceler_destroy(ph_canceler *canceler)
{
    delete canceler;
}

ph_status ph_identify(ph_connection *connection, ph_canceler *canceler, char **result, ph_error *error)
{
    return guard(error, [&] {
        require("ph_identify", connection, result);
        const Identity identity = connection->host->identify(canceler);
        *result = to_c({{"model", or_null(identity.model)}, {"serial", or_null(identity.serial)}, {"firmware", or_null(identity.firmware)}});
    });
}

ph_status ph_pair(ph_connection *connection, const ph_applicant *applicant, ph_canceler *canceler, char **user, char **secret, ph_error *error)
{
    return guard(error, [&] {
        require("ph_pair", connection, applicant);
        require("ph_pair", user, secret);
        require("ph_pair", applicant->application, applicant->user);
        const Access access = connection->host->pair(
            {applicant->application, applicant->user},
            [&] {
                if (applicant->asked != nullptr)
                    applicant->asked(applicant->context);
            },
            canceler);
        std::unique_ptr<char, decltype(&std::free)> name(copied(access.user), &std::free);
        *secret = copied(access.secret);
        *user   = name.release();
    });
}

ph_status ph_list_units(ph_connection *connection, ph_canceler *canceler, char **result, ph_error *error)
{
    return guard(error, [&] {
        require("ph_list_units", connection, result);
        json units = json::array();
        for (const Unit &unit : connection->host->units(canceler))
            units.push_back({{"unit", unit.slug}, {"name", unit.name}, {"online", unit.online ? json(*unit.online) : json()}});
        *result = to_c(json{{"units", std::move(units)}});
    });
}

ph_status ph_send(ph_connection *connection, const ph_file *file, const ph_progress *progress, ph_canceler *canceler, char **result,
                  ph_error *error)
{
    return guard(error, [&] {
        require("ph_send", connection, file, result);
        require("ph_send", file->path, file->name);
        const File data{file->path, file->name, file->start_print, file->level_bed, file->calibrate_flow, file->record_timelapse};
        const Sent sent = connection->host->send(
            data,
            [&](double fraction) {
                if (progress != nullptr && progress->changed != nullptr)
                    progress->changed(progress->context, fraction);
            },
            canceler);
        *result = to_c({{"name", sent.name}, {"started", sent.started}});
    });
}

static Klipper &klipper_of(ph_connection *connection)
{
    if (!connection->klipper)
        throw Error(PH_NOT_ALLOWED, "The app cannot watch or control a printer with this kind of connection.");
    return *connection->klipper;
}

ph_status ph_state(ph_connection *connection, ph_canceler *canceler, char **result, ph_error *error)
{
    return guard(error, [&] {
        require("ph_state", connection, result);
        *result = to_c(klipper_of(connection).state(canceler));
    });
}

ph_status ph_control(ph_connection *connection, ph_action action, ph_canceler *canceler, ph_error *error)
{
    return guard(error, [&] {
        require("ph_control", connection);
        if (action != PH_PAUSE && action != PH_RESUME && action != PH_STOP)
            throw Error(PH_INVALID_ARGUMENT, "ph_control: unknown action");
        klipper_of(connection).control(action, canceler);
    });
}
