import CryptoKit
import Foundation
import SlicerEngine

/// An answer of an RTSP server, RFC 2326.
struct RTSPAnswer {
    /// 0 for a request of the server. Nobody has to answer those.
    let status: Int
    private let headers: [(name: String, value: String)]
    fileprivate(set) var body = Data()

    /// Lines end wherever a program could see an end, because parts of them go back to the server in our requests.
    init?(head: String) {
        guard head.unicodeScalars.allSatisfy({ $0.value >= 32 || "\r\n\t".unicodeScalars.contains($0) }) else { return nil }
        let lines = head.split(whereSeparator: \.isNewline)
        guard let words = lines.first?.split(separator: " ") else { return nil }
        status = words[0].hasPrefix("RTSP/") && words.count > 1 ? Int(words[1]) ?? 0 : 0
        headers = lines.dropFirst().compactMap { line in
            guard let colon = line.firstIndex(of: ":") else { return nil }
            return (line[..<colon].trimmingCharacters(in: .whitespaces).lowercased(), line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces))
        }
    }

    subscript(_ name: String) -> String? { all(name).first }
    func all(_ name: String) -> [String] { headers.filter { $0.name == name.lowercased() }.map(\.value) }
}

/// Cuts the bytes of a connection into answers and the packets between them.
struct RTSPReader {
    struct Malformed: Error {}
    enum Item { case answer(RTSPAnswer), packet(channel: UInt8, Data) }

    /// Real ones have some hundred bytes.
    static let largestHead = 16384
    static let largestBody = 65536
    private static let end = Data("\r\n\r\n".utf8)
    private var buffer = ByteQueue()

    mutating func add(_ data: Data) { buffer.add(data) }

    /// nil when more bytes are needed.
    mutating func next() throws(Malformed) -> Item? {
        // Some servers end a line too much.
        while buffer.count > 0, buffer[0] == 0x0D || buffer[0] == 0x0A { buffer.skip(1) }
        guard buffer.count > 0 else { return nil }
        // "$", the channel and the length. It is at most 65535, so this needs no limit.
        if buffer[0] == 0x24 {
            guard buffer.count >= 4 else { return nil }
            let channel = buffer[1], length = Int(buffer[2]) << 8 | Int(buffer[3])
            guard buffer.count >= 4 + length else { return nil }
            buffer.skip(4)
            return .packet(channel: channel, buffer.take(length))
        }
        // Anything else has to begin with a word in capital letters, so noise is noticed at once.
        guard (0x41...0x5A).contains(buffer[0]) else { throw Malformed() }
        let length = buffer.firstIndex(of: Self.end)
        guard length ?? buffer.count <= Self.largestHead else { throw Malformed() }
        guard let length else { return nil }
        guard let head = String(data: buffer.peek(length), encoding: .utf8), var answer = RTSPAnswer(head: head) else { throw Malformed() }
        var bodyLength = 0
        if let text = answer["Content-Length"] {
            guard let value = Int(text), (0...Self.largestBody).contains(value) else { throw Malformed() }
            bodyLength = value
        }
        guard buffer.count >= length + 4 + bodyLength else { return nil }
        buffer.skip(length + 4)
        answer.body = buffer.take(bodyLength)
        return .answer(answer)
    }
}

/// How an RTSP server wants to have the access code: RFC 2617 and 7616.
struct RTSPLogin {
    private enum Kind: Equatable { case basic, digest(isSHA256: Bool) }

    private let kind: Kind
    private let values: [String: String]
    private var count = 0

    var nonce: String? { values["nonce"] }
    /// The access code was right, only the number that came with it was too old.
    var isStale: Bool { values["stale"]?.lowercased() == "true" }

    /// The best of those that the server offers, or nil when this app knows none of them.
    init?(_ offers: [String]) {
        let known = offers.compactMap(Self.read)
        // With Digest the access code does not leave this device. The first one is the one the server likes best.
        guard let best = known.first(where: { $0.kind != .basic }) ?? known.first else { return nil }
        (kind, values) = best
    }

    private static func read(_ offer: String) -> (kind: Kind, values: [String: String])? {
        let words = offer.split(separator: " ", maxSplits: 1)
        let values = pairs(words.count > 1 ? words[1] : "")
        switch words.first?.lowercased() {
        case "basic": return (.basic, values)
        case "digest":
            guard values["realm"] != nil, values["nonce"] != nil else { return nil }
            // "auth-int" alone would need the body, which nobody asks for.
            if let quality = values["qop"], !quality.split(separator: ",").contains(where: { $0.trimmingCharacters(in: .whitespaces).lowercased() == "auth" }) { return nil }
            switch values["algorithm"]?.uppercased() ?? "MD5" {
            case "MD5": return (.digest(isSHA256: false), values)
            case "SHA-256": return (.digest(isSHA256: true), values)
            default: return nil
            }
        default: return nil
        }
    }

