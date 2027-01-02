import Foundation

/// Printers that exist only in the app, for tests and for building the screens. Nothing is sent anywhere.
///
/// The address decides what happens:
/// - "offline": nobody answers
/// - "locked": takes no orders but the one for the light, as a P1S without Developer Mode, and says it with the text the clients have for it
/// - "blocked": Developer Mode is off
/// - "full": no space for a file
/// - "breaks": the connection breaks off halfway through a file
/// - anything else works. Bambu Lab printers want the access code 12345678 and have a certificate to confirm.
public struct MockPrinterService: PrinterService {
    public static let accessCode = "12345678"
    public static let fingerprint = "A1:B2:C3:D4:E5:F6:07:18"

    /// How long one percent of a file or of a print takes.
    let step: Duration
    /// One printer for each ID, so that every connection sees the same print.
    private let printers = Printers()

    public init(step: Duration = .milliseconds(40)) { self.step = step }

    public func connection(to printer: Printer, secret: PrinterSecret) -> any PrinterConnection {
        MockPrinterConnection(printer, secret, step, printers)
    }

    actor Printers {
        private var all: [UUID: MockPrinter] = [:]
        func printer(_ id: UUID, _ make: @Sendable () -> MockPrinter) -> MockPrinter {
            if let known = all[id] { return known }
            let new = make()
            all[id] = new
            return new
        }
    }
}

