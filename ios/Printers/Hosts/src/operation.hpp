// One call of printer_hosts.h, with everything that upstream's interfaces have no place for. The code below the host classes
// finds it through the thread: Http.mm, the WebSocket client, the TCP console and the log.
#pragma once

#include "digest.hpp"

#include <atomic>
#include <functional>
#include <map>
#include <memory>
#include <optional>
#include <string>
#include <vector>

struct ph_canceler
{
    std::atomic<bool> canceled{false};
};

namespace hosts {

// What can go wrong before a host gives a complete answer.
enum class Problem {
    None,
    Canceled,
    Unreachable,
    Interrupted, // while sending, or before the answer was complete
    Certificate, // Exchange::text is the fingerprint
    Redirect,    // to another host, so a person has to decide
    NotAllowed,  // by iOS
    Address,
    File,        // the file to send cannot be read
    TooLong,     // the answer
};

// One request and what came back.
struct Exchange
{
    std::string path;   // without the query, which can have a secret
    unsigned    status = 0; // 0 without a complete answer
    std::string body;   // the first 64 KB
    Problem     problem = Problem::None;
    std::string text;   // for people when there is a problem
};

// How long to wait for a printer, in seconds.
struct Patience
{
    explicit Patience(double scale = 1) : scale(scale) {}

    double scale; // less than 1 in tests
    double connect   = 10 * scale;  // until the connection is there, when the host class does not say how long
    double answer    = 10 * scale;  // after that, until the answer starts
    double transfer  = 30 * scale;  // while sending or receiving, until the next bytes get through
    double digestion = 300 * scale; // after a file. Hosts read it once more before they answer, which takes long for a large one.
    double approval  = 300 * scale; // until a person at the printer has decided. As long as in Cura.
    double question  = 1 * scale;   // between two questions whether they have
};

class Operation
{
public:
    explicit Operation(const ph_canceler *canceler) : m_canceler(canceler) {}

    bool canceled() const { return m_canceler != nullptr && m_canceler->canceled; }

    // Replaces the secrets, and everything in an answer that looks like one.
    std::string without_secrets(std::string text) const;

    std::vector<std::string>           secrets;
    std::string                        certificate; // the fingerprint a person has confirmed
    std::map<std::string, std::string> ports;       // of a test printer, by the usual port
    Patience                           patience;
    std::vector<Exchange>              exchanges;
    // Hears about every request with a body, now and then and when the host has taken it.
    std::function<void(const std::string &path, double sent, double size, bool arrived)> sending;

    // What is known about a server, "http://octopi.local:80".
    struct Server
    {
        std::optional<Challenge> challenge; // it wants a digest login
        unsigned                 logins = 0; // with this challenge
        std::string              moved_to; // the same server with a safe connection
    };
    std::map<std::string, Server> servers;

    // The operation of this thread, or nothing.
    static std::shared_ptr<Operation> current();
    static bool                       is_canceled();
    static std::string                port(const std::string &usual);
    static double                     scaled(double seconds); // by the patience of the current operation

    // Makes an operation the current one.
    class Scope
    {
    public:
        explicit Scope(std::shared_ptr<Operation> operation);
        ~Scope();
        Scope(const Scope &)            = delete;
        Scope &operator=(const Scope &) = delete;

    private:
        std::shared_ptr<Operation> m_previous;
    };

private:
    const ph_canceler *m_canceler;
};

} // namespace hosts
