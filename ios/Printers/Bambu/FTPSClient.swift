import Foundation
import Network
import SlicerEngine

/// A connection to the file server in a printer: FTP with TLS from the first byte, and an encrypted connection for the file.
actor FTPSClient {
    private struct Reply {
        let code: Int
        let text: String
        var isGood: Bool { code < 400 }
    }

    private let target: BambuTarget
    private let tunnel: Tunnel
    private let commands: SecureStream
    private var received = Data()

    private init(_ target: BambuTarget, _ tunnel: Tunnel, _ commands: SecureStream) {
        self.target = target
        self.tunnel = tunnel
        self.commands = commands
    }

    static func open(_ target: BambuTarget) async throws(PrinterError) -> FTPSClient {
        let limit = target.limits.connect
        let tunnel = try await Tunnel.open(limit: limit)
        let lane = try await tunnel.lane(to: target.endpoint(target.ports.files), limit: limit)
        let commands = try await tunnel.secure(lane, confirmed: target.certificate, limit: limit)
        let client = FTPSClient(target, tunnel, commands)
        try await client.logIn()
        return client
    }

    private func logIn() async throws(PrinterError) {
        let greeting = try await reply()
        guard greeting.isGood else { throw PrinterError(.busy, "The printer has too many connections. Close other programs that show it and try again.") }
        guard try await command("USER \(BambuTarget.user)").isGood, try await command("PASS \(target.secret.value)").isGood else { throw .wrongCode }
        // An encrypted connection for the file, which has to be asked for in this order, and bytes as they are.
        for line in ["PBSZ 0", "PROT P", "TYPE I"] {
            let reply = try await command(line)
            guard reply.isGood else { throw refusal(reply) }
        }
    }

    /// Ends the connection in good order.
    func close() async {
        _ = try? await within(.seconds(1), orThrow: .silent) { () async throws(PrinterError) in _ = try await self.command("QUIT") }
        cancel()
    }

    nonisolated func cancel() {
        commands.cancel()
        tunnel.close()
    }

    // MARK: Commands

    private func command(_ line: String) async throws(PrinterError) -> Reply {
        try await commands.write(Data((line + "\r\n").utf8))
        return try await reply()
    }

    private func reply() async throws(PrinterError) -> Reply {
        try await within(target.limits.answer, orThrow: .silent) { () async throws(PrinterError) in try await self.nextReply() }
    }

    /// A reply ends with a line that has its number and a space.
    private func nextReply() async throws(PrinterError) -> Reply {
        while true {
            while let end = received.firstRange(of: Data("\n".utf8)) {
                let line = String(decoding: received[..<end.lowerBound], as: UTF8.self).trimmingCharacters(in: .newlines)
                received.removeSubrange(..<end.upperBound)
                if let code = Int(line.prefix(3)), (100..<600).contains(code), line.dropFirst(3).first != "-" {
                    return Reply(code: code, text: String(line.dropFirst(4)))
                }
            }
            guard received.count < 65536 else { throw .anotherDevice }
            guard let data = try await commands.read() else { throw .brokenOff }
            received += data
        }
    }

    private func refusal(_ reply: Reply) -> PrinterError {
        switch reply.code {
        case 452, 552: .storageFull
        case 421: .brokenOff
        case 425, 426: .brokenOff
        case 530: .notAllowed
        case 550, 553: PrinterError(.rejected, "The printer cannot store the file. Check its memory card or USB drive.")
        default: PrinterError(.rejected, "The printer refuses the file: \(reply.code) \(reply.text)")
        }
    }

    func delete(_ name: String) async throws(PrinterError) -> Bool { try await command("DELE \(name)").isGood }

    /// nil when there is no such file, or when the server cannot tell.
    func size(of name: String) async throws(PrinterError) -> Int? {
        let reply = try await command("SIZE \(name)")
        return reply.code == 213 ? Int(reply.text.trimmingCharacters(in: .whitespaces)) : nil
    }

    /// Asks for the first half of a renaming, for a file that does not exist. A server that can do it says that it is missing.
    /// vsftpd has the same number for commands that its settings forbid.
    func canRename(_ name: String) async throws(PrinterError) -> Bool {
        let reply = try await command("RNFR \(name)")
        return reply.code / 10 != 50 && !reply.text.localizedCaseInsensitiveContains("denied")
    }

    func rename(_ name: String, to new: String) async throws(PrinterError) {
        let first = try await command("RNFR \(name)")
        guard first.isGood else { throw refusal(first) }
        let second = try await command("RNTO \(new)")
        guard second.isGood else { throw refusal(second) }
    }

    // MARK: A file

    /// The port for the next file. The address in the answer is ignored: it can be wrong behind a router, and it must not
    /// lead us to another device.
    private func passivePort() async throws(PrinterError) -> UInt16 {
        let reply = try await command("PASV")
        if reply.code == 227 {
            let numbers = reply.text.split { !$0.isNumber }.compactMap { UInt8($0) }
            if numbers.count >= 6 { return UInt16(numbers[numbers.count - 2]) << 8 | UInt16(numbers[numbers.count - 1]) }
        }
        // Printers with an IPv6 address have only this.
        let extended = try await command("EPSV")
        guard extended.code == 229, let port = extended.text.split(whereSeparator: { !$0.isNumber }).last.flatMap({ UInt16($0) }) else { throw refusal(extended) }
        return port
    }

    func upload(_ file: FileHandle, size: Int, as name: String, progress: @escaping @Sendable (Double) -> Void) async throws(PrinterError) {
        let limits = target.limits
        let lane = try await tunnel.lane(to: target.endpoint(try await passivePort()), limit: limits.connect)
        defer { lane.cancel() }
        let start = try await command("STOR \(name)")
        guard start.isGood else { throw refusal(start) }
        do throws(PrinterError) {
            // The server encrypts the connection only now.
            let data = try await tunnel.secure(lane, confirmed: target.certificate, limit: limits.connect)
            let watch = Task { [commands] in
                await Self.watch(lane, size: size, limits, progress)
                guard !Task.isCancelled else { return }
                data.cancel()
                commands.cancel()
            }
            defer { watch.cancel() }
            var sent = 0
            while sent < size, let part = try? file.read(upToCount: min(32768, size - sent)), !part.isEmpty {
                let isLast = sent + part.count == size
                // The connection must not end before everything is on its way. An encrypted piece is larger than it was before.
                let before = isLast ? try await lane.drained(atLeast: sent) : 0
                try await data.write(part)
                if isLast { _ = try await lane.drained(atLeast: before + part.count) }
                sent += part.count
            }
            guard sent == size else {
                data.cancel()
                throw PrinterError(.rejected, "The file cannot be read any more. Slice the plate again.")
            }
            // This is how FTP says that the file is complete.
            data.cancel()
            // `watch` decides how long this may take.
            let end = try await nextReply()
            guard end.isGood else { throw refusal(end) }
        } catch {
            // A server that cannot go on, for example because its storage is full, ends the connection for the file and tells
            // the reason on the other one.
            guard error.kind == .interrupted, let reason = try? await within(.seconds(3), orThrow: .silent, { () async throws(PrinterError) in try await self.nextReply() }), !reason.isGood else { throw error }
            throw refusal(reason)
        }
    }

    /// Tells the progress, and returns when nothing has moved for too long.
    private static func watch(_ lane: Tunnel.Lane, size: Int, _ limits: BambuLimits, _ progress: @Sendable (Double) -> Void) async {
        var arrived = 0, lastMove = ContinuousClock.now
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(100))
            let now = lane.arrived
            if now > arrived {
                arrived = now
                lastMove = .now
                // The rest is for the time until the printer has written and confirmed everything.
                progress(min(Double(arrived) / Double(size), 1) * 0.99)
            }
            if lastMove.duration(to: .now) > (arrived < size ? limits.stall : limits.confirmation) { return }
        }
    }
}
