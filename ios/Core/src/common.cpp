#include "common.hpp"

#include <libslic3r/Exception.hpp>
#include <libslic3r/PrintBase.hpp>

#include <boost/filesystem/exception.hpp>

#include <cstdlib>
#include <cstring>
#include <new>

namespace core {

static Failure describe(sc_status engine_status)
{
    try {
        throw;
    } catch (const Error &e) {
        return {e.status, e.what(), e.setting};
    } catch (const Slic3r::CanceledException &) {
        return {SC_CANCELED, "Canceled.", {}};
    } catch (const std::bad_alloc &) {
        return {SC_OUT_OF_MEMORY, "There is not enough memory for this.", {}};
    } catch (const Slic3r::SlicingErrors &e) {
        // Its own what() is only "Errors".
        std::string message;
        for (const Slic3r::SlicingError &error : e.errors_)
            message += (message.empty() ? "" : "\n") + std::string(error.what());
        return {engine_status, message, {}};
    } catch (const Slic3r::IOError &e) {
        return {SC_FILE_ERROR, e.what(), {}};
    } catch (const boost::filesystem::filesystem_error &e) {
        return {SC_FILE_ERROR, e.what(), {}};
    } catch (const Slic3r::Exception &e) {
        return {engine_status, e.what(), {}};
    } catch (const std::exception &e) {
        return {engine_status == SC_SLICING_ERROR ? SC_SLICING_ERROR : SC_INTERNAL_ERROR, e.what(), {}};
    } catch (...) {
        return {SC_INTERNAL_ERROR, "Unknown error.", {}};
    }
}

Failure describe_exception(sc_status engine_status) noexcept
{
    try {
        Failure failure = describe(engine_status);
        if (failure.message.empty())
            failure.message = "Unknown error.";
        return failure;
    } catch (...) {
        return {SC_OUT_OF_MEMORY, {}, {}};
    }
}

void Failure::copy_to(sc_error *error) const
{
    if (error == nullptr)
        return;
    error->status      = status;
    error->message     = ::strdup(message.c_str());
    error->setting_key = setting.empty() ? nullptr : ::strdup(setting.c_str());
}

char *duplicate(const std::string &text)
{
    char *copy = ::strdup(text.c_str());
    if (copy == nullptr)
        throw std::bad_alloc();
    return copy;
}

char *to_c_json(const nlohmann::json &json)
{
    // Names come from files, so they are not always valid UTF-8. Replace bad bytes instead of failing.
    return duplicate(json.dump(-1, ' ', false, nlohmann::json::error_handler_t::replace));
}

} // namespace core

void sc_error_clear(sc_error *error)
{
    if (error == nullptr)
        return;
    std::free(error->message);
    std::free(error->setting_key);
    *error = {};
}

void sc_string_free(char *string)
{
    std::free(string);
}
