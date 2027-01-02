import Foundation
import SlicerEngine
import Testing
@testable import SlicerApp

@MainActor
struct PrinterStoreTests {
    private let keychain = Keychain(service: "test-\(UUID().uuidString)")
    private let code = PrinterSecret(MockPrinterService.accessCode)

    private func store(_ defaults: UserDefaults? = nil) -> PrinterStore {
        PrinterStore(service: MockPrinterService(step: .milliseconds(1)), defaults: defaults, keychain: keychain, isSimulated: true)
    }

    private func bambu(_ address: String = "192.168.0.20") -> Printer {
        Printer(name: "Test", link: .bambuLAN, address: address, serialNumber: "00M", certificate: MockPrinterService.fingerprint)
    }

    private func file() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).gcode")
        try "G28\n".write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    @Test func printersAreRememberedWithoutTheirSecrets() throws {
        let suite = "test-\(UUID().uuidString)", defaults = try #require(UserDefaults(suiteName: suite))
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let printer = bambu()
        try store(defaults).add(printer, code)
        let saved = try #require(defaults.data(forKey: "networkPrinters"))
        #expect(!String(decoding: saved, as: UTF8.self).contains(MockPrinterService.accessCode))

        // Beside what the app keeps for the presets of printers.
        let setups = [Workspace.PrinterSetup(selection: .init(printer: "P", process: "S", filaments: ["F"]), settings: [])]
        SelectionStore(defaults: defaults).savePrinters(setups)
        #expect(SelectionStore(defaults: defaults).loadPrinters() == setups)

        let later = store(defaults)
        #expect(later.printers == [printer])
        #expect(later.savedSecret(printer.id) == code)
        later.remove(printer.id)
        #expect(later.savedSecret(printer.id).value.isEmpty)
        #expect(store(defaults).printers.isEmpty)
    }

    @Test func aFileIsSentAndPrinted() async throws {
        // Slow enough that the print is not over before it is stopped, also on a busy Mac.
        let store = PrinterStore(service: MockPrinterService(step: .milliseconds(50)), defaults: nil, keychain: keychain, isSimulated: true), printer = bambu()
        try store.add(printer, code)
        let watching = Task { await store.watch(printer) }
        defer { watching.cancel() }
        var options = PrintOptions()
        options.startsPrinting = true
        var isFinished = false
        store.send({ [file = try file()] in file }, as: "cube", to: printer, options: options) { isFinished = true }
        #expect(store.isSending)
        await store.finishSending()
        #expect(isFinished && !store.isSending)
        for _ in 0..<1000 where store.states[printer.id]?.activity != .printing { try await Task.sleep(for: .milliseconds(5)) }
        #expect(store.states[printer.id]?.job == "cube")
        try await store.stop(printer)
        for _ in 0..<1000 where store.states[printer.id]?.activity == .printing { try await Task.sleep(for: .milliseconds(5)) }
        #expect(store.states[printer.id]?.activity == .failed("Stopped"))
    }

    /// Nobody has tried it with a real printer yet.
    @Test func onlyPretendedPrintersStartPrints() {
        #expect(store().canStartPrints)
        #expect(!PrinterStore(service: MockPrinterService(), links: [.bambuLAN], defaults: nil, isSimulated: false).canStartPrints)
    }

    /// Sending to an UltiMaker is starting a print.
    @Test func printersThatPrintEveryFileGetNone() async throws {
        let store = PrinterStore(service: MockPrinterService(step: .milliseconds(1)), defaults: nil, keychain: keychain, isSimulated: false)
        var printer = bambu()
        printer.link = .ultimaker
        try store.add(printer, code)
        defer { store.remove(printer.id) }
        store.send({ Issue.record("must not make a file"); return URL(filePath: "/") }, as: "cube", to: printer, options: .init()) { Issue.record("must not finish") }
        await store.finishSending()
        guard case .failed(let error) = store.sending else { Issue.record("\(String(describing: store.sending))"); return }
        #expect(error.kind == .notAllowed)
    }

    @Test func eachKindOfPrinterHasItsClient() async {
        let services = PrinterServices(bambu: MockPrinterService(step: .milliseconds(1)), hosts: NoPrinters())
        #expect(services.connection(to: bambu(), secret: code) is NoPrinters.Connection == false)
        for link in PrinterLink.allCases where link != .bambuLAN {
            #expect(services.connection(to: Printer(name: "Test", link: link, address: "a"), secret: code) is NoPrinters.Connection)
        }
    }

    private struct NoPrinters: PrinterService {
        actor Connection: PrinterConnection {
            func identify() async throws(PrinterError) -> PrinterIdentity { throw PrinterError(.unreachable, "") }
            func states() -> AsyncStream<PrinterState> { AsyncStream { $0.finish() } }
            func send(_ file: URL, as name: String, options: PrintOptions, progress: @escaping @Sendable (Double) -> Void) async throws(PrinterError) {}
            func pause() async throws(PrinterError) {}
            func resume() async throws(PrinterError) {}
            func stop() async throws(PrinterError) {}
        }
        func connection(to printer: Printer, secret: PrinterSecret) -> any PrinterConnection { Connection() }
    }

    @Test func aBrokenTransferIsReportedAndCanBeRepeated() async throws {
        let store = store(), printer = bambu("breaks")
        try store.add(printer, code)
        store.send({ [file = try file()] in file }, as: "cube", to: printer, options: .init()) { Issue.record("must not finish") }
        await store.finishSending()
        guard case .failed(let error) = store.sending else { Issue.record("\(String(describing: store.sending))"); return }
        #expect(error.kind == .interrupted)
        store.forgetFailure()
        #expect(store.sending == nil)
    }

    @Test func sendingCanBeCanceled() async throws {
        let store = PrinterStore(service: MockPrinterService(step: .milliseconds(20)), defaults: nil, keychain: keychain, isSimulated: true), printer = bambu()
        try store.add(printer, code)
        store.send({ [file = try file()] in file }, as: "cube", to: printer, options: .init()) { Issue.record("must not finish") }
        try await Task.sleep(for: .milliseconds(150))
        store.cancelSending()
        await store.finishSending()
        #expect(store.sending == nil)
    }

    @Test func someModelsCanDoLess() {
        var printer = Printer(name: "Test", link: .elegoolink, address: "a", model: "Elegoo Centauri Carbon")
        #expect(printer.abilities == [.startAfterSending, .preparation, .webPage])
        printer.model = "Elegoo Centauri Carbon 2"
        #expect(!printer.abilities.contains(.startAfterSending) && printer.abilities.contains(.webPage))
    }

    @Test func filamentsFindTheirTrays() {
        let trays = [PrinterState.Tray(id: 0, label: "A1", material: "PLA", color: "FF0000"), .init(id: 1, label: "A2", material: "PLA", color: "#0000FFFF"),
                     .init(id: 2, label: "A3", material: "PETG", color: "0000FF"), .init(id: 3, label: "A4", material: nil, color: nil)]
        #expect(PrinterStore.match([("PLA", "#0000F0"), ("pla", "F01010"), ("PETG", nil), ("ABS", "FF0000")], to: trays) == [1, 0, 2, nil])
        #expect(PrinterStore.components("#1E90FF") == [30, 144, 255] && PrinterStore.components("red") == nil)
    }
}
