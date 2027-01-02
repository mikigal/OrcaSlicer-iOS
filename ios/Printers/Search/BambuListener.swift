import Dispatch
import Foundation
import SlicerEngine

/// Hears the announcements of Bambu Lab's printers. Says nothing itself.
///
/// The system tells on a queue when something has arrived, and this actor runs on the same one.
actor BambuListener {
    private struct Ear {
        let socket: AnnouncementSocket
        let source: any DispatchSourceRead
    }

    private let options: SearchOptions
    private let output: AsyncStream<SearchReport>.Continuation
    private let queue = DispatchSerialQueue(label: "bambu-search")
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    /// By port.
    private var ears: [UInt16: Ear] = [:]
    private var notices: BambuNotices
    private var last: SearchReport?
    private var listening: Task<Void, Never>?
    private var isStopped = false

    static func reports(_ options: SearchOptions) -> AsyncStream<SearchReport> {
        let (stream, output) = AsyncStream.makeStream(of: SearchReport.self, bufferingPolicy: .bufferingNewest(1))
        guard options.hearsBambuLab else {
            output.yield(SearchReport(problem: .bambuNotPossible))
            output.finish()
            return stream
        }
        let listener = BambuListener(options, output)
        output.onTermination = { _ in Task { await listener.stop() } }
        Task { await listener.start() }
        return stream
    }

    private init(_ options: SearchOptions, _ output: AsyncStream<SearchReport>.Continuation) {
        self.options = options
        self.output = output
        notices = BambuNotices(limit: options.limit)
    }

    private func start() {
        guard !isStopped else { return }
        listening = Task { [pause = options.pause] in
            while !Task.isCancelled {
                listen()
                // Not longer, because a printer that is gone should not stay in the list for much longer than it has to.
                try? await Task.sleep(for: min(pause, .seconds(5)))
            }
        }
    }

    private func stop() {
        isStopped = true
        listening?.cancel()
        for port in ears.keys { close(port) }
    }

    /// Opens what is not open yet, and forgets printers that are silent.
    private func listen() {
        for port in options.bambuPorts where ears[port] == nil { open(port) }
        // Also the networks that have come since the last time.
        for ear in ears.values { ear.socket.joinGroup() }
        notices.forget(before: .now - options.forgetsAfter)
        report()
    }

    private func report() {
        let new = SearchReport(announcements: notices.announcements.sorted { $0.printer.id < $1.printer.id }, problem: ears.count < options.bambuPorts.count ? .bambuFailed : nil)
        guard new != last, !isStopped else { return }
        last = new
        output.yield(new)
    }

    // MARK: Ports

    private func open(_ port: UInt16) {
        guard let socket = AnnouncementSocket(port: port, isOnlyThisDevice: options.isOnlyThisDevice) else { return }
        let source = DispatchSource.makeReadSource(fileDescriptor: socket.descriptor, queue: queue)
        source.setEventHandler { [weak self] in self?.assumeIsolated { $0.read(port) } }
        source.setCancelHandler { socket.close() }
        source.activate()
        ears[port] = Ear(socket: socket, source: source)
    }

    private func close(_ port: UInt16) {
        ears[port]?.source.cancel()
        ears[port] = nil
    }

    private func read(_ port: UInt16) {
        guard let socket = ears[port]?.socket else { return }
        // Not endless, so that nobody can keep this queue busy. What is left starts this function again.
        for _ in 0..<100 {
            switch socket.receive(atMost: BambuNotice.longest) {
            case .data(let data): if let notice = BambuNotice(data, options.models) { notices.hear(notice, at: .now) }
            case .nothing: return report()
            // iOS takes the sockets of an app that it has stopped for a while. `listen` opens another one.
            case .broken:
                close(port)
                return report()
            }
        }
        report()
    }
}
