/// How to search. Tests look only at this Mac, and only for what they have announced themselves.
struct SearchOptions: Sendable {
    var models = BambuModelNames()
    var hearsBambuLab = false
    var types = BonjourType.allCases
    /// By the name of a service, before anything else is done with it.
    var accepts: @Sendable (String) -> Bool = { _ in true }
    /// In each part of the search. Nobody has so many printers, so the rest would be a fault or an attack.
    var limit = 200
    /// Hears and asks nobody outside of this device.
    var isOnlyThisDevice = false
    /// Where printers of Bambu Lab announce themselves (community notes, unofficial).
    var bambuPorts: [UInt16] = [2021, 1990]
    /// A printer of Bambu Lab is gone when it has said nothing for so long. They announce themselves every few seconds
    /// (community notes, unofficial), and the time is upstream's `DISCONNECT_TIMEOUT`.
    var forgetsAfter: Duration = .seconds(30)
    /// Before something that failed is tried again.
    var pause: Duration = .seconds(5)
    /// A part of the search works again when it has done so for this long. Without the permission, a browser can be ready
    /// for a moment before the system refuses.
    var settles: Duration = .seconds(1)
}
