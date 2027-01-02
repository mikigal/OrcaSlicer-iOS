import Foundation
import Testing
@testable import SlicerEngine

/// The connection as the app uses it, against the mock hosts in ios/Printers/mock/hosts. What each host does is tested in C++,
/// in ios/Printers/Hosts/tests.
struct HostConnectionTests {
    private let secret = PrinterSecret("s3cr3t")
    private let key = ["key": "s3cr3t"]

    private let folder = TestFolder()

    private func file(_ size: Int = 200_000) throws -> URL {
        let url = folder.url.appending(path: "\(UUID().uuidString).gcode")
        try Data(repeating: 65, count: size).write(to: url)
        return url
    }

    private func kind(_ body: () async throws(PrinterError) -> Void) async -> PrinterError.Kind? {
        do throws(PrinterError) { try await body(); return nil } catch {
            #expect(!error.message.isEmpty && !error.message.contains("s3cr3t"))
            return error.kind
        }
    }

    private func printing(_ body: (inout PrintOptions) -> Void = { _ in }) -> PrintOptions {
        var options = PrintOptions()
        options.startsPrinting = true
        body(&options)
        return options
    }

    @Test func everyLinkButBambuIsKnown() async throws {
        for link in PrinterLink.allCases {
            let handle = Result { () throws(PrinterError) in
                try HostHandle(Printer(name: "", link: link, address: "127.0.0.1", serialNumber: "1", user: "a"), secret, test: nil)
            }
            #expect((try? handle.get()) != nil || link == .bambuLAN, "\(link)")
        }
        let bambu = HostPrinterService().connection(to: Printer(name: "", link: .bambuLAN, address: "127.0.0.1"), secret: secret)
        #expect(await kind { () throws(PrinterError) in _ = try await bambu.identify() } == .rejected)
    }

    @Test func aFileGoesThroughAndStarts() async throws {
        let mock = try MockHost("octoprint", key), connection = mock.connection(secret)
        #expect(try await connection.identify() == PrinterIdentity(model: nil, serialNumber: nil, firmware: "OctoPrint 1.10.2"))

        let seen = Seen()
        try await connection.send(try file(), as: "Käse #1", options: PrintOptions()) { seen.add($0) }
        #expect(seen.values.last == 1 && seen.values == seen.values.sorted())
        #expect(try mock.record().files["Käse #1.gcode"]?.size == 200_000)
        #expect(try mock.record().started == nil)

        try await connection.send(try file(), as: "cube", options: printing()) { _ in }
        #expect(try mock.record().started == "cube.gcode")
        #expect(try mock.record().problems == [])
    }

    @Test func problemsHaveTheirKinds() async throws {
        let file = try file()
        func sending(_ mock: MockHost, _ secret: PrinterSecret) async -> PrinterError.Kind? {
            await kind { () throws(PrinterError) in try await mock.connection(secret).send(file, as: "cube", options: printing()) { _ in } }
        }
        let mock = try MockHost("octoprint", key)
        #expect(await sending(mock, PrinterSecret("other")) == .wrongCredentials)
        #expect(await kind { () throws(PrinterError) in _ = try await mock.connection(PrinterSecret("other")).identify() } == .wrongCredentials)
        #expect(await kind { () throws(PrinterError) in try await mock.connection(secret).pause() } == .notAllowed)
        #expect(await kind { () throws(PrinterError) in try await mock.connection(secret).send(file, as: "a/b", options: PrintOptions()) { _ in } } == .rejected)
        #expect(await sending(try MockHost("octoprint", ["key": "s3cr3t", "full": true]), secret) == .storageFull)
        #expect(await sending(try MockHost("octoprint", ["key": "s3cr3t", "busy": "cube.gcode"]), secret) == .busy)
        #expect(await sending(try MockHost("octoprint", ["key": "s3cr3t", "cut": 100_000]), secret) == .interrupted)
        mock.stop()
        #expect(await sending(mock, secret) == .unreachable)
    }

