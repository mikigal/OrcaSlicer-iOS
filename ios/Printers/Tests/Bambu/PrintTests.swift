@testable import BambuPrinters
import Foundation
import SlicerEngine
import Synchronization
import Testing

/// Files on their way to the printer, and prints.
@Suite(.serialized) struct PrintTests {
    private static let justPrint = {
        var options = PrintOptions()
        options.startsPrinting = true
        return options
    }()

    private static let everything = {
        var options = justPrint
        options.levelsBed = true
        options.calibratesFlow = true
        options.recordsTimelapse = false
        options.trays = [1, nil, 0]
        return options
    }()

    /// Collects the states until `isLast`, or for at most some seconds.
    private func states(of connection: BambuConnection, until isLast: @escaping @Sendable (PrinterState) -> Bool) async -> [PrinterState] {
        let seen = Mutex<[PrinterState]>([])
        _ = try? await within(.seconds(15), orThrow: .silent) { () async throws(PrinterError) in
            for await state in await connection.states() {
                seen.withLock { $0.append(state) }
                if isLast(state) { return }
            }
        }
        return seen.withLock { $0 }
    }

    @Test(arguments: ["X1C", "P1S", "H2D"])
    func aPrintFromTheFileToTheEnd(model: String) async throws {
        let mock = try MockPrinter("--model", model)
        let connection = mock.connect()
        let file = try SampleFile.make()
        let progress = Mutex<[Double]>([])
        let states = Task { await self.states(of: connection) { $0.activity == .finished } }
        try await connection.send(file.url, as: "Żółw 3/4.gcode.3mf", options: Self.everything) { value in progress.withLock { $0.append(value) } }

        let all = await states.value
        #expect(all.last?.activity == .finished)
        #expect(all.contains { $0.activity == .preparing("Levelling the bed") })
        #expect(all.contains { $0.activity == .preparing("Calibrating the flow") })
        let middle = try #require(all.last { $0.activity == .printing })
        #expect(middle.job == "Żółw 3/4")
        #expect(middle.layerCount == 20)
        #expect(middle.nozzle == .init(current: 220, target: 220))
        #expect(middle.bed == .init(current: 55, target: 55))
        #expect(middle.trays.count >= 5)

        let record = try mock.record()
        #expect(record.problems == [])
        #expect(record.files == ["Zolw_3_4.gcode.3mf": .init(size: try Data(contentsOf: file.url).count, sha256: file.sha256)])
        let order = try #require(record.orders.first)
        #expect(record.orders.count == 1)
        #expect(order["ams_mapping"] == [1, -1, 0])
        #expect(order["use_ams"] == true && order["bed_leveling"] == true && order["flow_cali"] == true && order["timelapse"] == false)
        let values = progress.withLock { $0 }
        #expect(values == values.sorted() && values.last == 1)
    }

    @Test func aFileCanBeSentWithoutPrinting() async throws {
        let mock = try MockPrinter()
        let file = try SampleFile.make()
        try await mock.connect().send(file.url, as: "cube", options: .init()) { _ in }
        // Once more, over the first one.
        try await mock.connect().send(file.url, as: "cube", options: .init()) { _ in }
        let record = try mock.record()
        #expect(record.problems == [] && record.orders.isEmpty && record.state == "IDLE")
        #expect(record.files.keys.sorted() == ["cube.gcode.3mf"])
        #expect(record.files["cube.gcode.3mf"]?.sha256 == file.sha256)
    }

    @Test(arguments: ["no-rename", "rename-denied", "late-confirmation", "no-session-reuse"])
    func otherFileServers(fault: String) async throws {
        let mock = try MockPrinter("--fault", fault)
        let file = try SampleFile.make()
        try await mock.connect().send(file.url, as: "cube", options: .init()) { _ in }
        #expect(try mock.record().files["cube.gcode.3mf"]?.sha256 == file.sha256)
        #expect(try mock.record().problems == [])
    }

    /// How the last bytes and the end of the connection meet is a matter of microseconds.
    @Test func manyFilesInARow() async throws {
        let mock = try MockPrinter()
        let file = try SampleFile.make(), connection = mock.connect()
        for number in 1...40 { try await connection.send(file.url, as: "\(number)", options: .init()) { _ in } }
        let files = try mock.record().files
        #expect(files.count == 40 && files.values.allSatisfy { $0.sha256 == file.sha256 })
    }

