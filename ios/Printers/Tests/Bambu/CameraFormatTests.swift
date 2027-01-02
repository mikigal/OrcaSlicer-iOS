@testable import BambuPrinters
import CoreGraphics
import CoreMedia
import Foundation
import ImageIO
import SlicerEngine
import Testing
import VideoToolbox

extension CameraFrame {
    /// The number that ios/Printers/mock/make_pictures.swift has drawn into the picture. nil when any part of it is not as drawn.
    var number: Int? {
        guard let image, let context = CGContext(data: nil, width: 320, height: 180, bitsPerComponent: 8, bytesPerRow: 1280, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                 bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: 320, height: 180))
        let bytes = context.data!.assumingMemoryBound(to: UInt8.self)
        func color(_ x: Int, _ y: Int) -> [Int] { (0..<3).map { Int(bytes[y * 1280 + x * 4 + $0]) } }
        func isLike(_ x: Int, _ y: Int, _ expected: [Int]) -> Bool { zip(color(x, y), expected).allSatisfy { abs($0 - $1) < 40 } }

        var number = 0
        for square in 0..<5 {
            let x = square * 64 + 32
            if isLike(x, 30, [255, 255, 255]) { number |= 16 >> square } else if !isLike(x, 30, [0, 0, 0]) { return nil }
        }
        // The bar moves with the number, so what is left of an earlier picture shows here.
        guard isLike((number * 10 + 10) % 320, 90, [255, 200, 0]), isLike(53, 150, [255, 0, 0]), isLike(160, 150, [0, 255, 0]), isLike(266, 150, [0, 0, 255]) else { return nil }
        return number
    }
}

/// Random numbers that are the same in every run.
private struct Dice: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return state ^ state >> 29
    }
}

