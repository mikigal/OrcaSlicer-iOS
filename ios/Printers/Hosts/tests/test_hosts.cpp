// Every kind of host against its mock: what works, what the mock calls a problem, and how each way to fail arrives in the app.
#include "support.hpp"

#include <catch2/catch_all.hpp>

#include <atomic>
#include <chrono>
#include <fstream>
#include <thread>

using Catch::Matchers::ContainsSubstring;
using nlohmann::json;

namespace {

struct Case
{
    const char *title;
    const char *kind;
    json        options;
    Login       login;
    bool        only_sends  = false; // cannot start a print
    bool        only_prints = false; // cannot send without printing
    bool        has_login   = true;
    const char *stored      = nullptr; // the name that "My cube" gets, when it is not "My cube.gcode"
};

const std::string SECRET = "s3cr3t+key/1 2";

const std::vector<Case> CASES = {
    {"OctoPrint", "octoprint", {{"key", SECRET}}, {{}, SECRET}},
    {"AstroBox", "astrobox", {{"key", SECRET}}, {{}, SECRET}},
    {"PrusaLink with a password", "prusalink", {{"user", "maker"}, {"password", SECRET}}, {"maker", SECRET}},
    {"PrusaLink with SHA-256", "prusalink", {{"user", "maker"}, {"password", SECRET}, {"algorithm", "SHA-256"}}, {"maker", SECRET}},
    {"PrusaLink with an API key", "prusalink", {{"key", SECRET}}, {{}, SECRET}},
    {"Old PrusaLink", "prusalink", {{"user", "maker"}, {"password", SECRET}, {"put", false}}, {"maker", SECRET}},
    {"Moonraker", "moonraker", {{"key", SECRET}}, {{}, SECRET}},
    {"Duet", "duet", {{"key", SECRET}}, {{}, SECRET}},
    {"Duet with a Raspberry Pi", "duet", {{"dsf", true}}, {}, false, false, false},
    {"Creality", "crealityprint", {{"key", SECRET}}, {{}, SECRET}, false, false, true, "My_cube.gcode"},
    {"Elegoo Centauri Carbon", "elegoolink", json::object(), {}, false, false, false},
    {"Elegoo Centauri Carbon 2", "elegoolink", {{"second", true}, {"key", SECRET}}, {{}, SECRET}, true},
    {"Flashforge", "flashforge", {{"serial", "SN1"}, {"key", SECRET}}, {{}, SECRET, "SN1"}},
    {"UltiMaker", "ultimaker", {{"user", "abc"}, {"password", SECRET}}, {"abc", SECRET}, false, true},
    {"Repetier-Server", "repetier", {{"key", SECRET}}, {{}, SECRET}},
    {"MKS", "mks", json::object(), {}, false, false, false},
    {"ESP3D", "esp3d", json::object(), {}, false, false, false, "Mycube.gco"},
    {"FlashAir", "flashair", json::object(), {}, true, false, false},
};

const char *const ULTIMAKER_HEADER = ";START_OF_HEADER\n;END_OF_HEADER\n";

// Runs the body for each host, as a section with its name.
template<class Body> void for_each_host(Body &&body)
{
    for (const Case &test : CASES)
        DYNAMIC_SECTION(test.title) { body(test); }
}

json with(json options, const json &more)
{
    options.update(more);
    return options;
}

void check_record(Mock &mock)
{
    const json record = mock.record();
    INFO(record["requests"].dump(1));
    CHECK(record["problems"] == json::array());
}

} // namespace

