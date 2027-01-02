import Foundation
import SlicerEngine
import Synchronization

/// Makes connections to printers of Bambu Lab in the local network. They need LAN Only mode and Developer Mode.
///
/// As long as one part of the app uses a connection to a printer, the others get the same one: small printers have room for
/// a few clients only, and it is work for them to tell their complete state.
public final class BambuPrinterService: PrinterService {
    private struct Entry {
        let printer: Printer
        let secret: PrinterSecret
        weak var connection: BambuConnection?
        weak var camera: BambuCamera?
    }

    private let texts: BambuErrorTexts
    private let ports: BambuPorts
    private let limits: BambuLimits
    private let entries = Mutex<[Entry]>([])

    public convenience init(errorTexts: BambuErrorTexts = BambuErrorTexts(), ports: BambuPorts = BambuPorts()) {
        self.init(errorTexts: errorTexts, ports: ports, limits: BambuLimits())
    }

    init(errorTexts: BambuErrorTexts, ports: BambuPorts, limits: BambuLimits) {
        texts = errorTexts
        self.ports = ports
        self.limits = limits
    }

    public func connection(to printer: Printer, secret: PrinterSecret) -> any PrinterConnection {
        entries.withLock { connection(in: &$0, printer, secret).connection }
    }

    /// The camera of a printer, which needs the same access code. Printers have room for one viewer only, so as long as one
    /// part of the app uses a camera, the others get the same one.
    public func camera(of printer: Printer, secret: PrinterSecret) -> any PrinterCamera {
        entries.withLock { entries in
            let (connection, index) = connection(in: &entries, printer, secret)
            if let known = entries[index].camera { return known }
            let new = BambuCamera(BambuTarget(printer, secret, ports, limits), connection)
            entries[index].camera = new
            return new
        }
    }

    private func connection(in entries: inout [Entry], _ printer: Printer, _ secret: PrinterSecret) -> (connection: BambuConnection, index: Int) {
        entries.removeAll { $0.connection == nil }
        if let index = entries.firstIndex(where: { $0.printer == printer && $0.secret == secret }), let known = entries[index].connection { return (known, index) }
        let new = BambuConnection(BambuTarget(printer, secret, ports, limits), texts)
        entries.append(Entry(printer: printer, secret: secret, connection: new))
        return (new, entries.count - 1)
    }
}

