import Foundation
@testable import PrinterFinder
import SlicerEngine
import Synchronization
import Testing

/// Waits for the first results that are right. Patient, because this Mac may have a lot to do.
@discardableResult
func wait(_ stream: AsyncStream<PrinterSearchResults>, _ comment: Comment? = nil, sourceLocation: SourceLocation = #_sourceLocation,
          until isRight: @escaping @Sendable (PrinterSearchResults) -> Bool) async -> PrinterSearchResults? {
    let result = await withTaskGroup(of: PrinterSearchResults?.self) { group in
        group.addTask { await stream.first { isRight($0) } }
        group.addTask {
            try? await Task.sleep(for: .seconds(60))
            return nil
        }
        defer { group.cancelAll() }
        return await group.next() ?? nil
    }
    if result == nil { Issue.record(comment ?? "The results did not come", sourceLocation: sourceLocation) }
    return result
}

/// A part of the search that reports what the test says.
final class PretendedPart: Sendable {
    private let running = Mutex<[AsyncStream<SearchReport>.Continuation]>([])
    private let counts = Mutex((started: 0, ended: 0))

    var started: Int { counts.withLock { $0.started } }
    var ended: Int { counts.withLock { $0.ended } }

    func run() -> AsyncStream<SearchReport> {
        let (stream, continuation) = AsyncStream.makeStream(of: SearchReport.self)
        continuation.onTermination = { [weak self] _ in self?.counts.withLock { $0.ended += 1 } }
        counts.withLock { $0.started += 1 }
        running.withLock { $0.append(continuation) }
        return stream
    }

    func report(_ printers: FoundPrinter..., problem: PrinterSearchProblem? = nil) {
        for part in running.withLock({ $0 }) { part.yield(SearchReport(announcements: printers.map { Announcement(printer: $0, marks: [$0.id]) }, problem: problem)) }
    }
}

/// Waits until something is true.
func wait(_ sourceLocation: SourceLocation = #_sourceLocation, for isTrue: () async -> Bool) async {
    for _ in 0..<6000 {
        if await isTrue() { return }
        try? await Task.sleep(for: .milliseconds(10))
    }
    Issue.record("It did not happen", sourceLocation: sourceLocation)
}

struct SearchTests {
    private let one = FoundPrinter(id: "1", name: "One", link: .octoprint, address: "one.local")
    private let two = FoundPrinter(id: "2", name: "Two", link: .moonraker, address: "two.local:7125")

    @Test func runsAsLongAsSomebodyListens() async {
        let part = PretendedPart(), search = PrinterSearch(parts: [part.run])
        #expect(part.started == 0)
        var first = Optional(await search.results()), second = Optional(await search.results())
        await wait { part.started == 1 }
        part.report(one)
        await wait(first!) { $0.printers == [one] }
        await wait(second!) { $0.printers == [one] }
        first = nil
        part.report(one, two)
        await wait(second!) { $0.printers == [one, two] }
        #expect(part.ended == 0)
        second = nil
        await wait { part.ended == 1 }
        #expect(part.started == 1)

        // From nothing, because what was found may be gone.
        let third = await search.results()
        #expect(await third.first { _ in true } == PrinterSearchResults())
        await wait { part.started == 2 }
        part.report(two)
        await wait(third) { $0.printers == [two] }
    }

    @Test func whoComesLaterKnowsTheSame() async {
        let part = PretendedPart(), search = PrinterSearch(parts: [part.run])
        let first = await search.results()
        await wait { part.started == 1 }
        part.report(one)
        await wait(first) { $0.printers == [one] }
        let second = await search.results()
        #expect(await second.first { _ in true }?.printers == [one])
        #expect(part.started == 1)
    }

    @Test func partsDoNotDependOnEachOther() async {
        let hosts = PretendedPart(), bambu = PretendedPart(), search = PrinterSearch(parts: [hosts.run, bambu.run])
        let results = await search.results()
        await wait { hosts.started == 1 && bambu.started == 1 }
        bambu.report(problem: .bambuFailed)
        hosts.report(one, two)
        await wait(results) { $0 == PrinterSearchResults(printers: [one, two], problems: [.bambuFailed]) }
        hosts.report(two)
        await wait(results) { $0 == PrinterSearchResults(printers: [two], problems: [.bambuFailed]) }
        bambu.report(one)
        await wait(results) { $0 == PrinterSearchResults(printers: [one, two]) }
        hosts.report(problem: .localNetworkDenied)
        await wait(results) { $0 == PrinterSearchResults(printers: [one], problems: [.localNetworkDenied]) }
    }

    /// As on a real iPhone without Apple's entitlement.
    @Test func saysThatItCannotHearBambuLab() async {
        let search = PrinterSearch(SearchOptions(hearsBambuLab: false, types: []))
        await wait(await search.results()) { $0 == PrinterSearchResults(problems: [.bambuNotPossible]) }
        #expect(PrinterSearch.canHearBambuLab) // this is a Mac
    }

    @Test func servicesForTheInfoPlist() {
        #expect(PrinterSearch.bonjourServices == ["_prusalink._tcp", "_octoprint._tcp", "_moonraker._tcp", "_ultimaker._tcp", "_http._tcp"])
    }
}
