// State and control of a printer with Klipper, through Moonraker's HTTP API. Upstream only sends files there, so this is ours,
// from https://moonraker.readthedocs.io and https://www.klipper3d.org/Status_Reference.html.
#pragma once

#include "host.hpp"

#include <nlohmann/json.hpp>

#include <map>
#include <mutex>
#include <string>
#include <vector>

namespace hosts {

class Klipper
{
public:
    explicit Klipper(const Host &host) : m_host(host) {}

    nlohmann::json state(const ph_canceler *canceler);
    void           control(ph_action action, const ph_canceler *canceler);

private:
    // Returns what is in "result". Throws for everything that is not an answer of Moonraker.
    nlohmann::json ask(Operation &operation, const char *method, const std::string &path) const;
    nlohmann::json read(Operation &operation);
    nlohmann::json metadata(Operation &operation, const std::string &file);

    const Host &m_host;

    std::mutex     m_mutex;
    bool           m_has_objects = false;
    std::string    m_chamber; // Klipper's name for the sensor or the heater in the chamber
    std::string    m_file;    // the one that m_metadata is for
    nlohmann::json m_metadata;
};

// What the answer to "objects/query" says, in the words of ph_state(). `metadata` is what Moonraker knows about the file.
nlohmann::json describe_klipper(const nlohmann::json &status, const nlohmann::json &metadata, const std::string &chamber);

} // namespace hosts
