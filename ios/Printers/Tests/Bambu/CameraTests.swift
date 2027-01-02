import AVFoundation
@testable import BambuPrinters
import Foundation
import SlicerEngine
import Synchronization
import Testing

extension CameraPicture {
    var frame: CameraFrame? { if case .frame(let frame) = self { frame } else { nil } }
    var error: PrinterError? { if case .unavailable(let error) = self { error } else { nil } }
    var isConnecting: Bool { if case .connecting = self { true } else { false } }
}

/// The live picture of the mock printer, with everything between its camera and the screen.
@Suite(.serialized) struct CameraTests {
    /// What the camera shows until `isLast`, or for ten seconds.
    private func watch(_ camera: any PrinterCamera, until isLast: @escaping @Sendable (CameraPicture) -> Bool) async -> [CameraPicture] {
        let seen = Mutex<[CameraPicture]>([])
        let task = Task {
            for await picture in await camera.pictures() {
                seen.withLock { $0.append(picture) }
                if isLast(picture) { return }
            }
        }
        let limit = Task {
            try await Task.sleep(for: .seconds(10))
            task.cancel()
        }
        await task.value
        limit.cancel()
        return seen.withLock { $0 }
    }

    private func frames(_ count: Int, of camera: any PrinterCamera) async -> [CameraFrame] {
        let left = Mutex(count)
        return await watch(camera) { picture in picture.frame != nil && left.withLock { $0 -= 1; return $0 == 0 } }.compactMap(\.frame)
    }

