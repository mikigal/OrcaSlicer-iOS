// What the form for a new printer needs: access to an UltiMaker, which a person allows there, and the printers of a Repetier-Server.
#include "support.hpp"

#include <catch2/catch_all.hpp>

#include <atomic>
#include <chrono>
#include <thread>

using Catch::Matchers::ContainsSubstring;
using nlohmann::json;
using Clock = std::chrono::steady_clock;

namespace {

const std::string SECRET = "s3cr3t+key/1 2";

// The requests whose path has this text.
size_t count(Mock &mock, const std::string &path)
{
    const json requests = mock.record()["requests"];
    return size_t(std::count_if(requests.begin(), requests.end(),
                                [&](const json &request) { return request["path"].get<std::string>().find(path) != std::string::npos; }));
}

const char *const ASK = "/auth/request", *const CHECK_ACCESS = "/auth/check/";

struct Canceler
{
    ph_canceler *pointer = ph_canceler_create();
    ~Canceler() { ph_canceler_destroy(pointer); }
};

} // namespace

// --- UltiMaker -------------------------------------------------------------------------------------------------------

TEST_CASE("A person allows the access at the printer", "[setup][ultimaker]")
{
    Mock       mock("ultimaker", {{"person", "allows"}, {"after", 3}});
    Connection connection(mock, {}, {}, 0.1);
    size_t     checks = 1;
    connection.asked  = [&] { checks = count(mock, CHECK_ACCESS); };
    const Paired paired = connection.pair("Plater & 切片 50%", "Mikołaj’s iPhone +1");
    INFO(paired.message);
    REQUIRE(paired.status == PH_OK);
    CHECK(paired.asked == 1);
    CHECK(checks == 0); // the person has to know before the app waits for them
    CHECK(paired.user.size() == 32);
    CHECK(paired.secret.size() == 64);

    const json record = mock.record();
    CHECK(record["problems"] == json::array());
    CHECK(count(mock, ASK) == 1);
    CHECK(count(mock, CHECK_ACCESS) == 4);
    for (const json &request : record["requests"])
        if (request["path"] == "/api/v1/auth/request")
            CHECK(request["fields"] == json{{"application", "Plater & 切片 50%"}, {"user", "Mikołaj’s iPhone +1"}});

    // What it got is what the other functions need.
    Connection     paired_connection(mock, {paired.user, paired.secret});
    const TestFile file(5000, ";START_OF_HEADER\n;END_OF_HEADER\n");
    CHECK(paired_connection.identify().json["model"] == "Ultimaker S5");
    CHECK(paired_connection.send(file.path, "cube", true).status == PH_OK);
    CHECK(mock.record()["started"] == "cube.gcode");
    CHECK(mock.record()["problems"] == json::array());
}

TEST_CASE("The models that upstream can send to can be asked", "[setup][ultimaker]")
{
    for (const char *model : {"Ultimaker 3", "Ultimaker 3 Extended", "Ultimaker S5"}) {
        INFO(model);
        Mock         mock("ultimaker", {{"person", "allows"}, {"variant", model}});
        const Paired paired = Connection(mock).pair();
        CHECK(paired.status == PH_OK);
        CHECK(Connection(mock, {paired.user, paired.secret}).identify().json["model"] == model);
    }
}

TEST_CASE("The app asks about once in a second", "[setup][ultimaker]")
{
    Mock       mock("ultimaker", {{"person", "allows"}, {"after", 4}});
    const auto start = Clock::now();
    REQUIRE(Connection(mock, {}, {}, 0.2).pair().status == PH_OK);
    const double seconds = std::chrono::duration<double>(Clock::now() - start).count();
    CHECK(seconds > 4 * 0.2);
    CHECK(seconds < 4 * 0.2 + 2);
}

TEST_CASE("A person refuses at the printer", "[setup][ultimaker]")
{
    Mock         mock("ultimaker", {{"person", "refuses"}, {"after", 2}});
    const Paired paired = Connection(mock, {}, {}, 0.1).pair();
    CHECK(paired.status == PH_REFUSED);
    CHECK(paired.asked == 1);
    CHECK_THAT(paired.message, ContainsSubstring("refused on the printer's screen"));
    CHECK(count(mock, CHECK_ACCESS) == 3); // and the app does not go on
}

