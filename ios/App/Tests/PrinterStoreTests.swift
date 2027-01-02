import Foundation
import SlicerEngine
import SlicerPrinters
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

    /// iOS refuses to search for a service that is not in Info.plist, and the search would only find less.
    @Test func theAppMaySearchForAllServices() throws {
        let allowed = try #require(Bundle.main.object(forInfoDictionaryKey: "NSBonjourServices") as? [String])
        #expect(Set(allowed) == Set(PrinterSearch.bonjourServices))
    }

    @Test func aFoundPrinterIsKnownByItsNumberOrAddress() throws {
        let store = PrinterStore(service: MockPrinterService(), defaults: nil, isSimulated: true)
        let bambu = FoundPrinter(id: "1", name: "P1S", link: .bambuLAN, address: "192.168.0.9", serialNumber: "00M1"), voron = FoundPrinter(id: "2", name: "voron", link: .moonraker, address: "Voron.local")
        #expect(!store.knows(bambu) && !store.knows(voron))
        // It has got another address since.
        try store.add(Printer(name: "Mine", link: .bambuLAN, address: "192.168.0.7", serialNumber: "00M1"), PrinterSecret("1"))
        try store.add(Printer(name: "Klipper", link: .moonraker, address: "voron.local"), PrinterSecret(""))
        #expect(store.knows(bambu) && store.knows(voron))
        #expect(!store.knows(FoundPrinter(id: "3", name: "voron", link: .octoprint, address: "voron.local")))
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
        #expect(store().canStartPrints(on: bambu()))
        #expect(!PrinterStore(service: MockPrinterService(), links: [.bambuLAN], defaults: nil, isSimulated: false).canStartPrints(on: bambu()))
        // A person allows it, and only for the client that has met a real printer.
        let real = PrinterStore(service: MockPrinterService(), defaults: nil, isSimulated: false)
        real.allowsPrints = true
        #expect(real.canStartPrints(on: bambu()) && !real.canStartPrints(on: Printer(name: "Test", link: .moonraker, address: "a")))
    }

    /// Seen on a P1S: everything but the light was refused with this number, and the text was the one of another model.
    @Test func aRefusedOrderIsNotAboutFilament() {
        let said = "Failed to start a new task: filament loading/unloading not completed. [0502-4007]"
        let p1s = Printer(name: "P1S", link: .bambuLAN, address: "a", serialNumber: "01P00A1"), h2d = Printer(name: "H2D", link: .bambuLAN, address: "a", serialNumber: "09400A1")
        let text = PrinterStore.explained(said, p1s)
        #expect(text.contains("Developer Mode") && text.hasSuffix("[0502-4007]"))
        #expect(EngineTexts(language: "pl").filled(text).hasSuffix("[0502-4007]") && EngineTexts(language: "pl").filled(text) != text)
        #expect(PrinterStore.explained(said, h2d) == said)
        #expect(PrinterStore.explained("x [0502-400D]", p1s) == "x [0502-400D]")
    }

    @Test func thePageStaysAsItWasWhileTheAppConnectsAgain() async throws {
        let store = store(), printer = bambu()
        try store.add(printer, code)
        defer { store.remove(printer.id) }
        func watch(until isDone: @escaping () -> Bool) async throws {
            let task = Task { await store.watch(printer) }
            for _ in 0..<1000 where !isDone() { try await Task.sleep(for: .milliseconds(2)) }
            task.cancel()
            await task.value
        }
        try await watch { store.states[printer.id]?.activity == .idle }
        let trays = try #require(store.states[printer.id]?.trays)
        #expect(!trays.isEmpty)
        // Each new connection begins with "connecting".
        var seen: Set<Bool> = []
        try await watch { seen.insert(store.states[printer.id]?.trays == trays); return seen.count > 1 || store.states[printer.id]?.isConnected != true || Int.random(in: 0..<50) == 0 }
        #expect(seen == [true])
    }

    @Test func whatIsLoadedComesFirst() async throws {
        let w = try await Workspace(engine: try MockEngine(behavior: .instant), store: nil)
        let presets = try #require(w.presets[.filament]), basic = try #require(presets.first { $0.name.hasPrefix("Bambu PLA Basic @") && $0.compatible })
        let trays = [PrinterState.Tray(id: 0, label: "A1", material: "PLA", product: "Bambu PLA Basic", color: "FEC600"), .init(id: 1, label: "A2", material: "PLA", product: "Bambu PLA Basic", color: "FFFFFF"),
                     .init(id: 2, label: "A3", material: "?", color: nil), .init(id: 3, label: "A4", material: nil, color: nil)]
        let found = PinnedPresets.filaments(trays, presets)
        #expect(found.map(\.preset) == [basic.name] && found.first?.places.map(\.color) == ["FEC600", "FFFFFF"])
        #expect(found.first?.places.first?.name.hasPrefix("A1, ") == true)
        let store = store(), model = try #require(w.printerModel)
        try store.add(Printer(name: "Garage", link: .bambuLAN, address: "a", serialNumber: "1", model: model), code)
        try store.add(Printer(name: "Other", link: .moonraker, address: "b"), code)
        defer { for printer in store.printers { store.remove(printer.id) } }
        let connected = PinnedPresets.printers(store, w.presets[.printer] ?? [])
        #expect(connected.map(\.printer.name) == ["Garage"] && connected.first?.preset.contains("0.4") == true)
        #expect(PinnedPresets.printer(store, model: model)?.name == "Garage" && PinnedPresets.printer(store, model: nil) == nil)
    }

    @Test func filamentIsLoadedAndDriedOnlyWhereThePrinterOffersIt() async throws {
        let store = store(), printer = bambu()
        try store.add(printer, code)
        defer { store.remove(printer.id) }
        let watching = Task { await store.watch(printer) }
        defer { watching.cancel() }
        func wait(_ isDone: (PrinterState) -> Bool) async throws -> PrinterState {
            for _ in 0..<1000 { if let state = store.states[printer.id], isDone(state) { return state }; try await Task.sleep(for: .milliseconds(2)) }
            return try #require(store.states[printer.id])
        }
        let first = try await wait { $0.activity == .idle }
        // The empty place and the one in the nozzle cannot be loaded.
        #expect(first.loaded == [0] && first.controls.loading == [1, 2] && first.controls.unloading == [0])
        await #expect(throws: PrinterError.self) { try await store.perform(.load(tray: 3), on: printer) }
        try await store.perform(.load(tray: 1), on: printer)
        #expect(try await wait { $0.isChangingFilament }.controls.loading.isEmpty)
        #expect(try await wait { $0.activity == .idle }.loaded == [1])
        await #expect(throws: PrinterError.self) { try await store.perform(.dry(unit: 0, temperature: 90, hours: 1, rotates: false), on: printer) }
        try await store.perform(.dry(unit: 0, temperature: 50, hours: 4, rotates: false), on: printer)
        let drying = try await wait { $0.units.first?.drying != nil }
        #expect(drying.units.first?.drying == .init(temperature: 50, remaining: 14400) && drying.controls.stopsDrying == [0] && drying.controls.drying.isEmpty)
        try await store.perform(.stopDrying(unit: 0), on: printer)
        #expect(try await wait { $0.units.first?.drying == nil }.controls.drying[0] != nil)
        // Nobody has allowed it on this one.
        let real = PrinterStore(service: MockPrinterService(), defaults: nil, keychain: keychain, isSimulated: false)
        await #expect(throws: PrinterError.self) { try await real.perform(.unload(tray: 0), on: printer) }
    }

    @Test func aChangeOfFilamentIsNoPrint() {
        var state = PrinterState(.preparing("Changing filament"))
        #expect(state.isChangingFilament && !state.hasPrint && !state.isFree)
        state.job = "cube"
        #expect(!state.isChangingFilament && state.hasPrint)
        #expect(PrinterState(.preparing("Heating the nozzle")).hasPrint)
    }

    /// Nobody has moved a real one from this app yet. Starting prints is another permission.
    @Test func nothingMovesBeforeAPersonAllowsIt() async throws {
        let real = PrinterStore(service: MockPrinterService(step: .milliseconds(1)), defaults: nil, keychain: keychain, isSimulated: false)
        let printer = bambu()
        try real.add(printer, code)
        defer { real.remove(printer.id) }
        real.allowsPrints = true
        #expect(!real.canControl(printer))
        await #expect(throws: PrinterError.self) { try await real.perform(.light(true), on: printer) }
        real.allowsControl = true
        #expect(real.canControl(printer))
        try await real.perform(.light(true), on: printer)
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

    @Test(arguments: [
        ("192.168.1.5", false), ("10.0.0.7:7125", false), ("172.20.1.1", false), ("172.33.1.1", true), ("127.0.0.1:80", false), ("169.254.3.4", false),
        ("100.101.102.103", false), ("100.20.1.1", true), ("8.8.8.8", true), ("http://8.8.8.8:5000/octoprint", true), ("https://8.8.8.8", false), (" HTTPS://8.8.8.8 ", false),
        ("fd7a:115c:a1e0::1", false), ("[fe80::1%en0]:80", false), ("::1", false), ("2001:4860:4860::8888", true), ("[2001:4860:4860::8888]:80", true),
        ("octopi.local", false), ("printer.tail1234.ts.net", false), ("", false),
    ]) func onlyTheNetworkAtHomeAndAVPNGoWithoutEncryption(address: String, needs: Bool) async throws {
        #expect(LocalAddress.needsEncryption(address) == needs)
        guard needs else { return }
        await #expect(throws: PrinterError.self) { try await store().check(Printer(name: "Test", link: .octoprint, address: address), code) }
    }

    private final class SharedCloud: PrinterCloud {
        var items: [UUID: SyncedPrinter] = [:]
        func all() -> [UUID: SyncedPrinter] { items }
        func save(_ printer: SyncedPrinter, for id: UUID) { items[id] = printer }
    }

    /// An iPhone and an iPad of one person.
    @Test func printersAppearOnTheOtherDevice() async throws {
        let cloud = SharedCloud(), suites = (0..<2).map { _ in "test-\(UUID().uuidString)" }, keychains = (0..<2).map { _ in Keychain(service: "test-\(UUID().uuidString)") }
        defer { for suite in suites { UserDefaults.standard.removePersistentDomain(forName: suite) } }
        func device(_ i: Int) throws -> PrinterStore {
            PrinterStore(service: MockPrinterService(step: .milliseconds(1)), defaults: try #require(UserDefaults(suiteName: suites[i])), keychain: keychains[i], cloud: cloud, isSimulated: true)
        }
        let phone = try device(0), pad = try device(1)
        var printer = bambu()
        try phone.add(printer, code)
        #expect(pad.printers.isEmpty)
        pad.sync()
        #expect(pad.printers == [printer] && pad.savedSecret(printer.id) == code)
        // Changed on the one, and removed on the other.
        printer.name = "Workshop"
        try pad.add(printer, PrinterSecret("87654321"))
        phone.sync()
        #expect(phone.printers == [printer] && phone.savedSecret(printer.id).value == "87654321")
        phone.remove(printer.id)
        #expect(cloud.items[printer.id]?.printer == nil && cloud.items[printer.id]?.secret == "")
        pad.sync()
        #expect(pad.printers.isEmpty && pad.savedSecret(printer.id).value.isEmpty)
        // It stays away after a launch.
        #expect(try device(0).printers.isEmpty && device(1).printers.isEmpty)

        // One that was added before printers were shared has no date.
        let old = bambu("192.168.0.99")
        try #require(UserDefaults(suiteName: suites[0])).set(JSONEncoder().encode([old]), forKey: "networkPrinters")
        #expect(keychains[0].save(code, for: old.id))
        let updated = try device(0)
        pad.sync()
        #expect(pad.printers == [old] && pad.savedSecret(old.id) == code)
        updated.remove(old.id)
        pad.sync()
        #expect(pad.printers.isEmpty)
        phone.sync()

        // The same one on both before they know of each other.
        pad.syncs = false
        try phone.add(bambu(), code)
        try pad.add(bambu(), code)
        pad.syncs = true
        phone.sync()
        pad.sync()
        #expect(phone.printers.count == 1 && phone.printers == pad.printers)
        // Who does not share keeps to himself.
        phone.syncs = false
        phone.remove(phone.printers[0].id)
        pad.sync()
        #expect(pad.printers.count == 1)
        for id in cloud.items.keys { keychains.forEach { $0.delete(id) } }
    }

    @Test func theICloudKeychainKeepsWhatItGets() {
        let cloud = KeychainCloud(service: "test-\(UUID().uuidString)"), id = UUID()
        let item = SyncedPrinter(printer: bambu(), secret: "12345678", changed: Date(timeIntervalSince1970: 1_000))
        cloud.save(item, for: id)
        #expect(cloud.all() == [id: item])
        let gone = SyncedPrinter(printer: nil, changed: Date(timeIntervalSince1970: 2_000))
        cloud.save(gone, for: id)
        #expect(cloud.all() == [id: gone])
        SecItemDelete([kSecClass: kSecClassGenericPassword, kSecAttrService: cloud.service, kSecAttrSynchronizable: true] as CFDictionary)
    }

    @Test func thePrinterObeysTheHand() async throws {
        let store = store(), printer = bambu()
        try store.add(printer, code)
        let watching = Task { await store.watch(printer) }
        defer { watching.cancel() }
        func wait(_ isRight: (PrinterState) -> Bool) async throws -> Bool {
            for _ in 0..<1000 {
                if let state = store.states[printer.id], isRight(state) { return true }
                try await Task.sleep(for: .milliseconds(5))
            }
            return false
        }
        #expect(try await wait { $0.controls.canMove && $0.controls.extruding.isEmpty && !$0.controls.hasSpeed })
        try await store.perform(.nozzleTemperature(220, nozzle: 0), on: printer)
        #expect(try await wait { $0.nozzles.first?.temperature.current == 220 && $0.controls.extruding == [0] })
        try await store.perform(.extrude(10, nozzle: 0), on: printer)
        try await store.perform(.fan(.part, 0.5), on: printer)
        try await store.perform(.light(false), on: printer)
        #expect(try await wait { $0.fans[.part] == 0.5 && $0.isLightOn == false })
        await #expect(throws: PrinterError.self) { try await store.perform(.nozzleTemperature(400, nozzle: 0), on: printer) }
        await #expect(throws: PrinterError.self) { try await store.perform(.speed(.sport), on: printer) }

        // Nothing moves while it prints.
        var options = PrintOptions()
        options.startsPrinting = true
        store.send({ [file = try file()] in file }, as: "cube", to: printer, options: options) {}
        await store.finishSending()
        #expect(try await wait { !$0.controls.canMove && $0.controls.hasSpeed })
        await #expect(throws: PrinterError.self) { try await store.perform(.home, on: printer) }
        try await store.stop(printer)
    }

    @Test(arguments: [
        ("FFFFFF", "Bambu PLA Basic @BBL X1C", "Jade White"), ("#FFFFFFFF", "Bambu PLA Matte", "Ivory White"), ("FFFFFF", "PLA", "White"), ("FF6A13", "Bambu PLA Basic", "Orange"),
        ("1E90FF", "PLA", "Blue"), ("222222", "PETG", "Black"), ("808080", "PLA", "Gray"), ("FF0000", "Generic ABS", "Red"), ("", "PLA", ""),
    ]) func colorsHaveNames(color: String, filament: String, name: String) {
        #expect(FilamentColors.bundled.name(color, of: filament) == name)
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
