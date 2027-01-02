import Foundation
import ImageIO
import SlicerEngine

/// Cuts what the A1 and P1 send on port 6000 into pictures: 16 bytes with the length first, then a JPEG.
/// https://github.com/Doridian/OpenBambuAPI/blob/main/video.md, unofficial.
struct JPEGReader {
    struct Malformed: Error {}

    /// A picture has 1280 x 720 pixels and about 100 KB.
    static let largest = 4 << 20
    private static let head = 16
    private var buffer = ByteQueue()

    /// The first thing that the printer wants to have. nil when something does not fit in.
    static func login(user: String, secret: PrinterSecret) -> Data? {
        func field(_ text: String) -> Data? { text.utf8.count <= 32 ? Data(text.utf8) + Data(count: 32 - text.utf8.count) : nil }
        guard let user = field(user), let code = field(secret.value) else { return nil }
        // The length of what follows and the kind of message, each with the lowest byte first. 64 is the length without these 16 bytes.
        return Data([64, 0, 0, 0, 0, 0x30, 0, 0]) + Data(count: 8) + user + code
    }

    mutating func add(_ data: Data) { buffer.add(data) }

    /// nil when more bytes are needed.
    mutating func next() throws(Malformed) -> Data? {
        guard buffer.count >= Self.head else { return nil }
        let length = (0..<4).reduce(0) { $0 | Int(buffer[$1]) << (8 * $1) }
        // Nobody knows what the other 12 bytes are for.
        guard (4...Self.largest).contains(length) else { throw Malformed() }
        guard buffer.count >= Self.head + length else {
            // No need to wait for the end when the beginning is wrong already.
            if buffer.count >= Self.head + 2, buffer[Self.head] != 0xFF || buffer[Self.head + 1] != 0xD8 { throw Malformed() }
            return nil
        }
        buffer.skip(Self.head)
        let picture = buffer.take(length)
        guard picture.starts(with: [0xFF, 0xD8]) else { throw Malformed() }
        return picture
    }
}

/// The camera of the A1 and P1: one JPEG after the other.
actor JPEGStream: CameraStream {
    private let stream: SecureStream
    private var reader = JPEGReader()
    private var hasAnswer = false

    private init(_ stream: SecureStream) { self.stream = stream }

    static func open(_ target: BambuTarget) async throws(PrinterError) -> JPEGStream {
        guard let login = JPEGReader.login(user: BambuTarget.user, secret: target.secret) else { throw .wrongCode }
        let stream = try await SecureStream.open(target.endpoint(target.ports.pictures), confirmed: target.certificate, newest: CameraLimits.newestTLS, limit: target.limits.connect)
        try await stream.write(login)
        return JPEGStream(stream)
    }

    func next() async throws(PrinterError) -> CameraFrame {
        while true {
            do throws(JPEGReader.Malformed) {
                while let data = try reader.next() {
                    // One that is damaged does not harm the next one.
                    if let frame = Self.decode(data) { return frame }
                }
            } catch { throw .unknownPicture }
            guard let data = try await read() else {
                // This is all that the printer says to a wrong access code (community notes, unofficial).
                throw hasAnswer ? .brokenOff : .wrongCode
            }
            hasAnswer = true
            reader.add(data)
        }
    }

    private func read() async throws(PrinterError) -> Data? {
        do throws(PrinterError) { return try await stream.read() } catch {
            if error == .brokenOff, !hasAnswer { return nil }
            throw error
        }
    }

    func close() { stream.cancel() }

    static func decode(_ data: Data) -> CameraFrame? {
        let options = [kCGImageSourceShouldCache: false, kCGImageSourceTypeIdentifierHint: "public.jpeg"] as CFDictionary
        // Without the end marker a part of the picture is missing, and the system would fill it with grey. The type is checked,
        // so that nothing from the network gets to the readers of rarer formats.
        guard data.suffix(2) == Data([0xFF, 0xD9]), let source = CGImageSourceCreateWithData(data as CFData, options), CGImageSourceGetType(source) as String? == "public.jpeg",
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int, CameraLimits.allows(width: width, height: height),
              let image = CGImageSourceCreateImageAtIndex(source, 0, options) else { return nil }
        return CameraFrame(image)
    }
}
