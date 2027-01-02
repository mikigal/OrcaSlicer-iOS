import Foundation
@testable import PrinterFinder
import SlicerEngine
import Testing

/// What services say about themselves, without a network.
struct AnnouncementTests {
    /// As it is in the list when the service is at "device.local", port 5000.
    private func found(_ type: BonjourType, _ name: String, _ record: [String: String] = [:], host: String = "device.local.", port: UInt16 = 5000) -> FoundPrinter? {
        BonjourService(type: type, name: name, record: record).printer?.announcement(service: name, host: host, port: port)?.printer
    }

    @Test func servicesOfPrinters() {
        let moonraker = found(.moonraker, "Moonraker @ voron", ["route_prefix": ""])
        #expect(moonraker == FoundPrinter(id: "device.local:5000", name: "voron", link: .moonraker, address: "device.local:5000"))
        #expect(found(.octoprint, "OctoPrint instance \"My Ender\"", ["path": "/", "model": "Ender 3", "vendor": "Creality"])
            == FoundPrinter(id: "device.local:5000", name: "My Ender", link: .octoprint, address: "device.local:5000", model: "Creality Ender 3"))
        #expect(found(.octoprint, "OctoPrint instance on octopi")?.name == "octopi")
        #expect(found(.octoprint, "OctoPrint instance \"My Ender\" (2)")?.name == "My Ender (2)")
        #expect(found(.octoprint, "OctoPrint instance \"a \"b\" c\"")?.name == "a \"b\" c")
        #expect(found(.octoprint, "Workshop", ["model": "Prusa MK3", "vendor": "prusa"])?.model == "Prusa MK3")
        #expect(found(.octoprint, "Workshop", ["model": "MK3"])?.model == "MK3")
        #expect(found(.octoprint, "Workshop", ["vendor": "Prusa"])?.model == nil)
        #expect(found(.ultimaker, "ultimakersystem-ccbdd3000000", ["type": "printer", "name": "Left one"])
            == FoundPrinter(id: "device.local:5000", name: "Left one", link: .ultimaker, address: "device.local:5000"))
        #expect(found(.ultimaker, "ultimakersystem-ccbdd3000000", ["type": "printer"])?.name == "ultimakersystem-ccbdd3000000")
        #expect(found(.http, "Kossel", ["product": "DuetWiFi", "version": "3.4"])
            == FoundPrinter(id: "device.local:5000", name: "Kossel", link: .duet, address: "device.local:5000", model: "DuetWiFi"))
        #expect(found(.http, "Kossel", ["product": "RepRapFirmware for Duet 3 Mini 5+"])?.model == "Duet 3 Mini 5+")
    }

    @Test func prusaLinkInItsThreeWays() {
        for type in [BonjourType.prusalink, .octoprint, .http] {
            #expect(found(type, "PrusaLink at prusa", ["path": "/"]) == FoundPrinter(id: "device.local:5000", name: "prusa", link: .prusalink, address: "device.local:5000"))
        }
        // The firmware gives only its name in the network.
        #expect(found(.prusalink, "prusa-mk4", port: 80) == FoundPrinter(id: "device.local:80", name: "prusa-mk4", link: .prusalink, address: "device.local"))
        // A person has chosen this name.
        #expect(found(.octoprint, "OctoPrint instance \"PrusaLink at home\"")?.link == .octoprint)
    }

    @Test func otherDevicesAreLeftOut() {
        #expect(found(.http, "Office printer") == nil)
        #expect(found(.http, "Office printer", ["product": "LaserJet"]) == nil)
        #expect(found(.http, "OctoPrint instance on octopi", ["path": "/"]) == nil)
        #expect(found(.http, "OctoPrint instance \"PrusaLink\"", ["path": "/"]) == nil)
        #expect(found(.ultimaker, "ultimakersystem", ["type": "other"]) == nil)
        #expect(found(.ultimaker, "ultimakersystem") == nil)
        #expect(found(.octoprint, "SL1", ["model": "SL1"]) == nil)
    }

    @Test func addresses() {
        func address(_ host: String, _ port: UInt16, _ path: String? = nil) -> String? { found(.octoprint, "x", path.map { ["path": $0] } ?? [:], host: host, port: port)?.address }
        #expect(address("octopi.local.", 80) == "octopi.local")
        #expect(address("octopi.local", 80, "/") == "octopi.local")
        #expect(address("octopi.local.", 5000, "/octoprint/") == "octopi.local:5000/octoprint")
        #expect(address("octopi.local.", 80, "one/two") == "octopi.local/one/two")
        #expect(address("octopi.local.", 443, "/x") == "https://octopi.local/x")
        #expect(address("my_pi-2.fritz.box.", 7125) == "my_pi-2.fritz.box:7125")
        #expect(address("octopi.local.", 0) == nil)
        // The prefix of Moonraker is its path.
        #expect(found(.moonraker, "Moonraker @ a", ["route_prefix": "/left"], port: 7125)?.address == "device.local:7125/left")
        for host in ["", ".", "..", "a..local.", "a b.local.", "a\\032b.local.", "user@host.local.", "a:80.local.", "a/b.local.", "pi%41.local.", "drücker.local.", "x?.local.",
                     "localhost.", "a.localhost.", "127.0.0.1.", "192.168.1.5", "2130706433.", "0x7f.1.", "[::1].", String(repeating: "a", count: 64) + ".local.",
                     String(repeating: "a.", count: 126) + "ab"] {
            #expect(address(host, 80) == nil, "\(host)")
        }
        for path in ["/a b", "/../x", "/./x", "/a?b", "/a#b", "/a%2e", "/a@b", "/a\\b", "/ü", "/a\nb", "/" + String(repeating: "a", count: 100)] {
            #expect(address("octopi.local.", 80, path) == nil, "\(path)")
        }
    }

    @Test func textFromTheNetwork() {
        #expect(NetworkText.shown("Drucker im Büro 🖨️") == "Drucker im Büro 🖨️")
        #expect(NetworkText.shown("one\r\n\ttwo\u{0}\u{1B}[31m  three ") == "one two [31m three")
        // The direction of writing, and characters nobody sees.
        #expect(NetworkText.shown("a\u{202E}b\u{2066}c\u{200B}d\u{FEFF}\u{E000}") == "abcd")
        #expect(NetworkText.shown(" \u{200B}\n ") == nil)
        #expect(NetworkText.shown("") == nil)
        #expect(NetworkText.shown(nil) == nil)
        #expect(NetworkText.shown(String(repeating: "x", count: 500)) == String(repeating: "x", count: 60))
        // One character for a person, and very many for the screen.
        #expect(NetworkText.shown("x" + String(repeating: "\u{301}", count: 500))?.unicodeScalars.count == 60)
        #expect(found(.moonraker, "Moonraker @ a\nb\u{202E}c")?.name == "a bc")
        #expect(found(.moonraker, "\u{200B}")?.name == "device.local")
        #expect(found(.octoprint, "x", ["model": "\u{202E}A\nB", "vendor": String(repeating: "v", count: 200)])?.model?.count == 60)
    }

    // MARK: The list

    private func announcement(_ type: BonjourType, _ name: String, _ record: [String: String] = [:], host: String = "device.local.", port: UInt16 = 80) throws -> Announcement {
        try #require(BonjourService(type: type, name: name, record: record).printer?.announcement(service: name, host: host, port: port))
    }

    @Test func onePrinterFoundInSeveralWaysIsOneEntry() throws {
        let three = try [announcement(.http, "PrusaLink at prusa"), announcement(.octoprint, "PrusaLink at prusa", ["path": "/"]), announcement(.prusalink, "PrusaLink at prusa")]
        for order in [[0, 1, 2], [2, 1, 0], [1, 2, 0]] {
            let printers = PrinterSearchResults(order.map { SearchReport(announcements: [three[$0]]) }).printers
            #expect(printers.map(\.link) == [.prusalink])
            #expect(printers.map(\.id) == ["device.local:80"])
        }
        // The firmware of an older printer, which looks like an OctoPrint alone. It is the same entry with a better description.
        let other = try announcement(.octoprint, "prusa-mini"), better = try announcement(.prusalink, "prusa-mini")
        #expect(PrinterSearchResults([SearchReport(announcements: [other])]).printers.map(\.id) == PrinterSearchResults([SearchReport(announcements: [other, better])]).printers.map(\.id))
        #expect(PrinterSearchResults([SearchReport(announcements: [other, better])]).printers.map(\.link) == [.prusalink])
        // Another port, or the name of the device in other letters.
        #expect(try PrinterSearchResults([SearchReport(announcements: [three[2], announcement(.http, "PrusaLink at prusa", port: 8080)])]).printers.map(\.address) == ["device.local"])
        #expect(try PrinterSearchResults([SearchReport(announcements: [three[2], announcement(.http, "another name", ["product": "Duet"], host: "DEVICE.local.")])]).printers.count == 1)
    }

    @Test func severalPrintersStaySeveral() throws {
        // Two behind one web server, one more program on the same device, and the same name on another device.
        let all = try [announcement(.octoprint, "a", ["path": "/one"]), announcement(.octoprint, "b", ["path": "/two"]), announcement(.moonraker, "a", port: 7125),
                       announcement(.octoprint, "a", host: "other.local.")]
        let printers = PrinterSearchResults([SearchReport(announcements: all)]).printers
        #expect(Set(printers.map(\.address)) == ["device.local/two", "device.local/one", "other.local", "device.local:7125"])
        #expect(Set(printers.map(\.id)).count == printers.count)
    }

    @Test func theListHasAnOrder() {
        func printer(_ id: String, _ name: String) -> Announcement { Announcement(printer: FoundPrinter(id: id, name: name, link: .duet, address: id), marks: [id]) }
        let reports = [SearchReport(announcements: [printer("4", "Printer 10"), printer("2", "printer 9")]), SearchReport(announcements: [printer("3", "Alpha"), printer("1", "Alpha")])]
        #expect(PrinterSearchResults(reports).printers.map(\.id) == ["1", "3", "2", "4"])
        #expect(PrinterSearchResults(reports.reversed()) == PrinterSearchResults(reports))
    }

    @Test func problemsAreToldOnce() {
        func problems(_ all: PrinterSearchProblem?...) -> [PrinterSearchProblem] { PrinterSearchResults(all.map { SearchReport(problem: $0) }).problems }
        #expect(problems(nil, nil).isEmpty)
        #expect(problems(.bonjourFailed, nil, .bonjourFailed) == [.bonjourFailed])
        #expect(problems(.bambuNotPossible, .bonjourFailed, .localNetworkDenied, .bambuFailed, .localNetworkDenied) == [.localNetworkDenied, .bambuNotPossible])
        #expect(problems(.bambuFailed, .bonjourFailed) == [.bonjourFailed, .bambuFailed])
    }
}
