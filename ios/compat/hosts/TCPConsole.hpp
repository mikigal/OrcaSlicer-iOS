// Upstream's own, for a test printer that cannot have the fixed port.
#pragma once

#include <slic3r/Utils/TCPConsole.hpp>

#include <slic3r/Utils/Http.hpp>

#include <operation.hpp>

#include <chrono>

namespace Slic3r::Utils {

class HostConsole : public TCPConsole
{
public:
    // The address can have a port, which is the one for HTTP.
    HostConsole(const std::string &host, const std::string &port) : TCPConsole(Http::get_host_from_url(host), hosts::Operation::port(port))
    {
        set_read_timeout(std::chrono::milliseconds(int(1000 * hosts::Operation::scaled(10))));
    }
};

} // namespace Slic3r::Utils

#define TCPConsole HostConsole
