import Foundation
import SlicerEngine

/// One announcement of a printer.
struct Announcement: Sendable, Equatable {
    let printer: FoundPrinter
    /// Which one describes the printer when several do. The lowest wins.
    var rank = 0
    /// Two announcements that share one of these are about the same printer.
    let marks: Set<String>
}

/// What one part of the search knows at the moment.
struct SearchReport: Sendable, Equatable {
    /// Of each part. Nobody has so many printers, so the rest would be a fault or an attack.
    static let limit = 200

    var announcements: [Announcement] = []
    var problem: PrinterSearchProblem?
}

extension PrinterSearchResults {
    init(_ reports: [SearchReport]) {
        var printers: [FoundPrinter] = [], marks: Set<String> = []
        // In a fixed order, so that the same announcements always give the same list.
        for next in reports.flatMap(\.announcements).sorted(by: { ($0.rank, $0.printer.id, $0.printer.name) < ($1.rank, $1.printer.id, $1.printer.name) }) {
            if marks.isDisjoint(with: next.marks) { printers.append(next.printer) }
            marks.formUnion(next.marks)
        }
        var problems: [PrinterSearchProblem] = []
        for problem in reports.compactMap(\.problem).sorted(by: { ($0.kind.rawValue, $0.message) < ($1.kind.rawValue, $1.message) }) where !problems.contains(problem) {
            // Without the permission nothing else can work either.
            if problem.kind == .failed, problems.contains(.localNetworkDenied) { continue }
            problems.append(problem)
        }
        self.init(printers: printers.sorted {
            switch $0.name.localizedStandardCompare($1.name) {
            case .orderedAscending: true
            case .orderedDescending: false
            case .orderedSame: $0.id < $1.id
            }
        }, problems: problems)
    }
}

/// Everything here comes from devices that nobody has checked.
enum NetworkText {
    /// One line for the screen, without invisible characters and not too long. nil when nothing is left.
    static func shown(_ text: String?, atMost limit: Int = 60) -> String? {
        var scalars = String.UnicodeScalarView()
        for scalar in (text ?? "").unicodeScalars {
            switch scalar.properties.generalCategory {
            case .spaceSeparator, .lineSeparator, .paragraphSeparator, .control: if scalars.last.map({ $0 != " " }) ?? false { scalars.append(" ") }
            // Also characters that turn the direction of the text around.
            case .format, .surrogate, .privateUse, .unassigned: continue
            default: scalars.append(scalar)
            }
            if scalars.count == limit { break }
        }
        let line = String(scalars).trimmingCharacters(in: .whitespaces)
        return line.isEmpty ? nil : line
    }

    /// The name of a device as it can be in an address, without the dot at the end. nil when it is not one.
    static func host(_ text: String) -> String? {
        let name = text.hasSuffix(".") ? String(text.dropLast()) : text
        let labels = name.split(separator: ".", omittingEmptySubsequences: false)
        let isName = name.utf8.count <= 253 && labels.allSatisfy { label in
            (1...63).contains(label.utf8.count) && label.utf8.allSatisfy { isLetterOrDigit($0) || $0 == UInt8(ascii: "-") || $0 == UInt8(ascii: "_") }
        }
        // Not a number, which could be read as an IP address, and not this device itself.
        guard isName, let last = labels.last?.lowercased(), last.first?.isLetter == true, last != "localhost" else { return nil }
        return name
    }

    /// The folder on a server: "" or "/one/two". nil when it cannot be in an address.
    static func path(_ text: String?) -> String? {
        let parts = (text ?? "").split(separator: "/")
        let isPath = (text ?? "").utf8.count <= 100 && parts.allSatisfy { part in
            part != "." && part != ".." && part.utf8.allSatisfy { isLetterOrDigit($0) || "-_.~".utf8.contains($0) }
        }
        return isPath ? parts.map { "/" + $0 }.joined() : nil
    }

    private static func isLetterOrDigit(_ byte: UInt8) -> Bool {
        switch byte {
        case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "0")...UInt8(ascii: "9"): true
        default: false
        }
    }
}
