import Foundation
import Network
import SlicerEngine
import Synchronization

/// Leads several encrypted connections to one printer through a single port of this device.
///
/// FTP servers can demand that the connection for the file takes up the TLS session of the connection for the commands.
/// Network.framework does that only for the same address and port, and has no setting for it. So both connections go to one
/// port here, and the bytes are passed on to the two ports of the printer as they are. Nobody in between can read them: the
/// encryption is between the app and the printer, and so is the check of the certificate.
final class Tunnel: Sendable {
    /// One connection to the printer and what has passed through it.
    final class Lane: Sendable {
        /// What came from the app, encrypted.
        fileprivate struct Inflow {
            var received = 0
            /// Everything was passed on, and the next bytes may come.
            var isWaiting = false
            var hasEnded = false
        }

        fileprivate let printer: NWConnection
        fileprivate let inflow = Mutex(Inflow())
        fileprivate let taken = Atomic(0)

        fileprivate init(_ printer: NWConnection) { self.printer = printer }

        /// The bytes that the printer's side has confirmed.
        var arrived: Int {
            let metadata = printer.metadata(definition: NWProtocolTCP.definition) as? NWProtocolTCP.Metadata
            return taken.load(ordering: .relaxed) - Int(metadata?.availableSendBuffer ?? 0)
        }

        /// Returns when what the app has written got here, at least so many bytes, and says how many there are so far.
        ///
        /// As long as the printer is slow, the system keeps the last bytes back without telling, and forgets them when the app
        /// ends the connection.
        func drained(atLeast count: Int) async throws(PrinterError) -> Int {
            var calm = 0, last = 0
            // One look is not enough, because the next bytes may be on their way.
            while calm < 3 {
                let now = inflow.withLock { $0 }
                guard !now.hasEnded else { throw .brokenOff }
                calm = now.isWaiting && now.received >= count && now.received == last ? calm + 1 : 0
                last = now.received
                do { try await Task.sleep(for: .milliseconds(5)) } catch { throw .canceled }
            }
            return last
        }

        func cancel() { printer.cancel() }
    }

    private let listener: NWListener
    private let queue = DispatchQueue(label: "Tunnel")
    private let next = Mutex<Lane?>(nil)

    private init() throws(PrinterError) {
        let parameters = NWParameters(tls: nil, tcp: .forPrinters)
        // Other devices cannot reach this address.
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        guard let listener = try? NWListener(using: parameters) else { throw .brokenOff }
        self.listener = listener
    }

    deinit { listener.cancel() }

    static func open(limit: Duration) async throws(PrinterError) -> Tunnel {
        let tunnel = try Tunnel()
        let (states, continuation) = AsyncStream.makeStream(of: NWListener.State.self)
        tunnel.listener.stateUpdateHandler = { continuation.yield($0) }
        tunnel.listener.newConnectionHandler = { [weak tunnel] in tunnel?.take($0) }
        tunnel.listener.start(queue: tunnel.queue)
        defer { continuation.finish() }
        try await within(limit, orThrow: .brokenOff) { () async throws(PrinterError) in
            for await state in states {
                switch state {
                case .ready: return
                case .failed, .cancelled: throw .brokenOff
                default: continue
                }
            }
            throw .canceled
        }
        return tunnel
    }

    func close() { listener.cancel() }

    /// Connects to a port of the printer, without encryption yet.
    func lane(to endpoint: NWEndpoint, limit: Duration) async throws(PrinterError) -> Lane {
        let connection = NWConnection(to: endpoint, using: NWParameters(tls: nil, tcp: .forPrinters))
        do throws(PrinterError) {
            try await connection.open(on: queue, limit: limit)
        } catch {
            connection.cancel()
            throw error
        }
        return Lane(connection)
    }

    /// Encrypts a lane. One at a time.
    func secure(_ lane: Lane, confirmed: String?, limit: Duration) async throws(PrinterError) -> SecureStream {
        guard let port = listener.port else { throw .brokenOff }
        next.withLock { $0 = lane }
        do throws(PrinterError) {
            return try await SecureStream.open(.hostPort(host: "127.0.0.1", port: port), confirmed: confirmed, limit: limit)
        } catch {
            next.withLock { $0 = nil }
            lane.cancel()
            throw error
        }
    }

    private func take(_ connection: NWConnection) {
        // Another app that knocks here gets nothing.
        guard let lane = next.withLock({ lane in defer { lane = nil }; return lane }) else { return connection.cancel() }
        connection.start(queue: queue)
        Self.pass(from: connection, to: lane.printer, lane)
        Self.pass(from: lane.printer, to: connection, nil)
    }

    /// Takes the next bytes only when the other side has taken the last ones, so that a slow printer slows down the sender.
    ///
    /// - Parameter lane: counts the bytes on their way to the printer; nil for the other way.
    private static func pass(from source: NWConnection, to target: NWConnection, _ lane: Lane?) {
        lane?.inflow.withLock { $0.isWaiting = true }
        source.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isEnd, error in
            lane?.inflow.withLock {
                $0.received += data?.count ?? 0
                $0.isWaiting = false
                $0.hasEnded = isEnd || error != nil
            }
            guard error == nil else { return target.cancel() }
            guard let data, !data.isEmpty else {
                if isEnd { end(target) } else { pass(from: source, to: target, lane) }
                return
            }
            target.send(content: data, completion: .contentProcessed { error in
                guard error == nil else {
                    lane?.inflow.withLock { $0.hasEnded = true }
                    return source.cancel()
                }
                lane?.taken.add(data.count, ordering: .relaxed)
                // Not together with the last bytes: the system then sometimes keeps them until the connection is closed.
                if isEnd { end(target) } else { pass(from: source, to: target, lane) }
            })
        }
    }

    private static func end(_ connection: NWConnection) {
        connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .idempotent)
    }
}
