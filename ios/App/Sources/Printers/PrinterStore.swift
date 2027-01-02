import Foundation
import Observation
import SlicerEngine
import SlicerPrinters
import UIKit

/// Picks the client by the kind of printer.
struct PrinterServices: PrinterService {
    let bambu, hosts: any PrinterService

    func connection(to printer: Printer, secret: PrinterSecret) -> any PrinterConnection {
        (printer.link == .bambuLAN ? bambu : hosts).connection(to: printer, secret: secret)
    }
}

private extension Printer {
    func isSamePrinter(as other: Printer) -> Bool {
        guard link == other.link else { return false }
        if let serialNumber, let number = other.serialNumber { return serialNumber == number }
        return address.lowercased() == other.address.lowercased() && unit == other.unit
    }
}

extension Printer {
    /// As it has announced itself. Anybody can announce anything, so a person still confirms it and enters the access data.
    init(_ found: FoundPrinter) {
        self.init(name: found.name, link: found.link, address: found.address, serialNumber: found.serialNumber)
    }
}

#if DEBUG
nonisolated private extension AsyncStream<PrinterSearchResults> {
    /// Two printers that nobody has added, and then the one of the demo.
    static var demo: Self {
        Self { continuation in
            continuation.yield(.init(printers: [
                FoundPrinter(id: "1", name: "Garage", link: .bambuLAN, address: "192.168.0.21", serialNumber: "00M123", model: "Bambu Lab P1S"),
                FoundPrinter(id: "2", name: "voron", link: .moonraker, address: "voron.local:7125"),
            ], problems: [.init(.failed, "Printers of Bambu Lab may be missing here, because the app cannot listen for them at the moment.")]))
        }
    }
}
#endif

extension PrinterLink {
    /// It starts to print whatever arrives, so sending is starting.
    nonisolated var printsEveryFile: Bool { self == .ultimaker }
}

/// The printers a person has added, what they are doing, and the file on its way to one of them.
@Observable
final class PrinterStore {
    /// nil when this build cannot reach printers. The screens are left out then.
    static let shared: PrinterStore? = {
        #if DEBUG
        // Tests and screenshots never reach a real printer. Nothing of this is kept.
        if LaunchOptions.current.usesMockEngine && !LaunchOptions.current.usesRealPrinters || LaunchOptions.current.hasDemoPrinter {
            let store = PrinterStore(service: MockPrinterService(step: .milliseconds(LaunchOptions.current.usesFastPrinters ? 10 : 100)), defaults: nil, isSimulated: true)
            let camera = MockCamera()
            store.cameras = { _, _ in camera }
            if LaunchOptions.current.hasDemoPrinter {
                store.addDemo()
                store.search = { .demo }
            }
            return store
        }
        #endif
        let folder = Bundle(for: BambuPrinterService.self).url(forResource: "Printers", withExtension: nil)
        let texts = folder?.appending(path: "bambu-errors.json")
        var ports = BambuPorts()
        if let files = LaunchOptions.current.printerFilesPort { ports.files = files }
        if let video = LaunchOptions.current.printerVideoPort { ports.video = video }
        let bambu = BambuPrinterService(errorTexts: texts.map(BambuErrorTexts.init(contentsOf:)) ?? BambuErrorTexts(), ports: ports), hosts = Engines.printHosts()
        let links = PrinterLink.allCases.filter { $0 == .bambuLAN || hosts != nil && !$0.printsEveryFile }
        let store = PrinterStore(service: PrinterServices(bambu: bambu, hosts: hosts ?? bambu), links: links, defaults: LaunchOptions.current.usesMockEngine ? nil : .standard,
                                 cloud: LaunchOptions.current.usesMockEngine ? nil : KeychainCloud(), isSimulated: false)
        store.search = results(of: PrinterSearch(models: BambuModelNames(contentsOf: folder?.appending(path: "bambu-models.json"))))
        store.cameras = { printer, secret in printer.link == .bambuLAN ? bambu.camera(of: printer, secret: secret) : nil }
        return store
    }()

    enum Sending {
        case running(printer: UUID, progress: Double)
        case failed(PrinterError)
    }