TEST_CASE("Nobody comes to the printer", "[setup][ultimaker]")
{
    Mock         mock("ultimaker");
    const auto   start  = Clock::now();
    const Paired paired = Connection(mock, {}, {}, 0.2, 2).pair();
    CHECK(paired.status == PH_NO_ANSWER);
    CHECK(paired.asked == 1);
    CHECK_THAT(paired.message, ContainsSubstring("in time"));
    const double seconds = std::chrono::duration<double>(Clock::now() - start).count();
    CHECK(seconds > 2);
    CHECK(seconds < 5);

    // The time can be over when the app runs again, and the person has been there.
    mock.set({{"person", "allows"}});
    CHECK(Connection(mock, {}, {}, 1, 0).pair().status == PH_OK);
}

TEST_CASE("Waiting for a person can be canceled", "[setup][ultimaker]")
{
    Mock              mock("ultimaker");
    Canceler          canceler;
    Connection        connection(mock);
    Clock::time_point canceled;
    std::thread       person;
    connection.canceler = canceler.pointer;
    connection.asked    = [&] {
        person = std::thread([&] {
            std::this_thread::sleep_for(std::chrono::milliseconds(300));
            canceled = Clock::now();
            ph_canceler_cancel(canceler.pointer);
        });
    };
    const Paired paired = connection.pair();
    const auto   end    = Clock::now();
    REQUIRE(person.joinable());
    person.join();
    CHECK(paired.status == PH_CANCELED);
    CHECK(end - canceled < std::chrono::milliseconds(300)); // not only at the next question
    CHECK(count(mock, CHECK_ACCESS) == 1);

    // While the printer gives no answer.
    mock.set({{"silent", "/auth/check/"}});
    Canceler   other;
    Connection silent(mock);
    silent.canceler = other.pointer;
    silent.asked    = [&] {
        person = std::thread([&] {
            std::this_thread::sleep_for(std::chrono::milliseconds(300));
            canceled = Clock::now();
            ph_canceler_cancel(other.pointer);
        });
    };
    CHECK(silent.pair().status == PH_CANCELED);
    CHECK(Clock::now() - canceled < std::chrono::milliseconds(700));
    person.join();

    // Before it has begun.
    const size_t requests = mock.record()["requests"].size();
    CHECK(silent.pair().status == PH_CANCELED);
    CHECK(mock.record()["requests"].size() == requests);
}

TEST_CASE("The connection breaks off while a person goes to the printer", "[setup][ultimaker][faults]")
{
    SECTION("for a moment")
    {
        const char  *fault = GENERATE("breaks", "restarts");
        Mock         mock("ultimaker", {{"person", "allows"}, {fault, 3}});
        const Paired paired = Connection(mock, {}, {}, 0.1).pair();
        INFO(fault << ": " << paired.message);
        CHECK(paired.status == PH_OK);
        CHECK(count(mock, CHECK_ACCESS) == 4);
    }
    SECTION("for good")
    {
        Mock         mock("ultimaker", {{"breaks", true}});
        const auto   start  = Clock::now();
        const Paired paired = Connection(mock, {}, {}, 0.05).pair();
        INFO(paired.message);
        CHECK(paired.status == PH_INTERRUPTED);
        const double seconds = std::chrono::duration<double>(Clock::now() - start).count();
        CHECK(seconds > 30 * 0.05);
        CHECK(seconds < 30 * 0.05 + 3); // and not as long as for a person
    }
    SECTION("because the printer does not start again")
    {
        Mock         mock("ultimaker", {{"restarts", true}});
        const Paired paired = Connection(mock, {}, {}, 0.05).pair();
        CHECK(paired.status == PH_REJECTED);
        CHECK_THAT(paired.message, ContainsSubstring("HTTP 502"));
    }
    SECTION("because the printer is off")
    {
        auto       mock = std::make_unique<Mock>("ultimaker");
        Connection connection(*mock, {}, {}, 0.05);
        connection.asked    = [&] { mock.reset(); };
        const Paired paired = connection.pair();
        CHECK(paired.status == PH_UNREACHABLE);
        CHECK(paired.asked == 1);
    }
    SECTION("now and then, while nobody comes")
    {
        // Each answer counts, so this is no broken connection, although it goes on for longer than one could last. It ends all the same.
        Mock              mock("ultimaker");
        std::atomic<bool> over{false};
        std::thread       breaking([&] {
            while (!over) {
                mock.set({{"restarts", 1}}); // iOS hides a single connection that breaks off
                std::this_thread::sleep_for(std::chrono::milliseconds(100));
            }
        });
        const Paired paired = Connection(mock, {}, {}, 0.05, 4).pair();
        over                = true;
        breaking.join();
        CHECK(paired.status == PH_NO_ANSWER);
    }
}

