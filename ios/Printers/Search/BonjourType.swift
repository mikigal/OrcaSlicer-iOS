import Foundation
import SlicerEngine

/// The kinds of service that printers announce with Bonjour. The app's Info.plist has to list all of them under
/// `NSBonjourServices`; iOS refuses the others.
///
/// Read from the sources of these programs in January 2027: Moonraker, OctoPrint, Prusa Link for the Raspberry Pi, Prusa's
/// firmware for its newer printers, Cura for the printers of UltiMaker, and RepRapFirmware for Duet. **No real printer was met
/// yet.** The desktop app looks for OctoPrint only.
enum BonjourType: String, CaseIterable, Sendable {
    /// Prusa's firmware says nothing about itself here. Its service has the name of the printer in the network.
    case prusalink = "_prusalink._tcp"
    /// Prusa Link for the Raspberry Pi announces itself like this too.
    case octoprint = "_octoprint._tcp"
    case moonraker = "_moonraker._tcp"
    case ultimaker = "_ultimaker._tcp"
    /// Web pages of all sorts of devices. Duet has nothing better, and Prusa Link is here as well.
    case http = "_http._tcp"

    /// All that is read of what a service says about itself. OctoPrint can also announce a user "u" and a password "p".
    static let keys: Set<String> = ["type", "name", "path", "route_prefix", "model", "vendor", "product"]
}

/// What a service says before anybody asks where it is.
struct BonjourService: Sendable, Equatable {
    let type: BonjourType
    /// The name of the service, for example "Moonraker @ voron".
    let name: String
    /// What it says about itself, `BonjourType.keys` only.
    let record: [String: String]

    /// nil when it is not a printer that the app can use.
    var printer: BonjourPrinter? {
        let name = NetworkText.shown(name) ?? ""
        func text(_ key: String) -> String? { NetworkText.shown(record[key]) }
        switch type {
        case .prusalink:
            return BonjourPrinter(.prusalink, name: Self.device(name), path: record["path"], rank: 0)
        case .octoprint:
            // OctoPrint puts the words of a person behind its own, so a name that begins like this is not from there.
            if name.hasPrefix("PrusaLink") { return BonjourPrinter(.prusalink, name: Self.device(name), path: record["path"], rank: 1) }
            // The desktop app leaves out this printer, which works with resin.
            if record["model"] == "SL1" { return nil }
            return BonjourPrinter(.octoprint, name: Self.device(name), model: Self.model(text("vendor"), text("model")), path: record["path"], rank: 1)
        case .moonraker:
            return BonjourPrinter(.moonraker, name: Self.device(name), path: record["route_prefix"], rank: 0)
        case .ultimaker:
            guard record["type"] == "printer" else { return nil }
            return BonjourPrinter(.ultimaker, name: text("name") ?? name, path: nil, rank: 0)
        case .http:
            if name.hasPrefix("PrusaLink") { return BonjourPrinter(.prusalink, name: Self.device(name), path: record["path"], rank: 2) }
            // Either the board, `DuetWiFi`, or the firmware, `RepRapFirmware for Duet 3 Mini 5+`.
            guard let product = text("product"), product.hasPrefix("Duet") || product.hasPrefix("RepRapFirmware") else { return nil }
            return BonjourPrinter(.duet, name: name, model: product.replacing(#/^RepRapFirmware for /#, with: ""), path: nil, rank: 2)
        }
    }

    /// Takes the name of the device out of the names that these programs make.
    private static func device(_ name: String) -> String {
        if let match = name.wholeMatch(of: /OctoPrint instance "(.+)"(.*)/) { return String(match.1 + match.2) }
        if let match = name.wholeMatch(of: /(?:OctoPrint instance on|PrusaLink at|Moonraker @) (.+)/) { return String(match.1) }
        return name
    }

    private static func model(_ vendor: String?, _ model: String?) -> String? {
        guard let vendor, let model, !model.lowercased().hasPrefix(vendor.lowercased()) else { return model }
        return NetworkText.shown(vendor + " " + model)
    }
}

/// A printer behind a service, as long as nobody knows where it is.
struct BonjourPrinter: Sendable, Equatable {
    let link: PrinterLink
    let name: String
    let model: String?
    let path: String
    let rank: Int

    init?(_ link: PrinterLink, name: String, model: String? = nil, path: String?, rank: Int) {
        guard let path = NetworkText.path(path) else { return nil }
        self.link = link
        self.name = name
        self.model = model
        self.path = path
        self.rank = rank
    }

    /// - Parameter service: the whole name of the service.
    /// - Parameter host: as the service gives it, "octopi.local.".
    /// - Returns: nil when no address can be made of it.
    func announcement(service: String, host: String, port: UInt16) -> Announcement? {
        guard let host = NetworkText.host(host), port != 0 else { return nil }
        // All of these clients use port 80 when the address has none, also the one for Moonraker, which is usually at 7125.
        // That 443 means a safe connection is upstream's rule, `BonjourReply`.
        let address = (port == 443 ? "https://" : "") + host + (port == 80 || port == 443 ? "" : ":\(port)") + path
        let place = "\(host.lowercased()):\(port)\(path)"
        let isNamed = !name.isEmpty
        return Announcement(
            printer: FoundPrinter(id: place, name: isNamed ? name : host, link: link, address: address, model: model), rank: rank,
            // Prusa Link announces itself as several types, always with the same name and maybe with another port.
            marks: [place, "\(link.rawValue) \(host.lowercased()) \(service)"])
    }
}