/// The pretended machine.
actor MockPrinter {
    private(set) var state: PrinterState
    private var listeners: [UUID: AsyncStream<PrinterState>.Continuation] = [:]
    private var job: Task<Void, Never>?
    private let step: Duration

    init(hasTrays: Bool, step: Duration) {
        self.step = step
        state = PrinterState(.idle)
        state.nozzle = .init(current: 26, target: 0)
        state.bed = .init(current: 24, target: 0)
        if hasTrays {
            state.chamber = .init(current: 27, target: 0)
            state.nozzles = [.init(.init(current: 26, target: 0), kind: "0.4 mm, hardened steel")]
            state.units = [.init(id: 0, label: "AMS-A", trays: [0, 1, 2, 3], humidity: 0.3)]
            state.loaded = [0]
            state.fans = [.part: 0, .auxiliary: 0, .chamber: 0.3]
            state.isLightOn = true
            state.speed = .standard
            state.trays = [.init(id: 0, label: "A1", material: "PLA", product: "Bambu PLA Basic", color: "0A2989", remaining: 0.6), .init(id: 1, label: "A2", material: "PLA", product: "Bambu PLA Matte", color: "FFFFFF"),
                           .init(id: 2, label: "A3", material: "PETG", color: "222222"), .init(id: 3, label: "A4", material: nil, color: nil)]
        }
    }

    func listen() -> AsyncStream<PrinterState> {
        let id = UUID()
        if state.isLightOn != nil { state.controls = controls }
        let (stream, continuation) = AsyncStream.makeStream(of: PrinterState.self, bufferingPolicy: .bufferingNewest(1))
        continuation.yield(state)
        listeners[id] = continuation
        continuation.onTermination = { [weak self] _ in Task { await self?.forget(id) } }
        return stream
    }

    private func forget(_ id: UUID) { listeners[id] = nil }

    private func change(_ change: (inout PrinterState) -> Void) {
        change(&state)
        if !state.nozzles.isEmpty, let nozzle = state.nozzle { state.nozzles[0].temperature = nozzle }
        if state.isLightOn != nil { state.controls = controls }
        for listener in listeners.values { listener.yield(state) }
    }

    func start(_ name: String) {
        change {
            $0.activity = .preparing("Heating")
            $0.job = name
            $0.progress = 0
            $0.layer = 0
            $0.layerCount = 100
            $0.remaining = 600
            $0.nozzle = .init(current: 120, target: 220)
            $0.bed = .init(current: 40, target: 55)
        }
        job = Task { [step] in
            try? await Task.sleep(for: step * 10)
            change { $0.activity = .printing; $0.nozzle = .init(current: 220, target: 220); $0.bed = .init(current: 55, target: 55) }
            var percent = 0
            while percent < 100 {
                try? await Task.sleep(for: step)
                if Task.isCancelled { return }
                guard state.activity == .printing else { continue }
                percent += 1
                change { $0.progress = Double(percent) / 100; $0.layer = percent; $0.remaining = Double(100 - percent) * 6 }
            }
            change { $0.activity = .finished; $0.nozzle = .init(current: 180, target: 0); $0.bed = .init(current: 50, target: 0); $0.remaining = 0 }
        }
    }

    /// Where the toolhead is, for tests. nil before it was homed.
    private(set) var position: SIMD3<Double>?
    private var heating: Task<Void, Never>?

    private var controls: PrinterControls {
        var controls = PrinterControls()
        controls.nozzle = 300
        controls.bed = 110
        controls.fans = Set(PrinterFan.allCases)
        controls.hasLight = true
        controls.hasSpeed = !state.isFree
        controls.canMove = state.isFree
        controls.extruding = state.isFree && (state.nozzle?.current ?? 0) >= 170 ? [0] : []
        if state.isFree {
            controls.loading = Set(state.trays.filter { $0.material != nil && !state.loaded.contains($0.id) }.map(\.id))
            controls.unloading = state.loaded
            controls.drying = [0: .init(temperature: 45...65, hours: 1...24, usualTemperature: 50, usualHours: 12, canRotate: true)]
        } else {
            controls.dryingObstacles = [0: "The printer is busy with another task."]
        }
        if state.units.contains(where: { $0.drying != nil }) { (controls.stopsDrying, controls.drying, controls.dryingObstacles) = ([0], [:], [:]) }
        return controls
    }

    /// False when it is not possible now.
    func perform(_ command: PrinterCommand) -> Bool {
        let controls = controls
        switch command {
        case .nozzleTemperature(let degrees, let nozzle):
            guard nozzle == 0, degrees >= 0, degrees <= controls.nozzle ?? 0 else { return false }
            change { $0.nozzle = .init(current: $0.nozzle?.current ?? 0, target: degrees) }
        case .bedTemperature(let degrees):
            guard degrees >= 0, degrees <= controls.bed ?? 0 else { return false }
            change { $0.bed = .init(current: $0.bed?.current ?? 0, target: degrees) }
        case .chamberTemperature: return false
        case .fan(let fan, let part):
            guard controls.fans.contains(fan), (0...1).contains(part) else { return false }
            change { $0.fans[fan] = part }
        case .light(let isOn): change { $0.isLightOn = isOn }
        case .speed(let speed):
            guard controls.hasSpeed else { return false }
            change { $0.speed = speed }
        case .home:
            guard controls.canMove else { return false }
            position = .zero
        case .move(let axis, let distance):
            guard controls.canMove else { return false }
            position = position ?? .zero
            switch axis {
            case .x: position!.x += distance
            case .y: position!.y += distance
            case .z: position!.z += distance
            }
        case .extrude(_, let nozzle): return controls.extruding.contains(nozzle)
        }
        heat()
        return true
    }

    /// False when it is not possible now.
    func perform(_ command: FilamentCommand) -> Bool {
        let controls = controls
        func setDrying(_ drying: PrinterState.Drying?) { change { $0.units = $0.units.map { .init(id: $0.id, label: $0.label, trays: $0.trays, humidity: $0.humidity, nozzle: $0.nozzle, drying: drying) } } }
        switch command {
        case .load(let tray):
            guard controls.loading.contains(tray) else { return false }
            exchange(to: [tray])
        case .unload(let tray):
            guard controls.unloading.contains(tray) else { return false }
            exchange(to: [])
        case .dry(let unit, let temperature, let hours, _):
            guard let limits = controls.drying[unit], limits.temperature.contains(temperature), limits.hours.contains(hours) else { return false }
            setDrying(.init(temperature: temperature, remaining: Double(hours) * 3600))
        case .stopDrying(let unit):
            guard controls.stopsDrying.contains(unit) else { return false }
            setDrying(nil)
        }
        return true
    }

    private func exchange(to loaded: Set<Int>) {
        change { $0.activity = .preparing("Changing filament") }
        Task { [step] in
            try? await Task.sleep(for: step * 20)
            change { $0.activity = .idle; $0.loaded = loaded }
        }
    }

    private func heat() {
        heating?.cancel()
        heating = Task { [step] in
            while !Task.isCancelled {
                func next(_ t: PrinterState.Temperature?) -> PrinterState.Temperature? {
                    t.map { .init(current: $0.current + max(-10, min(10, max($0.target, 25) - $0.current)), target: $0.target) }
                }
                let (nozzle, bed) = (next(state.nozzle), next(state.bed))
                guard nozzle != state.nozzle || bed != state.bed else { return }
                change { $0.nozzle = nozzle; $0.bed = bed }
                try? await Task.sleep(for: step)
            }
        }
    }

    func pause() -> Bool {
        guard state.activity == .printing else { return false }
        change { $0.activity = .paused(nil) }
        return true
    }

    func resume() -> Bool {
        guard case .paused = state.activity else { return false }
        change { $0.activity = .printing }
        return true
    }

    func stop() -> Bool {
        guard !state.isFree else { return false }
        job?.cancel()
        change { $0.activity = .failed("Stopped"); $0.nozzle = .init(current: 180, target: 0); $0.bed = .init(current: 50, target: 0); $0.remaining = nil }
        return true
    }
}