    /// Nobody watches any more, and nobody is connected.
    private func expectNobody(at mock: MockPrinter) async throws {
        for _ in 0..<100 {
            let record = try mock.record()
            if record.viewers == 0, record.clients == 0 { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        let record = try mock.record()
        #expect(record.viewers == 0 && record.clients == 0)
    }

    private static func open(_ model: String, _ target: BambuTarget) async throws(PrinterError) -> any CameraStream {
        if model == "P1S" { return try await JPEGStream.open(target) }
        return try await RTSPStream.open(target)
    }

    /// Every picture that a camera sends, without the part that leaves out some when the Mac is busy.
    private static func allFrames(_ count: Int, _ model: String, _ mock: MockPrinter) async throws -> [CameraFrame] {
        let stream = try await open(model, mock.target())
        let frames = try await within(.seconds(10), orThrow: .silent) { () async throws(PrinterError) in
            var frames: [CameraFrame] = []
            while frames.count < count { frames.append(try await stream.next()) }
            return frames
        }
        await stream.close()
        return frames
    }

    // MARK: Pictures

    @Test(arguments: ["P1S", "X1C", "H2D"]) func eachModelShowsItsPicture(model: String) async throws {
        let mock = try MockPrinter("--model", model)
        let frames = await frames(15, of: mock.camera())
        #expect(frames.count == 15 && frames.allSatisfy { $0.number != nil && $0.width == 320 && $0.height == 180 })
        #expect(try mock.record().problems == [])
        try await expectNobody(at: mock)
    }

    @Test(arguments: ["P1S", "X1C"], [[], ["--fault", "camera-splits"]]) func everyPictureArrives(model: String, options: [String]) async throws {
        let mock = try MockPrinter(["--model", model, "--camera-rate", "60"] + options)
        // The video starts at picture 7, which nobody can show, because it needs the ones before it.
        #expect(try await Self.allFrames(40, model, mock).map(\.number) == (model == "P1S" ? (0..<40).map { $0 % 4 } : (10..<50).map { $0 % 30 }))
    }

    @Test(arguments: ["digest", "digest-new", "basic", "both"], ["sdp", "stream"]) func everyWayToLogInAndToDescribeTheVideo(login: String, sets: String) async throws {
        let mock = try MockPrinter("--camera-login", login, "--camera-sets", sets)
        #expect(try await Self.allFrames(3, "X1C", mock).map(\.number) == [10, 11, 12])
        let record = try mock.record()
        #expect(record.problems == [])
        #expect(record.counts["camera_logins"] == 1 && record.counts["camera_refused"] == 0)
    }

    /// After a loss the next pictures would show ghosts, so the last good one stays until a picture comes that needs no others.
    @Test func lostPacketsDoNotSpoilThePicture() async throws {
        let mock = try MockPrinter("--fault", "camera-loses-packets", "--camera-rate", "60")
        #expect(try await Self.allFrames(10, "X1C", mock).map(\.number) == [10, 11, 12, 13, 20, 21, 22, 23, 0, 1])
    }

    @Test func theVideoChangesItsSize() async throws {
        let mock = try MockPrinter("--fault", "camera-resizes", "--camera-rate", "60")
        let frames = try await Self.allFrames(35, "X1C", mock)
        #expect(frames.map(\.width) == Array(repeating: 320, count: 20) + Array(repeating: 160, count: 10) + Array(repeating: 320, count: 5))
        #expect(frames.prefix(30).map(\.number) == Array(10..<30) + Array(0..<10))
    }

    /// Without requests the server ends the video after two seconds.
    @Test(arguments: [[], ["--fault", "camera-new-nonce"], ["--fault", "camera-no-options"]]) func theVideoGoesOn(options: [String]) async throws {
        let mock = try MockPrinter(["--camera-timeout", "2", "--camera-rate", "10"] + options)
        let frames = await frames(50, of: mock.camera())
        #expect(frames.count == 50 && frames.allSatisfy { $0.number != nil })
        let record = try mock.record()
        #expect(record.counts["camera_logins"] == 1 && record.counts["camera_pings"]! >= 3)
        #expect(record.problems == [])
    }

    /// What the app does with it. The layer takes the pictures of both kinds of camera.
    @Test(arguments: ["P1S", "X1C"]) @MainActor func theSystemCanShowThePictures(model: String) async throws {
        let mock = try MockPrinter("--model", model)
        let layer = AVSampleBufferDisplayLayer()
        for frame in await frames(5, of: mock.camera()) {
            layer.sampleBufferRenderer.enqueue(frame.sampleBuffer)
        }
        try await Task.sleep(for: .milliseconds(100))
        #expect(layer.sampleBufferRenderer.status == .rendering && layer.sampleBufferRenderer.error == nil)
    }

    // MARK: Somebody watches

    @Test(arguments: ["P1S", "X1C"]) func whoIsSlowGetsTheNewestPicture(model: String) async throws {
        let mock = try MockPrinter("--model", model, "--camera-rate", "60")
        let camera = mock.camera()
        let all = Mutex<[CMSampleBuffer]>([])
        let fast = Task { for await picture in await camera.pictures() { if let frame = picture.frame { all.withLock { $0.append(frame.sampleBuffer) } } } }
        defer { fast.cancel() }
        var ages: [Int?] = []
        for await picture in await camera.pictures() {
            guard let frame = picture.frame else { continue }
            // How many pictures are newer than this one.
            ages.append(all.withLock { all in all.lastIndex { $0 === frame.sampleBuffer }.map { all.count - 1 - $0 } ?? 0 })
            if ages.count == 4 { break }
            // About 30 pictures.
            try await Task.sleep(for: .milliseconds(500))
        }
        #expect(ages.count == 4 && ages.allSatisfy { $0! < 5 })
        #expect(all.withLock { $0.count } > 40)
        #expect(try mock.record().counts["camera_logins"] == 1)
    }

    @Test func allViewersShareOneConnection() async throws {
        let mock = try MockPrinter()
        let service = BambuPrinterService(errorTexts: .init(), ports: mock.ports, limits: MockPrinter.limits)
        let printer = mock.printer, secret = PrinterSecret(MockPrinter.code)
        let connection = service.connection(to: printer, secret: secret)
        let states = Task { for await _ in await connection.states() {} }
        let first = Task { [camera = service.camera(of: printer, secret: secret)] in await self.frames(25, of: camera) }
        try await Task.sleep(for: .milliseconds(700))
        #expect(await frames(3, of: service.camera(of: printer, secret: secret)).count == 3)
        // One has left, the other one goes on.
        #expect(await first.value.count == 25)
        let record = try mock.record()
        #expect(record.counts["camera_logins"] == 1 && record.counts["logins"] == 1)
        states.cancel()
        try await expectNobody(at: mock)
        #expect(try mock.record().problems == [])
    }

    /// There is room for one viewer, so the new connection has to wait for the end of the old one.
    @Test(arguments: ["P1S", "X1C"]) func leavingAndComingBack(model: String) async throws {
        let mock = try MockPrinter("--model", model)
        let camera = mock.camera()
        for _ in 0..<5 {
            #expect(await frames(2, of: camera).count == 2)
        }
        try await expectNobody(at: mock)
        let record = try mock.record()
        #expect(record.counts["camera_logins"] == 5 && record.problems == [])
        #expect(record.counts["camera_goodbyes"] == (model == "P1S" ? 0 : 5))
    }

    @Test(arguments: ["P1S", "X1C"]) func nothingIsLeftBehind(model: String) async throws {
        let mock = try MockPrinter("--model", model)
        weak var connection: BambuConnection?
        weak var camera: BambuCamera?
        for round in 0..<8 {
            try await {
                let target = mock.target()
                let new = BambuConnection(target, BambuErrorTexts()), ours = BambuCamera(target, new)
                (connection, camera) = (new, ours)
                if round % 2 == 0 {
                    #expect(await frames(2, of: ours).count == 2)
                } else {
                    // At some point on the way to the first picture.
                    let task = Task { for await _ in await ours.pictures() {} }
                    try await Task.sleep(for: .milliseconds(round * 15))
                    task.cancel()
                    await task.value
                }
            }()
            // A task that still runs would hold on to them.
            for _ in 0..<100 where camera != nil || connection != nil { try await Task.sleep(for: .milliseconds(20)) }
            #expect(camera == nil && connection == nil)
        }
        try await expectNobody(at: mock)
    }

    @Test(arguments: ["P1S", "X1C"]) func leavingEndsAnAttemptSoon(model: String) async throws {
        let mock = try MockPrinter("--model", model, "--fault", "camera-silent")
        let camera = mock.camera()
        let task = Task { for await _ in await camera.pictures() {} }
        for _ in 0..<100 where try mock.record().viewers == 0 { try await Task.sleep(for: .milliseconds(20)) }
        #expect(try mock.record().viewers == 1)
        let start = ContinuousClock.now
        task.cancel()
        await task.value
        try await expectNobody(at: mock)
        #expect(start.duration(to: .now) < .seconds(1.5))
    }

    // MARK: Who is at the other end

    @Test(arguments: ["P1S", "X1C"]) func aWrongAccessCode(model: String) async throws {
        let mock = try MockPrinter("--model", model)
        let wrong = await watch(mock.camera(code: "00000000")) { $0.error != nil }.last?.error
        #expect(wrong?.kind == .wrongCredentials)
        // Nobody asked the camera, because the printer has refused the code already.
        #expect(try mock.record().counts["camera_logins"] == 0)

        let direct = await failure { _ = try await Self.open(model, mock.target(code: "00000000")).next() }
        #expect(direct == .wrongCode)
        #expect(try mock.record().counts["camera_refused"] == 1)
        let long = await failure { _ = try await Self.open(model, mock.target(code: String(repeating: "7", count: 33))).next() }
        #expect(long == .wrongCode)

        try mock.set("camera-refuses")
        #expect(await watch(mock.camera()) { $0.error != nil }.last?.error == .pictureRefused)
    }

    @Test(arguments: ["P1S", "X1C"]) func theCameraHasToShowTheConfirmedCertificate(model: String) async throws {
        let mock = try MockPrinter("--model", model)
        var printer = mock.printer
        printer.certificate = nil
        let target = BambuTarget(printer, PrinterSecret(MockPrinter.code), mock.ports, MockPrinter.limits)
        #expect(await failure { _ = try await Self.open(model, target) }?.kind == .untrustedCertificate(fingerprint: mock.fingerprint))

        // The connection for messages is open already when the certificate changes.
        let connection = mock.connect()
        let states = Task { for await _ in await connection.states() {} }
        defer { states.cancel() }
        _ = try await connection.identify()
        let new = try mock.changeCertificate()
        let camera = BambuCamera(mock.target(), connection)
        let error = await watch(camera) { $0.error != nil }.last?.error
        #expect(error?.kind == .untrustedCertificate(fingerprint: new))
        #expect(error?.message.contains("another certificate") == true)
        // The access code has not left this device.
        #expect(try mock.record().counts["camera_logins"] == 0)
    }

    /// Neither in what a person or a log could see, nor in an address. The mock looks at the addresses.
    @Test func theAccessCodeStaysSecret() async throws {
        for (model, fault) in [("P1S", "camera-refuses"), ("X1C", "camera-refuses"), ("X1C", "camera-garbage")] {
            let mock = try MockPrinter("--model", model, "--fault", fault)
            let camera = mock.camera()
            let seen = await watch(camera) { $0.error != nil }
            #expect(seen.last?.error != nil)
            for text in [String(reflecting: seen), String(reflecting: seen.last?.error), String(reflecting: camera)] { #expect(!text.contains(MockPrinter.code)) }
            #expect(try mock.record().problems == [])
        }
        let mock = try MockPrinter()
        let stream = try await RTSPStream.open(mock.target())
        var text = ""
        dump(stream, to: &text)
        #expect(!text.contains(MockPrinter.code))
        await stream.close()
    }

    // MARK: Faults

    @Test(arguments: ["P1S", "X1C"]) func aConnectionThatBreaksInTheMiddleOfAPictureComesBack(model: String) async throws {
        let mock = try MockPrinter("--model", model, "--fault", "camera-cut", "--camera-after", "6")
        let camera = mock.camera()
        let hadBreak = Mutex(false)
        let seen = await watch(camera) { picture in
            if picture.isConnecting, (try? mock.record().counts["camera_logins"]) == 1 {
                hadBreak.withLock { $0 = true }
                try? mock.set("camera-cut", false)
            }
            return picture.frame != nil && (try? mock.record().counts["camera_logins"]) == 2
        }
        #expect(seen.allSatisfy { $0.error == nil })
        #expect(hadBreak.withLock { $0 })
        // Half a picture is none.
        #expect(seen.compactMap(\.frame).allSatisfy { $0.number != nil })
        #expect(seen.last?.frame != nil)
    }

    /// The printer ends the connection in both cases. Only before the first picture this is about the access code.
    @Test(arguments: ["P1S", "X1C"]) func aBrokenConnectionIsNoWrongAccessCode(model: String) async throws {
        let mock = try MockPrinter("--model", model, "--fault", "camera-cut", "--camera-after", "6")
        #expect(await failure { _ = try await Self.allFrames(20, model, mock) } == .brokenOff)
    }

    @Test(arguments: ["P1S", "X1C"], [0, 6]) func silenceIsNoticed(model: String, after: Int) async throws {
        let mock = try MockPrinter("--model", model, "--fault", "camera-silent", "--camera-after", String(after))
        var limits = MockPrinter.limits
        limits.picture = .milliseconds(700)
        limits.answer = .milliseconds(700)
        let camera = mock.camera(limits: limits)
        let seen = await watch(camera) { if $0.error != nil { return true } else { return $0.isConnecting && (try? mock.record().counts["camera_logins"]) != 0 } }
        if after == 0 { #expect(seen.last?.error == .silent) } else { #expect(seen.compactMap(\.frame).isEmpty == false && seen.last?.isConnecting == true) }
        try mock.set("camera-silent", false)
        #expect(await frames(2, of: camera).count == 2)
    }

    /// Random bytes, lengths that would fill the memory, and another kind of picture.
    @Test(arguments: [("P1S", "camera-garbage"), ("P1S", "camera-oversized"), ("P1S", "camera-not-jpeg"), ("X1C", "camera-garbage"), ("X1C", "camera-oversized"), ("X1C", "camera-other-codec")])
    func somethingElseThanPictures(model: String, fault: String) async throws {
        let mock = try MockPrinter("--model", model, "--fault", fault)
        #expect(await watch(mock.camera()) { $0.error != nil }.last?.error == .unknownPicture)
        try await expectNobody(at: mock)
    }

    @Test(arguments: ["P1S", "X1C"]) func garbageInTheMiddle(model: String) async throws {
        let mock = try MockPrinter("--model", model, "--fault", "camera-garbage", "--camera-after", "6")
        let camera = mock.camera()
        let left = Mutex(12)
        let seen = await watch(camera) { picture in picture.frame != nil && left.withLock { $0 -= 1; return $0 == 0 } }
        #expect(seen.compactMap(\.frame).count == 12 && seen.compactMap(\.frame).allSatisfy { $0.number != nil })
        #expect(try mock.record().counts["camera_logins"]! > 1)
    }

    @Test func theLivePictureIsTurnedOnAtThePrinter() async throws {
        let mock = try MockPrinter("--model", "H2D", "--fault", "camera-off")
        let camera = mock.camera()
        let seen = await watch(camera) { picture in
            if picture.error != nil {
                try? mock.set("camera-off", false)
                try? mock.tellCamera()
            }
            return picture.frame != nil
        }
        #expect(seen.compactMap(\.error) == [.cameraOff])
        #expect(seen.last?.frame != nil)
        #expect(try mock.record().problems == [])
    }

    @Test(arguments: [("camera-missing", PrinterError.noCamera), ("camera-unencrypted", .unencryptedCamera)]) func aCameraThatCannotBeUsed(fault: String, expected: PrinterError) async throws {
        let mock = try MockPrinter("--fault", fault)
        #expect(await watch(mock.camera()) { $0.error != nil }.last?.error == expected)
        #expect(try mock.record().counts["camera_logins"] == 0)
        try await expectNobody(at: mock)
    }

    /// The printer answers, only its camera does not.
    @Test func nobodyAtThePortOfTheCamera() async throws {
        let mock = try MockPrinter()
        var ports = mock.ports
        ports.video = 1
        let target = BambuTarget(mock.printer, PrinterSecret(MockPrinter.code), ports, MockPrinter.limits)
        #expect(await watch(BambuCamera(target, mock.connect())) { $0.error != nil }.last?.error == .noPicture)
    }
}