TEST_CASE("Every host tells who it is", "[hosts]")
{
    for_each_host([](const Case &test) {
        Mock         mock(test.kind, test.options);
        const Result result = Connection(mock, test.login).identify();
        INFO(result.message);
        REQUIRE(result.status == PH_OK);
        check_record(mock);

        const json expected = [&]() -> json {
            const std::string kind = test.kind;
            if (kind == "octoprint" || kind == "astrobox")
                return {{"model", nullptr}, {"serial", nullptr}, {"firmware", kind == "astrobox" ? "AstroBox 1.10.2" : "OctoPrint 1.10.2"}};
            if (kind == "prusalink")
                return {{"model", nullptr}, {"serial", test.options.value("put", true) ? json("CZPX0123X004XC00000") : json()}, {"firmware", "PrusaLink 0.8.1"}};
            if (kind == "moonraker")
                return {{"model", nullptr}, {"serial", nullptr}, {"firmware", "Moonraker v0.9.3-0"}};
            if (kind == "duet")
                return {{"model", nullptr}, {"serial", nullptr}, {"firmware", test.options.value("dsf", false) ? json() : json("RepRapFirmware on duet3mini5plus")}};
            if (kind == "crealityprint")
                return {{"model", "Creality K2 Pro"}, {"serial", nullptr}, {"firmware", nullptr}};
            if (kind == "elegoolink" && test.options.value("second", false))
                return {{"model", "Elegoo Centauri Carbon 2"}, {"serial", "CC2SERIAL"}, {"firmware", nullptr}};
            if (kind == "flashforge")
                return {{"model", "Adventurer 5M Pro"}, {"serial", "SN1"}, {"firmware", "3.1.3"}};
            if (kind == "ultimaker")
                return {{"model", "Ultimaker S5"}, {"serial", nullptr}, {"firmware", nullptr}};
            if (kind == "repetier")
                return {{"model", nullptr}, {"serial", nullptr}, {"firmware", "Repetier-Server 1.4.16"}};
            return {{"model", nullptr}, {"serial", nullptr}, {"firmware", nullptr}};
        }();
        CHECK(result.json == expected);
    });
}

TEST_CASE("A file arrives as it is, and nothing starts", "[hosts]")
{
    // Three parts for Elegoo's printers, and the last one is short.
    const TestFile file(2 * 1024 * 1024 + 12345, ULTIMAKER_HEADER);
    for_each_host([&](const Case &test) {
        Mock         mock(test.kind, test.options);
        Connection   connection(mock, test.login);
        const Result result = connection.send(file.path, "My cube");
        INFO(result.message);
        const json record = mock.record();
        CHECK(record["started"].is_null());
        if (test.only_prints) {
            CHECK(result.status == PH_NOT_ALLOWED);
            CHECK(record["requests"].empty());
            return;
        }
        REQUIRE(result.status == PH_OK);
        check_record(mock);
        const std::string name = test.stored ? test.stored : "My cube.gcode";
        CHECK(result.json == json{{"name", name}, {"started", false}});
        CHECK(record["files"] == json{{name, {{"size", file.size}, {"sha256", file.sha256}}}});
        REQUIRE_FALSE(result.progress.empty());
        CHECK(std::is_sorted(result.progress.begin(), result.progress.end()));
        CHECK(result.progress.front() >= 0);
        CHECK(result.progress.back() == 1);
        if (std::string(test.kind) == "elegoolink") // once for each part at least, because upstream can skip all of them
            CHECK(result.progress.size() >= 3);
    });
}

TEST_CASE("A print starts when asked to", "[hosts]")
{
    const TestFile file(100000, ULTIMAKER_HEADER);
    for_each_host([&](const Case &test) {
        Mock       mock(test.kind, test.options);
        Connection connection(mock, test.login);
        connection.file.level_bed = true;
        const Result result       = connection.send(file.path, "My cube.gcode", true);
        INFO(result.message);
        const json record = mock.record();
        if (test.only_sends) {
            CHECK(result.status == PH_NOT_ALLOWED);
            CHECK_THAT(result.message, ContainsSubstring("Nothing was sent"));
            CHECK(record["files"].empty());
            return;
        }
        REQUIRE(result.status == PH_OK);
        check_record(mock);
        const std::string name = test.stored ? test.stored : "My cube.gcode";
        CHECK(result.json == json{{"name", name}, {"started", true}});
        CHECK(record["started"] == name);
        CHECK(record["files"][name]["size"] == file.size);
        CHECK(record["files"][name]["sha256"] == file.sha256);
    });
}