    /// `name="value", name=value`. A value in quotes can have commas in it.
    private static func pairs(_ text: Substring) -> [String: String] {
        var result: [String: String] = [:], rest = text
        while let equals = rest.firstIndex(of: "=") {
            let name = rest[..<equals].trimmingCharacters(in: CharacterSet(charactersIn: ", \t")).lowercased()
            rest = rest[rest.index(after: equals)...]
            let value: Substring
            if rest.first == "\"" {
                rest = rest.dropFirst()
                value = rest.prefix { $0 != "\"" }
            } else {
                value = rest.prefix { $0 != "," }
            }
            result[name] = String(value)
            rest = rest[value.endIndex...].drop { $0 != "," }
        }
        return result
    }

    /// The line for a request. Contains the access code when the server wants it, so it must not be shown or kept.
    mutating func line(_ method: String, _ url: String, user: String, secret: PrinterSecret) -> String {
        guard case .digest(let isSHA256) = kind, let realm = values["realm"], let nonce else {
            return "Authorization: Basic " + Data("\(user):\(secret.value)".utf8).base64EncodedString()
        }
        func digest(_ text: String) -> String {
            func hex(_ bytes: some Sequence<UInt8>) -> String { bytes.map { String(format: "%02x", $0) }.joined() }
            let data = Data(text.utf8)
            return isSHA256 ? hex(SHA256.hash(data: data)) : hex(Insecure.MD5.hash(data: data))
        }
        let person = digest("\(user):\(realm):\(secret.value)"), request = digest("\(method):\(url)")
        var line = "Authorization: Digest username=\"\(user)\", realm=\"\(realm)\", nonce=\"\(nonce)\", uri=\"\(url)\""
        if values["qop"] != nil {
            count += 1
            let number = String(format: "%08x", count), own = String(format: "%016llx", UInt64.random(in: .min ... .max))
            line += ", response=\"\(digest("\(person):\(nonce):\(number):\(own):auth:\(request)"))\", qop=auth, nc=\(number), cnonce=\"\(own)\""
        } else {
            line += ", response=\"\(digest("\(person):\(nonce):\(request)"))\""
        }
        if let algorithm = values["algorithm"] { line += ", algorithm=\(algorithm)" }
        if let opaque = values["opaque"] { line += ", opaque=\"\(opaque)\"" }
        return line
    }
}

/// What the server offers: the first video in H.264. SDP is RFC 4566, the parameters are from RFC 6184.
struct RTSPVideo: Equatable {
    /// The number of the format in the packets.
    let format: UInt8
    let url: String
    /// Can be missing. Then they are in the video itself.
    let parameterSets: [Data]

    /// - Parameter base: what an address without a server belongs to.
    init?(_ description: Data, base: String) {
        guard let text = String(data: description, encoding: .utf8) else { return nil }
        // "m=" begins another stream.
        var streams: [[Substring]] = [[]]
        for line in text.split(whereSeparator: \.isNewline) {
            if line.hasPrefix("m=") { streams.append([]) }
            streams[streams.count - 1].append(line)
        }
        for stream in streams.dropFirst() where stream[0].hasPrefix("m=video ") {
            func values(_ name: String) -> [Substring] { stream.filter { $0.hasPrefix("a=\(name):") }.map { $0.dropFirst(name.count + 3) } }
            // "96 H264/90000"
            let formats = values("rtpmap").map { $0.split(separator: " ") }
            guard let format = formats.first(where: { $0.count > 1 && $0[1].uppercased().hasPrefix("H264/") }).flatMap({ UInt8($0[0]) }), format < 128 else { continue }
            var parameters: [Substring: Substring] = [:]
            for part in values("fmtp").first(where: { $0.hasPrefix("\(format) ") })?.dropFirst("\(format) ".count).split(separator: ";") ?? [] {
                let pair = part.split(separator: "=", maxSplits: 1)
                if pair.count == 2 { parameters[pair[0].drop { $0 == " " }] = pair[1] }
            }
            // Packets in another order than the pictures, which nobody needs for a live picture.
            guard parameters["packetization-mode"] != "2" else { continue }
            let control = values("control").first.map(String.init) ?? "*"
            let url = control == "*" ? base : control.contains("://") ? control : base + (base.hasSuffix("/") ? "" : "/") + control
            guard Self.isSafe(url) else { return nil }
            self.format = format
            self.url = url
            parameterSets = (parameters["sprop-parameter-sets"] ?? "").split(separator: ",").compactMap { Data(base64Encoded: String($0)) }
            return
        }
        return nil
    }

    /// It becomes a part of our requests, so nothing in it may end a line, a word or a quote.
    static func isSafe(_ url: String) -> Bool {
        (url.hasPrefix("rtsps://") || url.hasPrefix("rtsp://")) && url.utf8.count < 1024 && url.utf8.allSatisfy { $0 > 32 && $0 < 127 && $0 != 0x22 }
    }
}