    @Test func aServerWithSeveralPrinters() async throws {
        let mock = try MockHost("repetier", ["key": "s3cr3t", "printers": ["Delta", "Prusa"]]), file = try file()
        for unit in [nil, "", "Ender"] {
            #expect(await kind { () throws(PrinterError) in _ = try await mock.connection(secret, unit: unit).identify() } == .rejected)
        }
        try await mock.connection(secret, unit: "Prusa").send(file, as: "cube", options: PrintOptions()) { _ in }
        #expect(try mock.record().requests.last?.path == "/printer/model/Prusa")
        #expect(try mock.record().files["cube.gcode"]?.size == 200_000)
    }

    @Test func thePrintersOfAServerAreListed() async throws {
        let printers: [[String: Any]] = [["slug": "Delta", "name": "Żółta drukarka", "online": 1], ["slug": "b", "name": "プリンター", "online": 0], ["slug": "c"]]
        let mock = try MockHost("repetier", ["key": "s3cr3t", "printers": printers])
        let units = try await mock.service.units(of: mock.printer(), secret: secret)
        #expect(units == [.init(id: "Delta", name: "Żółta drukarka", isOnline: true), .init(id: "b", name: "プリンター", isOnline: false), .init(id: "c", name: "c", isOnline: nil)])
        _ = try await mock.connection(secret, unit: units[1].id).identify()

        #expect(await kind { () throws(PrinterError) in _ = try await mock.service.units(of: mock.printer(), secret: PrinterSecret("other")) } == .wrongCredentials)
        try mock.set(["printers": [String]()])
        #expect(try await mock.service.units(of: mock.printer(), secret: secret) == [])
        let other = try MockHost("octoprint", key)
        #expect(await kind { () throws(PrinterError) in _ = try await other.service.units(of: other.printer(), secret: secret) } == .notAllowed)
        mock.stop()
        #expect(await kind { () throws(PrinterError) in _ = try await mock.service.units(of: mock.printer(), secret: secret) } == .unreachable)
    }

    @Test func aPersonAllowsTheAccess() async throws {
        let mock = try MockHost("ultimaker", ["person": "allows", "after": 2]), asked = Seen()
        let outcome = try await mock.service.pair(with: mock.printer(), application: "Plater", user: "Mikołaj’s iPhone") { asked.add(1) }
        guard case .allowed(let user, let secret) = outcome else { Issue.record("\(outcome)"); return }
        #expect(asked.values == [1])
        #expect(user.count == 32 && secret.value.count == 64)
        #expect(!"\(outcome)".contains(secret.value) && !String(reflecting: outcome).contains(secret.value))

        // As the form goes on: the same printer with what it got.
        var printer = mock.printer()
        printer.user = user
        #expect(try await mock.service.connection(to: printer, secret: secret).identify().model == "Ultimaker S5")
        #expect(try mock.record().problems == [])
    }

    @Test func aPersonDoesNotAllowTheAccess() async throws {
        let refusing = try MockHost("ultimaker", ["person": "refuses"]), alone = try MockHost("ultimaker"), asked = Seen()
        guard case .refused(let why) = try await refusing.service.pair(with: refusing.printer(), application: "Plater", user: "iPhone", asked: { asked.add(1) }) else { Issue.record(); return }
        #expect(why.contains("refused"))
        guard case .noAnswer(let why) = try await alone.service.pair(with: alone.printer(), application: "Plater", user: "iPhone", asked: { asked.add(2) }) else { Issue.record(); return }
        #expect(why.contains("in time"))
        #expect(asked.values == [1, 2])
    }

