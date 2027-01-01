import Foundation
import Testing
@testable import SlicerEngine

struct MockPrinterTests {
    private let service = MockPrinterService(step: .milliseconds(1))
    private let code = PrinterSecret(MockPrinterService.accessCode)

    private func bambu(_ address: String = "192.168.0.20") -> Printer {
        Printer(name: "Test", link: .bambuLAN, address: address, serialNumber: "00M", certificate: MockPrinterService.fingerprint)
    }

    private func file() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).gcode")
        try "G28\n".write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private func kind(_ body: () async throws -> Void) async -> PrinterError.Kind? {
        do { try await body(); return nil } catch { return (error as? PrinterError)?.kind }
    }

    @Test func problemsHaveTheirKinds() async throws {
        var unknown = bambu()
        unknown.certificate = nil
        #expect(await kind { _ = try await service.connection(to: unknown, secret: code).identify() } == .untrustedCertificate(fingerprint: MockPrinterService.fingerprint))
        #expect(await kind { _ = try await service.connection(to: bambu(), secret: .init("0")).identify() } == .wrongCredentials)
        #expect(await kind { _ = try await service.connection(to: bambu("offline"), secret: code).identify() } == .unreachable)
        #expect(await kind { _ = try await service.connection(to: bambu("blocked"), secret: code).identify() } == .notAllowed)
        let file = try file()
        #expect(await kind { try await service.connection(to: bambu("full"), secret: code).send(file, as: "a", options: .init()) { _ in } } == .storageFull)
        #expect(await kind { try await service.connection(to: bambu("breaks"), secret: code).send(file, as: "a", options: .init()) { _ in } } == .interrupted)
    }

    @Test func aPrintGoesThroughItsStates() async throws {
        let printer = bambu(), connection = service.connection(to: printer, secret: code)
        #expect(try await connection.identify().model == "Bambu Lab X1 Carbon")
        var options = PrintOptions()
        options.startsPrinting = true
        try await connection.send(try file(), as: "cube", options: options) { _ in }
        // Another connection sees the same print.
        var seen: [PrinterState.Activity] = []
        for await state in await service.connection(to: printer, secret: code).states() {
            if seen.last != state.activity { seen.append(state.activity) }
            if state.activity == .printing, state.layer == 5 { try await connection.pause() }
            if state.activity == .paused(nil) { try await connection.resume() }
            if state.activity == .finished { break }
        }
        #expect(seen.contains(.printing) && seen.contains(.paused(nil)) && seen.last == .finished)
    }

    @Test func aBusyPrinterTakesNoNewPrint() async throws {
        let connection = service.connection(to: bambu(), secret: code)
        var options = PrintOptions()
        options.startsPrinting = true
        let file = try file()
        try await connection.send(file, as: "one", options: options) { _ in }
        try await connection.pause2(after: .milliseconds(30))
        #expect(await kind { try await connection.send(file, as: "two", options: options) { _ in } } == .busy)
        try await connection.stop()
        #expect(await kind { try await connection.stop() } == .rejected)
    }

    @Test func secretsDoNotPrintThemselves() {
        let secret = PrinterSecret("hunter2")
        var dumped = ""
        dump(secret, to: &dumped)
        #expect(!"\(secret) \(String(reflecting: secret)) \(dumped)".contains("hunter2"))
    }
}

private extension PrinterConnection {
    func pause2(after delay: Duration) async throws {
        try await Task.sleep(for: delay)
        try await pause()
    }
}