/// One printer. The conversation with it is open only while somebody uses it: a stream of states or a single order.
actor BambuConnection: PrinterConnection {
    private let target: BambuTarget
    private let texts: BambuErrorTexts

    private var channel: BambuChannel?
    private var opening: (task: Task<Result<BambuChannel, PrinterError>, Never>, waiting: Int)?
    private var users = 0
    /// An order that moves something is on its way.
    private var isMoving = false

    private var state = PrinterState(.connecting)
    private var listeners: [UUID: AsyncStream<PrinterState>.Continuation] = [:]
    private var watching: Task<Void, Never>?

    init(_ target: BambuTarget, _ texts: BambuErrorTexts) {
        self.target = target
        self.texts = texts
    }

    // MARK: The conversation

    /// Runs `work` with the open channel, which is opened for it when necessary.
    private func use<Value: Sendable>(_ work: (BambuChannel) async throws(PrinterError) -> Value) async throws(PrinterError) -> Value {
        users += 1
        defer {
            users -= 1
            if users == 0 { hangUp() }
        }
        return try await work(try await openChannel())
    }

    private func openChannel() async throws(PrinterError) -> BambuChannel {
        if let known = channel {
            if await known.failure == nil { return known }
            if channel === known { channel = nil }
        }
        let task = opening?.task ?? Task { [target] in
            do throws(PrinterError) { return .success(try await BambuChannel.open(target)) } catch { return .failure(error) }
        }
        opening = (task, (opening?.waiting ?? 0) + 1)
        // Others may wait for the same one, so whoever is cancelled leaves without ending it.
        let (results, continuation) = AsyncStream.makeStream(of: Result<BambuChannel, PrinterError>.self)
        Task { continuation.yield(await task.value) }
        let result = await results.first { _ in true }
        if opening?.task == task { opening?.waiting -= 1 }
        guard let result else {
            if opening?.task == task, opening?.waiting == 0 {
                opening = nil
                task.cancel()
                Task { if case .success(let unwanted) = await task.value { await unwanted.close() } }
            }
            throw .canceled
        }
        if opening?.task == task { opening = nil }
        let new = try result.get()
        channel = new
        return new
    }

    private func hangUp() {
        guard let channel else { return }
        self.channel = nil
        Task { await channel.close() }
    }

    // MARK: PrinterConnection

    func identify() async throws(PrinterError) -> PrinterIdentity {
        try await use { channel throws(PrinterError) in
            let report = try await channel.completeReport()
            if report.needsSignedOrders { throw .notAllowed }
            let known = try await channel.report(within: target.limits.answer, orThrow: .unknownModel) { $0.info["module"] != nil }
            let identity = known.identity
            return PrinterIdentity(model: identity.model, serialNumber: identity.serialNumber ?? channel.serialNumber, firmware: identity.firmware)
        }
    }

    func states() -> AsyncStream<PrinterState> {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: PrinterState.self, bufferingPolicy: .bufferingNewest(1))
        continuation.onTermination = { [weak self] _ in Task { await self?.forget(id) } }
        if listeners.isEmpty { state = PrinterState(.connecting) }
        listeners[id] = continuation
        continuation.yield(state)
        // Holds on to this connection until nobody listens any more.
        if watching == nil { watching = Task { await watch() } }
        return stream
    }

    private func forget(_ id: UUID) {
        listeners[id] = nil
        guard listeners.isEmpty else { return }
        watching?.cancel()
        watching = nil
    }

    private func show(_ new: PrinterState) {
        guard new != state, !Task.isCancelled else { return }
        state = new
        for listener in listeners.values { listener.yield(new) }
    }

    private func watch() async {
        var pause = target.limits.firstPause
        while !Task.isCancelled {
            var hasReport = false
            do throws(PrinterError) {
                try await use { channel throws(PrinterError) in
                    let events = await channel.events()
                    var report = try await channel.completeReport()
                    hasReport = true
                    pause = target.limits.firstPause
                    show(report.state(texts, serialNumber: channel.serialNumber))
                    for await event in events {
                        guard case .report(let new) = event, new != report else { continue }
                        report = new
                        show(report.state(texts, serialNumber: channel.serialNumber))
                    }
                    throw await channel.failure ?? .canceled
                }
            } catch {
                // A short break is not worth a message. If the next try fails too, its reason is shown until one succeeds.
                if !Task.isCancelled { show(hasReport ? PrinterState(.connecting) : PrinterState(.offline(error.message))) }
                // These do not get better by themselves.
                switch error.kind {
                case .wrongCredentials, .untrustedCertificate: pause = target.limits.longestPause
                default: break
                }
            }
            try? await Task.sleep(for: pause)
            pause = min(pause * 2, target.limits.longestPause)
        }
    }

    // MARK: Camera

    /// Where the printer sends its live picture.
    func camera() async throws(PrinterError) -> BambuCameraSource {
        try await use { channel throws(PrinterError) in
            _ = try await channel.completeReport()
            return try await channel.report(within: target.limits.answer, orThrow: .unknownCamera) { $0.camera != nil }.camera ?? .unknown
        }
    }

    /// Returns when the printer says something else about its camera than this, or after the limit.
    func waitForCamera(otherThan source: BambuCameraSource, limit: Duration) async {
        try? await use { channel throws(PrinterError) in
            _ = try await channel.completeReport()
            _ = try await channel.report(within: limit, orThrow: .silent) { $0.camera != nil && $0.camera != source }
        }
    }

    // MARK: Orders

    func pause() async throws(PrinterError) { try await order("pause", when: ["RUNNING"]) }
    func resume() async throws(PrinterError) { try await order("resume", when: ["PAUSE"]) }
    func stop() async throws(PrinterError) { try await order("stop", when: ["RUNNING", "PAUSE", "PREPARE", "SLICING"]) }

    private func order(_ command: String, when possible: Set<String>) async throws(PrinterError) {
        try await use { channel throws(PrinterError) in
            let state = try await channel.completeReport().print["gcode_state"]?.text ?? ""
            // Otherwise the printer confirms the order and does nothing.
            guard possible.contains(state) else {
                let reason = switch state {
                case "PREPARE", "SLICING": "The printer is still reading the file. Try again in a moment."
                case "RUNNING": "The print is not paused."
                case "PAUSE": "The print is paused already."
                default: "The printer is not printing any more."
                }
                throw PrinterError(.rejected, reason)
            }
            try await channel.order(command, ["param": ""], texts)
        }
    }

    func perform(_ command: PrinterCommand) async throws(PrinterError) {
        let moves = switch command {
        case .home, .move, .extrude: true
        case .nozzleTemperature, .bedTemperature, .chamberTemperature, .fan, .light, .speed: false
        }
        // Impatient taps must not pile up while the printer does not answer.
        if moves, isMoving { throw PrinterError(.busy, "The printer is busy with another task.") }
        if moves { isMoving = true }
        defer { if moves { isMoving = false } }
        try await use { channel throws(PrinterError) in
            _ = try await channel.completeReport()
            // What is possible depends on the model, which a new connection does not know at once.
            _ = try await channel.report(within: target.limits.answer, orThrow: .unknownModel) { $0.info["module"] != nil || $0.needsSignedOrders }
            try await channel.perform(command, texts)
        }
    }

    // MARK: A print

    func send(_ file: URL, as name: String, options: PrintOptions, progress: @escaping @Sendable (Double) -> Void) async throws(PrinterError) {
        let names = BambuFileName(name)
        try await use { channel throws(PrinterError) in
            try await check(channel, names, options)
        }
        let upload = BambuUpload(target: target)
        do throws(PrinterError) {
            try await upload.send(file, as: names.file, progress: progress)
        } catch {
            // The same access code was right a moment ago.
            throw error.kind == .wrongCredentials ? .notAllowed : error
        }
        if Task.isCancelled {
            await upload.delete([names.file])
            throw .canceled
        }
        guard options.startsPrinting else { return }
        // From here on the print may have started, so it is too late to cancel.
        try await toTheEnd { () async throws(PrinterError) in try await self.start(names, options) }
    }

    private func check(_ channel: BambuChannel, _ names: BambuFileName, _ options: PrintOptions) async throws(PrinterError) {
        let report = try await channel.completeReport()
        if options.startsPrinting {
            if report.needsSignedOrders { throw .notAllowed }
            if report.isPrinting { throw .busy }
            if report.isChangingFilament { throw .changingFilament }
        }
        // It may still be reading it. Some models give the name of a file inside of ours, so the name of the print counts too.
        if report.isPrinting, report.file == names.file || report.print["subtask_name"]?.text == names.title {
            throw PrinterError(.busy, "The printer is printing a file with this name. Choose another name or wait until the print is done.")
        }
    }

    private func start(_ names: BambuFileName, _ options: PrintOptions) async throws(PrinterError) {
        try await use { channel throws(PrinterError) in
            // Somebody else may have started a print in the meantime.
            let now = try await channel.completeReport()
            if now.isPrinting { throw PrinterError(.busy, "The printer has the file, but started another print in the meantime.") }
            if now.isChangingFilament { throw .changingFilament }
            let before = await channel.report
            try await channel.order("project_file", BambuOrder.print(names, options), texts)
            // The printer confirms before it opens the file. If this takes long, the state will tell later.
            let after = try? await channel.report(within: target.limits.start, orThrow: .silent) { report in
                let state = report.print["gcode_state"]
                if state == "RUNNING" || state == "PAUSE" { return true }
                return state == "FAILED" && state != before.print["gcode_state"] || report.errorCode != 0 && report.errorCode != before.errorCode
            }
            if let after, !after.isPrinting, let reason = after.failure(texts, serialNumber: channel.serialNumber) { throw PrinterError(.rejected, reason) }
        }
    }
}

