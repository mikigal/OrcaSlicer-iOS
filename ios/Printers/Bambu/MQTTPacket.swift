import Foundation

/// The packets of MQTT 3.1.1 that a client for one printer needs.
/// http://docs.oasis-open.org/mqtt/mqtt/v3.1.1/os/mqtt-v3.1.1-os.html
enum MQTTPacket: Equatable {
    /// 0 stands for accepted.
    case connectAnswer(UInt8)
    case message(topic: String, payload: Data, confirm: UInt16?)
    case messageConfirmed(UInt16)
    /// false when the server refuses the topic.
    case subscribed(Bool)
    case pong

    static func connect(client: String, user: String, password: String, keepAlive: UInt16) -> Data {
        // User, password and a clean session.
        var body = text("MQTT") + [4, 0b1100_0010] + bytes(keepAlive)
        for value in [client, user, password] { body += text(value) }
        return packet(1, body)
    }

    static func subscribe(to topic: String) -> Data { packet(8, flags: 2, bytes(1) + text(topic) + [0]) }
    /// With a number the server confirms the message.
    static func publish(_ payload: Data, to topic: String, number: UInt16?) -> Data {
        packet(3, flags: number == nil ? 0 : 2, text(topic) + (number.map(bytes) ?? []) + payload)
    }
    static func confirm(_ number: UInt16) -> Data { packet(4, bytes(number)) }
    static let ping = packet(12, [])
    static let disconnect = packet(14, [])

    private static func bytes(_ number: UInt16) -> [UInt8] { [UInt8(number >> 8), UInt8(number & 255)] }

    private static func text(_ value: String) -> [UInt8] {
        let content = Array(value.utf8.prefix(Int(UInt16.max)))
        return bytes(UInt16(content.count)) + content
    }

    private static func packet(_ kind: UInt8, flags: UInt8 = 0, _ body: [UInt8]) -> Data {
        var data = Data([kind << 4 | flags])
        var length = body.count
        repeat {
            data.append(UInt8(length & 127) | (length > 127 ? 128 : 0))
            length >>= 7
        } while length > 0
        return data + body
    }
}

/// Cuts the bytes of a connection into packets.
struct MQTTReader {
    struct Malformed: Error {}

    /// A complete state has about 20 KB. Something that wants to send more than this is not a printer.
    static let largest = 4 << 20
    private var buffer: [UInt8] = []

    mutating func add(_ data: Data) { buffer += data }

    /// nil when more bytes are needed.
    mutating func next() throws(Malformed) -> MQTTPacket? {
        var length = 0, head = 1
        while true {
            guard head < buffer.count else { return nil }
            guard head <= 4 else { throw Malformed() }
            let byte = buffer[head]
            length |= Int(byte & 127) << (7 * (head - 1))
            head += 1
            if byte < 128 { break }
        }
        guard length <= Self.largest else { throw Malformed() }
        guard buffer.count >= head + length else { return nil }
        let first = buffer[0], body = Array(buffer[head..<head + length])
        buffer.removeFirst(head + length)
        return try Self.packet(first >> 4, flags: first & 15, body)
    }

    private static func packet(_ kind: UInt8, flags: UInt8, _ body: [UInt8]) throws(Malformed) -> MQTTPacket {
        func number(_ at: Int) throws(Malformed) -> UInt16 {
            guard at + 1 < body.count else { throw Malformed() }
            return UInt16(body[at]) << 8 | UInt16(body[at + 1])
        }
        switch kind {
        case 2:
            guard body.count == 2 else { throw Malformed() }
            return .connectAnswer(body[1])
        case 3:
            var start = 2 + Int(try number(0))
            guard start <= body.count, let topic = String(bytes: body[2..<start], encoding: .utf8) else { throw Malformed() }
            let quality = flags >> 1 & 3
            // We subscribe with quality 0, so 1 is already more than we asked for.
            guard quality < 2 else { throw Malformed() }
            let confirm: UInt16? = quality == 0 ? nil : try number(start)
            if confirm != nil { start += 2 }
            return .message(topic: topic, payload: Data(body[start...]), confirm: confirm)
        case 4: return .messageConfirmed(try number(0))
        case 9:
            guard body.count == 3 else { throw Malformed() }
            return .subscribed(body[2] < 128)
        case 13: return .pong
        default: throw Malformed()
        }
    }
}