    @Test func thePrinterCannotBeAsked() async throws {
        func pairing(_ mock: MockHost, _ application: String = "Plater") async -> PrinterError.Kind? {
            await kind { () throws(PrinterError) in _ = try await mock.service.pair(with: mock.printer(), application: application, user: "iPhone") { Issue.record("nobody was asked") } }
        }
        let mock = try MockHost("ultimaker")
        #expect(await pairing(mock, "") == .rejected)
        #expect(await pairing(try MockHost("ultimaker", ["variant": "Ultimaker S7"])) == .rejected)
        #expect(await pairing(try MockHost("octoprint")) == .notAllowed)
        mock.stop()
        #expect(await pairing(mock) == .unreachable)
    }

    @Test(.timeLimit(.minutes(1))) func cancellingTheTaskStopsWaitingForAPerson() async throws {
        let mock = try MockHost("ultimaker"), asked = Seen(), service = HostPrinterService(), printer = mock.printer()
        let task = Task { await kind { () throws(PrinterError) in _ = try await service.pair(with: printer, application: "Plater", user: "iPhone") { asked.add(1) } } }
        while asked.values.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        let clock = ContinuousClock(), start = clock.now
        task.cancel()
        #expect(await task.value == .canceled)
        #expect(clock.now - start < .seconds(1))
    }

    @Test func aCertificateIsConfirmedOnce() async throws {
        let mock = try MockHost("octoprint", ["key": "s3cr3t", "tls": true])
        let fingerprint = try #require(mock.fingerprint)
        #expect(await kind { () throws(PrinterError) in _ = try await mock.connection(secret).identify() } == .untrustedCertificate(fingerprint: fingerprint))
        #expect(try mock.record().requests.isEmpty)
        #expect(try await mock.connection(secret, certificate: fingerprint).identify().firmware == "OctoPrint 1.10.2")
    }

    @Test func cancellingTheTaskStopsSending() async throws {
        let mock = try MockHost("octoprint", ["key": "s3cr3t", "slow": 0.02]), connection = mock.connection(secret)
        let file = try file(20_000_000), begun = Seen()
        let task = Task { await kind { () throws(PrinterError) in try await connection.send(file, as: "cube", options: printing()) { begun.add($0) } } }
        while begun.values.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        let clock = ContinuousClock(), start = clock.now
        task.cancel()
        #expect(await task.value == .canceled)
        #expect(clock.now - start < .seconds(1))
        try await Task.sleep(for: .milliseconds(200))
        #expect(try mock.record().files.isEmpty && mock.record().started == nil)

        // Cancelled before it started.
        let late = Task {
            while !Task.isCancelled { await Task.yield() }
            return await kind { () throws(PrinterError) in _ = try await connection.identify() }
        }
        late.cancel()
        #expect(await late.value == .canceled)
    }

    @Test(.timeLimit(.minutes(1))) func moonrakerTellsItsState() async throws {
        let mock = try MockHost("moonraker", key), connection = mock.connection(secret)
        var seen: [PrinterState.Activity] = []
        for await state in await connection.states() {
            guard seen.last != state.activity else { continue }
            seen.append(state.activity)
            switch seen.count {
            case 2: // idle
                #expect(state.bed == .init(current: 60.1, target: 60) && state.chamber == .init(current: 35.5, target: 0))
                try await connection.send(try file(), as: "cube", options: printing()) { _ in }
            case 3:
                #expect(state.job == "cube.gcode" && state.progress == 0.25)
                try await connection.pause()
            case 4: try await connection.resume()
            case 5: try mock.set(["klippy": "disconnected"])
            case 6: try mock.set(["klippy": "ready", "key": "changed"])
            case 7: try mock.set(["key": "s3cr3t"])
            case 8: try await connection.stop()
            default: break
            }
            if seen.count == 9 { break }
        }
        func name(_ activity: PrinterState.Activity) -> Substring { "\(activity)".prefix { $0 != "(" } }
        #expect(seen.map(name) == ["connecting", "idle", "printing", "paused", "printing", "offline", "offline", "printing", "idle"])
        #expect(try mock.record().problems == [])

        // Nobody listens any more, so nobody asks.
        try await Task.sleep(for: .milliseconds(300))
        let count = try mock.record().requests.count
        try await Task.sleep(for: .milliseconds(300))
        #expect(try mock.record().requests.count == count)
    }