TEST_CASE("Difficult names arrive right or are refused", "[hosts][names]")
{
    const TestFile file(5000, ULTIMAKER_HEADER);
    const char    *name = GENERATE("Käse & Würstel #1 100% +2=ü.gcode", "it's a; \"test\".gcode", "it's {1}, [2]; x.gcode", "a%20b%2Fc.gcode", "日本語 🙂.gcode",
                                   "what?.gcode", "a:b*c|d<e>.gcode", " space.gcode", "a\\b.gcode");
    for_each_host([&](const Case &test) {
        Mock         mock(test.kind, test.options);
        const Result result = Connection(mock, test.login).send(file.path, name, !test.only_sends);
        INFO(name << ": " << result.message);
        const json record = mock.record();
        if (result.status != PH_OK) {
            CHECK(result.status == PH_REJECTED);
            CHECK_THAT(result.message, ContainsSubstring("cannot take this file name"));
            CHECK(record["requests"].empty());
            return;
        }
        check_record(mock);
        std::string expected = name[0] == ' ' ? name + 1 : name;
        if (std::string(test.kind) == "crealityprint")
            std::replace(expected.begin(), expected.end(), ' ', '_');
        if (std::string(test.kind) != "esp3d" && std::string(test.kind) != "moonraker")
            CHECK(result.json["name"] == expected);
        CHECK(record["files"].size() == 1);
        CHECK(record["files"].contains(result.json["name"].get<std::string>()));
        CHECK(record["started"] == (test.only_sends ? json() : result.json["name"]));
    });
}

TEST_CASE("Names that a memory card cannot store are refused", "[hosts][names]")
{
    const TestFile file(5000, ULTIMAKER_HEADER);
    for (const Case &test : CASES) {
        const std::string kind   = test.kind;
        const bool        stores = kind == "octoprint" || kind == "astrobox" || kind == "moonraker" || kind == "crealityprint" || kind == "ultimaker" ||
                            kind == "repetier"; // these run Linux
        Mock mock(test.kind, test.options);
        for (const char *name : {"a<b", "a>b", "a:b", "a|b", "a?b", "a*b"}) {
            INFO(test.title << ": " << name);
            CHECK(Connection(mock, test.login).send(file.path, name, test.only_prints).status == (stores ? PH_OK : PH_REJECTED));
        }
    }
}

TEST_CASE("Most hosts take umlauts and signs", "[hosts][names]")
{
    const TestFile    file(5000, ULTIMAKER_HEADER);
    const std::string name = "Käse & Würstel #1 100% +2=ü.gcode";
    for (const Case &test : CASES) {
        const std::string kind = test.kind;
        if (kind == "mks" || kind == "flashair" || kind == "esp3d")
            continue;
        INFO(test.title);
        Mock         mock(test.kind, test.options);
        const Result result = Connection(mock, test.login).send(file.path, name, !test.only_sends);
        INFO(result.message);
        CHECK(result.status == PH_OK);
    }

    // The same letters, written as a letter and its dots, are the same name.
    Mock mock("octoprint");
    REQUIRE(Connection(mock).send(file.path, "Ka\xCC\x88se").status == PH_OK);
    CHECK(mock.record()["files"].contains("Käse.gcode"));
}

TEST_CASE("Wrong logins are told as such, and the secret stays secret", "[hosts][secrets]")
{
    const TestFile file(5000, ULTIMAKER_HEADER);
    for_each_host([&](const Case &test) {
        if (!test.has_login)
            return;
        Mock  mock(test.kind, test.options);
        Login login  = test.login;
        login.secret = "wr0ng+key/3 4";
        take_log();
        for (const Result &result : {Connection(mock, login).identify(), Connection(mock, login).send(file.path, "cube", !test.only_sends)}) {
            INFO(result.message);
            CHECK(result.status == PH_WRONG_CREDENTIALS);
            CHECK_THAT(result.message, !ContainsSubstring("wr0ng"));
        }
        CHECK(mock.record()["files"].empty());
        CHECK_THAT(take_log(), !ContainsSubstring("wr0ng"));
    });
}

TEST_CASE("A host that repeats the secret does not get it on the screen", "[hosts][secrets]")
{
    const TestFile file(5000);
    Mock           mock("octoprint", {{"key", SECRET}, {"error", "Key " + SECRET + " may not do this"}});
    const Result   result = Connection(mock, {{}, SECRET}).send(file.path, "cube");
    CHECK_THAT(result.message, ContainsSubstring("may not do this") && !ContainsSubstring("s3cr3t"));
}

