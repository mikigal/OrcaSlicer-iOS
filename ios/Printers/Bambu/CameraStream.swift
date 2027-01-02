import Foundation
import Security
import SlicerEngine

/// An open connection to a camera. When it ends, it stays ended; `BambuCamera` opens another one.
protocol CameraStream: Actor {
    /// The next picture. One caller at a time.
    func next() async throws(PrinterError) -> CameraFrame
    /// Says goodbye, so that the printer has room for another viewer at once. A waiting `next` fails.
    func close() async
}

enum CameraLimits {
    /// The P2S does not answer when it is offered a newer version (ha-bambulab, unofficial).
    static let newestTLS = tls_protocol_version_t.TLSv12

    /// Printers have 1920 x 1080 at most. A few bytes can claim a picture that fills the memory.
    static func allows(width: Int, height: Int) -> Bool { (1...4096).contains(width) && (1...4096).contains(height) }
}

/// Bytes that arrive at the end and are taken from the beginning, without moving the rest each time.
struct ByteQueue {
    private var bytes = Data()
    private var start = 0

    var count: Int { bytes.count - start }
    /// What is in memory, for tests.
    var held: Int { bytes.count }

    /// Counted from the first byte that was not taken.
    subscript(_ at: Int) -> UInt8 { bytes[start + at] }

    mutating func add(_ data: Data) {
        // Only the rest stays, so memory is as large as what is waiting and the newest part.
        if start > 0 {
            bytes = bytes.subdata(in: start..<bytes.count)
            start = 0
        }
        bytes.append(data)
    }

    mutating func skip(_ count: Int) { start += count }
    func peek(_ count: Int) -> Data { bytes.subdata(in: start..<start + count) }

    mutating func take(_ count: Int) -> Data {
        defer { skip(count) }
        return peek(count)
    }

    /// Where `pattern` begins.
    func firstIndex(of pattern: Data) -> Int? { bytes.firstRange(of: pattern, in: start..<bytes.count).map { $0.lowerBound - start } }
}
