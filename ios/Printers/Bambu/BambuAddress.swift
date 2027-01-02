import Foundation
import Network
import SlicerEngine

/// Where a printer listens.
public struct BambuPorts: Sendable, Equatable {
    public var messages: UInt16
    public var files: UInt16
    /// The camera of the A1 and P1.
    public var pictures: UInt16
    /// The camera of the X1 and newer models.
    public var video: UInt16

    /// Other ports than the usual ones are for the mock printer.
    public init(messages: UInt16 = 8883, files: UInt16 = 990, pictures: UInt16 = 6000, video: UInt16 = 322) {
        self.messages = messages
        self.files = files
        self.pictures = pictures
        self.video = video
    }
}

/// How long to wait. Tests use shorter times.
struct BambuLimits: Sendable {
    var connect: Duration = .seconds(10)
    var answer: Duration = .seconds(10)
    /// For the first complete state. A P1 needs some seconds to put it together.
    var firstReport: Duration = .seconds(15)
    /// A file that does not get any further.
    var stall: Duration = .seconds(30)
    /// Until the printer has written a complete file. The H2D takes more than 30 seconds (community notes, unofficial).
    var confirmation: Duration = .seconds(120)
    /// For deleting what is left of a broken transfer.
    var cleanUp: Duration = .seconds(10)
    /// Until an accepted print shows up in the state.
    var start: Duration = .seconds(10)
    /// For the next picture of the camera. The A1 and P1 send one every second or two (ha-bambulab, unofficial).
    var picture: Duration = .seconds(20)
    var keepAlive: Duration = .seconds(20)
    var firstPause: Duration = .seconds(1)
    var longestPause: Duration = .seconds(30)
}

/// Everything that is needed to reach one printer.
struct BambuTarget: Sendable {
    static let user = "bblp"

    let host: NWEndpoint.Host
    let ports: BambuPorts
    /// As a person typed it; nil when it is empty.
    let serialNumber: String?
    let certificate: String?
    let secret: PrinterSecret
    let limits: BambuLimits

    /// The address may have a port, which is the one for messages.
    init(_ printer: Printer, _ secret: PrinterSecret, _ ports: BambuPorts, _ limits: BambuLimits) {
        var ports = ports
        var name = printer.address.trimmingCharacters(in: .whitespacesAndNewlines)
        // An IPv6 address has colons of its own, and is in brackets when a port follows.
        if name.hasPrefix("["), let end = name.lastIndex(of: "]") {
            if let port = UInt16(name[end...].dropFirst(2)) { ports.messages = port }
            name = String(name[name.index(after: name.startIndex)..<end])
        } else if name.count(where: { $0 == ":" }) == 1, let colon = name.firstIndex(of: ":"), let port = UInt16(name[name.index(after: colon)...]) {
            ports.messages = port
            name = String(name[..<colon])
        }
        host = NWEndpoint.Host(name)
        self.ports = ports
        // Both end up in commands, so nothing else may get there. Printers use letters and digits only.
        let serial = printer.serialNumber?.uppercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) } ?? ""
        serialNumber = serial.isEmpty ? nil : serial
        certificate = printer.certificate
        self.secret = PrinterSecret(secret.value.filter { !$0.isWhitespace && !$0.isNewline })
        self.limits = limits
    }

    /// As it is written in an address with a port. An IPv6 address needs brackets, and its "%en0" means nothing to the printer.
    var hostInAddress: String {
        let name = "\(host)".split(separator: "%").first.map(String.init) ?? ""
        return name.contains(":") ? "[\(name)]" : name
    }

    func endpoint(_ port: UInt16) -> NWEndpoint { .hostPort(host: host, port: NWEndpoint.Port(rawValue: port) ?? .any) }
}