enum BambuOrder {
    /// What `project_file` needs for a file in the storage of the printer.
    ///
    /// No document of Bambu Lab describes it. The fields are those on which the community notes agree, and their meaning is
    /// from upstream's `PrintParams`. README.md lists what still has to be checked on a printer.
    static func print(_ names: BambuFileName, _ options: PrintOptions) -> [String: JSON] {
        // One entry for each filament slot of the plate, used or not.
        let trays = (options.trays.isEmpty ? [nil] : options.trays).map(BambuTray.order)
        return [
            // Our files have one plate.
            "param": "Metadata/plate_1.gcode",
            "url": .text("ftp:///" + names.file),
            "file": .text(names.file),
            "subtask_name": .text(names.title),
            // Empty: not checked. BambuUpload has compared the size.
            "md5": "",
            // Numbers of Bambu Lab's cloud, which a local print does not have.
            "project_id": "0", "profile_id": "0", "task_id": "0", "subtask_id": "0",
            // The printer compares the plate by itself, where it can.
            "bed_type": "auto",
            // Two spellings, because the notes do not agree, and the numbers that newer models have for "off, on, automatic".
            "bed_leveling": .bool(options.levelsBed), "bed_levelling": .bool(options.levelsBed), "auto_bed_leveling": options.levelsBed ? 1 : 0,
            "flow_cali": .bool(options.calibratesFlow), "extrude_cali_flag": options.calibratesFlow ? 1 : 0,
            "timelapse": .bool(options.recordsTimelapse),
            // As upstream sets them for several printers at once.
            "vibration_cali": false, "layer_inspect": true,
            "use_ams": .bool(trays.contains { $0.number >= 0 }),
            "ams_mapping": .list(trays.map { .number(Double($0.number)) }),
            "ams_mapping2": .list(trays.map { ["ams_id": .number(Double($0.unit)), "slot_id": .number(Double($0.slot))] }),
        ]
    }
}
