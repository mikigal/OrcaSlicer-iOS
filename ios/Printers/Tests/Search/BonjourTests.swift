import Darwin
import Foundation
import Network
@testable import PrinterFinder
import SlicerEngine
import Testing
import dnssd

/// Announces services as printers do, but on the loopback interface of this Mac only. They are gone with this object.
final class PretendedServices {
    struct Failure: Error { let code: DNSServiceErrorType }

    /// In the name of everything that this test announces. The search ignores whatever does not have it.
    let mark = "test" + UUID().uuidString.prefix(8)
    private var references: [String: DNSServiceRef] = [:]

    /// The name in the network of the device that is pretended.
    var host: String { mark + ".local" }

    var options: SearchOptions {
        var options = SearchOptions(hearsBambuLab: false)
        options.isOnlyThisDevice = true
        options.accepts = { [mark] in $0.contains(mark) }
        options.pause = .milliseconds(300)
        options.settles = .milliseconds(300)
        return options
    }

    func announce(_ type: BonjourType, _ name: String, _ record: [(String, String)] = [], host: String? = nil, port: UInt16) throws {
        precondition(name.contains(mark))
        withdraw(type, name)
        var data = Data()
        for (key, value) in record {
            let entry = Data("\(key)=\(value)".utf8)
            data += [UInt8(entry.count)] + entry
        }
        var reference: DNSServiceRef?
        let code = data.withUnsafeBytes {
            DNSServiceRegister(&reference, 0, if_nametoindex("lo0"), name, type.rawValue, "local.", host ?? self.host, port.bigEndian,
                               UInt16($0.count), $0.baseAddress, nil, nil)
        }
        guard code == kDNSServiceErr_NoError else { throw Failure(code: code) }
        references[type.rawValue + name] = reference
    }

    func withdraw(_ type: BonjourType, _ name: String) {
        if let reference = references.removeValue(forKey: type.rawValue + name) { DNSServiceRefDeallocate(reference) }
    }

    deinit { references.values.forEach { DNSServiceRefDeallocate($0) } }
}

/// With the Bonjour of this Mac.
@Suite(.timeLimit(.minutes(3)))
struct BonjourTests {
    @Test func findsPrintersAndForgetsThem() async throws {
        let services = PretendedServices(), mark = services.mark
        try services.announce(.moonraker, "Moonraker @ \(mark)", [("uuid", "1"), ("https_port", ""), ("version", "0.9"), ("route_prefix", "")], port: 7125)
        try services.announce(.octoprint, "OctoPrint instance \"Ünit \(mark)\"", [("path", "/"), ("version", "1.10"), ("model", "Ender 3"), ("vendor", "Creality")], port: 80)
        try services.announce(.ultimaker, "ultimakersystem-\(mark)", [("type", "printer"), ("name", "S5 \(mark)")], host: "s5-\(mark).local", port: 80)
        try services.announce(.http, "Duet \(mark)", [("product", "DuetWiFi"), ("version", "3.4")], host: "duet-\(mark).local", port: 80)
        // Not printers.
        try services.announce(.http, "Camera \(mark)", [("path", "/")], host: "camera-\(mark).local", port: 80)
        try services.announce(.ultimaker, "other-\(mark)", [("type", "other")], host: "other-\(mark).local", port: 80)

        let results = await PrinterSearch(services.options).results()
        let host = services.host, all: Set = ["\(host):7125", host, "s5-\(mark).local", "duet-\(mark).local"]
        let found = try #require(await wait(results) { Set($0.printers.map(\.address)) == all })
        #expect(found.printers.contains(FoundPrinter(id: "\(host):7125".lowercased(), name: mark, link: .moonraker, address: "\(host):7125")))
        #expect(found.printers.contains(FoundPrinter(id: "\(host):80".lowercased(), name: "Ünit \(mark)", link: .octoprint, address: host, model: "Creality Ender 3")))
        #expect(found.printers.contains(FoundPrinter(id: "s5-\(host):80".lowercased(), name: "S5 \(mark)", link: .ultimaker, address: "s5-\(host)")))
        #expect(found.printers.contains(FoundPrinter(id: "duet-\(host):80".lowercased(), name: "Duet \(mark)", link: .duet, address: "duet-\(host)", model: "DuetWiFi")))
        #expect(found.problems == [.bambuNotPossible])

        services.withdraw(.moonraker, "Moonraker @ \(mark)")
        await wait(results) { Set($0.printers.map(\.address)) == all.subtracting(["\(host):7125"]) }
        // One that comes while the search runs.
        try services.announce(.prusalink, "mk4-\(mark)", host: "mk4-\(mark).local", port: 80)
        await wait(results) { $0.printers.contains { $0.link == .prusalink && $0.name == "mk4-\(mark)" && $0.address == "mk4-\(mark).local" } }
    }

