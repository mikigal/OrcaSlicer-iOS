import CryptoKit
import Foundation
import Network
import Security
import SlicerEngine
import Synchronization

/// The SHA-256 of a certificate, as `Printer.certificate` keeps it: "A1:B2:...".
enum Fingerprint {
    static func of(_ certificate: SecCertificate) -> String {
        SHA256.hash(data: SecCertificateCopyData(certificate) as Data).map { String(format: "%02X", $0) }.joined(separator: ":")
    }

    static func areEqual(_ a: String, _ b: String) -> Bool {
        func digits(_ text: String) -> String { text.filter(\.isHexDigit).uppercased() }
        return !digits(a).isEmpty && digits(a) == digits(b)
    }
}

/// An encrypted connection to a printer with the certificate that a person has confirmed. With another one it does not open,
/// and the printer gets no access code.
final class SecureStream: Sendable {
    /// The P2S does not answer when it is offered a newer version, and file servers in printers do not all know how newer ones
    /// take up a session (ha-bambulab and community notes, unofficial). Every printer knows this one.
    private static let version = tls_protocol_version_t.TLSv12

    private let connection: NWConnection
    /// The name in the certificate. Bambu Lab puts the serial number there (community notes, unofficial).
    let certificateName: String?

    private init(_ connection: NWConnection, certificateName: String?) {
        self.connection = connection
        self.certificateName = certificateName
    }

    deinit { connection.cancel() }

    /// - Parameter confirmed: the fingerprint a person has confirmed, or nil.
    static func open(_ endpoint: NWEndpoint, confirmed: String?, limit: Duration) async throws(PrinterError) -> SecureStream {
        let queue = DispatchQueue(label: "Printer")
        let refused = Mutex<String?>(nil)
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        sec_protocol_options_set_min_tls_protocol_version(options, version)
        sec_protocol_options_set_max_tls_protocol_version(options, version)
        let isConfirmed: @Sendable (SecCertificate) -> Bool = { certificate in
            let fingerprint = Fingerprint.of(certificate)
            if let confirmed, Fingerprint.areEqual(fingerprint, confirmed) { return true }
            refused.withLock { $0 = fingerprint }
            return false
        }
        // This replaces the system's checks. They cannot work here: the printer's certificate is not signed by anybody the
        // system knows, and it is made out to a serial number instead of an address.
        sec_protocol_options_set_verify_block(options, { _, trust, complete in
            let chain = SecTrustCopyCertificateChain(sec_trust_copy_ref(trust).takeRetainedValue()) as? [SecCertificate]
            complete(chain?.first.map(isConfirmed) ?? false)
        }, queue)

        let connection = NWConnection(to: endpoint, using: NWParameters(tls: tls, tcp: .forPrinters))
        do throws(PrinterError) {
            try await connection.open(on: queue, limit: limit)
            // The system does not ask the block above when it takes up an earlier session.
            guard let certificate = connection.peerCertificate, isConfirmed(certificate) else { throw .anotherDevice }
            return SecureStream(connection, certificateName: certificate.commonName)
        } catch {
            connection.cancel()
            if error.kind != .canceled, let fingerprint = refused.withLock({ $0 }) { throw .untrusted(fingerprint, isKnown: confirmed != nil) }
            throw error
        }
    }

    func read(atMost count: Int = 65536) async throws(PrinterError) -> Data? { try await connection.read(atMost: count) }
    func write(_ data: Data) async throws(PrinterError) { try await connection.write(data) }
    /// Ends both directions. The system has no way to end only one: it sends the end of an encrypted stream not before this,
    /// whatever one asks for. Bytes that were written can get lost when the other side is slow, see `Tunnel.Lane.drained`.
    func cancel() { connection.cancel() }
    /// Ends the connection at once. What the other side does not have yet, it never gets; after `cancel` the system goes on
    /// trying for a while.
    func abort() { connection.forceCancel() }
}

private extension NWConnection {
    /// The one of the other side itself, not of who signed it.
    var peerCertificate: SecCertificate? {
        guard let metadata = metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata else { return nil }
        var first: SecCertificate?
        sec_protocol_metadata_access_peer_certificate_chain(metadata.securityProtocolMetadata) { certificate in
            if first == nil { first = sec_certificate_copy_ref(certificate).takeRetainedValue() }
        }
        return first
    }
}

private extension SecCertificate {
    var commonName: String? {
        var name: CFString?
        SecCertificateCopyCommonName(self, &name)
        return name as String?
    }
}
