#include "klipper.hpp"
#include "support.hpp"

#include <catch2/catch_all.hpp>

using Catch::Matchers::ContainsSubstring;
using nlohmann::json;

static const json METADATA = {{"estimated_time", 1000}, {"layer_height", 0.2}, {"first_layer_height", 0.2}, {"object_height", 20.0},
                              {"gcode_start_byte", 500}, {"gcode_end_byte", 8500}};

TEST_CASE("The state of a print", "[klipper]")
{
    const TestFile file(5000);
    Mock           mock("moonraker", {{"metadata", METADATA}});
    Connection     connection(mock);
    Result         result = connection.state();
    INFO(result.message);
    REQUIRE(result.status == PH_OK);
    CHECK(result.json == json{{"activity", "idle"}, {"message", nullptr}, {"job", nullptr}, {"progress", nullptr}, {"remaining", nullptr},
                              {"layer", nullptr}, {"layerCount", nullptr}, {"nozzle", {{"current", 219.8}, {"target", 220.0}}},
                              {"bed", {{"current", 60.1}, {"target", 60.0}}}, {"chamber", {{"current", 35.5}, {"target", nullptr}}}});

    REQUIRE(connection.send(file.path, "Käse #1", true).status == PH_OK);
    mock.set({{"status", {{"print_stats", {{"print_duration", 400.0}}}}}});
    result = connection.state();
    REQUIRE(result.status == PH_OK);
    CHECK(result.json["activity"] == "printing");
    CHECK(result.json["job"] == "Käse #1.gcode");
    CHECK(result.json["progress"] == 0.25); // (2500 - 500) / (8500 - 500)
    CHECK(result.json["remaining"] == 600);
    CHECK(result.json["layer"] == 11); // at 2.2 mm
    CHECK(result.json["layerCount"] == 100);
    CHECK(mock.record()["problems"] == json::array());
}

TEST_CASE("Pause, resume and stop", "[klipper]")
{
    const TestFile file(5000);
    Mock           mock("moonraker", {{"key", "s3cr3t"}});
    Connection     connection(mock, {{}, "s3cr3t"});
    for (const ph_action action : {PH_PAUSE, PH_RESUME, PH_STOP}) {
        const Result result = connection.control(action);
        CHECK(result.status == PH_REJECTED);
        CHECK_THAT(result.message, ContainsSubstring("not printing"));
    }
    CHECK(mock.record()["messages"].empty());

    REQUIRE(connection.send(file.path, "cube", true).status == PH_OK);
    CHECK(connection.control(PH_PAUSE).status == PH_OK);
    CHECK(connection.state().json["activity"] == "paused");
    CHECK(connection.control(PH_PAUSE).status == PH_OK); // is paused already
    CHECK(connection.control(PH_RESUME).status == PH_OK);
    CHECK(connection.state().json["activity"] == "printing");
    CHECK(connection.control(PH_STOP).status == PH_OK);
    CHECK(connection.state().json["activity"] == "idle");
    CHECK(mock.record()["messages"] == json{"pause", "resume", "cancel"});
    CHECK(mock.record()["problems"] == json::array());

    REQUIRE(connection.send(file.path, "cube", true).status == PH_OK);
    mock.set({{"refuses", "Extrude below minimum temp"}});
    const Result refused = connection.control(PH_PAUSE);
    CHECK(refused.status == PH_REJECTED);
    CHECK_THAT(refused.message, ContainsSubstring("Extrude below minimum temp"));

    Mock other("octoprint");
    CHECK(Connection(other).control(PH_STOP).status == PH_NOT_ALLOWED);
    CHECK(Connection(other).state().status == PH_NOT_ALLOWED);
}

TEST_CASE("Klipper that does not run", "[klipper]")
{
    Mock       mock("moonraker", {{"klippy", "disconnected"}});
    Connection connection(mock);
    CHECK(connection.state().json["activity"] == "offline");
    mock.set({{"klippy", "startup"}});
    CHECK(connection.state().json["activity"] == "preparing");
    mock.set({{"klippy", "error"}, {"klippy_message", "mcu 'mcu': Unable to connect\nOnce the underlying issue is corrected, use RESTART"}});
    Result result = connection.state();
    CHECK(result.json["activity"] == "failed");
    CHECK(result.json["message"] == "mcu 'mcu': Unable to connect");
    CHECK(connection.control(PH_STOP).status == PH_BUSY);
    mock.set({{"klippy", "ready"}});
    CHECK(connection.state().json["activity"] == "idle");

    Mock locked("moonraker", {{"key", "s3cr3t"}});
    CHECK(Connection(locked, {{}, "other"}).state().status == PH_WRONG_CREDENTIALS);
    Mock wrong("octoprint");
    wrong.kind = "moonraker";
    CHECK(Connection(wrong).state().status == PH_REJECTED);
}

TEST_CASE("Klipper's state in other words", "[klipper]")
{
    json       status = {{"print_stats", {{"state", "printing"}, {"filename", "a.gcode"}, {"print_duration", 0.0}, {"message", ""}}},
                         {"virtual_sdcard", {{"progress", 0.01}, {"file_position", 100}}},
                         {"display_status", {{"progress", 0.01}}},
                         {"extruder", {{"temperature", 25.0}, {"target", 0.0}}}};
    const auto read   = [&](const json &metadata = nullptr) { return hosts::describe_klipper(status, metadata, {}); };

    // Heating up: the file is open, but nothing is printed.
    CHECK(read()["activity"] == "preparing");
    CHECK(read()["progress"] == 0.01);
    CHECK(read(METADATA)["progress"] == 0); // before the first move that prints
    CHECK(read(METADATA)["remaining"] == 1000);
    CHECK(read(METADATA)["layer"].is_null());
    CHECK(read()["nozzle"] == json{{"current", 25.0}, {"target", nullptr}});
    CHECK(read()["bed"].is_null());

    // Without metadata, the time so far is the only measure.
    status["print_stats"]["print_duration"] = 100.0;
    status["virtual_sdcard"]["progress"]    = 0.2;
    status["display_status"]["progress"]    = 0.2;
    CHECK(read()["remaining"] == 400);
    CHECK(read()["layerCount"].is_null());

    // The slicer's own words count more.
    status["display_status"]["progress"] = 0.5;
    status["print_stats"]["info"]        = {{"total_layer", 50}, {"current_layer", 7}};
    CHECK(read(METADATA)["progress"] == 0.5);
    CHECK(read(METADATA)["layer"] == 7);
    CHECK(read(METADATA)["layerCount"] == 50);

    status["print_stats"]["state"] = "complete";
    CHECK(read()["activity"] == "finished");
    CHECK(read()["progress"] == 1);
    status["print_stats"]["state"] = "cancelled";
    CHECK(read()["activity"] == "idle");
    CHECK(read()["job"].is_null());
    status["print_stats"]["state"]   = "error";
    status["print_stats"]["message"] = "Heater extruder not heating at expected rate";
    CHECK(read()["activity"] == "failed");
    CHECK(read()["message"] == "Heater extruder not heating at expected rate");

    // Nonsense does not crash it.
    for (const json &nonsense : {json(), json::array(), json{{"print_stats", 1}}, json{{"print_stats", {{"state", 5}, {"filename", nullptr}}}}})
        CHECK(hosts::describe_klipper(nonsense, 7, "x")["activity"] == "idle");
}
