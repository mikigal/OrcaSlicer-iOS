// One print host: upstream's class for it, and around that what upstream leaves to the desktop interface or to nobody. That is
// names and addresses it cannot take, typed errors, and the small differences in what a host means by "sent".
#pragma once

#include "operation.hpp"

#include <printer_hosts.h>

#include <functional>
#include <memory>
#include <optional>
#include <stdexcept>
#include <string>

namespace hosts {

class Error : public std::runtime_error
{
public:
    Error(ph_status status, const std::string &message, std::string fingerprint = {})
        : std::runtime_error(message), status(status), fingerprint(std::move(fingerprint))
    {}

    ph_status   status;
    std::string fingerprint;
};

struct Printer
{
    std::string                        kind, address, user, secret, serial, model, certificate, unit;
    std::map<std::string, std::string> ports;        // for tests; see printer_hosts.h
    double                             patience = 1;
    std::optional<double>              approval; // seconds until a person has decided
};

// What is empty is not known.
struct Identity
{
    std::string model, serial, firmware;
};

struct File
{
    std::string path, name;
    bool        start = false, level = false, calibrate = false, timelapse = false;
};

struct Sent
{
    std::string name;
    bool        started = false;
};

// One printer of a server with several.
struct Unit
{
    std::string         slug, name;
    std::optional<bool> online;
};

// Who wants to use a printer, as it shows that to the person who decides.
struct Applicant
{
    std::string application, user;
};

// What a printer hands out when they allow it.
struct Access
{
    std::string user, secret;
};

class Host
{
public:
    // Throws when the printer's data cannot be right.
    static std::unique_ptr<Host> create(Printer printer);
    explicit Host(Printer printer) : m_printer(std::move(printer)) {}
    virtual ~Host() = default;

    Identity identify(const ph_canceler *canceler) const;
    Sent     send(const File &file, const std::function<void(double)> &progress, const ph_canceler *canceler) const;
    // Calls `asked` when the printer shows the question, and returns when a person has allowed it.
    Access            pair(const Applicant &applicant, const std::function<void()> &asked, const ph_canceler *canceler) const;
    std::vector<Unit> units(const ph_canceler *canceler) const;

    // Runs `body` with everything it needs on this thread. What it throws becomes an Error without secrets.
    void run(const ph_canceler *canceler, const std::function<void(Operation &)> &body) const;

    const Printer &printer() const { return m_printer; }
    std::string    url(const std::string &path) const; // of a page on the host
    // The error for the last answer, when that was one.
    std::optional<Error> error_of(const Operation &operation) const; // in the last answer
    std::optional<Error> error_of(const Exchange &exchange) const;

protected:
    virtual Identity    do_identify(Operation &operation) const = 0;
    virtual Sent        do_send(Operation &operation, const File &file, const std::function<void(double)> &progress) const = 0;
    virtual Access            do_pair(Operation &operation, const Applicant &applicant, const std::function<void()> &asked) const;
    virtual std::vector<Unit> do_list_units(Operation &operation) const;
    virtual std::string       checked_name(const std::string &name, bool start) const;

    std::string          device() const; // for messages

    Printer m_printer;
};

// The reason in an error answer, in any of the hosts' formats. Empty when there is none that a person can read.
std::string reason(const std::string &body);

} // namespace hosts
