import CPrinterHosts
import Foundation

// Owners of the library's handles, and the way to call it.

/// Lives as long as a call uses it.
final class HostHandle: @unchecked Sendable {
    let pointer: OpaquePointer

    init(_ printer: Printer, _ secret: PrinterSecret, test: String?) throws(PrinterError) {
        var pointer: OpaquePointer?
        try checkHost { error in
            withCStrings([printer.link.rawValue, printer.address, printer.user, secret.value, printer.serialNumber, printer.model, printer.certificate, printer.unit, test]) { texts in
                var description = ph_printer(kind: texts[0], address: texts[1], user: texts[2], secret: texts[3], serial: texts[4], model: texts[5],
                                             certificate: texts[6], unit: texts[7], test: texts[8])
                return ph_connection_create(&description, &pointer, error)
            }
        }
        self.pointer = pointer!
    }

    deinit { ph_connection_destroy(pointer) }
}

final class HostCanceler: @unchecked Sendable {
    let pointer = ph_canceler_create()
    func cancel() { ph_canceler_cancel(pointer) }
    deinit { ph_canceler_destroy(pointer) }
}

/// Calls the library and turns a failure into a `PrinterError`.
func checkHost(_ call: (UnsafeMutablePointer<ph_error>) -> ph_status) throws(PrinterError) {
    var error = ph_error()
    defer { ph_error_clear(&error) }
    guard let kind = PrinterError.Kind(status: call(&error), fingerprint: error.fingerprint) else { return }
    throw PrinterError(kind, error.message.map { String(cString: $0) } ?? "The connection to the printer failed without a message.")
}

/// Calls a function that returns a JSON document and decodes it.
func decodeHost<T: Decodable>(
    _ type: T.Type, _ call: (UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>, UnsafeMutablePointer<ph_error>) -> ph_status
) throws(PrinterError) -> T {
    var json: UnsafeMutablePointer<CChar>?
    defer { ph_string_free(json) }
    try checkHost { call(&json, $0) }
    do {
        return try JSONDecoder().decode(type, from: Data(bytes: json!, count: strlen(json!)))
    } catch {
        throw PrinterError(.rejected, "The answer of the printer cannot be read.")
    }
}

/// Runs a call, which can take minutes, on a thread of its own. Ends it early when the task is cancelled.
func onOwnThread<T: Sendable>(_ call: @escaping @Sendable (HostCanceler) throws(PrinterError) -> T) async throws(PrinterError) -> T {
    let canceler = HostCanceler()
    let result: Result<T, PrinterError> = await withTaskCancellationHandler {
        await withCheckedContinuation { continuation in
            let thread = Thread {
                do throws(PrinterError) { continuation.resume(returning: .success(try call(canceler))) } catch { continuation.resume(returning: .failure(error)) }
            }
            thread.name = "Print host"
            thread.stackSize = 4 << 20
            thread.qualityOfService = .userInitiated
            thread.start()
        }
    } onCancel: {
        canceler.cancel()
    }
    return try result.get()
}

/// Lends texts to C for one call.
func withCStrings<T>(_ texts: [String?], _ body: ([UnsafePointer<CChar>?]) -> T) -> T {
    let copies = texts.map { $0.flatMap { strdup($0) } }
    defer { copies.forEach { free($0) } }
    return body(copies.map { UnsafePointer($0) })
}

extension PrinterError.Kind {
    /// Nil when nothing failed.
    init?(status: ph_status, fingerprint: UnsafePointer<CChar>?) {
        switch status {
        case PH_OK: return nil
        case PH_UNREACHABLE: self = .unreachable
        case PH_WRONG_CREDENTIALS: self = .wrongCredentials
        case PH_NOT_ALLOWED: self = .notAllowed
        case PH_UNTRUSTED_CERTIFICATE: self = .untrustedCertificate(fingerprint: fingerprint.map { String(cString: $0) } ?? "")
        case PH_BUSY: self = .busy
        case PH_STORAGE_FULL: self = .storageFull
        case PH_INTERRUPTED: self = .interrupted
        case PH_CANCELED: self = .canceled
        default: self = .rejected // also for bugs; the message says what happened
        }
    }
}
