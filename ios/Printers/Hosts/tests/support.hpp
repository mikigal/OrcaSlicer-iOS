// Mock hosts, and the contract with less to write.
#pragma once

#include <printer_hosts.h>

#include <nlohmann/json.hpp>

#include <functional>
#include <memory>
#include <string>
#include <vector>

// A process with one mock host; see ios/Printers/mock/hosts/mock.py. Ends with this object.
class Mock
{
public:
    explicit Mock(const std::string &kind, const nlohmann::json &options = nlohmann::json::object());
    ~Mock();
    Mock(const Mock &)            = delete;
    Mock &operator=(const Mock &) = delete;

    nlohmann::json record() { return command("record"); }
    void           set(const nlohmann::json &options) { command("set " + options.dump()); }
    void           renew_certificate();

    std::string address() const { return "127.0.0.1:" + std::to_string(port); }

    std::string kind;
    int         port = 0;
    std::string ports; // as ph_printer wants them
    std::string fingerprint;

private:
    nlohmann::json command(const std::string &line);
    nlohmann::json read();
    void           describe(const nlohmann::json &description);

    int   m_input = -1, m_output = -1;
    pid_t m_process = 0;
};

struct Login
{
    std::string user, secret, serial, model, certificate, unit;
};

struct Result
{
    ph_status           status = PH_OK;
    std::string         message, fingerprint;
    nlohmann::json      json;
    std::vector<double> progress;
};

// What ph_pair() gives.
struct Paired : Result
{
    std::string user, secret;
    int         asked = 0; // how often it said so
};

class Connection
{
public:
    // `address` with a scheme, or empty for the one of the mock.
    explicit Connection(const Mock &mock, const Login &login = {}, std::string address = {}, double patience = 1, double approval = 300);
    ~Connection() { ph_connection_destroy(m_connection); }
    Connection(const Connection &)            = delete;
    Connection &operator=(const Connection &) = delete;

    Result identify();
    Result send(const std::string &path, const std::string &name, bool start = false);
    Result state();
    Result control(ph_action action);
    Paired pair(const std::string &application = "Plater", const std::string &user = "iPhone");
    Result units();

    ph_file file{};                         // the options for send()
    ph_canceler                *canceler = nullptr;
    std::function<void(double)> progressed;
    std::function<void()>       asked;

private:
    ph_connection *m_connection = nullptr;
};

Result create(const ph_printer &printer); // and destroys it

// A file with letters and numbers in the folder for temporary files. Is gone with this object.
class TestFile
{
public:
    explicit TestFile(size_t size, const std::string &start = {}, const std::string &extension = ".gcode");
    ~TestFile();

    std::string path, sha256;
    size_t      size;
};

std::string sha256_of(const std::string &text);

// Everything that was logged since the last call.
std::string take_log();
