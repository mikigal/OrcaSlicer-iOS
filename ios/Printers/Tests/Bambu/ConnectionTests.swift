@testable import BambuPrinters
import CryptoKit
import Foundation
import SlicerEngine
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
            try await SecureStream.open(port, confirmed: confirmed, newest: .TLSv12, limit: target.limits.connect)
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
