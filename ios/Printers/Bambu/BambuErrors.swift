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
    static let changingFilament = PrinterError(.busy, "The printer is changing its filament. Wait until this is done, or look at its screen if it needs help.")
    static let unknownModel = PrinterError(.rejected, "The printer does not tell its model. Restart it and try again.")
    static let storageFull = PrinterError(.storageFull, "The printer has no space left for this file.")

    // The camera. The printer has accepted the access code for its messages when one of these comes.
    static let noCamera = PrinterError(.rejected, "This printer has no camera, or its camera does not work.")
    static let cameraOff = PrinterError(.notAllowed, "The live picture is turned off. Turn it on at the printer, in the settings for LAN Only mode.")
    static let unknownCamera = PrinterError(.rejected, "The printer does not say how it sends its live picture. Update its firmware and try again.")
    static let unencryptedCamera = PrinterError(.notAllowed, "The printer sends its live picture without encryption. This app does not use it, because others in the network could see it.")
    static let noPicture = PrinterError(.rejected, "The printer answers, but does not send a live picture. Check that it is turned on in its settings for LAN Only mode.")
    static let pictureRefused = PrinterError(.notAllowed, "The printer does not show its live picture to this app. Close other programs that show it, and check that LAN Only mode and Developer Mode are on.")
    static let tooManyViewers = PrinterError(.busy, "The printer shows its live picture to somebody else. Close other programs that show it.")
    static let unknownPicture = PrinterError(.rejected, "The printer sends its live picture in a way that this app does not understand.")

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
