@testable import BambuPrinters
import CryptoKit
import Foundation
import Network
import SlicerEngine
import Synchronization
import Testing

extension Data {
    var sha256: String { SHA256.hash(data: self).map { String(format: "%02x", $0) }.joined() }
}

/// Who is at the other end, and what happens when it is not the right printer.
@Suite(.serialized) struct ConnectionTests {
    @Test(arguments: [("X1C", "Bambu Lab X1 Carbon"), ("P1S", "Bambu Lab P1S"), ("H2D", "Bambu Lab H2D")])
    func aPrinterTellsWhoItIs(option: String, model: String) async throws {
        let mock = try MockPrinter("--model", option)
        let identity = try await mock.connect().identify()
        #expect(identity == PrinterIdentity(model: model, serialNumber: mock.serial, firmware: "01.08.02.00"))
        #expect(try mock.record().problems == [])
    }

    /// A P2S does not answer when it is offered TLS 1.3.
    @Test func everyConnectionOffersTheVersionThatAllPrintersKnow() async throws {
        let greeted = try GreetedServer()
        var limits = MockPrinter.limits
        limits.connect = .milliseconds(500)
        let port = try await greeted.port()
        let printer = Printer(name: "P2S", link: .bambuLAN, address: "127.0.0.1", serialNumber: "1", certificate: "00")
        let target = BambuTarget(printer, PrinterSecret(MockPrinter.code), BambuPorts(messages: port, files: port, pictures: port, video: port), limits)
        #expect(await failure { _ = try await BambuChannel.open(target) } != nil)
        #expect(await failure { _ = try await FTPSClient.open(target) } != nil)
        #expect(await failure { _ = try await JPEGStream.open(target) } != nil)
        #expect(await failure { _ = try await RTSPStream.open(target) } != nil)
        #expect(greeted.versions == Array(repeating: [0x0303], count: 4))
    }

    @Test func aCertificateIsNeverAcceptedSilently() async throws {
        let mock = try MockPrinter()
        var printer = mock.printer
        printer.certificate = nil
        let unknown = await failure { _ = try await mock.connect(as: printer).identify() }
        #expect(unknown?.kind == .untrustedCertificate(fingerprint: mock.fingerprint))
        let file = try SampleFile.make()
        #expect(await failure { try await mock.connect(as: printer).send(file.url, as: "cube", options: .init()) { _ in } }?.kind == .untrustedCertificate(fingerprint: mock.fingerprint))
        // The access code has not left this device.
        #expect(try mock.record().counts["logins"] == 0)

        printer.certificate = mock.fingerprint.lowercased().replacing(":", with: "")
        _ = try await mock.connect(as: printer).identify()
        #expect(try mock.record().counts["logins"] == 1)
    }

    @Test func aChangedCertificateIsRefused() async throws {
        let mock = try MockPrinter()
        _ = try await mock.connect().identify()
        let new = try mock.changeCertificate()
        #expect(new != mock.fingerprint)
        let changed = await failure { _ = try await mock.connect().identify() }
        #expect(changed?.kind == .untrustedCertificate(fingerprint: new))
        #expect(changed?.message.contains("another certificate") == true)
        #expect(try mock.record().counts["logins"] == 1)
    }

    /// The system takes up an earlier TLS session without asking whether its certificate is fine.
    @Test func resumedSessionsAreCheckedToo() async throws {
        let mock = try MockPrinter()
        let target = BambuTarget(mock.printer, PrinterSecret(MockPrinter.code), mock.ports, MockPrinter.limits)
        let port = target.endpoint(mock.ports.files)
        func open(_ confirmed: String?) async throws(PrinterError) -> SecureStream {
            try await SecureStream.open(port, confirmed: confirmed, limit: target.limits.connect)
        }
        let first = try await open(mock.fingerprint)
        _ = try await first.read()
        let error = await failure { _ = try await open(nil) }
        #expect(error?.kind == .untrustedCertificate(fingerprint: mock.fingerprint))
        // Otherwise this would test nothing.
        #expect(try mock.record().counts["resumed"] == 1)
        first.cancel()
    }

    /// The port for files checks it too, here with a certificate that changes between the two connections.
    @Test func bothConnectionsCheckTheCertificate() async throws {
        let mock = try MockPrinter()
        let other = try mock.changeCertificate()
        let target = BambuTarget(mock.printer, PrinterSecret(MockPrinter.code), mock.ports, MockPrinter.limits)
        #expect(await failure { _ = try await FTPSClient.open(target) }?.kind == .untrustedCertificate(fingerprint: other))
        #expect(try mock.record().counts["ftp_logins"] == 0)
    }

    @Test func aWrongAccessCode() async throws {
        let mock = try MockPrinter()
        let error = await failure { _ = try await mock.connect(code: "00000000").identify() }
        #expect(error?.kind == .wrongCredentials)
        #expect(error?.message.contains("00000000") == false)
    }

    /// As it comes from the clipboard. A line break would also end a command of FTP early.
    @Test func spacesInTheAccessCode() async throws {
        let mock = try MockPrinter()
        let connection = mock.connect(code: " 8172 6354\r\n")
        _ = try await connection.identify()
        let file = try SampleFile.make()
        try await connection.send(file.url, as: "cube", options: .init()) { _ in }
    }

