import CPrinterHosts
import Foundation

/// Reaches print hosts: every `PrinterLink` but `.bambuLAN`.
public struct HostPrinterService: PrinterService {
    /// How long to wait between two questions for the state.
    private let interval: Duration
    /// See `ph_printer.test`.
    private let test: String?

    public init() { self.init(interval: .seconds(2), test: nil) }

    init(interval: Duration, test: String?) {
        self.interval = interval
        self.test = test
    }

    public func connection(to printer: Printer, secret: PrinterSecret) -> any PrinterConnection {
        HostConnection(printer, secret, interval, test)
    }
}

/// Nothing stays open between two calls, because print hosts speak HTTP.
actor HostConnection: PrinterConnection {
    private let printer: Printer
    private let interval: Duration
    /// Or what is wrong with the address. Each call tells it.
    private let handle: Result<HostHandle, PrinterError>

    init(_ printer: Printer, _ secret: PrinterSecret, _ interval: Duration, _ test: String?) {
        self.printer = printer
        self.interval = interval
        do throws(PrinterError) { handle = .success(try HostHandle(printer, secret, test: test)) } catch { handle = .failure(error) }
    }

    func identify() async throws(PrinterError) -> PrinterIdentity {
        struct Identity: Decodable, Sendable { let model, serial, firmware: String? }
        let handle = try handle.get()
        let identity = try await onOwnThread { canceler throws(PrinterError) in
            try decodeHost(Identity.self) { ph_identify(handle.pointer, canceler.pointer, $0, $1) }
        }
        return PrinterIdentity(model: identity.model, serialNumber: identity.serial, firmware: identity.firmware)
    }

    func send(_ file: URL, as name: String, options: PrintOptions, progress: @escaping @Sendable (Double) -> Void) async throws(PrinterError) {
        struct Sent: Decodable, Sendable { let name: String, started: Bool }
        let handle = try handle.get()
        _ = try await onOwnThread { canceler throws(PrinterError) in
            try decodeHost(Sent.self) { json, error in
                withCStrings([file.path(percentEncoded: false), name]) { texts in
                    var description = ph_file(path: texts[0], name: texts[1], start_print: options.startsPrinting, level_bed: options.levelsBed,
                                              calibrate_flow: options.calibratesFlow, record_timelapse: options.recordsTimelapse)
                    return withUnsafePointer(to: progress) { progress in
                        var listener = ph_progress(context: UnsafeMutableRawPointer(mutating: progress)) { context, fraction in
                            context!.assumingMemoryBound(to: (@Sendable (Double) -> Void).self).pointee(fraction)
                        }
                        return ph_send(handle.pointer, &description, &listener, canceler.pointer, json, error)
                    }
                }
            }
        }
    }

    func pause() async throws(PrinterError) { try await control(PH_PAUSE) }
    func resume() async throws(PrinterError) { try await control(PH_RESUME) }
    func stop() async throws(PrinterError) { try await control(PH_STOP) }

    private func control(_ action: ph_action) async throws(PrinterError) {
        let handle = try handle.get()
        try await onOwnThread { canceler throws(PrinterError) in
            try checkHost { ph_control(handle.pointer, action, canceler.pointer, $0) }
        }
    }

    // MARK: State

    func states() -> AsyncStream<PrinterState> {
        let (stream, continuation) = AsyncStream.makeStream(of: PrinterState.self, bufferingPolicy: .bufferingNewest(1))
        let asking = Task {
            var last = PrinterState(.connecting), failures = 0
            continuation.yield(last)
            while !Task.isCancelled {
                let state: PrinterState
                do throws(PrinterError) {
                    state = try await readState()
                    failures = 0
                } catch {
                    if error.kind == .canceled { break }
                    // Not finished or failed: nobody knows what the printer is doing now.
                    state = PrinterState(.offline(error.message))
                    failures += 1
                }
                if state != last { continuation.yield(state) }
                last = state
                // Less often the longer nobody answers: up to 16 times the usual wait.
                try? await Task.sleep(for: interval * (1 << min(max(failures - 1, 0), 4)))
            }
            continuation.finish()
        }
        continuation.onTermination = { _ in asking.cancel() }
        return stream
    }

    private func readState() async throws(PrinterError) -> PrinterState {
        let handle = try handle.get()
        let answer = try await onOwnThread { canceler throws(PrinterError) in
            try decodeHost(HostState.self) { ph_state(handle.pointer, canceler.pointer, $0, $1) }
        }
        return PrinterState(answer)
    }
}

/// What `ph_state` returns.
struct HostState: Decodable, Sendable {
    struct Heater: Decodable, Sendable {
        let current: Double
        let target: Double?
    }
    let activity: String
    let message, job: String?
    let progress, remaining: Double?
    let layer, layerCount: Int?
    let nozzle, bed, chamber: Heater?
}

extension PrinterState {
    init(_ state: HostState) {
        switch state.activity {
        case "idle": self.init(.idle)
        case "preparing": self.init(.preparing(state.message ?? "Preparing"))
        case "printing": self.init(.printing)
        case "paused": self.init(.paused(state.message))
        case "finished": self.init(.finished)
        case "failed": self.init(.failed(state.message ?? "The print failed."))
        default: self.init(.offline(state.message ?? "The printer is not ready."))
        }
        func temperature(_ heater: HostState.Heater?) -> Temperature? {
            heater.map { Temperature(current: $0.current, target: $0.target ?? 0) }
        }
        job = state.job
        progress = state.progress
        remaining = state.remaining
        layer = state.layer
        layerCount = state.layerCount
        nozzle = temperature(state.nozzle)
        bed = temperature(state.bed)
        chamber = temperature(state.chamber)
    }
}
