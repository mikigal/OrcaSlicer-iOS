@testable import BambuPrinters
import Foundation
import SlicerEngine
import Synchronization
import Testing

/// Orders of the hands-on controls against a pretended printer, which notes what would have done damage to a real one.
struct ControlTests {
    /// What the app does as long as its screen is open: it keeps the conversation going and knows the newest state.
    private final class Screen: Sendable {
        let connection: BambuConnection
        private let latest: Mutex<PrinterState>
        private let task: Task<Void, Never>

        init(_ mock: MockPrinter, limits: BambuLimits = MockPrinter.limits) {
            let connection = mock.connect(limits: limits)
            let states = AsyncStream.makeStream(of: PrinterState.self)
            self.connection = connection
            latest = Mutex(PrinterState(.connecting))
            task = Task { for await state in await connection.states() { states.continuation.yield(state) } }
            Task { [weak self] in for await state in states.stream { self?.latest.withLock { $0 = state } } }
        }

        deinit { task.cancel() }

        var state: PrinterState { latest.withLock { $0 } }

        @discardableResult
        func wait(_ location: SourceLocation = #_sourceLocation, until isWanted: (PrinterState) -> Bool) async throws -> PrinterState {
            for _ in 0..<250 where !isWanted(state) { try await Task.sleep(for: .milliseconds(20)) }
            #expect(isWanted(state), "\(state)", sourceLocation: location)
            return state
        }
    }

    /// The printer is asked for a sign of life only before an order, so that the faults that wait for it do not come too early.
    private static let quiet = {
        var limits = MockPrinter.limits
        limits.keepAlive = .seconds(60)
        return limits
    }()

    /// Homed, and with a warm nozzle.
    private func ready(_ mock: MockPrinter, limits: BambuLimits = MockPrinter.limits) async throws -> Screen {
        let screen = Screen(mock, limits: limits)
        try await screen.wait { $0.controls.canMove }
        try await screen.connection.perform(.home)
        try await screen.connection.perform(.nozzleTemperature(220, nozzle: 0))
        try await screen.wait { $0.controls.canMove && $0.controls.extruding == [0] && $0.nozzle?.current == 220 }
        #expect(try mock.record().machine.home)
        return screen
    }

    // MARK: Everything that works

