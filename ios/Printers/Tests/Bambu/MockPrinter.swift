@testable import BambuPrinters
import Foundation
import SlicerEngine
import Testing

/// Runs ios/Printers/mock/bambu_mock.py for one test.
final class MockPrinter: Sendable {
    struct Failure: Error {}

    struct Record: Decodable {
        struct File: Decodable, Equatable {
            let size: Int
            let sha256: String
        }

        struct Upload: Decodable {
            let name: String
            let size: Int
        }

        /// What people move by hand, as it really is and not as the printer tells it.
        struct Machine: Decodable {
            let x: Double
            let y: Double
            let z: Double
            /// Between nozzle and plate.
            let distance: Double
            /// Heights in the room.
            let plate: Double
            let head: Double
            let home: Bool
            /// By the printer's number of the nozzle.
            let filament: [Double]
            /// In percent, by number.
            let fans: [String: Int]
            let lights: [String: Bool]
            let speed: Int
        }

        let problems: [String]
        let orders: [JSON]
        let uploads: [Upload]
        let files: [String: File]
        let counts: [String: Int]
        let state: String
        let clients: Int
        /// Who watches the camera.
        let viewers: Int
        let machine: Machine
    }

    private struct Start: Decodable {
        let mqtt: UInt16
        let ftps: UInt16
        let pictures: UInt16
        let video: UInt16
        let serial: String
        let fingerprint: String
    }

    static let code = "81726354"

    let ports: BambuPorts
    let serial: String
    let fingerprint: String
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()

    /// - Parameter options: see `bambu_mock.py --help`.
    convenience init(_ options: String...) throws { try self.init(options) }

    init(_ options: [String]) throws {
        let script = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../mock/bambu_mock.py").standardized
        process.executableURL = URL(filePath: "/usr/bin/python3")
        process.arguments = [script.path, "--control", "--code", Self.code, "--tick", "0.03", "--delay", "0.2"] + options
        process.standardInput = input
        process.standardOutput = output
        try process.run()
        let start = try JSONDecoder().decode(Start.self, from: Self.line(output))
        ports = BambuPorts(messages: start.mqtt, files: start.ftps, pictures: start.pictures, video: start.video)
        serial = start.serial
        fingerprint = start.fingerprint
    }

    /// The mock ends with its input.
    deinit { try? input.fileHandleForWriting.close() }

    private static func line(_ pipe: Pipe) throws -> Data {
        var line = Data()
        while let byte = try pipe.fileHandleForReading.read(upToCount: 1), !byte.isEmpty {
            if byte[0] == 10 { return line }
            line += byte
        }
        throw Failure()
    }

    @discardableResult
    private func ask(_ order: JSON) throws -> Data {
        try input.fileHandleForWriting.write(contentsOf: order.data + Data("\n".utf8))
        return try Self.line(output)
    }

    func record() throws -> Record { try JSONDecoder().decode(Record.self, from: ask(["do": "record"])) }
    /// Waits for a moment until it is as wanted, and returns the last one in any case.
    func record(until isWanted: (Record) -> Bool) async throws -> Record {
        for _ in 0..<100 {
            let record = try record()
            if isWanted(record) { return record }
            try await Task.sleep(for: .milliseconds(20))
        }
        return try record()
    }
    /// The printer answers an order before it has carried it out.
    func wait(for state: String) async throws {
        for _ in 0..<100 where try record().state != state { try await Task.sleep(for: .milliseconds(20)) }
        #expect(try record().state == state)
    }

    func set(_ fault: String, _ isOn: Bool = true) throws { try ask(["do": "fault", "name": .text(fault), "on": .bool(isOn)]) }
    /// Returns the fingerprint of the new one.
    func changeCertificate() throws -> String { JSON(try ask(["do": "certificate"]))?["fingerprint"]?.text ?? "" }
    func dropConnections() throws { try ask(["do": "drop"]) }
    func pause(error: Int, stage: Int) throws { try ask(["do": "pause", "error": .number(Double(error)), "stage": .number(Double(stage))]) }
    func fail(error: Int) throws { try ask(["do": "fail", "error": .number(Double(error))]) }
    /// The printer tells what the faults say about its camera.
    func tellCamera() throws { try ask(["do": "camera"]) }
    func change(_ values: JSON) throws { try ask(["do": "change", "values": values]) }
    /// 1 is the one for heating the chamber.
    func setAir(mode: Int) throws { try ask(["do": "air", "mode": .number(Double(mode))]) }
    /// The state of both nozzles, as in `device.extruder`.
    func setNozzles(state: Int) throws { try ask(["do": "nozzles", "state": .number(Double(state))]) }
    func publish(_ text: String) throws { try ask(["do": "publish", "text": .text(text)]) }

    // MARK: The other side

    static let limits = {
        var limits = BambuLimits()
        limits.connect = .seconds(4)
        limits.answer = .seconds(4)
        limits.firstReport = .seconds(4)
        limits.stall = .seconds(3)
        limits.confirmation = .seconds(6)
        limits.cleanUp = .seconds(5)
        limits.start = .seconds(1)
        limits.picture = .seconds(4)
        limits.keepAlive = .seconds(2)
        limits.firstPause = .milliseconds(50)
        limits.longestPause = .milliseconds(400)
        return limits
    }()

    /// As a person has added it, after confirming the certificate.
    var printer: Printer { Printer(name: "Mock", link: .bambuLAN, address: "127.0.0.1", serialNumber: serial, certificate: fingerprint) }

    /// For parts of the client without the others.
    func target(code: String = MockPrinter.code) -> BambuTarget { BambuTarget(printer, PrinterSecret(code), ports, Self.limits) }

    /// Without the cache of `BambuPrinterService`, so each call is another client.
    func connect(as printer: Printer? = nil, code: String = MockPrinter.code, limits: BambuLimits = MockPrinter.limits) -> BambuConnection {
        BambuConnection(BambuTarget(printer ?? self.printer, PrinterSecret(code), ports, limits), BambuErrorTexts())
    }
}

extension MockPrinter {
    /// A camera of its own, which asks the printer over a connection of its own.
    func camera(code: String = MockPrinter.code, limits: BambuLimits = MockPrinter.limits) -> BambuCamera {
        let target = BambuTarget(printer, PrinterSecret(code), ports, limits)
        return BambuCamera(target, BambuConnection(target, BambuErrorTexts()))
    }
}

/// Runs `body` and returns the error it must throw.
func failure(_ body: () async throws -> Void) async -> PrinterError? {
    do { try await body(); return nil } catch { return error as? PrinterError }
}

/// A G-code file in a 3MF, as printers take it, and its SHA-256. Random bytes, so that no missing piece goes unnoticed.
enum SampleFile {
    static func make(_ size: Int = 600_000) throws -> (url: URL, sha256: String) {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).gcode.3mf")
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/python3")
        process.arguments = ["-c", "import os,sys,zipfile\nwith zipfile.ZipFile(sys.argv[1],'w') as z: z.writestr('Metadata/plate_1.gcode',os.urandom(int(sys.argv[2])))", url.path, String(size)]
        try process.run()
        process.waitUntilExit()
        return (url, Data(try Data(contentsOf: url)).sha256)
    }
}