/// The formats of the two cameras without a connection: what real cameras may send, and what nobody should.
struct CameraFormatTests {
    private static func file(_ name: String) throws -> Data {
        try Data(contentsOf: URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../mock/\(name)").standardized)
    }

    /// The units of a file, which are between start codes.
    private static func units(_ name: String) throws -> [Data] {
        var rest = try file(name)[...], result: [Data] = []
        let mark = Data([0, 0, 0, 1])
        while let start = rest.firstRange(of: mark) {
            rest = rest[start.upperBound...]
            let end = rest.firstRange(of: mark)?.lowerBound ?? rest.endIndex
            result.append(Data(rest[..<end]))
            rest = rest[end...]
        }
        return result
    }

    private static func jpeg() throws -> Data {
        let all = try file("pictures.mjpeg")
        return Data(all[..<all.firstRange(of: Data([0xFF, 0xD9]))!.upperBound])
    }

    /// Something grey.
    private static func jpeg(width: Int, height: Int) throws -> Data {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        let data = NSMutableData(), destination = try #require(CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }

    /// Something green, encoded by this Mac.
    private static func video(width: Int, height: Int) throws -> H264Picture {
        var session: VTCompressionSession?, pixels: CVPixelBuffer?
        #expect(VTCompressionSessionCreate(allocator: nil, width: Int32(width), height: Int32(height), codecType: kCMVideoCodecType_H264, encoderSpecification: nil, imageBufferAttributes: nil,
                                           compressedDataAllocator: nil, outputCallback: nil, refcon: nil, compressionSessionOut: &session) == noErr)
        #expect(CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, nil, &pixels) == kCVReturnSuccess)
        nonisolated(unsafe) var sample: CMSampleBuffer?
        VTCompressionSessionEncodeFrame(try #require(session), imageBuffer: try #require(pixels), presentationTimeStamp: .zero, duration: .invalid, frameProperties: nil, infoFlagsOut: nil) { sample = $2 }
        VTCompressionSessionCompleteFrames(try #require(session), untilPresentationTimeStamp: .invalid)
        var sets = H264ParameterSets(), rest = try #require(try sample?.dataBuffer?.dataBytes()), slices: [Data] = []
        for set in try #require(sample?.formatDescription).parameterSets { sets.take(Data(set)) }
        while rest.count > 4 {
            let length = rest.prefix(4).reduce(0) { $0 << 8 | Int($1) }, unit = Data(rest.dropFirst(4).prefix(length))
            if unit[0] & 31 == 5 { slices.append(unit) }
            rest = Data(rest.dropFirst(4 + length))
        }
        return H264Picture(isKey: true, slices: slices, sets: sets)
    }

    // MARK: JPEG on a port of its own

    /// Byte for byte as in OpenBambuAPI's video.md.
    @Test func theLoginForPictures() throws {
        let login = try #require(JPEGReader.login(user: "bblp", secret: PrinterSecret("12345678")))
        let parts = [Data([0x40, 0, 0, 0, 0, 0x30, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]), Data("bblp".utf8), Data(count: 28), Data("12345678".utf8), Data(count: 24)]
        #expect(login == Data(parts.joined()))
        #expect(JPEGReader.login(user: "bblp", secret: PrinterSecret(String(repeating: "1", count: 32)))?.count == 80)
        #expect(JPEGReader.login(user: "bblp", secret: PrinterSecret(String(repeating: "1", count: 33))) == nil)
    }

    private static func framed(_ content: Data, length: UInt32? = nil) -> Data {
        withUnsafeBytes(of: (length ?? UInt32(content.count)).littleEndian) { Data($0) } + Data([0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0]) + content
    }

    @Test func picturesAreCutOutWhereverTheBytesAreSplit() throws {
        let picture = try Self.jpeg(), all = Self.framed(picture) + Self.framed(Data([0xFF, 0xD8, 0xFF, 0xD9])) + Self.framed(picture)
        for count in [1, 7, 16, 1000, all.count] {
            var reader = JPEGReader(), found: [Data] = []
            for start in stride(from: 0, to: all.count, by: count) {
                reader.add(all[start..<min(start + count, all.count)])
                while let next = try reader.next() { found.append(next) }
            }
            #expect(found == [picture, Data([0xFF, 0xD8, 0xFF, 0xD9]), picture])
        }
    }

    @Test(arguments: [0, 3, UInt32(JPEGReader.largest) + 1, 0x8000_0000, .max]) func impossibleLengthsOfPictures(length: UInt32) {
        var reader = JPEGReader()
        reader.add(Self.framed(Data(), length: length))
        #expect(throws: JPEGReader.Malformed.self) { try reader.next() }
    }

    @Test func somethingElseThanAPictureIsNoticedAtOnce() {
        var reader = JPEGReader()
        reader.add(Self.framed(Data("GIF89a".utf8), length: 100_000))
        #expect(throws: JPEGReader.Malformed.self) { try reader.next() }
    }

    @Test func damagedPicturesAreNotShown() throws {
        let picture = try Self.jpeg()
        #expect(JPEGStream.decode(picture)?.number == 0)
        #expect(JPEGStream.decode(picture.prefix(picture.count / 2)) == nil)
        #expect(JPEGStream.decode(picture.prefix(200) + Data([0xFF, 0xD9])) == nil)
        #expect(JPEGStream.decode(Data("GIF89a".utf8) + Data([1, 0, 1, 0, 0, 0, 0, 0x3B, 0xFF, 0xD9])) == nil)
        #expect(JPEGStream.decode(Data()) == nil)
        // One that the system could show, but larger than any camera.
        #expect(try JPEGStream.decode(Self.jpeg(width: 4096, height: 16)) != nil && JPEGStream.decode(Self.jpeg(width: 4112, height: 16)) == nil && JPEGStream.decode(Self.jpeg(width: 16, height: 4112)) == nil)
        // Height and width come after the length and the depth of the frame header. A few KB would become 17 GB.
        var large = picture
        let header = try #require(large.firstRange(of: Data([0xFF, 0xC0])) ?? large.firstRange(of: Data([0xFF, 0xC2])))
        large.replaceSubrange(header.upperBound + 3..<header.upperBound + 7, with: [0xFF, 0xFF, 0xFF, 0xFF])
        #expect(JPEGStream.decode(large) == nil)
    }

    // MARK: RTSP

    /// A video runs for hours.
    @Test func whatWasReadIsNotKept() {
        var queue = ByteQueue(), sum = 0
        for number in 0..<1000 {
            queue.add(Data(repeating: UInt8(number % 256), count: 1000))
            sum += queue.take(queue.count - 1).reduce(0) { $0 + Int($1) }
            #expect(queue.held <= 1001 && queue.count == 1)
        }
        #expect(sum + Int(queue[0]) == (0..<1000).reduce(0) { $0 + $1 % 256 * 1000 })
    }

    private static func read(_ data: Data, by count: Int) throws -> [String] {
        var reader = RTSPReader(), found: [String] = []
        for start in stride(from: 0, to: data.count, by: count) {
            reader.add(data[start..<min(start + count, data.count)])
            while let item = try reader.next() {
                switch item {
                case .answer(let answer): found.append("\(answer.status) \(answer["cseq"] ?? "-") \(String(decoding: answer.body, as: UTF8.self))")
                case .packet(let channel, let data): found.append("$\(channel) \(data.count)")
                }
            }
        }
        return found
    }

    @Test func answersAndPacketsAreCutOutWhereverTheBytesAreSplit() throws {
        var all = Data("RTSP/1.0 200 OK\r\nCSeq: 1\r\nContent-Length: 5\r\n\r\nv=0\r\n".utf8)
        // A packet may look like the beginning of an answer.
        all += [0x24, 0, 0, 3, 0x52, 0x54, 0x53, 0x24, 1, 1, 0] as [UInt8]
        all += Data(count: 256)
        all += Data("\r\n\r\nRTSP/1.0 401 Unauthorized\r\ncseq:2\r\n\r\nOPTIONS * RTSP/1.0\r\nCSeq: 7\r\n\r\n".utf8)
        all += [0x24, 9, 0, 0] as [UInt8]
        for count in [1, 2, 5, 64, all.count] {
            #expect(try Self.read(all, by: count) == ["200 1 v=0\r\n", "$0 3", "$1 256", "401 2 ", "0 7 ", "$9 0"])
        }
    }

    @Test(arguments: ["Content-Length: -1", "Content-Length: 65537", "Content-Length: 99999999999999999999", "Content-Length: many", "X: a\u{0}b", "X: " + String(repeating: "x", count: 20000)])
    func impossibleAnswers(header: String) {
        #expect(throws: RTSPReader.Malformed.self) { try Self.read(Data("RTSP/1.0 200 OK\r\n\(header)\r\n\r\n".utf8), by: 4096) }
    }

    @Test func anAnswerWithoutAnEndDoesNotFillTheMemory() {
        #expect(throws: RTSPReader.Malformed.self) { try Self.read(Data(repeating: 0x41, count: RTSPReader.largestHead + 1), by: 100) }
        #expect(throws: RTSPReader.Malformed.self) { try Self.read(Data("http".utf8), by: 1) }
    }

    /// The answers were computed with Python's hashlib, and the first one is in the errata of RFC 2069.
    @Test func digestLogin() throws {
        let secret = PrinterSecret("CircleOfLife")
        let offer = #"Digest realm="testrealm@host.com", nonce="dcd98b7102dd2f0e8b11d0f600bfb0c093", opaque="5ccc069c403ebaf9f0171e9517f40e41""#
        var login = try #require(RTSPLogin([offer]))
        #expect(login.line("GET", "/dir/index.html", user: "Mufasa", secret: secret).contains(#"response="1949323746fe6a43ef61f9606e7febea""#))
        #expect(!login.isStale)

        // The best one that is known, and each request has its own number.
        login = try #require(RTSPLogin(["Basic realm=\"a\"", offer + ", algorithm=SHA-512", offer + ", qop=\"auth-int\"", offer + ", algorithm=SHA-256, qop=\"auth-int, auth\", stale=true", offer]))
        let lines = [1, 2].map { _ in login.line("GET", "/", user: "Mufasa", secret: secret) }
        #expect(lines[0].contains("nc=00000001") && lines[1].contains("nc=00000002") && lines[0].contains("qop=auth,") && lines[0].contains("algorithm=SHA-256"))
        #expect(login.isStale && !lines[0].contains(secret.value))

        login = try #require(RTSPLogin([offer + ", algorithm=SHA-512", "Basic realm=\"a\""]))
        #expect(login.line("GET", "/", user: "Mufasa", secret: secret) == "Authorization: Basic TXVmYXNhOkNpcmNsZU9mTGlmZQ==")
        for unknown in [[], ["Bearer"], [""], ["Digest"], ["Digest realm=\"a\""], [offer + ", algorithm=SHA-512"]] { #expect(RTSPLogin(unknown) == nil) }
    }

    @Test func theDescriptionOfTheVideo() {
        func video(_ lines: String...) -> RTSPVideo? { RTSPVideo(Data((["v=0", "a=control:*"] + lines).joined(separator: "\r\n").utf8), base: "rtsps://host/live/") }
        let h264 = "a=rtpmap:96 H264/90000"
        #expect(video("m=video 0 RTP/AVP 96", h264, "a=control:track1")?.url == "rtsps://host/live/track1")
        #expect(video("m=video 0 RTP/AVP 96", h264)?.url == "rtsps://host/live/")
        #expect(video("m=video 0 RTP/AVP 96", h264, "a=control:rtsps://other/2")?.url == "rtsps://other/2")
        // Spaces after the semicolon, and a value that ends with "=" signs.
        let sets = video("m=video 0 RTP/AVP 97", "a=rtpmap:97 h264/90000", "a=fmtp:97 packetization-mode=1; sprop-parameter-sets=Z0IAKQ==,aM4=")
        #expect(sets?.format == 97 && sets?.parameterSets == [Data([0x67, 0x42, 0, 0x29]), Data([0x68, 0xCE])])
        // Sound comes first, and another codec.
        let second = video("m=audio 0 RTP/AVP 8", "a=rtpmap:8 PCMA/8000", "a=control:track1", "m=video 0 RTP/AVP 98", "a=rtpmap:98 H265/90000", "m=video 0 RTP/AVP 96", h264, "a=control:track3")
        #expect(second?.url == "rtsps://host/live/track3")

        for address in ["rtsps://x/ y", "http://x/", "rtsps://x/\"", "rtsps://x/\u{7F}", "rtsps://x/ü"] { #expect(video("m=video 0 RTP/AVP 96", h264, "a=control:" + address) == nil) }
        #expect(video("m=video 0 RTP/AVP 96", h264, "a=fmtp:96 packetization-mode=2") == nil)
        #expect(video("m=video 0 RTP/AVP 200", "a=rtpmap:200 H264/90000") == nil)
        #expect(video("m=audio 0 RTP/AVP 8") == nil && video() == nil && RTSPVideo(Data([0xFF, 0xFE]), base: "") == nil)
    }

    // MARK: Packets

    private static func packet(_ number: Int, time: Int = 0, last: Bool = false, _ content: [UInt8], first: UInt8 = 0x80) -> RTPPacket? {
        RTPPacket(Data([first, last ? 0xE0 : 0x60, UInt8(number >> 8 & 255), UInt8(number & 255), 0, 0, UInt8(time >> 8), UInt8(time & 255), 1, 2, 3, 4] + content))
    }

    @Test func partsOfAPacket() {
        #expect(Self.packet(258, time: 259, last: true, [1, 2, 3])! == Self.packet(258, time: 259, last: true, [1, 2, 3, 0, 0, 3], first: 0xA0)!)
        let packet = Self.packet(258, time: 259, last: true, [9, 9, 9, 9, 0xBE, 0xDE, 0, 1, 7, 7, 7, 7, 1, 2, 3], first: 0x91)
        #expect(packet?.content == Data([1, 2, 3]) && packet?.number == 258 && packet?.time == 259 && packet?.format == 96 && packet?.isLast == true)
        // Empty, too much padding, an extension that goes on after the end, another version, and too short.
        #expect(Self.packet(1, []) == nil)
        #expect(Self.packet(1, [1, 2, 200], first: 0xA0) == nil)
        #expect(Self.packet(1, [0, 0, 0xFF, 0xFF, 1], first: 0x90) == nil)
        #expect(Self.packet(1, [0, 0], first: 0x90) == nil)
        #expect(Self.packet(1, [1], first: 0x40) == nil)
        #expect(RTPPacket(Data([0x80, 0x60])) == nil)
    }

    private static let sps: [UInt8] = [0x67, 0x64, 0, 0x0D, 0xAC], pps: [UInt8] = [0x68, 0xEE]
    /// The first slice of a picture has its highest bit set, the others not.
    private static let key: [UInt8] = [0x65, 0x80, 1], keyAgain: [UInt8] = [0x65, 0x40, 2], change: [UInt8] = [0x41, 0x80, 3]

    private static func assembler() -> H264Assembler { H264Assembler(format: 96, sets: [Data(sps), Data(pps)]) }

    /// Feeds packets and returns the slices of the pictures that come out.
    private static func pictures(_ packets: RTPPacket?..., from assembler: H264Assembler = assembler()) -> [[[UInt8]]] {
        var assembler = assembler
        return packets.compactMap { assembler.take($0!)?.slices.map { [UInt8]($0) } }
    }

    @Test func unitsInEveryKindOfPacket() {
        // Alone, several slices, several units in one packet, and in pieces.
        #expect(Self.pictures(Self.packet(1, last: true, Self.key)) == [[Self.key]])
        #expect(Self.pictures(Self.packet(1, Self.key), Self.packet(2, last: true, Self.keyAgain)) == [[Self.key, Self.keyAgain]])
        #expect(Self.pictures(Self.packet(1, last: true, [0x78, 0, 3] + Self.key + [0, 3] + Self.keyAgain)) == [[Self.key, Self.keyAgain]])
        #expect(Self.pictures(Self.packet(1, [0x7C, 0x85, 0x80]), Self.packet(2, [0x7C, 0x05, 9]), Self.packet(3, last: true, [0x7C, 0x45, 8])) == [[[0x65, 0x80, 9, 8]]])
        // Other things that belong to a picture are left out.
        #expect(Self.pictures(Self.packet(1, [9, 0x10]), Self.packet(2, [6, 5, 1, 0]), Self.packet(3, last: true, Self.key)) == [[Self.key]])
    }

    @Test func parameterSetsInTheVideo() {
        var assembler = H264Assembler(format: 96, sets: [])
        // Nobody can decode this one.
        #expect(assembler.take(Self.packet(1, last: true, Self.key)!) == nil)
        #expect(assembler.take(Self.packet(2, time: 1, last: true, [0x78, 0, 5] + Self.sps + [0, 2] + Self.pps)!) == nil)
        let first = assembler.take(Self.packet(3, time: 2, last: true, Self.key)!)
        #expect(first?.sets.all == [Data(Self.sps), Data(Self.pps)])
        // Another set with the same number replaces the old one, one with another number does not. AC begins with 1, 58 with 011.
        let changed: [UInt8] = [0x67, 0x64, 0, 0x28, 0xAC], second: [UInt8] = [0x67, 0x64, 0, 0x28, 0x58]
        _ = assembler.take(Self.packet(4, time: 3, changed)!)
        _ = assembler.take(Self.packet(5, time: 3, second)!)
        #expect(assembler.take(Self.packet(6, time: 3, last: true, Self.key)!)?.sets.all == [Data(changed), Data(second), Data(Self.pps)])
        // Sets that are far too large are none.
        _ = assembler.take(Self.packet(7, time: 4, Self.pps + Array(repeating: 1, count: 2000))!)
        #expect(assembler.take(Self.packet(8, time: 4, last: true, Self.key)!)?.sets.all.last == Data(Self.pps))
    }

    @Test func afterALossOnlyAKeyPictureHelps() {
        // The stream begins in the middle.
        #expect(Self.pictures(Self.packet(1, last: true, Self.change), Self.packet(2, time: 1, last: true, Self.key), Self.packet(3, time: 2, last: true, Self.change)) == [[Self.key], [Self.change]])
        // A whole picture is missing.
        #expect(Self.pictures(Self.packet(1, last: true, Self.key), Self.packet(3, time: 2, last: true, Self.change), Self.packet(4, time: 3, last: true, Self.key)) == [[Self.key], [Self.key]])
        // The first, a middle and the last piece of a slice.
        let pieces = [Self.packet(2, time: 1, [0x5C, 0x81, 0x80]), Self.packet(3, time: 1, [0x5C, 0x01, 9]), Self.packet(4, time: 1, last: true, [0x5C, 0x41, 8])]
        for missing in 0..<3 {
            var assembler = Self.assembler(), found: [[Data]] = []
            for packet in [Self.packet(1, last: true, Self.key)] + pieces.enumerated().filter({ $0.offset != missing }).map(\.element)
                + [Self.packet(5, time: 2, last: true, Self.change), Self.packet(6, time: 3, last: true, Self.key)] {
                if let picture = assembler.take(packet!) { found.append(picture.slices) }
            }
            #expect(found == [[Data(Self.key)], [Data(Self.key)]], "piece \(missing)")
        }
        // The upper half of a key picture is missing.
        #expect(Self.pictures(Self.packet(1, last: true, Self.key), Self.packet(3, time: 1, last: true, Self.keyAgain), Self.packet(4, time: 2, last: true, Self.change)) == [[Self.key]])
        // What was lost belongs to the picture before this one.
        #expect(Self.pictures(Self.packet(1, last: true, Self.key), Self.packet(3, time: 1, last: true, Self.key)) == [[Self.key], [Self.key]])
        // A piece without an end, and one without a beginning, although no number is missing.
        #expect(Self.pictures(Self.packet(1, last: true, [0x7C, 0x85, 0x80]), Self.packet(2, time: 1, last: true, Self.change)) == [])
        #expect(Self.pictures(Self.packet(1, last: true, [0x7C, 0x45, 0x80]), Self.packet(2, time: 1, last: true, Self.change)) == [])
    }

    @Test func numbersRunOverAndPacketsComeTwice() {
        #expect(Self.pictures(Self.packet(65535, last: true, Self.key), Self.packet(0, time: 1, last: true, Self.change), Self.packet(1, time: 2, last: true, Self.change)).count == 3)
        #expect(Self.pictures(Self.packet(5, last: true, Self.key), Self.packet(5, last: true, Self.key), Self.packet(6, time: 1, last: true, Self.change)).count == 2)
    }

    @Test func aMissingMarkAtTheEndOfAPicture() {
        #expect(Self.pictures(Self.packet(1, Self.key), Self.packet(2, time: 1, Self.change), Self.packet(3, time: 2, last: true, Self.change), Self.packet(4, time: 3, last: true, Self.change)) == [[Self.key], [Self.change], [Self.change]])
    }

    @Test func aPictureWithoutAnEndDoesNotFillTheMemory() {
        var assembler = Self.assembler(), largest = 0
        _ = assembler.take(Self.packet(0, [0x7C, 0x85, 0x80])!)
        for number in 1..<200 {
            #expect(assembler.take(Self.packet(number, [0x7C, 0x05] + Array(repeating: 1, count: 60000))!) == nil)
            largest = max(largest, assembler.waiting)
        }
        #expect(largest > 1 << 20 && largest <= H264Assembler.largest)
        // Whole slices count too.
        assembler = Self.assembler()
        for number in 0..<200 {
            _ = assembler.take(Self.packet(number, [0x65, 0x80] + Array(repeating: 1, count: 60000))!)
            largest = max(largest, assembler.waiting)
        }
        #expect(largest <= H264Assembler.largest)
        #expect(assembler.take(Self.packet(200, time: 1, last: true, Self.key)!) != nil)
    }

    @Test func unknownAndBrokenPackets() {
        for content: [UInt8] in [[0x78, 0, 9, 1], [0x78, 0, 0, 1], [0x7C], [0x7C, 0x85], [0x79, 0, 0], [0x7D, 0x85, 1, 2, 3], [0x65]] {
            #expect(Self.pictures(Self.packet(1, last: true, content), Self.packet(2, time: 1, last: true, Self.change), Self.packet(3, time: 2, last: true, Self.key)) == [[Self.key]])
        }
        // Another format in the same channel.
        #expect(Self.pictures(RTPPacket(Data([0x80, 0xE1, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0] + Self.key))) == [])
    }

    // MARK: Decoding

    /// The pictures of a file as the camera would send them.
    private static func encoded(_ name: String) throws -> [H264Picture] {
        var sets = H264ParameterSets(), result: [H264Picture] = []
        for unit in try units(name) {
            switch unit[0] & 31 {
            case 1, 5: result.append(H264Picture(isKey: unit[0] & 31 == 5, slices: [unit], sets: sets))
            default: sets.take(unit)
            }
        }
        return result
    }

    @Test func picturesAreDecodedInEverySize() throws {
        let decoder = H264Decoder(), large = try Self.encoded("pictures.h264"), small = try Self.encoded("pictures-small.h264")
        #expect(large.count == 30 && small.count == 10)
        let frames = (large + small + large).map { decoder.decode($0) }
        #expect(frames.map { $0?.number } == Array(0..<30) + Array(0..<10) + Array(0..<30))
        #expect(frames[35]?.width == 160 && frames[35]?.height == 90 && frames[45]?.width == 320)
    }

    @Test func aDecoderThatFailsStartsAgain() throws {
        let decoder = H264Decoder(), pictures = try Self.encoded("pictures.h264")
        #expect(decoder.decode(pictures[0])?.number == 0)
        #expect(decoder.decode(H264Picture(isKey: true, slices: [Data([0x65, 0xFF, 0xFF, 0xFF])], sets: pictures[0].sets))?.number == nil)
        #expect(decoder.decode(pictures[10])?.number == 10)
        #expect(decoder.decode(pictures[11])?.number == 11)
        // The system does this to an app in the background.
        VTDecompressionSessionInvalidate(try #require(decoder.session))
        #expect(decoder.decode(pictures[12]) == nil)
        #expect(decoder.decode(pictures[20])?.number == 20 && decoder.decode(pictures[21])?.number == 21)
        var wrong = H264ParameterSets()
        wrong.take(Data(Self.sps))
        wrong.take(Data(Self.pps))
        #expect(wrong.isComplete)
        #expect(decoder.decode(H264Picture(isKey: true, slices: pictures[0].slices, sets: wrong))?.number == nil)
        #expect(decoder.decode(pictures[0])?.number == 0)
    }

    @Test func videosThatAreTooLargeAreNotDecoded() throws {
        #expect(H264Decoder().decode(try Self.video(width: 1920, height: 1080))?.height == 1080)
        #expect(H264Decoder().decode(try Self.video(width: 4096, height: 128))?.width == 4096)
        #expect(H264Decoder().decode(try Self.video(width: 4160, height: 128)) == nil)
    }

    /// Nothing that arrives may end the app. Changes single bytes of what real cameras send, and sends noise.
    @Test func noiseDoesNoHarm() throws {
        var dice = Dice(state: 1)
        let units = try Self.units("pictures.h264"), picture = try Self.jpeg(), decoder = H264Decoder()
        func damaged(_ data: Data) -> Data {
            var data = data
            for _ in 0..<Int.random(in: 1...4, using: &dice) where !data.isEmpty { data[Int.random(in: 0..<data.count, using: &dice)] = UInt8.random(in: 0...255, using: &dice) }
            return Bool.random(using: &dice) ? data : data.prefix(Int.random(in: 0...data.count, using: &dice))
        }
        for round in 0..<300 {
            var assembler = Self.assembler()
            for (number, unit) in units.prefix(12).enumerated() {
                let bytes = Self.packet(number, time: number, last: true, [UInt8](damaged(unit)))
                if let bytes, let encoded = assembler.take(bytes), round % 10 == 0 { _ = decoder.decode(encoded) }
            }
            let noise = Data((0..<Int.random(in: 0...60, using: &dice)).map { _ in UInt8.random(in: 0...255, using: &dice) })
            if let packet = RTPPacket(noise) { _ = assembler.take(packet) }
            _ = try? Self.read(noise, by: 7)
            _ = try? Self.read(damaged(Data("RTSP/1.0 200 OK\r\nCSeq: 1\r\nContent-Length: 5\r\n\r\nv=0\r\n".utf8)), by: 7)
            _ = RTSPVideo(damaged(Data("v=0\nm=video 0 RTP/AVP 96\na=rtpmap:96 H264/90000\na=fmtp:96 sprop-parameter-sets=Z0IAKQ==,aM4=\na=control:a".utf8)), base: "rtsps://a/")
            _ = RTSPLogin([String(decoding: damaged(Data(#"Digest realm="a, b", nonce="c", qop="auth""#.utf8)), as: UTF8.self)])
            if round % 10 == 0 { _ = JPEGStream.decode(damaged(picture)) }
        }
    }

    // MARK: Which camera

    @Test func whichCameraAPrinterHas() {
        func source(_ camera: String, model: String? = nil) -> BambuCameraSource? {
            var report = BambuReport()
            _ = report.take(JSON(Data(#"{"print":{"command":"push_status","msg":0,"ipcam":{\#(camera)}}}"#.utf8))!)
            if let model { _ = report.take(JSON(Data(#"{"info":{"command":"get_version","module":[{"name":"ota","product_name":"\#(model)"}]}}"#.utf8))!) }
            return report.camera
        }
        #expect(source(#""ipcam_dev":"1","rtsp_url":"rtsps://192.168.1.64/streaming/live/1""#) == .video)
        #expect(source(#""rtsp_url":"rtsp://192.168.1.64/streaming/live/1""#) == .unencrypted)
        #expect(source(#""rtsp_url":"disable""#) == .off)
        #expect(source(#""ipcam_dev":"0","rtsp_url":"rtsps://192.168.1.64/streaming/live/1""#) == .missing)
        // The address is newer than the other field and wins, unless it is empty.
        #expect(source(#""liveview":{"local":"local"},"rtsp_url":"disable""#) == .off)
        #expect(source(#""liveview":{"local":"local"},"rtsp_url":"""#) == .pictures)
        #expect(source(#""liveview":{"local":"rtsps"}"#) == .video && source(#""liveview":{"local":"rtsp"}"#) == .unencrypted && source(#""liveview":{"local":"disabled"}"#) == .off)
        // Otherwise the model has to tell.
        #expect(source(#""ipcam_dev":"1""#) == nil)
        for model in ["A1", "A1 mini", "A2L", "P1P", "P1S"] { #expect(source(#""ipcam_dev":1"#, model: "Bambu Lab " + model) == .pictures) }
        for model in ["X1 Carbon", "X1E", "H2D", "P2S", "Z9"] { #expect(source("", model: "Bambu Lab " + model) == .unknown) }
    }

    @Test func theAddressForRequests() {
        func host(_ address: String) -> String { BambuTarget(Printer(name: "", link: .bambuLAN, address: address), PrinterSecret(""), BambuPorts(), BambuLimits()).hostInAddress }
        #expect(host("192.168.1.64") == "192.168.1.64" && host("x1c.local:8883") == "x1c.local")
        #expect(host("fe80::1") == "[fe80::1]" && host("[fe80::1%lo0]:8883") == "[fe80::1]")
    }
}