    @Test func nobodyThere() async throws {
        let mock = try MockPrinter()
        var printer = mock.printer
        // A port on which nothing listens.
        printer.address = "127.0.0.1:1"
        #expect(await failure { _ = try await mock.connect(as: printer).identify() }?.kind == .unreachable)
    }

    @Test func aPrinterThatNeverAnswers() async throws {
        let mock = try MockPrinter("--fault", "silent")
        var limits = MockPrinter.limits
        limits.connect = .milliseconds(500)
        #expect(await failure { _ = try await mock.connect(limits: limits).identify() }?.kind == .unreachable)

        let mute = try MockPrinter("--fault", "mute")
        limits.firstReport = .milliseconds(500)
        let error = await failure { _ = try await mute.connect(limits: limits).identify() }
        #expect(error?.kind == .rejected)
        #expect(error?.message.contains("does not tell its state") == true)
    }

    @Test func aWrongSerialNumberIsNamed() async throws {
        let mock = try MockPrinter()
        var printer = mock.printer
        printer.serialNumber = "01P00A000000000"
        var limits = MockPrinter.limits
        limits.firstReport = .milliseconds(500)
        #expect(await failure { _ = try await mock.connect(as: printer, limits: limits).identify() }?.message.contains("serial number") == true)
    }

    /// The certificate has it too.
    @Test func theSerialNumberMayBeMissing() async throws {
        let mock = try MockPrinter()
        var printer = mock.printer
        printer.serialNumber = ""
        #expect(try await mock.connect(as: printer).identify().serialNumber == mock.serial)
    }

    @Test func somethingElseAtTheAddress() async throws {
        let mock = try MockPrinter()
        var printer = mock.printer
        // The same certificate, but another protocol. Its greeting looks like the beginning of a message.
        printer.address = "127.0.0.1:\(mock.ports.files)"
        var limits = MockPrinter.limits
        limits.answer = .milliseconds(500)
        #expect(await failure { _ = try await mock.connect(as: printer, limits: limits).identify() }?.kind == .interrupted)
    }

    @Test func developerModeIsOff() async throws {
        let mock = try MockPrinter("--fault", "developer-mode-off", "--tick", "0.2")
        let connection = mock.connect()
        #expect(await failure { _ = try await connection.identify() }?.kind == .notAllowed)
        var options = PrintOptions()
        options.startsPrinting = true
        let file = try SampleFile.make()
        #expect(await failure { try await connection.send(file.url, as: "cube", options: options) { _ in } }?.kind == .notAllowed)
        #expect(try mock.record().uploads.isEmpty)
        // It still tells its state.
        for await state in await connection.states() where state.activity == .idle { break }
    }

    @Test func cancellingAnAttemptEndsItSoon() async throws {
        let mock = try MockPrinter("--fault", "silent")
        let connection = mock.connect()
        // Somebody else waits for the same connection, and goes on waiting.
        let other = Task { for await _ in await connection.states() {} }
        defer { other.cancel() }
        let task = Task { await failure { _ = try await connection.identify() } }
        try await Task.sleep(for: .milliseconds(200))
        let start = ContinuousClock.now
        task.cancel()
        #expect(await task.value?.kind == .canceled)
        #expect(start.duration(to: .now) < .seconds(1))
    }
}

/// Reads how TLS connections begin, and does not answer.
private final class GreetedServer: Sendable {
    private let listener: NWListener
    private let seen = Mutex<[[Int]]>([])

    init() throws {
        listener = try NWListener(using: .tcp, on: .any)
        listener.newConnectionHandler = { [weak self] connection in
            connection.start(queue: .global())
            connection.receive(minimumIncompleteLength: 100, maximumLength: 16384) { [weak self] data, _, _, _ in
                self?.seen.withLock { $0.append(data.map { Self.versions([UInt8]($0)) } ?? []) }
                // Kept until the other side hangs up.
                connection.receive(minimumIncompleteLength: 1, maximumLength: 1) { _, _, _, _ in connection.cancel() }
            }
        }
        listener.start(queue: .global())
    }

    deinit { listener.cancel() }

    func port() async throws -> UInt16 {
        for _ in 0..<100 where (listener.port?.rawValue ?? 0) == 0 { try await Task.sleep(for: .milliseconds(20)) }
        return try #require(listener.port?.rawValue)
    }

    /// What each connection offered, in the order they came. 0x0303 is TLS 1.2.
    var versions: [[Int]] { seen.withLock { $0 } }

    /// The versions in a ClientHello, RFC 8446, 4.1.2.
    private static func versions(_ bytes: [UInt8]) -> [Int] {
        func number(_ at: Int, _ count: Int) -> Int { at + count <= bytes.count ? bytes[at..<at + count].reduce(0) { $0 << 8 | Int($1) } : 0 }
        guard number(0, 1) == 22, number(5, 1) == 1 else { return [] }
        let highest = number(9, 2)
        var at = 43
        at += 1 + number(at, 1) // the session
        at += 2 + number(at, 2) // the ciphers
        at += 1 + number(at, 1) // the compression
        at += 2
        while at + 4 <= bytes.count {
            let kind = number(at, 2), length = number(at + 2, 2)
            // Each one has two bytes, and some are only there to keep servers flexible: 0x?A?A.
            if kind == 43 { return stride(from: at + 5, to: at + 4 + length, by: 2).map { number($0, 2) }.filter { $0 & 0x0F0F != 0x0A0A } }
            at += 4 + length
        }
        return [highest]
    }
}