TEST_CASE("No log has a secret", "[hosts][secrets]")
{
    const TestFile file(5000, ULTIMAKER_HEADER);
    take_log();
    for (const Case &test : CASES) {
        Mock       mock(test.kind, test.options);
        Connection connection(mock, test.login);
        connection.identify();
        connection.send(file.path, "cube", !test.only_sends);
        const std::string log = take_log();
        INFO(test.title);
        CHECK_THAT(log, !ContainsSubstring("s3cr3t"));
        if (test.has_login)
            CHECK_FALSE(log.empty()); // or this test sees nothing
    }
}

TEST_CASE("A broken connection leaves no file", "[hosts][faults]")
{
    const TestFile file(3 * 1024 * 1024, ULTIMAKER_HEADER);
    for_each_host([&](const Case &test) {
        Mock         mock(test.kind, with(test.options, {{"cut", 300000}}));
        const Result result = Connection(mock, test.login).send(file.path, "cube", !test.only_sends);
        INFO(result.message);
        CHECK(result.status == PH_INTERRUPTED);
        const json record = mock.record();
        CHECK(record["files"].empty());
        CHECK(record["started"].is_null());
        // The app decides whether to try again, and not NSURLSession.
        CHECK(std::count_if(record["requests"].begin(), record["requests"].end(), [](const json &request) { return request.contains("cut"); }) == 1);
    });
}

TEST_CASE("Canceling ends at once and leaves no file", "[hosts][faults]")
{
    const TestFile file(20 * 1024 * 1024, ULTIMAKER_HEADER);
    for_each_host([&](const Case &test) {
        Mock         mock(test.kind, with(test.options, {{"slow", 0.02}}));
        ph_canceler *canceler = ph_canceler_create();
        Connection   connection(mock, test.login);
        connection.canceler = canceler;
        std::atomic<std::chrono::steady_clock::time_point> canceled{};
        connection.progressed = [&](double) {
            if (canceled.load() == std::chrono::steady_clock::time_point{}) {
                canceled = std::chrono::steady_clock::now();
                ph_canceler_cancel(canceler);
            }
        };
        const Result result = connection.send(file.path, "cube", !test.only_sends);
        CHECK(result.status == PH_CANCELED);
        CHECK(result.progress.size() < 3);
        CHECK(std::chrono::steady_clock::now() - canceled.load() < std::chrono::milliseconds(700));
        std::this_thread::sleep_for(std::chrono::milliseconds(200));
        const json record = mock.record();
        CHECK(record["files"].empty());
        CHECK(record["started"].is_null());
        // It stays canceled.
        CHECK(connection.identify().status == PH_CANCELED);
        ph_canceler_destroy(canceler);
    });
}

TEST_CASE("Full storage is told as such", "[hosts][faults]")
{
    const TestFile file(2 * 1024 * 1024 + 5, ULTIMAKER_HEADER);
    for_each_host([&](const Case &test) {
        const std::string kind = test.kind;
        if (kind == "ultimaker" || (kind == "prusalink" && !test.options.value("put", true)))
            return; // nobody says what they answer
        Mock         mock(test.kind, with(test.options, {{"full", kind == "prusalink" ? json("early") : json(1)}}));
        const Result result = Connection(mock, test.login).send(file.path, "cube", !test.only_sends);
        INFO(result.message);
        // These only say that something went wrong.
        const bool silent = (kind == "duet" && !test.options.value("dsf", false)) || (kind == "elegoolink" && !test.options.value("second", false)) ||
                            kind == "mks" || kind == "flashair";
        CHECK(result.status == (silent ? PH_REJECTED : PH_STORAGE_FULL));
        CHECK_THAT(result.message, !ContainsSubstring("The file is on the printer"));
        CHECK(mock.record()["files"].empty());
    });
}

