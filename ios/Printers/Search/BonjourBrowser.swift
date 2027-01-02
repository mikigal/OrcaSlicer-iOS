import Dispatch
import Foundation
import Network
import SlicerEngine
import dnssd

/// Follows one type of service: who announces it, and where each of them is.
///
/// Bonjour calls back on a queue, and this actor runs on the same one.
actor BonjourBrowser {
    private struct Entry {
        let printer: BonjourPrinter
        /// As long as the host and port are not known, or may have changed.
        var question: BonjourQuestion?
        var announcement: Announcement?
    }

    private struct Name: Hashable {
        let service, domain: String
    }

    private let type: BonjourType
    private let options: SearchOptions
    private let output: AsyncStream<SearchReport>.Continuation
    private let queue = DispatchSerialQueue(label: "bonjour-search")
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private var browser: NWBrowser?
    /// Counts the browsers, so that nobody listens to an old one.
    private var attempt = 0
    private var works = false
    private var isStopped = false
    private var entries: [Name: Entry] = [:]
    private var problem: PrinterSearchProblem?
    private var last: SearchReport?

    static func reports(of type: BonjourType, _ options: SearchOptions) -> AsyncStream<SearchReport> {
        let (stream, output) = AsyncStream.makeStream(of: SearchReport.self, bufferingPolicy: .bufferingNewest(1))
        let browser = BonjourBrowser(type, options, output)
        output.onTermination = { _ in Task { await browser.stop() } }
        Task { await browser.start() }
        return stream
    }

    init(_ type: BonjourType, _ options: SearchOptions, _ output: AsyncStream<SearchReport>.Continuation) {
        self.type = type
        self.options = options
        self.output = output
    }

    func start() {
        guard !isStopped else { return }
        // Whoever has left in the meantime is not reported as gone by a new browser.
        endSearch()
        attempt += 1
        works = false
        let attempt = attempt, parameters = NWParameters()
        if options.isOnlyThisDevice { parameters.requiredInterfaceType = .loopback }
        // With the record, so that no other device in _http._tcp has to be asked for anything.
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: type.rawValue, domain: "local."), using: parameters)
        browser.stateUpdateHandler = { [weak self] state in self?.assumeIsolated { $0.browser(attempt, is: state) } }
        browser.browseResultsChangedHandler = { [weak self] results, changes in self?.assumeIsolated { $0.browser(attempt, found: results, changes) } }
        browser.start(queue: queue)
        self.browser = browser
    }

    func stop() {
        isStopped = true
        endSearch()
    }

    private func endSearch() {
        browser?.cancel()
        browser = nil
        for entry in entries.values { entry.question?.cancel() }
        entries = [:]
    }

    private func report() {
        let new = SearchReport(announcements: entries.values.compactMap(\.announcement).sorted { $0.printer.id < $1.printer.id }, problem: problem)
        guard new != last, !isStopped else { return }
        last = new
        output.yield(new)
    }

    // MARK: State

    func browser(_ attempt: Int, is state: NWBrowser.State) {
        guard attempt == self.attempt, !isStopped else { return }
        switch state {
        case .ready:
            works = true
            if problem != nil { later(options.settles) { if $0.works { $0.solved() } } }
        case .waiting(let error), .failed(let error):
            works = false
            // -65555, NoAuth, means that the type is missing in Info.plist.
            problem = error == .dns(DNSServiceErrorType(kDNSServiceErr_PolicyDenied)) ? .localNetworkDenied : .bonjourFailed
            report()
            // A browser that waits may go on by itself. Nobody has written down whether it does after a person has given the
            // permission, so a new one starts anyway.
            later(options.pause) { if !$0.works { $0.start() } }
        default: break
        }
    }

    private func solved() {
        guard problem != nil else { return }
        problem = nil
        report()
    }

    /// Runs `work` after a while, unless another browser has started.
    private func later(_ pause: Duration, _ work: @escaping @Sendable (isolated BonjourBrowser) -> Void) {
        let attempt = attempt
        Task { [weak self] in
            try? await Task.sleep(for: pause)
            await self?.run(work, ifStill: attempt)
        }
    }

    private func run(_ work: @Sendable (isolated BonjourBrowser) -> Void, ifStill attempt: Int) {
        if attempt == self.attempt, !isStopped { work(self) }
    }

    // MARK: Services

    private func browser(_ attempt: Int, found results: Set<NWBrowser.Result>, _ changes: Set<NWBrowser.Result.Change>) {
        guard attempt == self.attempt, !isStopped else { return }
        // A service that has changed may be somewhere else now.
        let changed = Set(changes.compactMap { change in
            switch change {
            case .added(let result), .changed(old: _, new: let result, flags: _): name(of: result)
            default: nil
            }
        })
        let services = results.compactMap { result in name(of: result).map { ($0, result) } }
        var found: [Name: BonjourPrinter] = [:]
        for (name, result) in services {
            found[name] = BonjourService(type: type, name: name.service, record: Self.record(of: result)).printer
        }
        // Always the same ones.
        for (name, _) in found.sorted(by: { $0.key.service < $1.key.service }).dropFirst(options.limit) { found[name] = nil }
        for (name, entry) in entries where found[name] == nil {
            entry.question?.cancel()
            entries[name] = nil
        }
        for (name, printer) in found where entries[name]?.printer != printer || changed.contains(name) {
            entries[name]?.question?.cancel()
            // The old one stays in the list until the answer comes, when it only says something else about itself.
            entries[name] = Entry(printer: printer, announcement: entries[name]?.announcement)
            ask(for: name)
        }
        // Also when it is no printer: the search works.
        if !services.isEmpty { problem = nil }
        report()
    }

    private func name(of result: NWBrowser.Result) -> Name? {
        guard case .service(let name, _, let domain, _) = result.endpoint, options.accepts(name) else { return nil }
        return Name(service: name, domain: domain)
    }

    private static func record(of result: NWBrowser.Result) -> [String: String] {
        guard case .bonjour(let record) = result.metadata else { return [:] }
        var texts: [String: String] = [:]
        for (key, value) in record {
            let key = key.lowercased()
            // The first one counts, says RFC 6763.
            if BonjourType.keys.contains(key), texts[key] == nil, case .string(let text) = value { texts[key] = text }
        }
        return texts
    }

    private func ask(for name: Name) {
        let question = BonjourQuestion(name.service, type.rawValue, name.domain, isOnlyThisDevice: options.isOnlyThisDevice, on: queue) { [weak self] number, answer in
            self?.assumeIsolated { $0.answered(name, number, answer) }
        }
        entries[name]?.question = question
        question.start()
    }

    private func answered(_ name: Name, _ number: Int, _ answer: BonjourQuestion.Answer?) {
        guard let entry = entries[name], entry.question?.number == number else { return }
        entries[name]?.question?.cancel()
        entries[name]?.question = nil
        guard let answer else {
            // The browser says why when it is the permission. Otherwise it may be better in a moment.
            return later(options.pause) { if $0.entries[name] != nil, $0.entries[name]?.question == nil { $0.ask(for: name) } }
        }
        entries[name]?.announcement = entry.printer.announcement(service: name.service, host: answer.host, port: answer.port)
        report()
    }
}