    @Test(.timeLimit(.minutes(1))) func aPrinterComesBack() async throws {
        let mock = try MockHost("moonraker")
        let printer = Printer(name: "", link: .moonraker, address: mock.address)
        try mock.set(["redirect": "http://printer.invalid/"])
        var seen = 0
        for await state in await HostPrinterService(interval: .milliseconds(20), test: nil).connection(to: printer, secret: PrinterSecret("")).states() {
            if case .offline(let why) = state.activity {
                #expect(why.contains("printer.invalid"))
                seen += 1
                try await Task.sleep(for: .milliseconds(300))
                try mock.set(["redirect": ""])
            }
            if state.activity == .idle { break }
        }
        #expect(seen == 1)
    }
}

/// Is gone after the test.
private final class TestFolder: Sendable {
    let url = FileManager.default.temporaryDirectory.appending(path: "HostConnectionTests-\(UUID().uuidString)")
    init() { try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: url) }
}

/// Collects values from any thread.
private final class Seen: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [Double] = []
    var values: [Double] { lock.withLock { all } }
    func add(_ value: Double) { lock.withLock { all.append(value) } }
}

/// A process with one mock host; see ios/Printers/mock/hosts/mock.py.
private final class MockHost {
    struct Record: Decodable {
        struct File: Decodable { let size: Int, sha256: String }
        struct Request: Decodable { let path: String }
        let files: [String: File], started: String?, problems: [String], requests: [Request]
    }
    private struct Description: Decodable { let port: Int, fingerprint: String? }

    private let process = Process(), input = Pipe(), output = Pipe()
    private let link: PrinterLink
    private var rest = Data()
    private(set) var address = ""
    private(set) var fingerprint: String?

    init(_ kind: String, _ options: [String: Any] = [:]) throws {
        link = PrinterLink(rawValue: kind)!
        let script = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../mock/hosts/mock.py").standardizedFileURL
        process.executableURL = URL(filePath: "/usr/bin/env")
        process.arguments = ["python3", "-B", script.path, kind, String(decoding: try JSONSerialization.data(withJSONObject: options), as: UTF8.self)]
        process.standardInput = input
        process.standardOutput = output
        try process.run()
        let description = try JSONDecoder().decode(Description.self, from: line())
        address = "127.0.0.1:\(description.port)"
        fingerprint = description.fingerprint
    }

    deinit { stop() }

    /// Nobody answers from now on.
    func stop() {
        guard process.isRunning else { return }
        try? input.fileHandleForWriting.close()
        process.waitUntilExit()
    }

    /// Waits two seconds for a person, and not five minutes.
    let service = HostPrinterService(interval: .milliseconds(20), test: "approval=2")

    func printer(certificate: String? = nil, unit: String? = nil) -> Printer {
        Printer(name: "Test", link: link, address: fingerprint == nil ? address : "https://" + address, certificate: certificate, unit: unit)
    }

    func connection(_ secret: PrinterSecret, certificate: String? = nil, unit: String? = nil) -> any PrinterConnection {
        service.connection(to: printer(certificate: certificate, unit: unit), secret: secret)
    }

    func record() throws -> Record { try JSONDecoder().decode(Record.self, from: command("record")) }

    func set(_ options: [String: Any]) throws {
        _ = try command("set " + String(decoding: try JSONSerialization.data(withJSONObject: options), as: UTF8.self))
    }

    private func command(_ text: String) throws -> Data {
        try input.fileHandleForWriting.write(contentsOf: Data((text + "\n").utf8))
        return line()
    }

    private func line() -> Data {
        while true {
            if let end = rest.firstIndex(of: 10) {
                defer { rest = Data(rest[(end + 1)...]) }
                return Data(rest[..<end])
            }
            let more = output.fileHandleForReading.availableData
            if more.isEmpty { return rest }
            rest += more
        }
    }
}