TEST_CASE("A refusal in the middle of a file counts at once", "[hosts][faults]")
{
    const TestFile file(2 * 1024 * 1024);
    {
        Mock         mock("octoprint", {{"full", "early"}, {"holds", true}}); // the connection stays open
        const Result result = Connection(mock).send(file.path, "cube");
        INFO(result.message);
        CHECK(result.status == PH_STORAGE_FULL);
    }
    // Now and then NSURLSession does not end such a request by itself. It takes some load to see that.
    Mock                     mock("prusalink", {{"key", "1"}, {"full", "early"}});
    const std::string        address = mock.address();
    std::atomic<int>         full{0};
    std::vector<std::thread> threads;
    const auto               start = std::chrono::steady_clock::now();
    for (int i = 0; i < 16; ++i)
        threads.emplace_back([&] {
            ph_printer printer{};
            printer.kind    = "prusalink";
            printer.address = address.c_str();
            printer.secret  = "1";
            ph_file sent{};
            sent.path                 = file.path.c_str();
            sent.name                 = "cube";
            ph_connection *connection = nullptr;
            ph_connection_create(&printer, &connection, nullptr);
            for (int j = 0; j < 12; ++j) {
                char *json = nullptr;
                full += ph_send(connection, &sent, nullptr, nullptr, &json, nullptr) == PH_STORAGE_FULL;
                ph_string_free(json);
            }
            ph_connection_destroy(connection);
        });
    for (std::thread &thread : threads)
        thread.join();
    CHECK(full == 16 * 12);
    CHECK(std::chrono::steady_clock::now() - start < std::chrono::seconds(25));
}

TEST_CASE("Nobody at the address", "[hosts][faults]")
{
    const TestFile file(5000, ULTIMAKER_HEADER);
    for_each_host([&](const Case &test) {
        int         port = 0;
        std::string ports;
        {
            Mock mock(test.kind, test.options);
            port  = mock.port;
            ports = mock.ports;
        }
        Mock other("octoprint"); // only for its kind
        other.kind  = test.kind;
        other.ports = ports;
        other.port = port;
        Connection connection(other, test.login);
        for (const Result &result : {connection.identify(), connection.send(file.path, "cube", !test.only_sends)}) {
            INFO(result.message);
            CHECK(result.status == PH_UNREACHABLE);
        }
    });
}

TEST_CASE("A host that says nothing", "[hosts][faults]")
{
    const TestFile file(200000);
    Mock           mock("octoprint", {{"silent", "/api/version"}});
    const auto     start = std::chrono::steady_clock::now();
    CHECK(Connection(mock, {}, {}, 0.02).identify().status == PH_UNREACHABLE);
    CHECK(std::chrono::steady_clock::now() - start < std::chrono::seconds(2));

    // It took the connection and then stops reading.
    mock.set({{"silent", "/api/files/local"}});
    const Result result = Connection(mock, {}, {}, 0.002).send(file.path, "cube");
    INFO(result.message);
    CHECK(result.status == PH_INTERRUPTED);

    Mock console("mks", {{"mute", true}});
    CHECK(Connection(console, {}, {}, 0.02).identify().status == PH_UNREACHABLE);
    Mock elegoo("elegoolink", {{"mute", true}});
    const Result muted = Connection(elegoo, {}, {}, 0.02).send(file.path, "cube", true);
    CHECK(muted.status == PH_REJECTED);
    CHECK_THAT(muted.message, ContainsSubstring("The file is on the printer, but the print did not start"));
}

TEST_CASE("The file is there but does not print", "[hosts][faults]")
{
    const TestFile file(5000);
    const auto     check = [&](const char *kind, const json &options, ph_status status) {
        Mock         mock(kind, options);
        Connection   connection(mock, {{}, options.value("key", ""), options.value("serial", "")});
        const Result result = connection.send(file.path, "cube", true);
        INFO(kind << ": " << result.message);
        CHECK(result.status == status);
        CHECK_THAT(result.message, ContainsSubstring("The file is on the printer, but the print did not start"));
        CHECK(mock.record()["files"].contains("cube.gcode"));
        CHECK(mock.record()["started"].is_null());
    };
    check("octoprint", {{"busy", "other.gcode"}}, PH_BUSY);
    check("crealityprint", {{"refuses", true}}, PH_REJECTED);
    check("elegoolink", {{"busy", true}}, PH_BUSY);
}