TEST_CASE("The printer cannot be asked", "[setup][ultimaker][faults]")
{
    const auto fails = [](Mock &mock, ph_status status, const char *text, double patience = 0.1) {
        const Paired paired = Connection(mock, {}, {}, patience).pair();
        INFO(paired.message);
        CHECK(paired.status == status);
        CHECK(paired.asked == 0);
        CHECK_THAT(paired.message, ContainsSubstring(text));
        CHECK_THAT(paired.message, !ContainsSubstring("s3cr3t"));
        CHECK(count(mock, CHECK_ACCESS) == 0);
    };
    SECTION("because upstream cannot send to this model")
    {
        Mock mock("ultimaker", {{"variant", "Ultimaker S7"}});
        fails(mock, PH_REJECTED, "127.0.0.1 is an Ultimaker S7, and files can only go to an UltiMaker 3 or S5.");
        CHECK(count(mock, ASK) == 0);
    }
    SECTION("because it is something else")
    {
        Mock other("octoprint");
        other.kind = "ultimaker";
        const Paired paired = Connection(other).pair();
        CHECK(paired.status == PH_REJECTED);
        CHECK_THAT(paired.message, ContainsSubstring("Check the address and the kind of connection"));
        Mock odd("ultimaker", {{"variant", "Coffee machine"}});
        fails(odd, PH_REJECTED, "not as expected");
        CHECK(count(odd, ASK) == 0);
    }
    SECTION("because its answer makes no sense")
    {
        for (const char *answer : {"", "{}", "<html>", "[]", R"({"id": "abc"})", R"({"key": "s3cr3t"})", R"({"id": "", "key": "s3cr3t"})", R"({"id": "abc", "key": ""})",
                                   R"({"id": "../../x", "key": "s3cr3t"})", R"({"id": "..", "key": "s3cr3t"})", R"({"id": "a b", "key": "s3cr3t"})",
                                   R"({"id": "abc", "key": "s3cr3t\r\nX: y"})", R"({"message": "s3cr3t"})"}) {
            INFO(answer);
            Mock mock("ultimaker", {{"answer", answer}});
            fails(mock, PH_REJECTED, "not as expected");
        }
    }
    SECTION("because it does not answer")
    {
        Mock mock("ultimaker", {{"silent", ASK}});
        fails(mock, PH_INTERRUPTED, "stopped answering", 0.05);
        Mock silent("ultimaker", {{"silent", "/system/variant"}});
        fails(silent, PH_UNREACHABLE, "Nobody answers", 0.05);
        CHECK(count(silent, ASK) == 0);
    }
}

TEST_CASE("The printer says something else about the question", "[setup][ultimaker][faults]")
{
    for (const char *says : {"", "{}", "<html>", R"({"message": "maybe"})"}) {
        INFO(says);
        Mock         mock("ultimaker", {{"says", says}});
        const Paired paired = Connection(mock, {}, {}, 0.1).pair();
        CHECK(paired.status == PH_REJECTED);
        CHECK_THAT(paired.message, ContainsSubstring("not as expected"));
        CHECK(count(mock, CHECK_ACCESS) == 1);
    }
}

TEST_CASE("The printer forgets a key", "[setup][ultimaker]")
{
    // Nobody describes which of the two a printer says then.
    const std::string says = GENERATE("unknown", "unauthorized");
    Mock              mock("ultimaker", {{"forgotten", says}});
    INFO(says);
    Connection connection(mock, {}, {}, 0.2, 1);
    connection.asked = [&] { mock.set({{"forget", true}, {"person", "allows"}}); };
    CHECK(connection.pair().status == (says == "unknown" ? PH_NO_ANSWER : PH_REFUSED));

    // And later, when the app uses it.
    connection.asked    = nullptr;
    const Paired paired = Connection(mock, {}, {}, 0.1).pair();
    REQUIRE(paired.status == PH_OK);
    Connection later(mock, {paired.user, paired.secret});
    CHECK(later.identify().status == PH_OK);
    mock.set({{"forget", true}});
    const Result forgotten = later.identify();
    INFO(forgotten.message);
    CHECK(forgotten.status == PH_WRONG_CREDENTIALS);
    CHECK_THAT(forgotten.message, !ContainsSubstring(paired.secret));
    if (says == "unknown")
        CHECK_THAT(forgotten.message, ContainsSubstring("ask the printer for a new one"));
}