    private(set) var printers: [Printer] = []
    private(set) var states: [UUID: PrinterState] = [:]
    private(set) var sending: Sending?
    /// Who wants to see the live picture once wants to see it the next time.
    var showsPicture = false { didSet { defaults?.set(showsPicture, forKey: Self.pictureKey) } }
    /// Grows when a printer is saved. Its access data can be other ones although it looks the same.
    private(set) var saves = 0
    /// Nothing here is real.
    let isSimulated: Bool
    /// The kinds of connection there are.
    let links: [PrinterLink]
    /// Starting a print moves and heats the printer. No real one has met this app yet; the list in ios/Printers/Bambu/README.md
    /// comes first, with the owner at the printer. Before this is true for real ones, `shared` leaves out printers that print
    /// every file.
    /// So a person has to allow it first, at the printer. Only for the client that has met a real printer.
    func canStartPrints(on printer: Printer) -> Bool { isSimulated || allowsPrints && printer.link == .bambuLAN }
    var allowsPrints = false { didSet { defaults?.set(allowsPrints, forKey: Self.allowsKey) } }
    /// The same for heating and moving by hand. What nobody has allowed is not offered.
    func canControl(_ printer: Printer) -> Bool { isSimulated || allowsControl && printer.link == .bambuLAN }
    var allowsControl = false { didSet { defaults?.set(allowsControl, forKey: Self.controlKey) } }
    /// How long the last state stays while the app connects again.
    var patience = Duration.seconds(6)
    /// The printer that another screen wants to see.
    var wanted: UUID?

    /// Looks for printers in the network as long as somebody reads the results. nil when this build cannot.
    private(set) var search: (@Sendable () async -> AsyncStream<PrinterSearchResults>)?
    private nonisolated static func results(of search: PrinterSearch) -> @Sendable () async -> AsyncStream<PrinterSearchResults> { { await search.results() } }
    /// Whether a person has added it already.
    func knows(_ found: FoundPrinter) -> Bool { printers.contains(where: { $0.isSamePrinter(as: Printer(found)) }) }

    /// The camera of a printer, when the app can show it.
    private var cameras: (Printer, PrinterSecret) -> (any PrinterCamera)? = { _, _ in nil }
    private let service: any PrinterService
    private let defaults: UserDefaults?
    private let keychain: Keychain
    /// nil when nothing is shared.
    private let cloud: (any PrinterCloud)?
    /// When each printer was changed or removed here. The newest change counts on all devices.
    private var changes: [UUID: Date] = [:]
    private var transfer: Task<Void, Never>?
    private static let key = "networkPrinters"
    private static let pictureKey = "showsLivePicture"
    private static let changesKey = "networkPrinterChanges"
    private static let syncKey = "syncsPrinters"
    private static let allowsKey = "startsPrints"
    private static let controlKey = "controlsPrinters"

    /// - Parameter defaults: where the list is kept; nil forgets it.
    init(service: any PrinterService, links: [PrinterLink] = PrinterLink.allCases, defaults: UserDefaults?, keychain: Keychain = Keychain(), cloud: (any PrinterCloud)? = nil, isSimulated: Bool) {
        self.links = links
        self.service = service
        self.defaults = defaults
        self.keychain = keychain
        self.cloud = cloud
        syncs = defaults?.object(forKey: Self.syncKey) as? Bool ?? true
        self.isSimulated = isSimulated
        showsPicture = defaults?.bool(forKey: Self.pictureKey) ?? false
        allowsPrints = defaults?.bool(forKey: Self.allowsKey) ?? false
        allowsControl = defaults?.bool(forKey: Self.controlKey) ?? false
        if let data = defaults?.data(forKey: Self.key) { printers = (try? JSONDecoder().decode([Printer].self, from: data)) ?? [] }
        if let data = defaults?.data(forKey: Self.changesKey) { changes = (try? JSONDecoder().decode([UUID: Date].self, from: data)) ?? [:] }
        sync()
    }

    private func save() {
        defaults?.set(try? JSONEncoder().encode(printers), forKey: Self.key)
        defaults?.set(try? JSONEncoder().encode(changes), forKey: Self.changesKey)
    }

    // MARK: Other devices

    var canSync: Bool { cloud != nil }
    /// Whether this device shares its printers with the others of the same person.
    var syncs: Bool {
        didSet {
            defaults?.set(syncs, forKey: Self.syncKey)
            sync()
        }
    }

