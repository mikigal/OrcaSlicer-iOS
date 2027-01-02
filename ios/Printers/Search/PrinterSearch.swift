import Foundation

/// Finds printers that announce themselves in the local network. It connects to none of them and saves nothing.
public actor PrinterSearch {
    /// Whether the announcements of Bambu Lab's printers can be heard. On an iPhone or iPad that takes an entitlement from
    /// Apple, `com.apple.developer.networking.multicast`. Without it the system withholds them and does not tell, and an app
    /// cannot ask for its own entitlements. The simulator and the Mac do not need it.
    public static var canHearBambuLab: Bool {
        #if os(macOS) || targetEnvironment(simulator)
        true
        #else
        false
        #endif
    }

    /// What `NSBonjourServices` in the app's Info.plist has to list. iOS refuses to search for anything else.
    public static let bonjourServices = BonjourType.allCases.map(\.rawValue)

    private let parts: [@Sendable () -> AsyncStream<SearchReport>]
    private var reports: [Int: SearchReport] = [:]
    private var current = PrinterSearchResults()
    private var listeners: [UUID: AsyncStream<PrinterSearchResults>.Continuation] = [:]
    private var searching: Task<Void, Never>?

    /// - Parameter models: the names of Bambu Lab's models.
    /// - Parameter hearsBambuLab: pass true on a real device once the app has the entitlement.
    public init(models: BambuModelNames = BambuModelNames(), hearsBambuLab: Bool = PrinterSearch.canHearBambuLab) {
        self.init(SearchOptions(models: models, hearsBambuLab: hearsBambuLab))
    }

    init(_ options: SearchOptions) {
        self.init(parts: options.types.map { type in { BonjourBrowser.reports(of: type, options) } } + [{ BambuListener.reports(options) }])
    }

    init(parts: [@Sendable () -> AsyncStream<SearchReport>]) { self.parts = parts }

    /// What is known now and every change, until the caller stops listening. The search runs as long as somebody listens, and
    /// starts from nothing each time. The first use makes the system ask the person whether the app may use the local network.
    public func results() -> AsyncStream<PrinterSearchResults> {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: PrinterSearchResults.self, bufferingPolicy: .bufferingNewest(1))
        continuation.onTermination = { [weak self] _ in Task { await self?.forget(id) } }
        listeners[id] = continuation
        continuation.yield(current)
        // Holds on to this search until nobody listens any more.
        if searching == nil { searching = Task { await search() } }
        return stream
    }

    private func forget(_ id: UUID) {
        listeners[id] = nil
        guard listeners.isEmpty else { return }
        searching?.cancel()
        searching = nil
        reports = [:]
        current = PrinterSearchResults()
    }

    private func search() async {
        await withTaskGroup { group in
            for (number, part) in parts.enumerated() {
                group.addTask { for await report in part() { await self.take(report, from: number) } }
            }
        }
    }

    private func take(_ report: SearchReport, from part: Int) {
        // Not from an earlier search that has just ended.
        guard !Task.isCancelled else { return }
        reports[part] = report
        let new = PrinterSearchResults(Array(reports.values))
        guard new != current else { return }
        current = new
        for listener in listeners.values { listener.yield(new) }
    }
}