    /// The last bytes are still on their way when the client ends the connection for the file.
    @Test func aSlowNetwork() async throws {
        let mock = try MockPrinter("--data-rate", "2000000")
        // This Mac takes the first 600 KB into its memory at once.
        let file = try SampleFile.make(4_000_000)
        let progress = Mutex<[Double]>([])
        try await mock.connect().send(file.url, as: "cube", options: .init()) { value in progress.withLock { $0.append(value) } }
        #expect(try mock.record().files["cube.gcode.3mf"]?.sha256 == file.sha256)
        // It grows while the printer takes the file.
        #expect(progress.withLock { $0.count { $0 < 1 } } > 5)
    }

    /// The system keeps the last bytes back while the printer is slow. Without waiting for them, some of a hundred files miss
    /// their end.
    @Test func manyFilesInASlowNetwork() async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            for number in 0..<8 {
                group.addTask {
                    let mock = try MockPrinter("--data-rate", "4000000")
                    for round in 0..<8 {
                        // The last piece has some hundred bytes.
                        let file = try SampleFile.make(122 * 32768 + 300 * number + 30 * round)
                        try await mock.connect().send(file.url, as: "cube", options: .init()) { _ in }
                        #expect(try mock.record().files["cube.gcode.3mf"]?.sha256 == file.sha256)
                    }
                }
            }
            try await group.waitForAll()
        }
    }

    @Test(arguments: [("cut-upload", false), ("cut-upload", true), ("lose-bytes", false), ("lose-bytes", true), ("cut-rename", true), ("full", false), ("full", true)])
    func aBrokenTransferLeavesNothing(fault: String, canRename: Bool) async throws {
        let mock = canRename ? try MockPrinter("--fault", fault) : try MockPrinter("--fault", fault, "--fault", "no-rename")
        let file = try SampleFile.make()
        let error = await failure { try await mock.connect().send(file.url, as: "cube", options: Self.everything) { _ in } }
        #expect(error?.kind == (fault == "full" ? .storageFull : .interrupted))
        let record = try mock.record()
        #expect(record.files.isEmpty)
        #expect(record.orders.isEmpty && record.problems == [])

        // The next try works.
        try mock.set(fault, false)
        try await mock.connect().send(file.url, as: "cube", options: .init()) { _ in }
        #expect(try mock.record().files["cube.gcode.3mf"]?.sha256 == file.sha256)
    }

    @Test(arguments: [false, true])
    func aCanceledTransferLeavesNothing(canRename: Bool) async throws {
        let mock = canRename ? try MockPrinter("--data-rate", "200000") : try MockPrinter("--data-rate", "200000", "--fault", "no-rename")
        let file = try SampleFile.make()
        let (reached, continuation) = AsyncStream.makeStream(of: Void.self)
        let task = Task { await failure { try await mock.connect().send(file.url, as: "cube", options: Self.everything) { if $0 > 0.2 { continuation.yield() } } } }
        for await _ in reached { break }
        #expect(try mock.record().files.count == 1)
        task.cancel()
        #expect(await task.value?.kind == .canceled)
        let record = try mock.record()
        #expect(record.files.isEmpty)
        #expect(record.orders.isEmpty)
    }

    /// The file is complete, but the print has not been ordered yet.
    @Test func cancellingInTheLastMomentStartsNothing() async throws {
        let mock = try MockPrinter("--fault", "slow")
        let file = try SampleFile.make()
        let (reached, continuation) = AsyncStream.makeStream(of: Void.self)
        let task = Task { await failure { try await mock.connect().send(file.url, as: "cube", options: Self.everything) { if $0 == 1 { continuation.yield() } } } }
        for await _ in reached { break }
        task.cancel()
        try mock.set("slow", false)
        #expect(await task.value?.kind == .canceled)
        let record = try mock.record()
        #expect(record.orders.isEmpty && record.files.isEmpty && record.uploads.map(\.name) == ["cube.gcode.3mf.part"])
    }

    @Test(arguments: ["X1C", "P1S"])
    func aFileOfAnotherPrintIsNotTouched(model: String) async throws {
        let mock = try MockPrinter("--model", model, "--tick", "0.2")
        let connection = mock.connect()
        let file = try SampleFile.make()
        try await connection.send(file.url, as: "cube", options: Self.everything) { _ in }
        let other = try SampleFile.make()
        #expect(await failure { try await connection.send(other.url, as: "cube", options: .init()) { _ in } }?.kind == .busy)
        #expect(await failure { try await connection.send(other.url, as: "other", options: Self.everything) { _ in } }?.kind == .busy)
        // Only to store another one is fine.
        try await connection.send(other.url, as: "other", options: .init()) { _ in }
        #expect(try mock.record().files["cube.gcode.3mf"]?.sha256 == file.sha256)
    }

    @Test func noMemoryCard() async throws {
        let mock = try MockPrinter("--fault", "no-storage")
        let file = try SampleFile.make()
        let error = await failure { try await mock.connect().send(file.url, as: "cube", options: .init()) { _ in } }
        #expect(error?.kind == .rejected && error?.message.contains("memory card") == true)
    }

    /// While another program gives orders too.
    @Test func pauseResumeAndStop() async throws {
        // So many layers that the print does not end by itself on a busy Mac.
        let mock = try MockPrinter("--tick", "0.1", "--layers", "500", "--fault", "others")
        let connection = mock.connect()
        #expect(await failure { try await connection.pause() }?.kind == .rejected)
        let file = try SampleFile.make()
        let states = Task { await self.states(of: connection) { if case .failed = $0.activity { true } else { false } } }
        try await connection.send(file.url, as: "cube", options: Self.justPrint) { _ in }
        try await mock.wait(for: "RUNNING")
        try await connection.pause()
        try await mock.wait(for: "PAUSE")
        #expect(await failure { try await connection.pause() }?.kind == .rejected)
        try await connection.resume()
        try await mock.wait(for: "RUNNING")
        try await connection.stop()
        let all = await states.value
        #expect(all.contains { $0.activity == .paused(nil) })
        #expect(all.last?.activity == .failed("The print was stopped. [0300-400C]"))
        #expect(try mock.record().problems == [])
    }

    @Test func refusedOrders() async throws {
        let mock = try MockPrinter("--fault", "refuse")
        let file = try SampleFile.make()
        let error = await failure { try await mock.connect().send(file.url, as: "cube", options: Self.everything) { _ in } }
        #expect(error?.kind == .rejected)
        #expect(error?.message.contains("0500-4005") == true)
    }

    /// Nobody knows whether the print has started, and the message must not say that it has not.
    @Test func theConnectionBreaksAfterTheOrder() async throws {
        let mock = try MockPrinter("--fault", "hang-up")
        let file = try SampleFile.make()
        let error = await failure { try await mock.connect().send(file.url, as: "cube", options: Self.everything) { _ in } }
        #expect(error?.kind == .interrupted && error?.message.contains("Look at its screen") == true)
        // It is not sent a second time either.
        #expect(try mock.record().orders.count == 1)
    }

    /// An order that is only answered after the state said that Developer Mode is on.
    @Test func developerModeGoesOff() async throws {
        let mock = try MockPrinter()
        let file = try SampleFile.make()
        try mock.set("developer-mode-off")
        #expect(await failure { try await mock.connect().send(file.url, as: "cube", options: Self.everything) { _ in } }?.kind == .notAllowed)
    }

    @Test func aPrinterThatCannotReadTheFileSaysSo() async throws {
        let mock = try MockPrinter("--fault", "unreadable")
        let file = try SampleFile.make()
        let error = await failure { try await mock.connect().send(file.url, as: "cube", options: Self.everything) { _ in } }
        #expect(error?.kind == .rejected && error?.message.contains("cannot read the file") == true)
    }

    /// As the first real printer did: it confirmed the order, and then its state had an error.
    @Test(arguments: ["IDLE", "FINISH", "FAILED"])
    func aPrintThatIsRefusedAfterItsConfirmation(state: String) async throws {
        let mock = try MockPrinter("--model", "P1S", "--fault", "refuse-late")
        try mock.change(["gcode_state": .text(state)])
        let file = try SampleFile.make()
        let connection = mock.connect()
        let error = await failure { try await connection.send(file.url, as: "cube", options: Self.everything) { _ in } }
        #expect(error?.kind == .rejected && error?.message.contains("0502-400D") == true)
        #expect(try mock.record().orders.count == 1)
    }

    /// The printer would refuse the print. So nothing is sent, and the message says what to do.
    @Test func noPrintWhileFilamentIsChanged() async throws {
        let mock = try MockPrinter("--model", "P1S")
        let connection = mock.connect()
        let file = try SampleFile.make()
        // Its last print has the same name, but is over.
        try mock.change(["gcode_state": "FINISH", "gcode_file": "cube.gcode.3mf", "subtask_name": "cube", "ams_status": 0x0103])
        let error = await failure { try await connection.send(file.url, as: "cube", options: Self.everything) { _ in } }
        #expect(error == .changingFilament)
        #expect(try mock.record().files.isEmpty)
        try await connection.send(file.url, as: "cube", options: .init()) { _ in }
        #expect(try mock.record().files.keys.sorted() == ["cube.gcode.3mf"])

        try mock.change(["ams_status": 0x0300])
        let late = await failure {
            try await connection.send(file.url, as: "cube", options: Self.everything) { value in
                if value == 1 { try? mock.change(["ams_status": 0x0103]) }
            }
        }
        #expect(late == .changingFilament)
        let record = try mock.record()
        #expect(record.orders.isEmpty && record.problems == [])
    }

    @Test func aPauseOrFailureOfThePrinterSaysWhy() async throws {
        let mock = try MockPrinter("--model", "P1S", "--tick", "0.1")
        let connection = mock.connect()
        let file = try SampleFile.make()
        try await connection.send(file.url, as: "cube", options: Self.justPrint) { _ in }
        let states = Task { await self.states(of: connection) { if case .failed = $0.activity { true } else { false } } }
        try await Task.sleep(for: .milliseconds(500))
        try mock.pause(error: 0x07008011, stage: 6)
        try await Task.sleep(for: .milliseconds(300))
        try mock.fail(error: 0x03008003)
        let all = await states.value
        #expect(all.contains { $0.activity == .paused("The filament in the AMS has run out. Put a new spool into the same place. [0700-8011]") })
        #expect(all.last?.activity == .failed("The printer reports error 0300-8003. Its screen and Bambu Lab's wiki explain it."))
    }

    @Test func theConnectionComesBack() async throws {
        let mock = try MockPrinter("--model", "P1S")
        let connection = mock.connect()
        let states = Task { await self.states(of: connection) { $0.trays.isEmpty == false && $0.activity == .idle } }
        #expect(await states.value.last?.activity == .idle)
        let again = Task { await self.states(of: connection) { _ in false } }
        try await Task.sleep(for: .milliseconds(500))
        // Two, or one when the second stream began before the connection of the first one was closed.
        let logins = try #require(try mock.record().counts["logins"])
        try mock.dropConnections()
        try await Task.sleep(for: .seconds(2))
        again.cancel()
        let all = await again.value.map(\.activity)
        #expect(all.first == .connecting && all.last == .idle)
        #expect(try mock.record().counts["logins"] == logins + 1)
        #expect(try mock.record().counts["pushall"] == logins + 1)
    }

    /// The connection stays open on this side, and only the missing answers tell that nobody is there.
    @Test func aPrinterThatLosesItsPowerIsNoticed() async throws {
        let mock = try MockPrinter()
        let connection = mock.connect()
        #expect(await states(of: connection) { $0.activity == .idle }.last?.activity == .idle)
        let seen = Mutex<[PrinterState.Activity]>([])
        let watching = Task { for await state in await connection.states() { seen.withLock { $0.append(state.activity) } } }
        try await Task.sleep(for: .milliseconds(500))
        #expect(seen.withLock { $0.last } == .idle)
        try mock.set("silent")
        try await Task.sleep(for: .seconds(4))
        #expect(seen.withLock { $0.last } != .idle)
        try mock.set("silent", false)
        for _ in 0..<100 where seen.withLock({ $0.last }) != .idle { try await Task.sleep(for: .milliseconds(50)) }
        #expect(seen.withLock { $0.last } == .idle)
        watching.cancel()
    }

    @Test func severalPartsOfTheAppShareOneConnection() async throws {
        let mock = try MockPrinter()
        let service = BambuPrinterService(errorTexts: .init(), ports: mock.ports, limits: MockPrinter.limits)
        let printer = mock.printer, secret = PrinterSecret(MockPrinter.code)
        let watching = service.connection(to: printer, secret: secret)
        let task = Task { for await _ in await watching.states() {} }
        _ = try await service.connection(to: printer, secret: secret).identify()
        #expect(try mock.record().counts["logins"] == 1)
        task.cancel()
        _ = await task.value
        try await Task.sleep(for: .milliseconds(500))
        // Nobody is left, and the client said goodbye.
        let record = try mock.record()
        #expect(record.clients == 0 && record.counts["disconnects"] == 1)
    }

    /// The access code is in no text that a person or a log could see.
    @Test func theAccessCodeStaysSecret() async throws {
        let mock = try MockPrinter("--fault", "refuse")
        let connection = mock.connect()
        let file = try SampleFile.make()
        let errors = [
            await failure { _ = try await mock.connect(code: "99999999").identify() },
            await failure { try await connection.send(file.url, as: "cube", options: Self.everything) { _ in } },
        ]
        for error in errors {
            #expect(error != nil)
            #expect(!String(reflecting: error).contains(MockPrinter.code) && !String(reflecting: error).contains("99999999"))
        }
        let target = BambuTarget(mock.printer, PrinterSecret(MockPrinter.code), mock.ports, MockPrinter.limits)
        #expect(!String(reflecting: target).contains(MockPrinter.code))
        let record = try mock.record()
        #expect(!record.files.keys.contains { $0.contains(MockPrinter.code) })
        #expect(!record.orders.contains { String(decoding: $0.data, as: UTF8.self).contains(MockPrinter.code) })
    }
}