    @Test func prusaLinkIsOneEntry() async throws {
        let services = PretendedServices(), name = "PrusaLink at \(services.mark)"
        try services.announce(.http, name, [("path", "/")], port: 8080)
        let results = await PrinterSearch(services.options).results()
        let first = try #require(await wait(results) { !$0.printers.isEmpty })
        #expect(first.printers.map(\.link) == [.prusalink])
        try services.announce(.octoprint, name, [("path", "/")], port: 8080)
        try services.announce(.prusalink, name, [("path", "/")], port: 8080)
        // Last, so that the others are there when this one is.
        try services.announce(.moonraker, "Moonraker @ last \(services.mark)", port: 7125)
        let all = try #require(await wait(results) { $0.printers.contains { $0.link == .moonraker } })
        #expect(all.printers.filter { $0.link != .moonraker } == first.printers)
    }

    @Test func aPrinterThatMovesOrChanges() async throws {
        let services = PretendedServices(), name = "OctoPrint instance on \(services.mark)", host = services.host
        try services.announce(.octoprint, name, [("path", "/")], port: 5000)
        let results = await PrinterSearch(services.options).results()
        await wait(results) { $0.printers.map(\.address) == ["\(host):5000"] }
        try services.announce(.octoprint, name, [("path", "/")], port: 5001)
        await wait(results) { $0.printers.map(\.address) == ["\(host):5001"] }
        try services.announce(.octoprint, name, [("path", "/printer")], port: 5001)
        await wait(results) { $0.printers.map(\.address) == ["\(host):5001/printer"] }
    }

    /// OctoPrint can announce the user and password of a proxy in front of it.
    @Test func neverKeepsAPassword() async throws {
        let services = PretendedServices()
        try services.announce(.octoprint, "OctoPrint instance on \(services.mark)", [("u", "somebody"), ("p", "opensesame"), ("path", "/"), ("U", "SOMEBODY"), ("P", "OPENSESAME")], port: 80)
        for await report in BonjourBrowser.reports(of: .octoprint, services.options) where !report.announcements.isEmpty {
            var text = ""
            dump(report, to: &text)
            #expect(text.contains(services.host) && !text.lowercased().contains("somebody") && !text.lowercased().contains("opensesame"))
            break
        }
        #expect(BonjourType.keys.isDisjoint(with: ["u", "p"]))
    }

    @Test func strangeServicesAreLeftOut() async throws {
        let services = PretendedServices(), mark = services.mark
        try services.announce(.moonraker, "this device \(mark)", host: "localhost", port: 7125)
        try services.announce(.moonraker, "a space \(mark)", host: "a b-\(mark).local", port: 7125)
        try services.announce(.moonraker, "a way out \(mark)", [("route_prefix", "/../x")], port: 7125)
        try services.announce(.moonraker, "a \u{202E}line\nbreak \(mark)", host: "good-\(mark).local", port: 7125)
        let browser = BonjourBrowser.reports(of: .moonraker, services.options)
        for await report in browser where !report.announcements.isEmpty {
            #expect(report.announcements.map(\.printer.name) == ["a line break \(mark)"])
            break
        }
    }

    @Test func tooManyPrinters() async throws {
        let services = PretendedServices(), mark = services.mark
        var options = services.options
        options.limit = 2
        for name in ["c", "a", "d", "b"] { try services.announce(.moonraker, "Moonraker @ \(name) \(mark)", host: "\(name)-\(mark).local", port: 7125) }
        let results = await PrinterSearch(options).results()
        await wait(results) { $0.printers.map(\.name) == ["a \(mark)", "b \(mark)"] }
        services.withdraw(.moonraker, "Moonraker @ a \(mark)")
        await wait(results) { $0.printers.map(\.name) == ["b \(mark)", "c \(mark)"] }
    }

