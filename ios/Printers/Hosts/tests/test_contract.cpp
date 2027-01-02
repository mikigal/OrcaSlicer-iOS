#include "support.hpp"

#include <catch2/catch_all.hpp>

using Catch::Matchers::ContainsSubstring;

static Result with_address(const char *address, const char *kind = "octoprint")
{
    ph_printer printer{};
    printer.kind    = kind;
    printer.address = address;
    printer.user    = "maker";
    printer.secret  = "123";
    printer.serial  = "SN";
    return create(printer);
}

TEST_CASE("Addresses are checked before anything is sent", "[contract]")
{
    for (const char *address : {"octopi.local", " 192.168.1.5 ", "192.168.1.5:5000", "http://octopi", "HTTPS://octopi.local/printer/", "[fe80::1]:80", "fe80::1"}) {
        INFO(address);
        CHECK(with_address(address).status == PH_OK);
    }
    for (const char *address : {"", "  ", "http://", "ftp://octopi", "octopi:", "octopi:0", "octopi:70000", "octopi:80a", "octo pi", "octopi?x=1", "octopi/#a",
                                "maker:secret@octopi", "http://maker@octopi", "drücker.local", "octopi\r\nX: y", "[fe80::1", ":80"}) {
        INFO(address);
        const Result result = with_address(address);
        CHECK(result.status == PH_INVALID_ARGUMENT);
        CHECK_THAT(result.message, ContainsSubstring("address is not valid"));
        CHECK_THAT(result.message, !ContainsSubstring("secret"));
    }
}

TEST_CASE("Printers with one fixed way in refuse other addresses", "[contract]")
{
    for (const char *kind : {"mks", "esp3d", "ultimaker", "flashforge"}) {
        INFO(kind);
        CHECK(with_address("http://192.168.1.5/", kind).status == PH_OK);
        CHECK(with_address("https://192.168.1.5", kind).status == PH_INVALID_ARGUMENT);
        CHECK(with_address("192.168.1.5/printer", kind).status == PH_INVALID_ARGUMENT);
    }
    CHECK(with_address("192.168.1.5:8898", "flashforge").status == PH_INVALID_ARGUMENT);
}

TEST_CASE("Misuse is an error and not a crash", "[contract]")
{
    CHECK(with_address(nullptr).status == PH_INVALID_ARGUMENT);
    CHECK(with_address("octopi", nullptr).status == PH_INVALID_ARGUMENT);
    CHECK(with_address("octopi", "bambu-lan").status == PH_INVALID_ARGUMENT);
    CHECK(ph_connection_create(nullptr, nullptr, nullptr) == PH_INVALID_ARGUMENT);
    CHECK(ph_identify(nullptr, nullptr, nullptr, nullptr) == PH_INVALID_ARGUMENT);
    CHECK(ph_send(nullptr, nullptr, nullptr, nullptr, nullptr, nullptr) == PH_INVALID_ARGUMENT);
    CHECK(ph_state(nullptr, nullptr, nullptr, nullptr) == PH_INVALID_ARGUMENT);
    CHECK(ph_control(nullptr, PH_STOP, nullptr, nullptr) == PH_INVALID_ARGUMENT);
    ph_connection_destroy(nullptr);
    ph_canceler_cancel(nullptr);
    ph_canceler_destroy(nullptr);
    ph_error_clear(nullptr);
    ph_string_free(nullptr);

    ph_printer printer{};
    printer.kind    = "octoprint";
    printer.address = "octopi";
    printer.secret  = "abc\r\nX-Other: 1";
    CHECK(create(printer).status == PH_INVALID_ARGUMENT);
    printer.secret = nullptr;
    printer.kind   = "flashforge";
    CHECK(create(printer).status == PH_WRONG_CREDENTIALS);
}

TEST_CASE("Files are checked before anything is sent", "[contract]")
{
    Mock           mock("octoprint");
    Connection     connection(mock);
    const TestFile file(1000);
    CHECK(connection.send("/nowhere/cube.gcode", "cube").status == PH_INVALID_ARGUMENT);
    CHECK(connection.send(TestFile(0).path, "cube").status == PH_INVALID_ARGUMENT);
    for (const char *name : {"", " ", ".", "..", "a/b.gcode", "../b.gcode", "a\\b.gcode", "a\"b.gcode", "a\nb.gcode", "a\x7F.gcode"}) {
        INFO(name);
        CHECK(connection.send(file.path, name).status == PH_REJECTED);
    }
    CHECK(connection.send(file.path, std::string(300, 'a')).status == PH_REJECTED);
    CHECK(mock.record()["requests"].empty());
}