    /// Each model takes its own commands, and does what a person wanted.
    @Test(arguments: ["X1C", "X1E", "P1S", "A1", "P2S", "H2D"])
    func ordersReachThePrinter(model: String) async throws {
        let mock = try MockPrinter("--model", model)
        let screen = Screen(mock), connection = screen.connection
        let first = try await screen.wait { $0.activity == .idle && $0.controls.canMove && !$0.nozzles.isEmpty }
        let hasTwo = model == "H2D"
        #expect(first.nozzles.count == (hasTwo ? 2 : 1) && first.nozzles.allSatisfy { $0.kind?.hasPrefix("0.4 mm, ") == true })
        #expect(first.controls.extruding.isEmpty && !first.controls.hasSpeed)

        for isOn in [false, true] {
            try await connection.perform(.light(isOn))
            try await screen.wait { $0.isLightOn == isOn }
            #expect(try mock.record().machine.lights.values.allSatisfy { $0 == isOn })
        }

        #expect(first.controls.fans == (model == "A1" ? [.part] : model == "P2S" ? [.part, .auxiliary] : [.part, .auxiliary, .chamber]))
        for fan in first.controls.fans {
            try await connection.perform(.fan(fan, 0.7))
            try await screen.wait { $0.fans[fan] == 0.7 }
            #expect(try mock.record().machine.fans == ["1": 0, "2": 0, "3": 0].merging([String(fan.number): 70]) { $1 })
            try await connection.perform(.fan(fan, 0))
            try await screen.wait { $0.fans[fan] == 0 }
        }

        try await connection.perform(.bedTemperature(60))
        try await screen.wait { $0.bed == .init(current: 60, target: 60) }

        // One after the other, so that a wrong number would heat the other one.
        for nozzle in first.nozzles.indices {
            try await connection.perform(.nozzleTemperature(200, nozzle: nozzle))
            let state = try await screen.wait { $0.nozzles[nozzle].temperature == .init(current: 200, target: 200) }
            for other in state.nozzles.indices where other > nozzle { #expect(state.nozzles[other].temperature.target == 0) }
        }

        if model == "H2D" {
            #expect(await failure { try await connection.perform(.chamberTemperature(50)) }?.kind == .notAllowed)
            try mock.setAir(mode: 1)
            try await screen.wait { $0.controls.chamber == 65 && $0.controls.fans == [.part] }
        }
        if model == "H2D" || model == "X1E" {
            try await connection.perform(.chamberTemperature(50))
            try await screen.wait { $0.chamber?.target == 50 }
            try await connection.perform(.chamberTemperature(0))
            try await screen.wait { $0.chamber?.target == 0 }
        } else {
            #expect(await failure { try await connection.perform(.chamberTemperature(50)) }?.kind == .notAllowed)
        }

        // The printer does not know yet where its nozzle is.
        for axis in PrinterAxis.allCases { #expect(await failure { try await connection.perform(.move(axis, 10)) }?.message.hasPrefix("Home the printer first.") == true) }
        try await connection.perform(.home)
        try await screen.wait { !$0.controls.canMove }
        try await screen.wait { $0.controls.canMove }

        let before = try mock.record().machine
        #expect(before.home)
        try await connection.perform(.move(.z, 10))
        let higher = try mock.record().machine
        #expect(higher.distance == before.distance + 10)
        if model == "A1" { #expect(higher.head == before.head + 10 && higher.plate == before.plate) }
        else { #expect(higher.plate == before.plate - 10 && higher.head == before.head) }
        try await connection.perform(.move(.z, -1))
        try await connection.perform(.move(.x, 10))
        try await connection.perform(.move(.y, -10))
        let after = try mock.record().machine
        #expect(after.distance == before.distance + 9 && after.x == before.x + 10 && after.y == before.y - 10)

        // The right one is in use, which is the second of two for people and number 0 for the printer.
        let used = hasTwo ? 1 : 0
        try await screen.wait { $0.controls.extruding == [used] }
        try await connection.perform(.extrude(10, nozzle: used))
        try await connection.perform(.extrude(-3, nozzle: used))
        #expect(try mock.record().machine.filament == (hasTwo ? [7, 0] : [7]))
        if hasTwo {
            #expect(await failure { try await connection.perform(.extrude(10, nozzle: 0)) }?.kind == .notAllowed)
            try mock.setNozzles(state: 0x112)
            try await screen.wait { $0.controls.extruding == [0] }
            try await connection.perform(.extrude(5, nozzle: 0))
            #expect(try mock.record().machine.filament == [7, 5])
        }
        #expect(try mock.record().problems == [])
    }

    @Test(arguments: ["P1S", "H2D"])
    func speedOfAPrint(model: String) async throws {
        let mock = try MockPrinter("--model", model)
        let screen = Screen(mock)
        try await screen.wait { $0.controls.canMove }
        #expect(await failure { try await screen.connection.perform(.speed(.sport)) }?.kind == .notAllowed)
        try mock.change(["gcode_state": "RUNNING", "stg_cur": 0, "layer_num": 1, "mc_percent": 1])
        try await screen.wait { $0.controls.hasSpeed && !$0.controls.canMove }
        try await screen.connection.perform(.speed(.sport))
        try await screen.wait { $0.speed == .sport }
        let record = try mock.record()
        #expect(record.machine.speed == 3 && record.orders.count == 1 && record.problems == [])
    }

    /// With a screen that is open, and without one.
    @Test func whatIsNotAllowedIsNotSent() async throws {
        let mock = try MockPrinter("--model", "P1S")
        let wrong: [PrinterCommand] = [
            .nozzleTemperature(301, nozzle: 0), .nozzleTemperature(-1, nozzle: 0), .nozzleTemperature(.nan, nozzle: 0), .nozzleTemperature(200, nozzle: 1), .bedTemperature(101), .bedTemperature(.infinity),
            .chamberTemperature(50), .fan(.part, 1.5), .speed(.ludicrous), .move(.x, 10), .move(.z, 200), .extrude(10, nozzle: 0),
        ]
        for command in wrong { #expect(await failure { try await mock.connect().perform(command) }?.kind == .notAllowed, "\(command)") }
        let screen = try await ready(mock)
        let count = try mock.record().orders.count
        for command in [.move(.x, 51), .move(.y, .nan), .move(.z, 11), .extrude(11, nozzle: 0), .extrude(.infinity, nozzle: 0)] as [PrinterCommand] {
            #expect(await failure { try await screen.connection.perform(command) }?.kind == .notAllowed, "\(command)")
        }
        try mock.change(["gcode_state": "PAUSE", "stg_cur": 16])
        for command in [.home, .move(.x, 1), .move(.z, 1), .extrude(1, nozzle: 0)] as [PrinterCommand] {
            #expect(await failure { try await screen.connection.perform(command) }?.message == PrinterError.busy.message, "\(command)")
        }
        let record = try mock.record()
        #expect(record.orders.count == count && record.problems == [])
    }

    /// Each field comes in a message of its own.
    @Test func statesInPieces() async throws {
        let mock = try MockPrinter("--model", "P1S", "--fault", "pieces")
        let screen = try await ready(mock)
        try await screen.connection.perform(.move(.z, 5))
        try await screen.connection.perform(.extrude(5, nozzle: 0))
        try await screen.connection.perform(.fan(.chamber, 0.3))
        try await screen.wait { $0.fans == [.part: 0, .auxiliary: 0, .chamber: 0.3] }
        try mock.change(["gcode_state": "RUNNING", "stg_cur": 2])
        let state = try await screen.wait { $0.controls.hasSpeed }
        #expect(!state.controls.canMove && state.controls.extruding.isEmpty && state.controls.nozzle == 300)
        #expect(try mock.record().problems == [])
    }

    // MARK: Between the look at the state and the order

    /// The app's screen still shows that everything is possible.
    @Test(arguments: ["P1S", "H2D"])
    func aPrintStartsInThisMoment(model: String) async throws {
        let mock = try MockPrinter("--model", model)
        let screen = Screen(mock, limits: Self.quiet)
        try await screen.wait { $0.controls.canMove }
        try await screen.connection.perform(.home)
        try await screen.wait { !$0.controls.canMove }
        try await screen.wait { $0.controls.canMove }
        for command in [.home, .move(.z, 1), .extrude(1, nozzle: 0)] as [PrinterCommand] {
            #expect(screen.state.controls.canMove)
            try mock.set("starts-at-ping")
            #expect(await failure { try await screen.connection.perform(command) }?.message == PrinterError.busy.message, "\(command)")
            try mock.set("starts-at-ping", false)
            try mock.change(["gcode_state": "IDLE", "stg_cur": -1])
            try await screen.wait { $0.controls.canMove }
        }
        let record = try mock.record()
        #expect(record.orders.count == 1 && record.problems == [])
    }

    /// The order belongs to the old conversation. The next one, which is opened by itself, must not send it.
    @Test(arguments: ["gone-at-ping", "silent-at-ping"])
    func thePrinterIsGoneInThisMoment(fault: String) async throws {
        let mock = try MockPrinter("--model", "P1S")
        var limits = Self.quiet
        limits.answer = .seconds(1)
        let screen = Screen(mock, limits: limits)
        try await screen.wait { $0.controls.canMove }
        try mock.set(fault)
        for command in [.home, .light(false)] as [PrinterCommand] {
            #expect(await failure { try await screen.connection.perform(command) }?.kind == .interrupted, "\(command)")
            try mock.set("silent", false)
        }
        try mock.set(fault, false)
        try await screen.wait { $0.activity == .idle }
        try await Task.sleep(for: .milliseconds(500))
        #expect(try mock.record().orders.isEmpty)
    }

    @Test func anOldStateOffersNothing() async throws {
        let mock = try MockPrinter("--model", "H2D")
        let screen = Screen(mock)
        try await screen.wait { $0.controls.canMove }
        try mock.set("silent")
        let state = try await screen.wait { $0.activity != .idle }
        #expect(state.controls.isEmpty && state.nozzles.isEmpty && state.fans.isEmpty && state.isLightOn == nil)
        #expect(await failure { try await screen.connection.perform(.light(false)) } != nil)
        #expect(try mock.record().orders.isEmpty)
    }

    // MARK: After the order

    /// Nobody knows whether it was carried out, so it is not sent again.
    @Test(arguments: [PrinterCommand.home, .light(false), .bedTemperature(60)])
    func theConnectionBreaksAfterAnOrder(command: PrinterCommand) async throws {
        let mock = try MockPrinter("--model", "P1S", "--fault", "hang-up")
        let screen = Screen(mock)
        try await screen.wait { $0.controls.canMove }
        let error = await failure { try await screen.connection.perform(command) }
        #expect(error?.kind == .interrupted && error?.message.contains("Look at its screen") == true)
        try await screen.wait { $0.activity == .idle }
        try await Task.sleep(for: .milliseconds(500))
        let record = try mock.record()
        #expect(record.orders.count == 1 && (record.counts["logins"] ?? 0) > 1)
    }

    /// The state shows what was done, where it can.
    @Test(arguments: ["P1S", "P2S"])
    func aPrinterThatDoesNotConfirm(model: String) async throws {
        let mock = try MockPrinter("--model", model)
        var limits = Self.quiet
        limits.answer = .seconds(1)
        let screen = try await ready(mock, limits: limits)
        let before = try mock.record()
        try mock.set("no-answer")
        let visible: [PrinterCommand] = [.light(false), .fan(.part, 0.45), .bedTemperature(60), .nozzleTemperature(200, nozzle: 0)]
        for command in visible { #expect(await failure { try await screen.connection.perform(command) } == nil, "\(command)") }
        // It was on already, so nothing can be seen.
        #expect(await failure { try await screen.connection.perform(.light(false)) }?.kind == .interrupted)
        try await screen.wait { $0.controls.canMove }
        // A move leaves nothing behind that could be told from another one.
        let error = await failure { try await screen.connection.perform(.move(.z, 1)) }
        #expect(error?.kind == .interrupted && error?.message.contains("Look at its screen") == true)
        try await screen.wait { $0.controls.canMove }
        // Each time the connection was cut, so that nothing arrives late.
        let after = try await mock.record { $0.counts["aborted"] == 2 }
        #expect(after.counts["aborted"] == 2 && after.counts["disconnects"] == 0, "\(after.counts)")
        #expect(after.orders.count == before.orders.count + visible.count + 2 && after.machine.distance == before.machine.distance + 1 && after.problems == [])
    }

    @Test func cancellingCutsTheConnection() async throws {
        let mock = try MockPrinter("--model", "P1S", "--fault", "deaf")
        let screen = Screen(mock, limits: Self.quiet)
        try await screen.wait { $0.controls.canMove }
        let task = Task { await failure { try await screen.connection.perform(.home) } }
        _ = try await mock.record { !$0.orders.isEmpty }
        task.cancel()
        #expect(await task.value?.kind == .canceled)
        let record = try await mock.record { $0.counts["aborted"] != 0 }
        #expect(record.orders.count == 1 && record.counts["aborted"] == 1)
    }

    /// Impatient taps, while the first one is on its way.
    @Test func onlyOneMoveAtATime() async throws {
        let mock = try MockPrinter("--model", "P1S")
        let screen = try await ready(mock)
        let before = try mock.record()
        try mock.set("slow")
        let errors = await withTaskGroup(of: PrinterError?.self) { group in
            for _ in 0..<5 { group.addTask { await failure { try await screen.connection.perform(.move(.x, 10)) } } }
            return await group.reduce(into: []) { $0.append($1) }
        }
        #expect(errors.count { $0 == nil } == 1 && errors.count { $0?.kind == .busy } == 4)
        let after = try mock.record()
        #expect(after.orders.count == before.orders.count + 1 && after.machine.x == before.machine.x + 10)
        // And afterwards the next one.
        try mock.set("slow", false)
        try await screen.connection.perform(.move(.x, 10))
    }

    // MARK: Refusals

    @Test func aRefusal() async throws {
        let mock = try MockPrinter("--model", "P2S", "--fault", "refuse")
        for command in [.home, .light(false), .nozzleTemperature(200, nozzle: 0)] as [PrinterCommand] {
            let error = await failure { try await mock.connect().perform(command) }
            #expect(error?.kind == .rejected && error?.message.contains("0500-4005") == true, "\(command)")
        }
        #expect(try mock.record().orders.count == 3)
    }

    @Test func withoutDeveloperMode() async throws {
        let wanted = PrinterError.notAllowed.message
        // The printer says so at once, and no order is needed to find out.
        for model in ["X1C", "P1S", "H2D"] {
            let mock = try MockPrinter("--model", model, "--fault", "developer-mode-off")
            let screen = Screen(mock)
            try await screen.wait { $0.activity == .idle }
            #expect(screen.state.controls.isEmpty)
            #expect(await failure { try await screen.connection.perform(.light(false)) }?.message == wanted)
            #expect(try mock.record().orders.isEmpty)
        }
        // Only when it gets an order: in the answer, or only in the list of messages.
        for fault in ["developer-mode-off", "unsigned"] {
            let mock = try MockPrinter("--model", "P1S")
            var limits = Self.quiet
            limits.answer = .seconds(1)
            let screen = Screen(mock, limits: limits)
            try await screen.wait { $0.controls.canMove }
            try mock.set(fault)
            let error = await failure { try await screen.connection.perform(.home) }
            #expect(error?.kind == .notAllowed && error?.message == wanted, "\(fault)")
            #expect(try mock.record().orders.count == 1 && mock.record().machine.home == false)
        }
    }

    @Test func softFilamentKeepsTheChamberCold() async throws {
        let mock = try MockPrinter("--model", "X1E", "--fault", "low-filament")
        let error = await failure { try await mock.connect().perform(.chamberTemperature(50)) }
        #expect(error?.kind == .rejected && error?.message.hasPrefix("The chamber cannot be heated while filament is loaded") == true)
    }

    /// Everybody sees the answers to everybody's orders.
    @Test func answersForOtherPrograms() async throws {
        let mock = try MockPrinter("--model", "H2D", "--fault", "others")
        for command in [.light(false), .bedTemperature(50), .home] as [PrinterCommand] { try await mock.connect().perform(command) }
        #expect(try mock.record().orders.count == 4 && mock.record().problems == [])
    }
}