TEST_CASE("A new key is in no log and no message", "[setup][ultimaker][secrets]")
{
    take_log();
    for (const json &options : {json{{"person", "allows"}, {"after", 1}}, json{{"person", "refuses"}}, json{{"breaks", 2}, {"person", "allows"}}, json::object(),
                                json{{"answer", R"({"id": "abc", "key": "s3cr3t-1"})"}, {"says", R"({"key": "abc", "message": "s3cr3t-1"})"}}}) {
        Mock         mock("ultimaker", options);
        const Paired paired = Connection(mock, {}, {}, 0.2, 1).pair();
        INFO(options.dump() << ": " << paired.message);
        const std::string log = take_log();
        CHECK_FALSE(log.empty());
        CHECK_THAT(log + paired.message, !ContainsSubstring("s3cr3t"));
        CHECK_THAT(log, ContainsSubstring("(secret)")); // upstream's line about the login was there
        if (!paired.secret.empty())
            CHECK_THAT(log, !ContainsSubstring(paired.secret));
        // As everywhere, nothing that looks like one.
        for (const json &request : mock.record()["requests"])
            CHECK_THAT(request["query"].dump(), !ContainsSubstring("key"));
    }
}

TEST_CASE("Without access an UltiMaker can only be asked for it", "[setup][ultimaker]")
{
    Mock           mock("ultimaker", {{"person", "allows"}});
    const TestFile file(5000, ";START_OF_HEADER\n;END_OF_HEADER\n");
    for (const Login &login : {Login{}, Login{"abc", ""}, Login{"", SECRET}}) {
        Connection connection(mock, login);
        for (const Result &result : {connection.identify(), connection.send(file.path, "cube", true), connection.send(file.path, "cube", false)}) {
            CHECK(result.status == PH_WRONG_CREDENTIALS);
            CHECK_THAT(result.message, ContainsSubstring("the name and the key that the printer has created"));
        }
    }
    CHECK(mock.record()["requests"].empty());
}

// --- Repetier-Server -------------------------------------------------------------------------------------------------

TEST_CASE("The printers of a Repetier-Server", "[setup][repetier]")
{
    const auto units = [](const json &printers) {
        Mock         mock("repetier", {{"key", SECRET}, {"printers", printers}});
        const Result result = Connection(mock, {{}, SECRET}).units();
        INFO(result.message);
        CHECK(result.status == PH_OK);
        CHECK(mock.record()["problems"] == json::array());
        return result.json;
    };
    CHECK(units(json::array()) == json{{"units", json::array()}});
    CHECK(units({{{"slug", "Marlin_RAMPS"}, {"name", "Marlin RAMPS"}, {"online", 1}, {"active", true}}}) ==
          json{{"units", {{{"unit", "Marlin_RAMPS"}, {"name", "Marlin RAMPS"}, {"online", true}}}}});
    CHECK(units({{{"slug", "a"}, {"name", "Drukarka Żółć \"1\""}, {"online", 0}, {"active", false}},
                 {{"slug", "b"}, {"name", "プリンター 🙂"}, {"online", true}},
                 {{"slug", "c"}, {"name", "طابعة"}, {"online", false}},
                 {{"slug", "d"}, {"name", ""}},
                 {{"slug", "e"}, {"online", nullptr}}}) ==
          json{{"units",
                {{{"unit", "a"}, {"name", "Drukarka Żółć \"1\""}, {"online", false}},
                 {{"unit", "b"}, {"name", "プリンター 🙂"}, {"online", true}},
                 {{"unit", "c"}, {"name", "طابعة"}, {"online", false}},
                 {{"unit", "d"}, {"name", "d"}, {"online", nullptr}},
                 {{"unit", "e"}, {"name", "e"}, {"online", nullptr}}}}});
}

TEST_CASE("A printer from the list gets the file", "[setup][repetier]")
{
    Mock           mock("repetier", {{"printers", {{{"slug", "delta"}, {"name", "Duża drukarka"}, {"online", 1}}, {{"slug", "delta2"}, {"name", "Mała"}, {"online", 1}}}}});
    const TestFile file(5000);
    const Result   list = Connection(mock).units();
    REQUIRE(list.status == PH_OK);
    const std::string unit = list.json["units"][1]["unit"];
    Connection        connection(mock, {{}, {}, {}, {}, {}, unit});
    CHECK(connection.identify().status == PH_OK);
    CHECK(connection.send(file.path, "cube", true).status == PH_OK);
    CHECK(mock.record()["requests"].back()["path"] == "/printer/job/delta2");
    // The list does not depend on a choice from before.
    CHECK(Connection(mock, {{}, {}, {}, {}, {}, "gone"}).units().json == list.json);
}

