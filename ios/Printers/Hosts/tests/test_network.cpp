// Certificates, redirects, logins and memory: what ours does differently from upstream's HTTP class.
#include "operation.hpp"
#include "support.hpp"

#include <catch2/catch_all.hpp>

#include <boost/log/trivial.hpp> // the one in ios/compat/hosts

#include <mach/mach.h>

#include <algorithm>

using Catch::Matchers::ContainsSubstring;
using nlohmann::json;

TEST_CASE("An unknown certificate needs a person", "[network][certificate]")
{
    const TestFile file(300000);
    const auto [kind, options, login] = GENERATE(table<std::string, json, Login>({
        {"octoprint", {{"key", "s3cr3t"}}, {{}, "s3cr3t"}},
        {"moonraker", {{"key", "s3cr3t"}}, {{}, "s3cr3t"}},
        {"prusalink", {{"user", "maker"}, {"password", "s3cr3t"}}, {"maker", "s3cr3t"}},
    }));
    json with_tls = options;
    with_tls["tls"] = true;
    Mock              mock(kind, with_tls);
    const std::string address = "https://" + mock.address();
    const std::string first   = mock.fingerprint;
    REQUIRE(first.size() == 95);

    for (const Result &result : {Connection(mock, login, address).identify(), Connection(mock, login, address).send(file.path, "cube")}) {
        CHECK(result.status == PH_UNTRUSTED_CERTIFICATE);
        CHECK(result.fingerprint == first);
        CHECK_THAT(result.message, ContainsSubstring("not known"));
    }
    CHECK(mock.record()["requests"].empty()); // no request, and so no secret

    // Confirmed.
    Login confirmed       = login;
    confirmed.certificate = first;
    CHECK(Connection(mock, confirmed, address).identify().status == PH_OK);
    CHECK(Connection(mock, confirmed, address).send(file.path, "cube").status == PH_OK);
    CHECK(mock.record()["files"]["cube.gcode"]["sha256"] == file.sha256);
    CHECK(mock.record()["problems"] == json::array());

    // Not remembered anywhere but in the app.
    CHECK(Connection(mock, login, address).identify().status == PH_UNTRUSTED_CERTIFICATE);

    // Another one.
    const size_t count = mock.record()["requests"].size();
    mock.renew_certificate();
    REQUIRE(mock.fingerprint != first);
    const Result changed = Connection(mock, confirmed, address).identify();
    CHECK(changed.status == PH_UNTRUSTED_CERTIFICATE);
    CHECK(changed.fingerprint == mock.fingerprint);
    CHECK_THAT(changed.message, ContainsSubstring("has changed"));
    CHECK(mock.record()["requests"].size() == count);
}

TEST_CASE("No safe connection where there is none", "[network][certificate]")
{
    Mock plain("octoprint");
    const Result result = Connection(plain, {}, "https://" + plain.address()).identify();
    INFO(result.message);
    CHECK(result.status == PH_UNREACHABLE);
    CHECK_THAT(result.message, ContainsSubstring("without https://"));

    Mock safe("octoprint", {{"tls", true}});
    CHECK(Connection(safe, {}, "http://" + safe.address()).identify().status != PH_OK);
}

TEST_CASE("A redirect to another host gets nothing", "[network][redirect]")
{
    const TestFile file(300000);
    const int      status = GENERATE(301, 302, 307, 308);
    Mock           other("octoprint", {{"key", "s3cr3t"}});
    // Another name, and the same name with another port: both can be something else.
    for (const std::string &target : {"http://localhost:" + std::to_string(other.port), "http://" + other.address()}) {
        Mock       mock("octoprint", {{"key", "s3cr3t"}, {"redirect", target + "{target}"}, {"redirect_status", status}});
        Connection connection(mock, {{}, "s3cr3t"});
        for (const Result &result : {connection.identify(), connection.send(file.path, "cube")}) {
            INFO(result.message);
            CHECK(result.status == PH_REJECTED);
            CHECK_THAT(result.message, ContainsSubstring(target));
        }
    }
    CHECK(other.record()["requests"].empty());

    // Not even with a safe connection and a certificate that is known.
    Mock  safe("octoprint", {{"key", "s3cr3t"}, {"tls", true}});
    Mock  plain("octoprint", {{"key", "s3cr3t"}, {"redirect", "https://localhost:" + std::to_string(safe.port) + "{target}"}, {"redirect_status", status}});
    Login login{{}, "s3cr3t"};
    login.certificate = safe.fingerprint;
    CHECK(Connection(plain, login).identify().status == PH_REJECTED);
    CHECK(safe.record()["requests"].empty());
}

