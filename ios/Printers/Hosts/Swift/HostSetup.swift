import CPrinterHosts

// What the form for a new printer can ask a print host for. After that, `connection(to:secret:)` checks the whole printer as
// for every other kind.

/// How a person at the printer has decided. The texts are for the form, in English like the message of a `PrinterError`.
public enum PairingOutcome: Sendable, Equatable {
    /// For `Printer.user` and the Keychain.
    case allowed(user: String, secret: PrinterSecret)
    case refused(String)
    /// Nobody has decided within five minutes.
    case noAnswer(String)
}

/// One printer of a server with several.
public struct PrinterUnit: Sendable, Equatable, Identifiable, Decodable {
    /// For `Printer.unit`: the name the server uses in addresses.
    public let id: String
    /// For people.
    public let name: String
    /// Nil when the server does not tell it.
    public let isOnline: Bool?

    private enum CodingKeys: String, CodingKey {
        case id = "unit", name, isOnline = "online"
    }

    public init(id: String, name: String, isOnline: Bool?) {
        self.id = id
        self.name = name
        self.isOnline = isOnline
    }
}

extension HostPrinterService {
    /// Asks an UltiMaker for access and waits until a person has decided on its screen. Needs the address only. Other kinds fail
    /// with `.notAllowed`. Cancelling the task stops waiting; the question can stay on the printer's screen, and means nothing then.
    ///
    /// - Parameters:
    ///   - application: the name of this app, and `user` that of the device. The printer shows both, so the person knows who asks.
    ///   - asked: called once, when the printer shows the question: now somebody has to go there. On any thread.
    public func pair(
        with printer: Printer, application: String, user: String, asked: @escaping @Sendable () -> Void
    ) async throws(PrinterError) -> PairingOutcome {
        let handle = try HostHandle(printer, PrinterSecret(""), test: test)
        return try await onOwnThread { canceler throws(PrinterError) in
            var name: UnsafeMutablePointer<CChar>?, secret: UnsafeMutablePointer<CChar>?, status = PH_OK
            defer {
                ph_string_free(name)
                ph_string_free(secret)
            }
            do throws(PrinterError) {
                try checkHost { error in
                    status = withCStrings([application, user]) { texts in
                        withUnsafePointer(to: asked) { asked in
                            var applicant = ph_applicant(application: texts[0], user: texts[1], context: UnsafeMutableRawPointer(mutating: asked)) { context in
                                context!.assumingMemoryBound(to: (@Sendable () -> Void).self).pointee()
                            }
                            return ph_pair(handle.pointer, &applicant, canceler.pointer, &name, &secret, error)
                        }
                    }
                    return status
                }
            } catch {
                switch status {
                case PH_REFUSED: return .refused(error.message)
                case PH_NO_ANSWER: return .noAnswer(error.message)
                default: throw error
                }
            }
            return .allowed(user: String(cString: name!), secret: PrinterSecret(String(cString: secret!)))
        }
    }

    /// The printers of a Repetier-Server, to choose `Printer.unit` from. There can be none. Other kinds fail with `.notAllowed`.
    public func units(of printer: Printer, secret: PrinterSecret) async throws(PrinterError) -> [PrinterUnit] {
        struct Units: Decodable, Sendable { let units: [PrinterUnit] }
        let handle = try HostHandle(printer, secret, test: test)
        return try await onOwnThread { canceler throws(PrinterError) in
            try decodeHost(Units.self) { ph_list_units(handle.pointer, canceler.pointer, $0, $1) }.units
        }
    }
}
