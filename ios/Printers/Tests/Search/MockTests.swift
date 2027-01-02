import Foundation
@testable import PrinterFinder
import SlicerEngine
import Testing

/// The mocks in ios/Printers/mock announce themselves when asked, so that the app in the simulator has something to find.
@Suite(.timeLimit(.minutes(3)))
struct MockTests {
    /// Ends with this object.
    private final class Mock {
        struct Failure: Error {}

        /// The first line that it prints.
        let start: [String: Any]
        private let process = Process(), input = Pipe(), output = Pipe()

        init(_ script: String, _ arguments: [String]) throws {
            process.executableURL = URL(filePath: "/usr/bin/python3")
            process.arguments = ["-B", URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../mock/\(script)").standardized.path] + arguments
            process.standardInput = input
            process.standardOutput = output
            try process.run()
            start = try JSONSerialization.jsonObject(with: Self.line(output)) as? [String: Any] ?? [:]
        }

        private static func line(_ pipe: Pipe) throws -> Data {
            var line = Data()
            while let byte = try pipe.fileHandleForReading.read(upToCount: 1), !byte.isEmpty {
                if byte[0] == 10 { return line }
                line += byte
            }
            throw Failure()
        }

        func ask(_ command: String) throws -> Data {
            try input.fileHandleForWriting.write(contentsOf: Data((command + "\n").utf8))
            return try Self.line(output)
        }

        func end() {
            try? input.fileHandleForWriting.close()
            process.waitUntilExit()
        }

        deinit { end() }
    }

    @Test(arguments: [PrinterLink.octoprint, .prusalink, .moonraker, .ultimaker, .duet])
    func printHosts(link: PrinterLink) async throws {
        let name = "Mock \(UUID().uuidString.prefix(8))"
        let mock = try Mock("hosts/mock.py", [link.rawValue, "{\"announce\": \"\(name)\"}"])
        var options = SearchOptions()
        options.isOnlyThisDevice = true
        options.accepts = { $0.contains(name) }
        let results = await PrinterSearch(options).results()
        let found = try #require(await wait(results) { $0.printers.count == 1 }?.printers.first)
        #expect(found.link == link && found.name == name)
        #expect(found.address == mock.start["address"] as? String)
        // The address leads to the mock.
        let answer = try await URLSession(configuration: .ephemeral).data(from: #require(URL(string: "http://\(found.address)/")))
        #expect(answer.1 is HTTPURLResponse)
        let record = try #require(JSONSerialization.jsonObject(with: mock.ask("record")) as? [String: Any])
        #expect((record["requests"] as? [Any])?.isEmpty == false)
        #expect((record["problems"] as? [String]) == [])
        mock.end()
        await wait(results) { $0.printers.isEmpty }
    }

    @Test func bambuLab() async throws {
        let bambu = PretendedBambu()
        defer { bambu.finish() }
        let mock = try Mock("bambu_mock.py", ["--control", "--model", "P1S", "--serial", "01P00A000000009", "--name", "Büro", "--announce", "\(bambu.port)"])
        let results = await PrinterSearch(bambu.options).results()
        await wait(results) {
            $0 == PrinterSearchResults(printers: [FoundPrinter(id: "01P00A000000009", name: "Büro", link: .bambuLAN, address: "127.0.0.1", serialNumber: "01P00A000000009", model: "Bambu Lab P1S")])
        }
        mock.end()
    }
}
