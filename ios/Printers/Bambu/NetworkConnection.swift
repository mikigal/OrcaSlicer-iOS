import Foundation
import Network
import SlicerEngine

/// `NWConnection` with async functions and errors for people.
///
/// One task reads and one task writes at a time. Cancelling either of them ends the whole connection.
extension NWConnection {
    /// Starts the connection and returns when it can send.
    func open(on queue: DispatchQueue, limit: Duration) async throws(PrinterError) {
        let (states, continuation) = AsyncStream.makeStream(of: State.self)
        stateUpdateHandler = { continuation.yield($0) }
        defer {
            stateUpdateHandler = nil
            continuation.finish()
        }
        start(queue: queue)
        try await within(limit, orThrow: currentPath?.unsatisfiedReason == .localNetworkDenied ? .localNetworkDenied : .unreachable) { () async throws(PrinterError) in
            for await state in states {
                switch state {
                case .ready: return
                case .failed(let error): throw .whenOpening(error)
                case .waiting(.posix(.ECONNREFUSED)): throw .unreachable
                case .waiting(.tls): throw .anotherDevice
                // The system tries again by itself, for example while a person is asked whether the app may use the local network.
                case .waiting: continue
                case .cancelled: throw .canceled
                default: continue
                }
            }
            throw .canceled
        }
    }

    /// The next bytes, or nil when the other side has sent everything.
    func read(atMost count: Int = 65536) async throws(PrinterError) -> Data? {
        let result: Result<Data?, PrinterError> = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                receive(minimumIncompleteLength: 1, maximumLength: count) { data, _, isEnd, error in
                    if let data, !data.isEmpty { continuation.resume(returning: .success(data)) }
                    else if error == nil, isEnd { continuation.resume(returning: .success(nil)) }
                    else { continuation.resume(returning: .failure(.brokenOff)) }
                }
            }
        } onCancel: { cancel() }
        if Task.isCancelled { throw .canceled }
        return try result.get()
    }

    /// Returns when the system has taken the bytes, which is before the other side has them.
    func write(_ data: Data) async throws(PrinterError) {
        let error: NWError? = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                send(content: data, completion: .contentProcessed { continuation.resume(returning: $0) })
            }
        } onCancel: { cancel() }
        if Task.isCancelled { throw .canceled }
        if error != nil { throw .brokenOff }
    }
}

extension NWProtocolTCP.Options {
    static var forPrinters: NWProtocolTCP.Options {
        let options = NWProtocolTCP.Options()
        options.noDelay = true
        return options
    }
}