    /// Takes over what has changed on other devices, and hands on what has changed here. Nobody tells when something arrives, so call
    /// it when the app comes to the front, and now and then while the printers are on the screen.
    func sync() {
        guard syncs, let cloud else { return }
        var theirs = cloud.all(), hasChanged = false
        // One from before there were dates counts when this device does not know it.
        for (id, item) in theirs where changes[id].map({ item.changed > $0 }) ?? !printers.contains { $0.id == id } {
            if let printer = item.printer {
                guard keychain.save(PrinterSecret(item.secret), for: id) else { continue }
                if let i = printers.firstIndex(where: { $0.id == id }) { printers[i] = printer } else { printers.append(printer) }
            } else {
                printers.removeAll { $0.id == id }
                states[id] = nil
                keychain.delete(id)
            }
            changes[id] = item.changed
            hasChanged = true
        }
        func share(_ id: UUID, _ printer: Printer?) {
            let item = SyncedPrinter(printer: printer, secret: printer == nil ? "" : keychain.secret(for: id).value, changed: changes[id] ?? .distantPast)
            cloud.save(item, for: id)
            theirs[id] = item
        }
        // The same printer, added on two devices: every device keeps the one that was changed last.
        for printer in printers {
            guard let other = printers.first(where: { $0.id != printer.id && $0.isSamePrinter(as: printer) }) else { continue }
            let (a, b) = (changes[printer.id] ?? .distantPast, changes[other.id] ?? .distantPast)
            guard a < b || a == b && printer.id.uuidString > other.id.uuidString else { continue }
            printers.removeAll { $0.id == printer.id }
            states[printer.id] = nil
            keychain.delete(printer.id)
            changes[printer.id] = .now
            share(printer.id, nil)
            hasChanged = true
        }
        for printer in printers where theirs[printer.id] == nil || theirs[printer.id]!.changed < changes[printer.id] ?? .distantPast { share(printer.id, printer) }
        for (id, date) in changes where !printers.contains(where: { $0.id == id }) && theirs[id].map({ $0.changed < date }) == true { share(id, nil) }
        if hasChanged {
            saves += 1
            save()
        }
    }

    private func addDemo() {
        let demo = Printer(id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!, name: "Workshop", link: .bambuLAN, address: "192.168.0.20", serialNumber: "00M00A000000000", model: "Bambu Lab X1 Carbon",
                           certificate: MockPrinterService.fingerprint)
        _ = try? add(demo, PrinterSecret(MockPrinterService.accessCode))
    }

    // MARK: The list

    /// Connects without saving anything. Returns the printer with what it told about itself.
    func check(_ printer: Printer, _ secret: PrinterSecret) async throws(PrinterError) -> Printer {
        // Printers of Bambu Lab are always encrypted.
        guard printer.link == .bambuLAN || !LocalAddress.needsEncryption(printer.address) else {
            throw PrinterError(.notAllowed, String(localized: "This address is not in your network or VPN, so the connection has to be encrypted. Use an address that begins with https://."))
        }
        let identity = try await service.connection(to: printer, secret: secret).identify()
        var known = printer
        known.model = identity.model
        if let serial = identity.serialNumber { known.serialNumber = serial }
        return known
    }

    func add(_ printer: Printer, _ secret: PrinterSecret) throws(PrinterError) {
        guard keychain.save(secret, for: printer.id) else {
            throw PrinterError(.rejected, String(localized: "The access data cannot be saved in the Keychain of this device."))
        }
        if let i = printers.firstIndex(where: { $0.id == printer.id }) { printers[i] = printer } else { printers.append(printer) }
        saves += 1
        changes[printer.id] = .now
        save()
        sync()
    }

    func remove(_ id: UUID) {
        printers.removeAll { $0.id == id }
        states[id] = nil
        keychain.delete(id)
        changes[id] = .now
        save()
        sync()
    }

    func savedSecret(_ id: UUID) -> PrinterSecret { keychain.secret(for: id) }

    private func connection(_ printer: Printer) -> any PrinterConnection {
        service.connection(to: printer, secret: keychain.secret(for: printer.id))
    }

    func camera(_ printer: Printer) -> (any PrinterCamera)? { cameras(printer, keychain.secret(for: printer.id)) }

    // MARK: State and control

    /// Keeps the states up to date until the task is cancelled: while a screen shows them.
    func watch(_ printer: Printer) async {
        guard printer.abilities.contains(.status) else { return }
        // A connection ends in the background, and the next one needs a moment. Until then the page stays as it was.
        var late: Task<Void, Never>?
        defer { late?.cancel() }
        for await new in await connection(printer).states() {
            guard printers.contains(where: { $0.id == printer.id }) else { return }
            let state = Self.explained(new, printer)
            late?.cancel()
            if state.isConnected || states[printer.id]?.isConnected != true {
                states[printer.id] = state
            } else {
                late = Task {
                    try? await Task.sleep(for: patience)
                    if !Task.isCancelled { states[printer.id] = state }
                }
            }
        }
    }

    /// What a number means that Bambu Lab gives no text for. Printers use it when they do not take orders from other programs. The
    /// table for the H2D has other numbers, and its text for this one is about filament.
    static func explained(_ text: String, _ printer: Printer) -> String {
        let number = printer.serialNumber?.hasPrefix("094") == true ? "[0502-400B]" : "[0502-4007]"
        return printer.link == .bambuLAN && text.contains(number) ? "The printer does not take orders from this app. Turn on LAN Only mode and Developer Mode in its settings. \(number)" : text
    }