actor MockPrinterConnection: PrinterConnection {
    private let printer: Printer
    private let secret: PrinterSecret
    private let step: Duration
    private let printers: MockPrinterService.Printers

    init(_ printer: Printer, _ secret: PrinterSecret, _ step: Duration, _ printers: MockPrinterService.Printers) {
        self.printer = printer
        self.secret = secret
        self.step = step
        self.printers = printers
    }

    private func machine() async -> MockPrinter {
        await printers.printer(printer.id) { [link = printer.link, step] in MockPrinter(hasTrays: link == .bambuLAN, step: step) }
    }

    /// Everything that can be wrong before a printer listens.
    private func check() async throws(PrinterError) {
        try? await Task.sleep(for: step * 5)
        if Task.isCancelled { throw PrinterError(.canceled, "Canceled.") }
        switch printer.address {
        case "offline": throw PrinterError(.unreachable, "No printer answers at this address. Check that it is on and in the same network.")
        case "blocked": throw PrinterError(.notAllowed, "The printer refuses the connection. Turn on LAN Only mode and Developer Mode in its settings.")
        default: break
        }
        guard printer.link == .bambuLAN else { return }
        guard printer.certificate == MockPrinterService.fingerprint else {
            throw PrinterError(.untrustedCertificate(fingerprint: MockPrinterService.fingerprint), "This printer is not known yet.")
        }
        guard secret.value == MockPrinterService.accessCode else {
            throw PrinterError(.wrongCredentials, "The access code is wrong. It is shown on the printer, in the network settings.")
        }
    }

    func identify() async throws(PrinterError) -> PrinterIdentity {
        try await check()
        return printer.link == .bambuLAN
            ? PrinterIdentity(model: "Bambu Lab X1 Carbon", serialNumber: printer.serialNumber, firmware: "01.09.00.00")
            : PrinterIdentity(model: nil, serialNumber: nil, firmware: "mock")
    }

    func states() -> AsyncStream<PrinterState> {
        AsyncStream { continuation in
            let task = Task {
                continuation.yield(PrinterState(.connecting))
                do throws(PrinterError) {
                    try await check()
                    for await state in await machine().listen() { continuation.yield(state) }
                } catch {
                    continuation.yield(PrinterState(.offline(error.message)))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func send(_ file: URL, as name: String, options: PrintOptions, progress: @escaping @Sendable (Double) -> Void) async throws(PrinterError) {
        try await check()
        let machine = await machine()
        if options.startsPrinting, await !machine.state.isFree { throw PrinterError(.busy, "The printer is busy. Wait until its print is done.") }
        guard (try? file.checkResourceIsReachable()) == true else { throw PrinterError(.rejected, "The file is gone. Slice the plate again.") }
        if printer.address == "full" { throw PrinterError(.storageFull, "The printer has no space left for this file.") }
        for percent in 0...100 {
            do { try await Task.sleep(for: step) } catch { throw PrinterError(.canceled, "Sending was canceled.") }
            if printer.address == "breaks", percent == 50 { throw PrinterError(.interrupted, "The connection broke off. Nothing was printed.") }
            progress(Double(percent) / 100)
        }
        if options.startsPrinting { await machine.start(name) }
    }

    func pause() async throws(PrinterError) { try await control { await $0.pause() } }
    func resume() async throws(PrinterError) { try await control { await $0.resume() } }
    func stop() async throws(PrinterError) { try await control { await $0.stop() } }

    func perform(_ command: PrinterCommand) async throws(PrinterError) {
        try await check()
        if printer.address == "locked" {
            if case .light = command {} else { throw PrinterError(.rejected, "Failed to start a new task: filament loading/unloading not completed. [0502-4007]") }
        }
        guard await machine().perform(command) else { throw PrinterError(.notAllowed, "The printer cannot do that now.") }
    }

    func perform(_ command: FilamentCommand) async throws(PrinterError) {
        try await check()
        guard await machine().perform(command) else { throw PrinterError(.notAllowed, "The printer cannot do that now.") }
    }

    private func control(_ action: (MockPrinter) async -> Bool) async throws(PrinterError) {
        try await check()
        guard await action(machine()) else { throw PrinterError(.rejected, "The printer is not printing any more.") }
    }
}
