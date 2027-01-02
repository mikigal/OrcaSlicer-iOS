#include "support.hpp"

#include <catch2/catch_all.hpp>

#include <libslic3r/Utils.hpp>

#include <CommonCrypto/CommonDigest.h>

#include <boost/filesystem.hpp>
#include <boost/log/core.hpp>
#include <boost/log/sinks/sync_frontend.hpp>
#include <boost/log/sinks/text_ostream_backend.hpp>
#include <boost/log/trivial.hpp>
#include <boost/make_shared.hpp>

#include <csignal>
#include <fcntl.h>
#include <fstream>
#include <mutex>
#include <spawn.h>
#include <sstream>
#include <sys/wait.h>
#include <unistd.h>

using nlohmann::json;
extern char **environ;

Mock::Mock(const std::string &kind, const json &options) : kind(kind)
{
    std::signal(SIGPIPE, SIG_IGN);
    int input[2], output[2];
    REQUIRE(::pipe(input) == 0);
    REQUIRE(::pipe(output) == 0);
    // Another mock must not keep the input of this one open.
    for (const int end : {input[1], output[0]})
        ::fcntl(end, F_SETFD, FD_CLOEXEC);
    posix_spawn_file_actions_t actions;
    ::posix_spawn_file_actions_init(&actions);
    ::posix_spawn_file_actions_adddup2(&actions, input[0], 0);
    ::posix_spawn_file_actions_adddup2(&actions, output[1], 1);
    const std::string text        = options.dump();
    const char       *arguments[] = {"python3", "-B", MOCK, kind.c_str(), text.c_str(), nullptr};
    REQUIRE(::posix_spawnp(&m_process, "python3", &actions, nullptr, const_cast<char **>(arguments), environ) == 0);
    ::posix_spawn_file_actions_destroy(&actions);
    ::close(input[0]);
    ::close(output[1]);
    m_input  = input[1];
    m_output = output[0];
    describe(read());
}

Mock::~Mock()
{
    ::close(m_input);
    ::close(m_output);
    ::waitpid(m_process, nullptr, 0);
}

void Mock::describe(const json &description)
{
    port  = description.at("port");
    ports = {};
    for (const auto &[usual, real] : description.at("ports").items())
        ports += (ports.empty() ? "" : ",") + usual + "=" + std::to_string(real.get<int>());
    fingerprint = description.at("fingerprint").is_string() ? description.at("fingerprint").get<std::string>() : std::string();
}

void Mock::renew_certificate()
{
    describe(command("renew"));
}

json Mock::command(const std::string &line)
{
    const std::string text = line + "\n";
    REQUIRE(::write(m_input, text.data(), text.size()) == ssize_t(text.size()));
    return read();
}

json Mock::read()
{
    std::string line;
    char        buffer[65536];
    while (line.empty() || line.back() != '\n') {
        const ssize_t count = ::read(m_output, buffer, sizeof(buffer));
        REQUIRE(count > 0);
        line.append(buffer, size_t(count));
    }
    return json::parse(line);
}

static Result result_of(ph_status status, ph_error &error)
{
    Result result;
    result.status = status;
    if (status != PH_OK) {
        REQUIRE(error.message != nullptr);
        CHECK(error.status == status);
        CHECK((error.fingerprint != nullptr) == (status == PH_UNTRUSTED_CERTIFICATE));
        result.message     = error.message;
        result.fingerprint = error.fingerprint == nullptr ? "" : error.fingerprint;
    }
    ph_error_clear(&error);
    return result;
}

static json take(char *text)
{
    const json result = text == nullptr ? json() : json::parse(text);
    ph_string_free(text);
    return result;
}

Result create(const ph_printer &printer)
{
    ph_connection *connection = nullptr;
    ph_error       error{};
    Result         result = result_of(ph_connection_create(&printer, &connection, &error), error);
    ph_connection_destroy(connection);
    return result;
}

Connection::Connection(const Mock &mock, const Login &login, std::string address, double patience, double approval)
{
    if (address.empty())
        address = mock.kind == "flashforge" ? "127.0.0.1" : mock.address(); // its port is fixed
    const std::string test = mock.ports + (mock.ports.empty() ? "" : ",") + "patience=" + std::to_string(patience) + ",approval=" + std::to_string(approval);
    ph_printer        printer{};
    printer.kind        = mock.kind.c_str();
    printer.address     = address.c_str();
    printer.user        = login.user.c_str();
    printer.secret      = login.secret.c_str();
    printer.serial      = login.serial.c_str();
    printer.model       = login.model.c_str();
    printer.certificate = login.certificate.c_str();
    printer.unit        = login.unit.c_str();
    printer.test        = test.c_str();
    ph_error     error{};
    const Result result = result_of(ph_connection_create(&printer, &m_connection, &error), error);
    INFO(result.message);
    REQUIRE(result.status == PH_OK);
}

Result Connection::identify()
{
    char    *text = nullptr;
    ph_error error{};
    Result   result = result_of(ph_identify(m_connection, canceler, &text, &error), error);
    result.json     = take(text);
    return result;
}