    private static func explained(_ state: PrinterState, _ printer: Printer) -> PrinterState {
        guard case .failed(let reason) = state.activity else { return state }
        var state = state
        state.activity = .failed(explained(reason, printer))
        return state
    }

    private static func explained(_ error: PrinterError, _ printer: Printer) -> PrinterError { PrinterError(error.kind, explained(error.message, printer)) }

    func perform(_ command: PrinterCommand, on printer: Printer) async throws(PrinterError) {
        guard canControl(printer) else { throw PrinterError(.notAllowed, "This printer cannot do that.") }
        do { try await connection(printer).perform(command) } catch { throw Self.explained(error, printer) }
    }
    func perform(_ command: FilamentCommand, on printer: Printer) async throws(PrinterError) {
        guard canControl(printer) else { throw PrinterError(.notAllowed, "This printer cannot do that.") }
        do { try await connection(printer).perform(command) } catch { throw Self.explained(error, printer) }
    }
    func pause(_ printer: Printer) async throws(PrinterError) { try await connection(printer).pause() }
    func resume(_ printer: Printer) async throws(PrinterError) { try await connection(printer).resume() }
    func stop(_ printer: Printer) async throws(PrinterError) { try await connection(printer).stop() }

    // MARK: Sending

    var isSending: Bool { if case .running = sending { true } else { false } }

    /// Sends a file and returns at once. `finished` is called when the printer has it.
    /// - Parameter file: makes the file, or says where it is.
    func send(_ file: @escaping @Sendable () async throws -> URL, as name: String, to printer: Printer, options: PrintOptions, finished: @escaping () -> Void) {
        guard !isSending else { return }
        guard canStartPrints(on: printer) || !printer.link.printsEveryFile else {
            sending = .failed(PrinterError(.notAllowed, String(localized: "This printer prints every file it gets, and the app does not start prints yet.")))
            return
        }
        var options = options
        // Also when a screen forgets to ask.
        if !canStartPrints(on: printer) { options.startsPrinting = false }
        sending = .running(printer: printer.id, progress: 0)
        // A little extra time when the app goes to the background. iOS decides how much; a large file may need longer.
        let background = UIApplication.shared.beginBackgroundTask { [weak self] in self?.cancelSending() }
        transfer = Task {
            defer { UIApplication.shared.endBackgroundTask(background) }
            do throws(PrinterError) {
                let made: URL
                do { made = try await file() } catch {
                    throw PrinterError(.rejected, (error as? EngineError)?.message.translated ?? error.localizedDescription)
                }
                try await connection(printer).send(made, as: name, options: options) { progress in
                    Task { @MainActor in
                        // These can arrive late.
                        if case .running(let id, let shown) = self.sending, progress > shown { self.sending = .running(printer: id, progress: progress) }
                    }
                }
                sending = nil
                note("done, started: \(options.startsPrinting)")
                finished()
            } catch {
                note("\(error.kind): \(error.message)")
                sending = error.kind == .canceled ? nil : .failed(Self.explained(error, printer))
            }
        }
    }

    /// For `DeviceLook`: how the last one ended.
    private func note(_ text: String) {
        #if DEBUG
        defaults?.set("\(Date.now.formatted(.iso8601)) \(text)", forKey: "lastSending")
        #endif
    }

    func cancelSending() { transfer?.cancel() }
    func forgetFailure() { if case .failed = sending { sending = nil } }
    /// For tests.
    func finishSending() async { await transfer?.value }

    // MARK: Filaments

    /// The best tray for each filament: the same material, and of those the nearest colour. nil when none fits.
    nonisolated static func match(_ filaments: [(material: String, color: String?)], to trays: [PrinterState.Tray]) -> [Int?] {
        filaments.map { filament in
            trays.filter { $0.material?.caseInsensitiveCompare(filament.material) == .orderedSame }
                .min { distance($0.color, filament.color) < distance($1.color, filament.color) }?.id
        }
    }

    private nonisolated static func distance(_ a: String?, _ b: String?) -> Int {
        guard let a = a.flatMap(components), let b = b.flatMap(components) else { return 0 }
        return zip(a, b).reduce(0) { $0 + ($1.0 - $1.1) * ($1.0 - $1.1) }
    }

    /// From "RRGGBB", with or without "#" and alpha.
    nonisolated static func components(_ hex: String) -> [Int]? {
        let digits = hex.trimmingPrefix("#")
        guard digits.count >= 6, let value = Int(digits.prefix(6), radix: 16) else { return nil }
        return [value >> 16 & 255, value >> 8 & 255, value & 255]
    }
}