TEST_CASE("The hosts' own refusals", "[hosts][faults]")
{
    const TestFile file(5000, ULTIMAKER_HEADER);
    const auto     check = [&](const char *kind, const json &options, const Login &login, ph_status status, const char *text) {
        Mock         mock(kind, options);
        const Result result = Connection(mock, login).send(file.path, "cube", true);
        INFO(kind << ": " << result.message);
        CHECK(result.status == status);
        CHECK_THAT(result.message, ContainsSubstring(text));
        CHECK_THAT(result.message, !ContainsSubstring("The file is on the printer"));
        CHECK(mock.record()["files"].empty());
    };
    check("octoprint", {{"error", true}}, {}, PH_REJECTED, "The upload could not be processed");
    check("octoprint", {{"busy", "cube.gcode"}}, {}, PH_BUSY, "currently being printed");
    check("octoprint", {{"full", "early"}}, {}, PH_STORAGE_FULL, "too large");
    check("octoprint", {{"text", "Something 1.0"}}, {}, PH_REJECTED, "Something 1.0");
    check("moonraker", {{"error", true}}, {}, PH_REJECTED, "Unable to parse the file");
    check("moonraker", {{"busy", "cube.gcode"}}, {}, PH_BUSY, "File is loaded, upload not permitted");
    const json  prusa{{"user", "maker"}, {"password", "1234"}};
    const Login maker{"maker", "1234"};
    check("prusalink", with(prusa, {{"error", true}}), maker, PH_REJECTED, "Something is broken");
    check("prusalink", with(prusa, {{"busy", true}}), maker, PH_BUSY, "not ready to print");
    check("prusalink", with(prusa, {{"storages", json::array()}}), maker, PH_REJECTED, "no suitable storage");
    check("prusalink", with(prusa, {{"storages", {{{"path", "/usb"}, {"free_space", 100}, {"read_only", false}}}}}), maker, PH_STORAGE_FULL, "free space");
    check("duet", {{"sessions", true}}, {}, PH_BUSY, "Too many devices");
    check("flashforge", {{"serial", "SN1"}, {"key", "1234"}, {"busy", true}}, {{}, "1234", "SN1"}, PH_BUSY, "busy");
    check("flashair", {{"disabled", true}}, {}, PH_NOT_ALLOWED, "only a memory card");
    const json ultimaker{{"user", "abc"}, {"password", "1234"}};
    check("ultimaker", with(ultimaker, {{"approval", "unknown"}}), {"abc", "1234"}, PH_WRONG_CREDENTIALS, "Nobody has allowed this key");
    check("ultimaker", with(ultimaker, {{"variant", "Ultimaker S7"}}), {"abc", "1234"}, PH_REJECTED, "not as expected");
    check("ultimaker", with(ultimaker, {{"busy", true}}), {"abc", "1234"}, PH_BUSY, "busy");
}

TEST_CASE("PrusaLink uses the first storage with enough space", "[hosts]")
{
    const TestFile file(5000);
    const json     storages = {{{"path", "/local"}, {"free_space", 100}, {"read_only", false}, {"available", true}},
                               {{"path", "/gone"}, {"free_space", 100000}, {"read_only", false}, {"available", false}},
                               {{"path", "/usb"}, {"free_space", 100000}, {"read_only", false}, {"available", true}}};
    Mock           mock("prusalink", {{"key", "1"}, {"storages", storages}});
    const Result   result = Connection(mock, {{}, "1"}).send(file.path, "cube");
    INFO(result.message);
    CHECK(result.status == PH_OK);
    CHECK(mock.record()["files"].contains("cube.gcode"));
}

TEST_CASE("The printer's name for a file is the one that counts", "[hosts]")
{
    const TestFile file(5000);
    Mock           octoprint("octoprint", {{"renames", true}});
    CHECK(Connection(octoprint).send(file.path, "My cube").json["name"] == "My_cube.gcode");
    Mock moonraker("moonraker");
    CHECK(Connection(moonraker).send(file.path, " cube").json["name"] == "cube.gcode");
}

