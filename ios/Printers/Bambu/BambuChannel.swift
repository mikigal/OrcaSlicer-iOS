import Foundation
import SlicerEngine

/// The open conversation with a printer: its reports, and orders with their answers.
actor BambuChannel {
    enum Event: Sendable {
        /// Something in `report` has changed.
        case report(BambuReport)
        case answer(JSON)
        case pong(Int)
    }

    private(set) var report = BambuReport()
    /// nil as long as it is open.
    private(set) var failure: PrinterError?
    nonisolated let serialNumber: String

    private let client: MQTTClient
    private let certificateName: String?
    private let limits: BambuLimits
    private var listeners: [UUID: AsyncStream<Event>.Continuation] = [:]
    /// Other programs talk to the printer at the same time, and everybody sees all answers. Bambu Studio counts from 20000.
    private var sequence = Int.random(in: 1_000_000...1_000_000_000)

    private init(_ client: MQTTClient, serialNumber: String, certificateName: String?, limits: BambuLimits) {
        self.client = client
        self.serialNumber = serialNumber
        self.certificateName = certificateName
        self.limits = limits
    }

    /// Connects, and asks for the version and the complete state.
    static func open(_ target: BambuTarget) async throws(PrinterError) -> BambuChannel {
        let stream = try await SecureStream.open(target.endpoint(target.ports.messages), confirmed: target.certificate, limit: target.limits.connect)
        guard let serial = target.serialNumber ?? stream.certificateName else {
            throw PrinterError(.rejected, "The serial number of the printer is missing. It is shown on the printer, in the device settings.")
        }
        let client = try await MQTTClient.open(stream, user: BambuTarget.user, secret: target.secret, topic: "device/\(serial)/report",
                                               keepAlive: target.limits.keepAlive, limit: target.limits.answer)
        let channel = BambuChannel(client, serialNumber: serial, certificateName: stream.certificateName, limits: target.limits)
        await channel.start()
        return channel
    }

    private func start() async {
        Task { await listen() }
        do throws(PrinterError) {
            try await send("info", "get_version", [:], isOrder: false)
            try await askForEverything()
        } catch { await end(error) }
    }

    /// On a P1 this is work, so it is done only for a new connection.
    private func askForEverything() async throws(PrinterError) {
        try await send("pushing", "pushall", ["version": 1, "push_target": 1], isOrder: false)
    }

    private func listen() async {
        for await arrival in client.arrivals {
            switch arrival {
            case .pong(let number): tell(.pong(number))
            case .message(let data):
                guard let message = JSON(data) else { continue }
                if report.take(message) {
                    tell(.report(report))
                } else if let answer = message["print"] ?? message["system"], answer["sequence_id"] != nil {
                    tell(.answer(answer))
                }
            }
        }
        await end(client.failure ?? .brokenOff)
    }

    private func tell(_ event: Event) {
        for listener in listeners.values { listener.yield(event) }
    }

    private func end(_ error: PrinterError, isAtOnce: Bool = false) async {
        guard failure == nil else { return }
        failure = error
        for listener in listeners.values { listener.finish() }
        listeners = [:]
        if isAtOnce { await client.end(error) } else { await client.close() }
    }

    func close() async { await end(.canceled) }

    /// What happens from now on. Ends with the connection; `failure` then tells why.
    func events() -> AsyncStream<Event> {
        let (stream, continuation) = AsyncStream.makeStream(of: Event.self)
        guard failure == nil else {
            continuation.finish()
            return stream
        }
        let id = UUID()
        listeners[id] = continuation
        continuation.onTermination = { [weak self] _ in Task { await self?.forget(id) } }
        return stream
    }

    private func forget(_ id: UUID) { listeners[id] = nil }

    /// Waits until the report is as wanted.
    func report(within limit: Duration, orThrow late: PrinterError, _ isWanted: @escaping @Sendable (BambuReport) -> Bool) async throws(PrinterError) -> BambuReport {
        if let failure { throw failure }
        let events = events()
        if isWanted(report) { return report }
        return try await within(limit, orThrow: late) { () async throws(PrinterError) in
            for await event in events {
                if case .report(let report) = event, isWanted(report) { return report }
            }
            throw await self.failure ?? .canceled
        }
    }

    /// The complete state. Waits for it on a new connection.
    func completeReport() async throws(PrinterError) -> BambuReport {
        // The topic has the serial number in it, and the printer does not say that nobody uses this topic.
        let isOther = certificateName.map { $0.caseInsensitiveCompare(serialNumber) != .orderedSame } ?? false
        return try await report(within: limits.firstReport, orThrow: PrinterError(.rejected, isOther
            ? "The printer accepts the access code, but does not answer to this serial number. Compare the number with the one in the printer's settings."
            : "The printer accepts the access code, but does not tell its state. Restart it and try again.")) { $0.isComplete }
    }

    /// Sends an order and waits for its answer. Throws when the printer refuses.
    func order(_ command: String, _ values: [String: JSON], _ texts: BambuErrorTexts) async throws(PrinterError) {
        try await order(BambuMessage(command: command, values: values), texts) { _ in false }
    }

    /// An order of the hands-on controls. The printer may have begun to print a moment ago, or be gone without a word, so it is
    /// asked for a sign of life first. What it says before that is known then, and the order is made for this state.
    func perform(_ command: PrinterCommand, _ texts: BambuErrorTexts) async throws(PrinterError) {
        try await hearEverything()
        // Nothing is waited for between these two.
        for message in try BambuControls(report).messages(for: command) {
            try await order(message, texts) { BambuControls.isDone(command, $0.state(texts, serialNumber: nil)) }
        }
    }

    /// Returns when `report` has everything that the printer said until now.
    private func hearEverything() async throws(PrinterError) {
        if let failure { throw failure }
        let events = events()
        let number = try await client.ping()
        try await within(limits.answer, orThrow: .silent) { () async throws(PrinterError) in
            for await event in events {
                if case .pong(let known) = event, known >= number { return }
            }
            throw await self.failure ?? .canceled
        }
    }

    /// `isDone` tells from a report that the order was carried out, which counts when it was not so before.
    private func order(_ message: BambuMessage, _ texts: BambuErrorTexts, isDone: @escaping @Sendable (BambuReport) -> Bool) async throws(PrinterError) {
        if let failure { throw failure }
        let events = events()
        let canShow = !isDone(report)
        let number = try await send(message.section, message.command, message.values, isOrder: true)
        let noAnswer = PrinterError(.interrupted, "The printer did not confirm. Look at its screen to see what it does.")
        let answer: JSON?
        do throws(PrinterError) {
            answer = try await within(limits.answer, orThrow: noAnswer) { () async throws(PrinterError) in
                for await event in events {
                    switch event {
                    case .answer(let answer) where answer["sequence_id"]?.text == number && answer["command"]?.text == message.command: return answer
                    case .report(let report) where canShow && isDone(report): return nil
                    default: continue
                    }
                }
                // The order is on its way or was even carried out.
                throw noAnswer
            }
        } catch {
            let isUnsigned = report.hasMissedSignature
            // If it is still on its way, it must not arrive in some minutes, when nobody expects it any more.
            await end(error, isAtOnce: true)
            throw error.kind != .canceled && isUnsigned ? .notAllowed : error
        }
        guard let answer else { return }
        let result = answer["result"]?.text ?? "", reason = answer["reason"]?.text ?? "", code = answer["err_code"]?.int ?? 0, errno = answer["errno"]?.int ?? 0
        // Some firmware answers without a result.
        if code == 0, errno == 0, result.isEmpty || result.caseInsensitiveCompare("success") == .orderedSame { return }
        // Says who wants signed orders. The words are from a log in Bambu Lab's forum, unofficial.
        if reason.localizedCaseInsensitiveContains("verify failed") || report.needsSignedOrders { throw .notAllowed }
        if code != 0 { throw PrinterError(.rejected, texts.text(for: code, serialNumber: serialNumber)) }
        // Upstream knows these numbers for the chamber only.
        if message.command == "set_ctt", errno == -2 { throw PrinterError(.rejected, "The chamber cannot be heated while filament is loaded that softens early, like PLA, PETG or TPU.") }
        if reason.isEmpty, errno != 0 { throw PrinterError(.rejected, "The printer refuses the order: \(errno)") }
        throw PrinterError(.rejected, reason.isEmpty ? "The printer refuses the order." : "The printer refuses the order: \(reason)")
    }

    @discardableResult
    private func send(_ section: String, _ command: String, _ values: [String: JSON], isOrder: Bool) async throws(PrinterError) -> String {
        sequence += 1
        let number = String(sequence)
        let content = values.merging(["command": .text(command), "sequence_id": .text(number)]) { $1 }
        try await client.publish(JSON.object([section: .object(content)]).data, to: "device/\(serialNumber)/request", isOrder: isOrder)
        return number
    }
}