TEST_CASE("A list of printers that cannot be read", "[setup][repetier][faults]")
{
    for (const int status : {200, 401, 403}) {
        Mock mock("repetier", {{"key", SECRET}, {"refusal", status}});
        take_log();
        const Result result = Connection(mock, {{}, "wr0ng+key/3 4"}).units();
        INFO(status << ": " << result.message);
        CHECK(result.status == PH_WRONG_CREDENTIALS);
        CHECK_THAT(result.message + take_log(), !ContainsSubstring("wr0ng"));
    }
    for (const char *list : {"", "{}", "[]", "<html><body>Hello</body></html>", R"({"data": [{"name": "s3cr3t"}]})", R"({"data": [{"slug": "a"})"}) {
        Mock         mock("repetier", {{"list", list}});
        const Result result = Connection(mock).units();
        INFO(list << ": " << result.message);
        CHECK(result.status == PH_REJECTED);
        CHECK_THAT(result.message, ContainsSubstring("not as expected") && !ContainsSubstring("\n") && !ContainsSubstring("s3cr3t"));
        CHECK(Connection(mock).identify().message == result.message);
    }
    Mock         broken("repetier", {{"list", R"({"error": "The database is locked"})"}});
    const Result told = Connection(broken).units();
    CHECK(told.status == PH_REJECTED);
    CHECK_THAT(told.message, ContainsSubstring("The database is locked"));

    Mock       silent("repetier", {{"silent", "/printer/list"}});
    Connection connection(silent, {}, {}, 0.02);
    CHECK(connection.units().status == PH_UNREACHABLE);
    Canceler canceler;
    ph_canceler_cancel(canceler.pointer);
    connection.canceler = canceler.pointer;
    CHECK(connection.units().status == PH_CANCELED);
}

// --- Both ------------------------------------------------------------------------------------------------------------

TEST_CASE("Other kinds have nothing to ask for", "[setup]")
{
    for (const char *kind : {"octoprint", "astrobox", "prusalink", "moonraker", "duet", "crealityprint", "elegoolink", "flashforge", "ultimaker", "repetier", "mks", "esp3d",
                             "flashair"}) {
        INFO(kind);
        Mock       mock(kind);
        Connection connection(mock, {"abc", SECRET, "SN1"});
        const bool pairs = std::string(kind) == "ultimaker", lists = std::string(kind) == "repetier";
        if (!pairs) {
            const Paired paired = connection.pair();
            CHECK(paired.status == PH_NOT_ALLOWED);
            CHECK(paired.asked == 0);
            CHECK_THAT(paired.message, ContainsSubstring("Only an UltiMaker"));
        }
        if (!lists) {
            const Result list = connection.units();
            CHECK(list.status == PH_NOT_ALLOWED);
            CHECK_THAT(list.message, ContainsSubstring("Only a Repetier-Server"));
        }
        CHECK(mock.record()["requests"].empty());
    }
}

TEST_CASE("Misuse of the functions for the form", "[setup][contract]")
{
    CHECK(ph_pair(nullptr, nullptr, nullptr, nullptr, nullptr, nullptr) == PH_INVALID_ARGUMENT);
    CHECK(ph_list_units(nullptr, nullptr, nullptr, nullptr) == PH_INVALID_ARGUMENT);

    Mock       mock("ultimaker", {{"person", "allows"}});
    ph_printer printer{};
    const std::string address = mock.address();
    printer.kind              = "ultimaker";
    printer.address           = address.c_str();
    ph_connection *connection = nullptr;
    REQUIRE(ph_connection_create(&printer, &connection, nullptr) == PH_OK);
    char *user = nullptr, *secret = nullptr;
    for (const ph_applicant &applicant : {ph_applicant{nullptr, "iPhone", nullptr, nullptr}, ph_applicant{"Plater", nullptr, nullptr, nullptr},
                                          ph_applicant{"", "iPhone", nullptr, nullptr}, ph_applicant{"Plater", " ", nullptr, nullptr}, ph_applicant{"Pla\nter", "iPhone", nullptr, nullptr}})
        CHECK(ph_pair(connection, &applicant, nullptr, &user, &secret, nullptr) == PH_INVALID_ARGUMENT);
    const ph_applicant applicant{"Plater", "iPhone", nullptr, nullptr};
    CHECK(ph_pair(connection, &applicant, nullptr, nullptr, &secret, nullptr) == PH_INVALID_ARGUMENT);
    CHECK(ph_pair(connection, &applicant, nullptr, &user, nullptr, nullptr) == PH_INVALID_ARGUMENT);
    CHECK(user == nullptr);
    CHECK(secret == nullptr);
    CHECK(mock.record()["requests"].empty());

    // Nobody has to listen.
    CHECK(ph_pair(connection, &applicant, nullptr, &user, &secret, nullptr) == PH_OK);
    CHECK(user != nullptr);
    CHECK(secret != nullptr);
    ph_string_free(user);
    ph_string_free(secret);
    ph_connection_destroy(connection);
}
