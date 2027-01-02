import Foundation
import SlicerEngine

/// The names of Bambu Lab's models by the codes that printers announce, such as "C12" for "Bambu Lab P1S".
///
/// Upstream ships them in resources/printers. ios/scripts/core/printer_errors.py makes one small file of them, which the app
/// can hand over. Without it found printers have no model.
public struct BambuModelNames: Sendable {
    private let names: [String: String]

    /// - Parameter url: bambu-models.json, made by printer_errors.py.
    public init(contentsOf url: URL? = nil) {
        names = url.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
    }

    func name(of code: String?) -> String? { code.flatMap { names[$0] } }
}

/// How a printer of Bambu Lab announces itself: a NOTIFY of SSDP, sent to everybody every few seconds.
///
/// Bambu Lab has not published it. The fields are from community notes, unofficial, and no real printer was met yet.
enum BambuNotice: Equatable {
    case here(FoundPrinter)
    /// SSDP's way to say goodbye, with the serial number. Nobody has written down whether these printers do it.
    case gone(String)

    /// Longer ones are not from a printer.
    static let longest = 4096

    /// nil when it is something else. Other devices use SSDP too.
    init?(_ data: Data, _ models: BambuModelNames) {
        guard data.count <= Self.longest else { return nil }
        var lines = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline)[...]
        guard lines.popFirst()?.hasPrefix("NOTIFY ") == true else { return nil }
        var fields: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].lowercased()
            if fields[key] == nil { fields[key] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces) }
        }
        guard fields["nt"]?.hasPrefix("urn:bambulab-com:device:3dprinter:") == true, let serial = fields["usn"]?.uppercased(),
              (8...32).contains(serial.count), serial.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
        if fields["nts"] == "ssdp:byebye" {
            self = .gone(serial)
            return
        }
        guard let address = fields["location"].flatMap(Self.address) else { return nil }
        let model = models.name(of: fields["devmodel.bambu.com"])
        self = .here(FoundPrinter(id: serial, name: NetworkText.shown(fields["devname.bambu.com"]) ?? model ?? serial, link: .bambuLAN,
                                  address: address, serialNumber: serial, model: model))
    }

    /// Only an IPv4 address of a single device, as it is usually written.
    private static func address(_ text: String) -> String? {
        let numbers = text.split(separator: ".").compactMap { UInt8($0) }
        return numbers.count == 4 && (1...223).contains(numbers[0]) && numbers.map(String.init).joined(separator: ".") == text ? text : nil
    }
}

/// The printers of Bambu Lab that have announced themselves lately.
struct BambuNotices {
    let limit: Int
    private var heard: [String: (printer: FoundPrinter, at: ContinuousClock.Instant)] = [:]

    init(limit: Int) { self.limit = limit }

    var announcements: [Announcement] { heard.values.map { Announcement(printer: $0.printer, marks: [$0.printer.id]) } }

    mutating func hear(_ notice: BambuNotice, at now: ContinuousClock.Instant) {
        switch notice {
        case .here(let printer): if heard[printer.id] != nil || heard.count < limit { heard[printer.id] = (printer, now) }
        case .gone(let serial): heard[serial] = nil
        }
    }

    /// Forgets who has been silent since then.
    mutating func forget(before then: ContinuousClock.Instant) { heard = heard.filter { $0.value.at >= then } }
}
