import Foundation
import SlicerEngine

/// A connection to the message server in a printer. When it ends, it stays ended; `BambuConnection` opens another one.
actor MQTTClient {
    enum Arrival: Sendable {
        case message(Data)
        /// The answer to a `ping`, counted from 1. What the printer said before it is here already.
        case pong(Int)
    }

    /// What arrives, in this order. Ends with the connection; `failure` then tells why.
    nonisolated let arrivals: AsyncStream<Arrival>
    private(set) var failure: PrinterError?

    private let stream: SecureStream
    private let received: AsyncStream<Arrival>.Continuation
    private let keepAlive: Duration
    private var reader = MQTTReader()
    private var lastSign = ContinuousClock.now
    private var number: UInt16 = 0
    private var pings = 0
    private var pongs = 0
    private var work: [Task<Void, Never>] = []

    private init(_ stream: SecureStream, keepAlive: Duration) {
        self.stream = stream
        self.keepAlive = keepAlive
        (arrivals, received) = AsyncStream.makeStream(of: Arrival.self)
    }

    /// Logs in and subscribes to `topic`.
    static func open(_ stream: SecureStream, user: String, secret: PrinterSecret, topic: String, keepAlive: Duration, limit: Duration) async throws(PrinterError) -> MQTTClient {
        let client = MQTTClient(stream, keepAlive: keepAlive)
        try await within(limit, orThrow: .silent) { () async throws(PrinterError) in try await client.logIn(user: user, secret: secret, topic: topic) }
        await client.start()
        return client
    }

    private func logIn(user: String, secret: PrinterSecret, topic: String) async throws(PrinterError) {
        // Servers throw out the older of two clients with the same name.
        let name = "slicer-" + UUID().uuidString.prefix(8)
        // The server waits one and a half times as long, and never less than a second.
        let seconds = UInt16(clamping: max(1, keepAlive.components.seconds))
        try await stream.write(MQTTPacket.connect(client: name, user: user, password: secret.value, keepAlive: seconds))
        guard case .connectAnswer(let code) = try await nextPacket() else { throw .anotherDevice }
        switch code {
        case 0: break
        // "Bad user name or password" and "not authorized".
        case 4, 5: throw .wrongCode
        default: throw PrinterError(.rejected, "The printer refuses the connection. It may have too many already: close other programs that show it.")
        }
        try await stream.write(MQTTPacket.subscribe(to: topic))
    }

    private func nextPacket() async throws(PrinterError) -> MQTTPacket {
        while true {
            do throws(MQTTReader.Malformed) {
                if let packet = try reader.next() { return packet }
            } catch { throw .anotherDevice }
            guard let data = try await stream.read() else { throw .brokenOff }
            reader.add(data)
            lastSign = .now
        }
    }

    private func start() {
        work = [Task { await receive() }, Task { await keepAsking() }]
    }

    private func receive() async {
        do throws(PrinterError) {
            while true {
                switch try await nextPacket() {
                case .message(_, let payload, let confirm):
                    if let confirm { try await stream.write(MQTTPacket.confirm(confirm)) }
                    received.yield(.message(payload))
                case .subscribed(let isAllowed): if !isAllowed { throw .notAllowed }
                case .pong:
                    pongs += 1
                    received.yield(.pong(pongs))
                case .messageConfirmed: break
                case .connectAnswer: throw .anotherDevice
                }
            }
        } catch { end(error) }
    }

    /// A printer that lost its power says nothing, and so does one that has nothing to tell. Only an answer shows the difference.
    private func keepAsking() async {
        while !Task.isCancelled {
            try? await Task.sleep(for: keepAlive / 2)
            if lastSign.duration(to: .now) > keepAlive { return end(.silent) }
            do throws(PrinterError) { try await ping() } catch { return end(error) }
        }
    }

    /// Asks for a sign of life. Returns the number of the `pong` that is the answer to it, or to a later one.
    @discardableResult
    func ping() async throws(PrinterError) -> Int {
        if let failure { throw failure }
        if Task.isCancelled { throw .canceled }
        pings += 1
        let number = pings
        try await stream.write(MQTTPacket.ping)
        return number
    }

    /// The server confirms the message when `isOrder` is set. It is never sent twice, also not after a broken connection:
    /// nobody wants a print to start a second time.
    func publish(_ payload: Data, to topic: String, isOrder: Bool) async throws(PrinterError) {
        if let failure { throw failure }
        // Writing in a cancelled task would end the connection, which others may be using.
        if Task.isCancelled { throw .canceled }
        if isOrder { number = number == .max ? 1 : number + 1 }
        try await stream.write(MQTTPacket.publish(payload, to: topic, number: isOrder ? number : nil))
    }

    /// Without a goodbye, and so that nothing arrives any more that is still on its way.
    func end(_ error: PrinterError) {
        guard failure == nil else { return }
        failure = error
        received.finish()
        stream.abort()
        for task in work { task.cancel() }
    }

    /// Says goodbye, so that the printer has room for another client at once.
    func close() async {
        guard failure == nil else { return }
        failure = .canceled
        received.finish()
        try? await within(.seconds(1), orThrow: .silent) { [stream] () async throws(PrinterError) in
            try await stream.write(MQTTPacket.disconnect)
        }
        for task in work { task.cancel() }
        stream.cancel()
    }
}