TEST_CASE("Moonraker starts, queues or is told to start", "[hosts][moonraker]")
{
    const TestFile file(5000);
    {
        Mock mock("moonraker", {{"no_start", true}}); // an older one that ignores "print"
        CHECK(Connection(mock).send(file.path, "cube", true).json["started"] == true);
        CHECK(mock.record()["started"] == "cube.gcode");
        CHECK(mock.record()["requests"].back()["path"] == "/printer/print/start");
    }
    {
        Mock         mock("moonraker", {{"klippy", "startup"}, {"queue", true}});
        const Result result = Connection(mock).send(file.path, "cube", true);
        CHECK(result.status == PH_OK);
        CHECK(result.json["started"] == false);
    }
    {
        Mock       mock("moonraker");
        Connection connection(mock);
        REQUIRE(connection.send(file.path, "first", true).status == PH_OK);
        const Result result = connection.send(file.path, "second", true);
        INFO(result.message);
        CHECK(result.status == PH_BUSY);
        CHECK_THAT(result.message, ContainsSubstring("The file is on the printer, but the print did not start"));
        CHECK(mock.record()["started"] == "first.gcode");
    }
}

TEST_CASE("The options reach the printers that know them", "[hosts]")
{
    const TestFile file(5000);
    const bool     on = GENERATE(true, false);
    {
        Mock       mock("flashforge", {{"serial", "SN1"}, {"key", "1234"}});
        Connection connection(mock, {{}, "1234", "SN1"});
        connection.file.level_bed = connection.file.calibrate_flow = connection.file.record_timelapse = on;
        REQUIRE(connection.send(file.path, "cube", true).status == PH_OK);
        const json headers = mock.record()["requests"].back()["headers"];
        for (const char *name : {"levelingbeforeprint", "flowcalibration", "timelapsevideo"})
            CHECK(headers[name] == (on ? "true" : "false"));
        CHECK(headers["printnow"] == "true");
    }
    {
        Mock       mock("elegoolink");
        Connection connection(mock);
        connection.file.level_bed = connection.file.record_timelapse = on;
        REQUIRE(connection.send(file.path, "cube", true).status == PH_OK);
        const json data = mock.record()["messages"].back()["Data"]["Data"];
        CHECK(data["Calibration_switch"] == int(on));
        CHECK(data["Tlp_Switch"] == int(on));
    }
}

TEST_CASE("A Repetier-Server with several printers", "[hosts]")
{
    const TestFile file(5000);
    Mock           mock("repetier", {{"printers", {"Delta", "Prusa"}}});
    const Result   unclear = Connection(mock).send(file.path, "cube");
    CHECK(unclear.status == PH_REJECTED);
    CHECK_THAT(unclear.message, ContainsSubstring("Delta, Prusa"));
    CHECK(Connection(mock, {{}, {}, {}, {}, {}, "Other"}).identify().status == PH_REJECTED);
    CHECK(Connection(mock, {{}, {}, {}, {}, {}, "Prusa"}).send(file.path, "cube").status == PH_OK);
    CHECK(mock.record()["requests"].back()["path"] == "/printer/model/Prusa");
}

TEST_CASE("UltiMaker gets a changed copy", "[hosts]")
{
    Mock              mock("ultimaker", {{"user", "abc"}, {"password", "1234"}});
    Connection        connection(mock, {"abc", "1234"});
    const std::string start = ";junk before the header\n;START_OF_HEADER\n;PRINT.TIME:1\n;END_OF_HEADER\n; generated by OrcaSlicer 2.5.5 on 2026-07-01 at 10:20:30\n"
                              "; estimated printing time (normal mode) = 1h 2m 3s\n";
    const TestFile    file(start.size(), start);
    const Result      result = connection.send(file.path, "cube", true);
    INFO(result.message);
    REQUIRE(result.status == PH_OK);
    const std::string expected = ";START_OF_HEADER\n;PRINT.TIME:3723\n;END_OF_HEADER\n; generated by OrcaSlicer 2.5.5 on 2026-07-01 at 10-20-30\n"
                                 "; estimated printing time (normal mode) = 1h 2m 3s\n";
    CHECK(mock.record()["files"]["cube.gcode"]["sha256"] == sha256_of(expected));
    std::ifstream original(file.path);
    CHECK(std::string(std::istreambuf_iterator<char>(original), {}) == start);

    const TestFile other(5000);
    const Result   refused = connection.send(other.path, "cube2", true);
    CHECK(refused.status == PH_REJECTED);
    CHECK_THAT(refused.message, ContainsSubstring("not for an UltiMaker"));
}