Result Connection::send(const std::string &path, const std::string &name, bool start)
{
    struct Context
    {
        Connection         *connection;
        std::vector<double> progress;
    } context{this, {}};
    ph_progress progress{&context, [](void *pointer, double fraction) {
                             auto *context = static_cast<Context *>(pointer);
                             context->progress.push_back(fraction);
                             if (context->connection->progressed)
                                 context->connection->progressed(fraction);
                         }};
    file.path        = path.c_str();
    file.name        = name.c_str();
    file.start_print = start;
    char    *text    = nullptr;
    ph_error error{};
    Result   result = result_of(ph_send(m_connection, &file, &progress, canceler, &text, &error), error);
    result.json     = take(text);
    result.progress = std::move(context.progress);
    return result;
}

Result Connection::state()
{
    char    *text = nullptr;
    ph_error error{};
    Result   result = result_of(ph_state(m_connection, canceler, &text, &error), error);
    result.json     = take(text);
    return result;
}

Result Connection::control(ph_action action)
{
    ph_error error{};
    return result_of(ph_control(m_connection, action, canceler, &error), error);
}

Paired Connection::pair(const std::string &application, const std::string &user)
{
    struct Context
    {
        Connection *connection;
        int         asked = 0;
    } context{this};
    const ph_applicant applicant{application.c_str(), user.c_str(), &context, [](void *pointer) {
                                     auto *context = static_cast<Context *>(pointer);
                                     ++context->asked;
                                     if (context->connection->asked)
                                         context->connection->asked();
                                 }};
    char    *name = nullptr, *secret = nullptr;
    ph_error error{};
    Paired   paired;
    static_cast<Result &>(paired) = result_of(ph_pair(m_connection, &applicant, canceler, &name, &secret, &error), error);
    CHECK((name != nullptr) == (paired.status == PH_OK));
    CHECK((secret != nullptr) == (paired.status == PH_OK));
    paired.user   = name == nullptr ? "" : name;
    paired.secret = secret == nullptr ? "" : secret;
    paired.asked  = context.asked;
    ph_string_free(name);
    ph_string_free(secret);
    return paired;
}

Result Connection::units()
{
    char    *text = nullptr;
    ph_error error{};
    Result   result = result_of(ph_list_units(m_connection, canceler, &text, &error), error);
    result.json     = take(text);
    return result;
}

static std::string hex(const unsigned char *bytes)
{
    std::string text;
    char        digits[3];
    for (size_t i = 0; i < CC_SHA256_DIGEST_LENGTH; ++i) {
        std::snprintf(digits, sizeof(digits), "%02x", bytes[i]);
        text += digits;
    }
    return text;
}

std::string sha256_of(const std::string &text)
{
    unsigned char bytes[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(text.data(), CC_LONG(text.size()), bytes);
    return hex(bytes);
}

TestFile::TestFile(size_t size, const std::string &start, const std::string &extension) : size(size)
{
    namespace fs = boost::filesystem;
    path         = (fs::temp_directory_path() / fs::unique_path("printer-tests-%%%%%%%%")).string() + extension;
    std::ofstream file(path, std::ios::binary);
    CC_SHA256_CTX context;
    CC_SHA256_Init(&context);
    size_t      written = 0;
    std::string piece   = start;
    for (size_t line = 0; written < size; ++line) {
        while (piece.size() < 64 * 1024)
            piece += "G1 X" + std::to_string((line * 7919 + piece.size()) % 100003) + " Y" + std::to_string(line) + " E0.01\n";
        piece.resize(std::min(piece.size(), size - written));
        if (written + piece.size() == size)
            piece.back() = '\n';
        file.write(piece.data(), std::streamsize(piece.size()));
        CC_SHA256_Update(&context, piece.data(), CC_LONG(piece.size()));
        written += piece.size();
        piece.clear();
    }
    REQUIRE(file.good());
    unsigned char bytes[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_Final(bytes, &context);
    sha256 = hex(bytes);
}

TestFile::~TestFile()
{
    boost::system::error_code ignored;
    boost::filesystem::remove(path, ignored);
}

// The log, kept in memory from the first line on.
struct Log
{
    Log()
    {
        namespace sinks = boost::log::sinks;
        const auto backend = boost::make_shared<sinks::text_ostream_backend>();
        backend->add_stream(boost::shared_ptr<std::ostream>(&text, [](std::ostream *) {}));
        sink = boost::make_shared<sinks::synchronous_sink<sinks::text_ostream_backend>>(backend);
        boost::log::core::get()->add_sink(sink);
    }
    ~Log() { boost::log::core::get()->remove_sink(sink); }

    std::ostringstream                                                                                  text;
    boost::shared_ptr<boost::log::sinks::synchronous_sink<boost::log::sinks::text_ostream_backend>> sink;
} static s_log;

std::string take_log()
{
    Slic3r::set_logging_level(5); // everything, because upstream only logs warnings as long as nobody asks for more
    s_log.sink->flush();
    std::string text = s_log.text.str();
    s_log.text.str({});
    return text;
}
