import Network
import SlicerEngine

/// What can go wrong on the way to a printer. The texts are for people and never contain the access code.
extension PrinterError {
    static let canceled = PrinterError(.canceled, "Canceled.")
    static let unreachable = PrinterError(.unreachable, "No printer answers at this address. Check that it is on and in the same network.")
    static let localNetworkDenied = PrinterError(.unreachable, "This app may not use the local network. Allow it in the Settings app, under Privacy & Security, Local Network.")
    static let silent = PrinterError(.interrupted, "The printer does not answer any more.")
    static let brokenOff = PrinterError(.interrupted, "The connection to the printer broke off.")
    static let anotherDevice = PrinterError(.rejected, "A device answers at this address, but not like a Bambu Lab printer.")
    static let wrongCode = PrinterError(.wrongCredentials, "The access code is wrong. It is shown on the printer, in the network settings.")
    static let notAllowed = PrinterError(.notAllowed, "The printer does not take orders from this app. Turn on LAN Only mode and Developer Mode in its settings.")
    static let busy = PrinterError(.busy, "The printer is busy. Wait until its print is done.")
    static let storageFull = PrinterError(.storageFull, "The printer has no space left for this file.")

    static func untrusted(_ fingerprint: String, isKnown: Bool) -> PrinterError {
        PrinterError(.untrustedCertificate(fingerprint: fingerprint), isKnown
            ? "The printer shows another certificate than the one you confirmed. Another device may be using its address. Confirm the new one only if you know the reason."
            : "This printer is not known yet.")
    }

    /// The reason why a connection did not open.
    static func whenOpening(_ error: NWError) -> PrinterError {
        if case .tls = error { return .anotherDevice }
        return .unreachable
    }
}
