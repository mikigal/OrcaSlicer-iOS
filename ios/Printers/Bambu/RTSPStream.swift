import Foundation
import SlicerEngine

/// The camera of the X1 and newer models: H.264 over RTSP, with the pictures in the same encrypted connection.
actor RTSPStream: CameraStream {
    /// From upstream's `MediaPlayCtrl`.
    private static let path = "/streaming/live/1"

    private let stream: SecureStream
    private let secret: PrinterSecret
    private let limits: BambuLimits
    private var reader = RTSPReader()
    private var login: RTSPLogin?
    /// The printer has accepted the access code once.
    private var isIn = false
    private var number = 0

    private var url: String
    private var session: String?
    /// The server closes the connection when it does not hear from us in this time.
    private var timeout = Duration.seconds(60)
    private var lastRequest = ContinuousClock.now
    /// The last request was sent again with a new login.
    private var hasRepeated = false

    private var channel: UInt8 = 0
    private var assembler: H264Assembler?
    private let decoder = H264Decoder()
    /// The newest picture that `next` has not returned yet.
    private var picture: CameraFrame?

    private init(_ stream: SecureStream, _ target: BambuTarget) {
        self.stream = stream
        secret = target.secret
        limits = target.limits
        url = "rtsps://\(target.hostInAddress):\(target.ports.video)\(Self.path)"
    }

    static func open(_ target: BambuTarget) async throws(PrinterError) -> RTSPStream {
        let stream = try await SecureStream.open(target.endpoint(target.ports.video), confirmed: target.certificate, newest: CameraLimits.newestTLS, limit: target.limits.connect)
        let client = RTSPStream(stream, target)
        do throws(PrinterError) { try await client.play() } catch {
            await client.close()
            throw error
        }
        return client
    }

    private func play() async throws(PrinterError) {
        let offer = try await ask("DESCRIBE", url, "Accept: application/sdp")
        // Addresses in answers are for requests in this connection only. They cannot lead to another device.
        if let base = offer["Content-Base"] ?? offer["Content-Location"], RTSPVideo.isSafe(base) { url = base }
        guard let video = RTSPVideo(offer.body, base: url) else { throw .unknownPicture }
        assembler = H264Assembler(format: video.format, sets: video.parameterSets)

        let setup = try await ask("SETUP", video.url, "Transport: RTP/AVP/TCP;unicast;interleaved=0-1")
        // The server may choose other channels.
        for field in (setup["Transport"] ?? "").split(separator: ";") where field.hasPrefix("interleaved=") {
            if let first = field.dropFirst("interleaved=".count).split(separator: "-").first.flatMap({ UInt8($0) }) { channel = first }
        }
        // "12345678;timeout=60"
        let fields = (setup["Session"] ?? "").split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
        guard let id = fields.first, !id.contains(where: \.isWhitespace) else { throw .unknownPicture }
        session = id
        if let seconds = fields.dropFirst().first(where: { $0.hasPrefix("timeout=") }).flatMap({ Int($0.dropFirst("timeout=".count)) }) { timeout = .seconds(min(max(seconds, 1), 60)) }
        _ = try await ask("PLAY", url, "Range: npt=0.000-")
    }

    // MARK: Requests

    private func write(_ method: String, _ url: String, _ more: [String] = []) async throws(PrinterError) {
        number += 1
        lastRequest = .now
        var lines = ["\(method) \(url) RTSP/1.0", "CSeq: \(number)"] + more
        if let session { lines.append("Session: \(session)") }
        if let line = login?.line(method, url, user: BambuTarget.user, secret: secret) { lines.append(line) }
        try await stream.write(Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8))
    }

    /// Sends a request and waits for its answer. Logs in when the server wants it.
    private func ask(_ method: String, _ url: String, _ more: String...) async throws(PrinterError) -> RTSPAnswer {
        // The first answer says how to log in, and a second one may say that this took too long.
        for _ in 0..<3 {
            try await write(method, url, more)
            let answer = try await within(limits.answer, orThrow: .silent) { () async throws(PrinterError) in try await self.answer() }
            switch answer.status {
            case 200..<300:
                isIn = login != nil
                return answer
            case 401: try logIn(answer)
            case 403: throw .pictureRefused
            case 404: throw .noPicture
            case 453, 503: throw .tooManyViewers
            // Nobody is followed to another address, because the access code would go there too.
            default: throw PrinterError(.rejected, "The printer does not send its picture: error \(answer.status).")
            }
        }
        throw .wrongCode
    }

    private func logIn(_ answer: RTSPAnswer) throws(PrinterError) {
        guard let new = RTSPLogin(answer.all("WWW-Authenticate")) else { throw .unknownPicture }
        // Not every server says that only its number is too old.
        guard login == nil || (new.isStale || isIn) && new.nonce != login?.nonce else { throw .wrongCode }
        login = new
    }

    private func answer() async throws(PrinterError) -> RTSPAnswer {
        while true {
            if let answer = try await step(), answer["CSeq"].flatMap({ Int($0) }) == number { return answer }
        }
    }

    // MARK: Pictures

    /// Takes the next thing that arrives: an answer, or a packet, which may complete `picture`.
    private func step() async throws(PrinterError) -> RTSPAnswer? {
        let item: RTSPReader.Item?
        do throws(RTSPReader.Malformed) { item = try reader.next() } catch { throw .unknownPicture }
        switch item {
        case .answer(let answer): return answer.status == 0 ? nil : answer
        case .packet(let channel, let data):
            // The other channel has reports about the stream.
            guard channel == self.channel, let packet = RTPPacket(data), let encoded = assembler?.take(packet) else { return nil }
            if let new = decoder.decode(encoded) { picture = new } else { assembler?.waitForKey() }
        case nil:
            guard let data = try await stream.read() else { throw .brokenOff }
            reader.add(data)
        }
        return nil
    }

    func next() async throws(PrinterError) -> CameraFrame {
        while true {
            if let picture {
                self.picture = nil
                return picture
            }
            if lastRequest.duration(to: .now) > timeout / 2 {
                try await write("OPTIONS", url)
                hasRepeated = false
            }
            // The answer comes between the pictures. As long as those come, it does not matter what it says, but for a login
            // that has become too old: without a new one the server would end the video later.
            guard let answer = try await step(), answer.status == 401, !hasRepeated, (try? logIn(answer)) != nil else { continue }
            hasRepeated = true
            try await write("OPTIONS", url)
        }
    }

    func close() async {
        if session != nil {
            try? await within(.seconds(1), orThrow: .silent) { () async throws(PrinterError) in try await self.write("TEARDOWN", self.url) }
        }
        stream.cancel()
    }
}
