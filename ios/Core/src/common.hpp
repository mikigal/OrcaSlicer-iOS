// Error handling and small helpers shared by the implementation of slicer_core.h.
#pragma once

#include <slicer_core.h>

#include <nlohmann/json.hpp>

#include <stdexcept>
#include <string>
#include <utility>

namespace core {

// A failure with a contract status. Everything else that is thrown gets a status in describe_exception().
class Error : public std::runtime_error
{
public:
    Error(sc_status status, const std::string &message, std::string setting = {})
        : std::runtime_error(message), status(status), setting(std::move(setting))
    {}

    sc_status   status;
    std::string setting;
};

struct Failure
{
    sc_status   status = SC_OK;
    std::string message;
    std::string setting;

    void copy_to(sc_error *error) const;
};

// Call from a catch block. `engine_status` is used for errors the engine reports without a more precise type.
Failure describe_exception(sc_status engine_status) noexcept;

char *duplicate(const std::string &text);
char *to_c_json(const nlohmann::json &json);

// Runs `body` and turns anything it throws into a status, so no exception crosses the contract.
template<class Body> sc_status guard(sc_error *error, sc_status engine_status, Body &&body) noexcept
{
    try {
        body();
        return SC_OK;
    } catch (...) {
        const Failure failure = describe_exception(engine_status);
        failure.copy_to(error);
        return failure.status;
    }
}

template<class... Pointers> void require(const char *function, const Pointers *...pointers)
{
    if (((pointers == nullptr) || ...))
        throw Error(SC_INVALID_ARGUMENT, std::string(function) + ": an argument is NULL");
}

} // namespace core
