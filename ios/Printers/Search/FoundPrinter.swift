import Foundation
import SlicerEngine

/// A printer that has announced itself in the network.
///
/// Anybody in the network can announce anything, so this is only a proposal for the form in which a person adds a printer.
/// Who it is turns out when `PrinterConnection.identify` has checked its certificate and the access data.
public struct FoundPrinter: Sendable, Equatable, Identifiable {
    /// The same each time this printer is found. Two printers in the list never have the same one.
    public let id: String
    public let name: String
    public let link: PrinterLink
    /// As `Printer.address` takes it. A name such as "octopi.local" where the printer has one, because it outlives an IP address.
    public let address: String
    /// Only printers of Bambu Lab announce it.
    public let serialNumber: String?
    /// For example "Bambu Lab X1 Carbon"; nil when the printer does not announce it.
    public let model: String?

    public init(id: String, name: String, link: PrinterLink, address: String, serialNumber: String? = nil, model: String? = nil) {
        self.id = id
        self.name = name
        self.link = link
        self.address = address
        self.serialNumber = serialNumber
        self.model = model
    }
}

/// Why printers may be missing in the list. The search goes on with everything that works.
public struct PrinterSearchProblem: Sendable, Equatable {
    public enum Kind: Int, Sendable {
        /// A person has not allowed the local network, or has not answered yet. Goes away by itself when they allow it.
        case localNetworkDenied
        /// Something does not work at the moment. It is tried again until it does.
        case failed
        /// This device cannot do a part of the search at all.
        case notPossible
    }

    public let kind: Kind
    /// For the user, in English.
    public let message: String

    public init(_ kind: Kind, _ message: String) {
        self.kind = kind
        self.message = message
    }

    static let localNetworkDenied = PrinterSearchProblem(.localNetworkDenied, "This app may not use the local network. Allow it in the Settings app, under Privacy & Security, Local Network.")
    static let bonjourFailed = PrinterSearchProblem(.failed, "Printers may be missing here, because the search in the network does not work at the moment.")
    static let bambuFailed = PrinterSearchProblem(.failed, "Printers of Bambu Lab may be missing here, because the app cannot listen for them at the moment.")
    static let bambuNotPossible = PrinterSearchProblem(.notPossible, "This device cannot find printers of Bambu Lab. Add them with the address that the printer shows in its network settings.")
}

/// What the search knows at one moment.
public struct PrinterSearchResults: Sendable, Equatable {
    /// Sorted by name.
    public var printers: [FoundPrinter]
    /// The most important one first.
    public var problems: [PrinterSearchProblem]

    public init(printers: [FoundPrinter] = [], problems: [PrinterSearchProblem] = []) {
        self.printers = printers
        self.problems = problems
    }
}
