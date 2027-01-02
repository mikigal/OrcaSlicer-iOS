import Foundation

/// One packet of RTP, RFC 3550.
struct RTPPacket: Equatable {
    /// On the last packet of a picture.
    let isLast: Bool
    let format: UInt8
    let number: UInt16
    let time: UInt32
    let content: Data

    /// nil when it is none, or when it ends too early.
    init?(_ data: Data) {
        let bytes = [UInt8](data)
        guard bytes.count >= 12, bytes[0] >> 6 == 2 else { return nil }
        isLast = bytes[1] & 0x80 != 0
        format = bytes[1] & 0x7F
        number = UInt16(bytes[2]) << 8 | UInt16(bytes[3])
        time = bytes[4..<8].reduce(0) { $0 << 8 | UInt32($1) }
        var start = 12 + 4 * Int(bytes[0] & 15), end = bytes.count
        if bytes[0] & 0x10 != 0 {
            // An extension: two bytes of something, and its length in words.
            guard start + 4 <= end else { return nil }
            start += 4 + 4 * (Int(bytes[start + 2]) << 8 | Int(bytes[start + 3]))
        }
        if bytes[0] & 0x20 != 0 { end -= Int(bytes[end - 1]) }
        guard start < end else { return nil }
        content = Data(bytes[start..<end])
    }
}

/// What a decoder has to know before the first picture: SPS and PPS, by their numbers.
struct H264ParameterSets: Equatable {
    /// Real ones have less than 100 bytes.
    private static let largest = 1024
    private var sequences: [UInt8: Data] = [:]
    private var pictures: [UInt8: Data] = [:]

    var isComplete: Bool { !sequences.isEmpty && !pictures.isEmpty }
    /// In the order that decoders want.
    var all: [Data] { [sequences, pictures].flatMap { sets in sets.keys.sorted().compactMap { sets[$0] } } }

    /// Replaces the one with the same number.
    mutating func take(_ unit: Data) {
        guard let kind = unit.first.map({ $0 & 31 }), unit.count <= Self.largest else { return }
        // The number comes first in a PPS, and after profile, limits and level in an SPS.
        switch kind {
        case 7: if unit.count > 4, let number = Self.number(unit, at: 4), number < 32 { sequences[number] = unit }
        case 8: if unit.count > 1, let number = Self.number(unit, at: 1) { pictures[number] = unit }
        default: break
        }
    }

    /// ue(v) of the standard: as many bits after the first 1 as zeros before it. nil above 254, which no set has.
    private static func number(_ unit: Data, at: Int) -> UInt8? {
        let bits = unit.dropFirst(at).prefix(2).reduce(0) { $0 << 8 | UInt16($1) } << (unit.count - at == 1 ? 8 : 0)
        let zeros = bits.leadingZeroBitCount
        guard zeros < 8 else { return nil }
        return UInt8(bits >> (15 - 2 * zeros) - 1)
    }
}

/// A picture as it was encoded.
struct H264Picture: Equatable {
    /// Needs no pictures before it.
    let isKey: Bool
    let slices: [Data]
    let sets: H264ParameterSets
}

/// Puts packets together to pictures, RFC 6184. When something is missing, it waits for the next picture that needs no others,
/// because the ones until then would show ghosts of what was lost.
struct H264Assembler {
    /// The largest picture of a printer has some 100 KB.
    static let largest = 4 << 20

    private let format: UInt8
    private var sets = H264ParameterSets()
    private var expected: UInt16?
    private var time: UInt32?
    private var slices: [Data] = []
    /// A slice that comes in several packets.
    private var part: Data?
    private var size = 0
    /// Nothing of the current picture is missing so far.
    private var isWhole = false
    private var needsKey = true

    /// What is in memory, for tests.
    var waiting: Int { size }

    init(format: UInt8, sets: [Data]) {
        self.format = format
        for set in sets { self.sets.take(set) }
    }

    /// For a decoder that has lost what it knew.
    mutating func waitForKey() { needsKey = true }

    /// Returns a picture when this was its last packet.
    mutating func take(_ packet: RTPPacket) -> H264Picture? {
        guard packet.format == format else { return nil }
        if let expected, packet.number != expected {
            // One that came twice, or after its time.
            if (1...100).contains(expected &- packet.number) { return nil }
            lose()
        }
        expected = packet.number &+ 1
        // Some servers do not mark the last packet.
        var earlier: H264Picture?
        if let time, time != packet.time { earlier = finish() }
        time = packet.time
        read(packet.content)
        guard packet.isLast else { return earlier }
        // Two at once happen only after a missing mark. The newer one is not lost: it stays until the next packet.
        return earlier ?? finish()
    }

    private mutating func lose() {
        slices = []
        part = nil
        size = 0
        isWhole = false
        needsKey = true
    }

    private mutating func finish() -> H264Picture? {
        let picture = H264Picture(isKey: slices.allSatisfy { $0[0] & 31 == 5 }, slices: slices, sets: sets)
        let isComplete = isWhole && part == nil
        defer {
            slices = []
            part = nil
            size = 0
            isWhole = false
        }
        // Parameter sets may come with a mark of their own.
        if slices.isEmpty, part == nil { return nil }
        // Later ones may need the one that is missing.
        guard isComplete else { needsKey = true; return nil }
        guard picture.isKey || !needsKey, sets.isComplete else { return nil }
        needsKey = false
        return picture
    }

    private mutating func read(_ content: Data) {
        let first = content[0]
        switch first & 31 {
        case 1...23: take(unit: content)
        case 24:
            // Several small units, each after its length.
            var rest = content.dropFirst()
            while rest.count > 2 {
                let length = Int(rest[rest.startIndex]) << 8 | Int(rest[rest.startIndex + 1])
                rest = rest.dropFirst(2)
                guard length > 0, length <= rest.count else { return lose() }
                take(unit: Data(rest.prefix(length)))
                rest = rest.dropFirst(length)
            }
        case 28:
            // A piece of a large unit. Its second byte says whether it is the first or the last one.
            guard content.count > 2 else { return lose() }
            let position = content[1]
            if position & 0x80 != 0 {
                if part != nil { lose() }
                let header = first & 0xE0 | position & 31
                if Self.isSlice(header) { begin(content[2]) }
                part = Data([header])
            }
            guard part != nil else { return lose() }
            guard grow(content.count - 2) else { return }
            part?.append(content.dropFirst(2))
            if position & 0x40 != 0, let unit = part {
                part = nil
                add(unit)
            }
        // The others are for packets that are not in order.
        default: lose()
        }
    }

    private static func isSlice(_ header: UInt8) -> Bool { (1...5).contains(header & 31) }

    private mutating func take(unit: Data) {
        if Self.isSlice(unit[0]) {
            guard unit.count > 1 else { return lose() }
            begin(unit[1])
            guard grow(unit.count) else { return }
        }
        add(unit)
    }

    /// A slice whose first bit is set begins at the top of the picture.
    private mutating func begin(_ byte: UInt8) { if slices.isEmpty, byte & 0x80 != 0 { isWhole = true } }

    private mutating func grow(_ count: Int) -> Bool {
        size += count
        guard size <= Self.largest else { lose(); return false }
        return true
    }

    private mutating func add(_ unit: Data) {
        if Self.isSlice(unit[0]) { slices.append(unit) } else { sets.take(unit) }
    }
}