    @Test func whereAServiceIs() async throws {
        let services = PretendedServices(), name = "Moonraker @ \(services.mark)", queue = DispatchQueue(label: "test")
        try services.announce(.moonraker, name, port: 7125)
        func answers(_ type: String) -> (BonjourQuestion, AsyncStream<BonjourQuestion.Answer?>) {
            let (stream, output) = AsyncStream.makeStream(of: BonjourQuestion.Answer?.self)
            let question = BonjourQuestion(name, type, "local.", isOnlyThisDevice: true, on: queue) { _, answer in output.yield(answer) }
            return (question, stream)
        }
        let (question, stream) = answers(BonjourType.moonraker.rawValue), (wrong, refusal) = answers("not a type")
        queue.sync {
            question.start()
            wrong.start()
        }
        let answer = await stream.first { _ in true }
        #expect(answer??.host == services.host + "." && answer??.port == 7125)
        let refused = await refusal.first { _ in true }
        #expect(refused != nil && refused! == nil)
        queue.sync {
            question.cancel()
            wrong.cancel()
        }
    }

    // MARK: Problems

    /// The system of a Mac does not refuse, so this pretends its answers.
    @Test func thePermission() async throws {
        let services = PretendedServices(), (stream, output) = AsyncStream.makeStream(of: SearchReport.self)
        var options = services.options
        options.pause = .seconds(3600)
        let browser = BonjourBrowser(.moonraker, options, output), denied = NWError.dns(DNSServiceErrorType(kDNSServiceErr_PolicyDenied))
        #expect(kDNSServiceErr_PolicyDenied == -65570)
        await browser.start()
        var reports = stream.makeAsyncIterator()
        await browser.browser(1, is: .waiting(denied))
        #expect(await reports.next() == SearchReport(problem: .localNetworkDenied))
        await browser.browser(1, is: .failed(.dns(DNSServiceErrorType(kDNSServiceErr_NoAuth))))
        #expect(await reports.next() == SearchReport(problem: .bonjourFailed))
        // An old browser has nothing to say.
        await browser.browser(0, is: .waiting(denied))
        // It is allowed now, and the same browser goes on.
        await browser.browser(1, is: .ready)
        #expect(await reports.next() == SearchReport())
        // It looks ready for a moment and is not.
        await browser.browser(1, is: .waiting(denied))
        #expect(await reports.next() == SearchReport(problem: .localNetworkDenied))
        await browser.browser(1, is: .ready)
        await browser.browser(1, is: .waiting(.posix(.ENETDOWN)))
        #expect(await reports.next() == SearchReport(problem: .bonjourFailed))
        try services.announce(.moonraker, "Moonraker @ \(services.mark)", port: 7125)
        // Whoever finds something is allowed to. Where the printer is comes a little later.
        #expect(await reports.next() == SearchReport())
        let last = await reports.next()
        #expect(last?.announcements.count == 1 && last?.problem == nil)
        await browser.stop()
    }

    @Test func aBrowserThatFailsStartsAgain() async throws {
        let services = PretendedServices(), (stream, output) = AsyncStream.makeStream(of: SearchReport.self)
        let browser = BonjourBrowser(.octoprint, services.options, output)
        await browser.start()
        await browser.browser(1, is: .failed(.dns(DNSServiceErrorType(kDNSServiceErr_PolicyDenied))))
        var reports = stream.makeAsyncIterator()
        #expect(await reports.next()?.problem == .localNetworkDenied)
        // Another browser, which is not refused.
        #expect(await reports.next()?.problem == nil)
        try services.announce(.octoprint, "OctoPrint instance on \(services.mark)", port: 80)
        while let report = await reports.next(), report.announcements.isEmpty { #expect(report.problem == nil) }
        // What an earlier browser has found may be gone.
        await browser.browser(2, is: .failed(.posix(.ENETDOWN)))
        while let report = await reports.next(), !report.announcements.isEmpty {}
        while let report = await reports.next(), report.announcements.isEmpty {}
        await browser.stop()
    }
}