TEST_CASE("A redirect to the safe connection of the same host works", "[network][redirect]")
{
    const TestFile file(300000);
    const auto [kind, options, login] = GENERATE(table<std::string, json, Login>({
        {"octoprint", {{"key", "s3cr3t"}}, {{}, "s3cr3t"}},
        {"prusalink", {{"user", "maker"}, {"password", "s3cr3t"}}, {"maker", "s3cr3t"}},
    }));
    json with_tls = options;
    with_tls["tls"] = true;
    Mock  safe(kind, with_tls);
    Mock  plain(kind, {{"redirect", "https://" + safe.address() + "{target}"}});
    CHECK(Connection(plain, login).identify().fingerprint == safe.fingerprint);

    Login confirmed       = login;
    confirmed.certificate = safe.fingerprint;
    const Result result   = Connection(plain, confirmed).send(file.path, "cube", true);
    INFO(result.message);
    CHECK(result.status == PH_OK);
    CHECK(safe.record()["files"]["cube.gcode"]["sha256"] == file.sha256);
    CHECK(safe.record()["started"] == "cube.gcode");
    CHECK(safe.record()["problems"] == json::array());
    // Once is enough to know it, so the file does not go out without protection.
    const json before = plain.record()["requests"];
    CHECK(before.size() > 0);
    for (const json &request : before)
        CHECK(request["method"] == "GET");

    // Never back.
    Mock down(kind, {{"tls", true}, {"redirect", "http://" + plain.address() + "{target}"}});
    Login last       = login;
    last.certificate = down.fingerprint;
    CHECK(Connection(down, last, "https://" + down.address()).identify().status == PH_REJECTED);
}

TEST_CASE("Redirects in a circle end", "[network][redirect]")
{
    Mock mock("octoprint");
    mock.set({{"redirect", "http://" + mock.address() + "{target}"}});
    CHECK(Connection(mock).identify().status == PH_REJECTED);
    CHECK(mock.record()["requests"].size() < 10);
    mock.set({{"redirect", "{target}"}, {"redirect_status", 300}}); // relative, and so the same
    CHECK(Connection(mock).identify().status == PH_REJECTED);
}

TEST_CASE("A digest login sends the file once", "[network][digest]")
{
    const TestFile file(300000);
    const auto     uploads = [](Mock &mock) {
        const json requests = mock.record()["requests"];
        return std::count_if(requests.begin(), requests.end(), [](const json &request) { return request["headers"].value("content-length", "0").size() > 5; });
    };
    Mock mock("prusalink", {{"user", "maker"}, {"password", "s3cr3t"}});
    CHECK(Connection(mock, {"maker", "s3cr3t"}).send(file.path, "cube").status == PH_OK);
    CHECK(uploads(mock) == 1);

    // Servers that want a new login for every request, or only for the upload, still get the file.
    for (const json &option : {json{{"stale", 1}}, json{{"open", true}}}) {
        json options = {{"user", "maker"}, {"password", "s3cr3t"}};
        options.update(option);
        Mock         strict("prusalink", options);
        const Result result = Connection(strict, {"maker", "s3cr3t"}).send(file.path, "cube");
        INFO(option.dump() << result.message);
        CHECK(result.status == PH_OK);
        CHECK(strict.record()["files"]["cube.gcode"]["sha256"] == file.sha256);
        CHECK(strict.record()["problems"] == json::array());
        CHECK(Connection(strict, {"maker", "other"}).send(file.path, "cube").status == PH_WRONG_CREDENTIALS);
    }

    const json requests = mock.record()["requests"];
    CHECK(requests.size() > 3);
    for (const json &request : requests)
        CHECK_THAT(request["headers"].dump(), !ContainsSubstring("s3cr3t"));
}

TEST_CASE("Every line of the log is filtered", "[network][secrets]")
{
    const auto operation = std::make_shared<hosts::Operation>(nullptr);
    operation->secrets   = {"s3cr3t/1 2"};
    const hosts::Operation::Scope scope(operation);
    const auto                    log = [](const std::string &text) {
        take_log();
        hosts::LogLine(boost::log::trivial::error).stream() << text;
        return take_log();
    };
    CHECK_THAT(log("key s3cr3t/1 2 at http://a/?X-Token=s3cr3t%2F1%202&b=1"), !ContainsSubstring("s3cr3t") && ContainsSubstring("b=1"));
    CHECK_THAT(log("nothing at http://a/s3cr3t%2F1%202/b"), !ContainsSubstring("s3cr3t") && ContainsSubstring("nothing at"));
    // What an answer tells without being asked.
    CHECK_THAT(log(R"({"apikey": "0123-abc", "name": "Workshop"})"), !ContainsSubstring("0123") && ContainsSubstring("Workshop"));
    CHECK_THAT(log("http://a/rr_connect?password=reprap&time=1"), !ContainsSubstring("reprap") && ContainsSubstring("time=1"));
    // Long lines are cut, and the cut must not save the first half of a secret.
    for (size_t length = 1985; length < 2005; ++length)
        CHECK_THAT(log(std::string(length, '.') + "s3cr3t/1 2" + std::string(100, '.')), !ContainsSubstring("s3cr"));
}

static size_t memory()
{
    task_vm_info_data_t    info;
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    REQUIRE(task_info(mach_task_self(), TASK_VM_INFO, reinterpret_cast<task_info_t>(&info), &count) == KERN_SUCCESS);
    return size_t(info.phys_footprint);
}

TEST_CASE("A large file is not in memory", "[network][memory]")
{
    const TestFile file(400 * 1024 * 1024);
    // Upstream reads the whole file first for Duet, and ours must not.
    const std::string kind = GENERATE("octoprint", "duet");
    Mock              mock(kind);
    Connection        connection(mock);
    const size_t      before = memory();
    size_t            most   = 0;
    connection.progressed    = [&](double) { most = std::max(most, memory()); };
    const Result result      = connection.send(file.path, "large");
    INFO(result.message);
    REQUIRE(result.status == PH_OK);
    CHECK(result.progress.size() > 2);
    CHECK(most - std::min(most, before) < 40 * 1024 * 1024);
    CHECK(mock.record()["files"]["large.gcode"]["sha256"] == file.sha256);
}
