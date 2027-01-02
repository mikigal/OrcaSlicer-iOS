import Foundation
import SlicerEngine

/// What a model lets people set by hand, from upstream's resources/printers. ControlRuleTests compares the two, so that an upgrade
/// does not go unnoticed. A model that is not here has no controls.
struct BambuModel: Sendable, Equatable {
    /// The highest temperatures in degrees.
    var nozzle: Double
    var bed: Double
    /// Less where the mains have 220 V (upstream's `get_bed_temperature_limit`).
    var bedAt220V: Double?
    /// nil when nothing heats the chamber.
    var chamber: Double?
    /// The air of the chamber has modes, and the chamber is only heated in one of them.
    var hasAirModes = false
    var fans = Set(PrinterFan.allCases)
    /// The printer's numbers of its nozzles, from the left to the right: `physical_extruder_map` in upstream's profiles. On the X2D
    /// the left one is the main one.
    var nozzles = [0]

    static let all: [String: BambuModel] = [
        "Bambu Lab X1 Carbon": .init(nozzle: 300, bed: 120, bedAt220V: 110),
        "Bambu Lab X1": .init(nozzle: 300, bed: 120, bedAt220V: 110),
        "Bambu Lab X1E": .init(nozzle: 320, bed: 110, chamber: 60),
        "Bambu Lab P1P": .init(nozzle: 300, bed: 100),
        "Bambu Lab P1S": .init(nozzle: 300, bed: 100),
        "Bambu Lab P2S": .init(nozzle: 300, bed: 110),
        "Bambu Lab A1 mini": .init(nozzle: 300, bed: 80, fans: [.part]),
        "Bambu Lab A1": .init(nozzle: 300, bed: 100, fans: [.part]),
        "Bambu Lab A2L": .init(nozzle: 300, bed: 80, fans: [.part]),
        "Bambu Lab X2D": .init(nozzle: 300, bed: 120, chamber: 65, hasAirModes: true, nozzles: [1, 0]),
        "Bambu Lab H2S": .init(nozzle: 350, bed: 120, chamber: 65, hasAirModes: true),
        "Bambu Lab H2C": .init(nozzle: 350, bed: 120, chamber: 65, hasAirModes: true, nozzles: [1, 0]),
        "Bambu Lab H2D": .init(nozzle: 350, bed: 120, chamber: 65, hasAirModes: true, nozzles: [1, 0]),
        "Bambu Lab H2D Pro": .init(nozzle: 350, bed: 120, chamber: 65, hasAirModes: true, nozzles: [1, 0]),
    ]
}

/// A command in the words of the printer.
struct BambuMessage: Sendable, Equatable {
    var section = "print"
    let command: String
    let values: [String: JSON]

    static func gcode(_ lines: String) -> BambuMessage { .init(command: "gcode_line", values: ["param": .text(lines)]) }
}

/// What a person can do by hand with the printer that has sent this report. Every rule is here once: `offered` leaves out what a
/// rule forbids, and an order throws the reason.
///
/// Commands and rules are from upstream's `StatusPanel` and `DeviceCore`. README.md says where this is stricter. Nozzles are
/// counted from the left in orders of the app, and as the printer counts them in messages.
struct BambuControls {
    /// Upstream's TEMP_THRESHOLD_ALLOW_E_CTRL.
    static let warmEnough = 170.0
    /// Below this the printer turns the heater of the chamber off instead (upstream, where it explains `errno` -4).
    static let lowestChamber = 40.0
    /// The longest way of one order, in millimetres. Upstream's buttons go 10 at most, the app's 50 along the plate.
    static let longest: [PrinterAxis: Double] = [.x: 50, .y: 50, .z: 10]
    static let longestFilament = 10.0

    private let report: BambuReport
    private let model: BambuModel

    /// Throws when nothing can be set at all.
    init(_ report: BambuReport) throws(PrinterError) {
        if report.needsSignedOrders { throw .notAllowed }
        guard report.isComplete, let model = report.abilities else {
            throw .forbidden("This app does not know this model well enough to control it by hand.")
        }
        if report.isUpdating { throw .forbidden("The printer is updating its firmware.") }
        // Upstream's `is_fdm_type`: 1 is the nozzle, the others a laser and a cutter.
        if let tool = report.print["device"]?["type"]?.int, tool != 1 { throw .forbidden("The printer is not set up for printing, but for its laser or cutter.") }
        self.report = report
        self.model = model
    }

    var offered: PrinterControls {
        var offered = PrinterControls()
        offered.nozzle = report.nozzles.isEmpty ? nil : hottest
        offered.bed = try? bed()
        offered.chamber = try? chamber()
        offered.fans = Set(PrinterFan.allCases.filter { (try? check($0)) != nil })
        offered.hasLight = report.isLightOn != nil
        offered.hasSpeed = (try? checkSpeed()) != nil
        // Before the first homing too: then this is how a person gets to it.
        offered.canMove = (try? checkRest()) != nil
        offered.extruding = Set(report.nozzles.indices.filter { (try? checkFilament($0)) != nil })
        return offered
    }

    /// What to send for an order. More than one message only for a light with two parts.
    func messages(for command: PrinterCommand) throws(PrinterError) -> [BambuMessage] {
        switch command {
        case .nozzleTemperature(let degrees, let nozzle):
            let number = try number(nozzle)
            let value = try Self.whole(degrees, upTo: hottest)
            return [model.nozzles.count == 1 ? .gcode("M104 S\(value)\n")
                : .init(command: "set_nozzle_temp", values: ["extruder_index": .number(Double(number)), "target_temp": .number(Double(value))])]

        case .bedTemperature(let degrees):
            let value = try Self.whole(degrees, upTo: bed())
            return [report.can(.bedTemperature) ? .init(command: "set_bed_temp", values: ["temp": .number(Double(value))]) : .gcode("M140 S\(value)\n")]

        case .chamberTemperature(let degrees):
            let limit = try chamber()
            let value = try Self.whole(degrees, upTo: limit)
            guard degrees == 0 || degrees >= Self.lowestChamber else {
                throw .forbidden("The chamber can be heated to \(Int(Self.lowestChamber)) to \(Int(limit)) °C. 0 turns the heater off.")
            }
            return [.init(command: "set_ctt", values: ["ctt_val": .number(Double(value))])]

        case .fan(let fan, let speed):
            try check(fan)
            guard speed >= 0, speed <= 1 else { throw .forbidden("Choose a speed from 0 to 100 %.") }
            let steps = Self.steps(speed)
            return [report.isNew ? .init(command: "set_fan", values: ["fan_index": .number(Double(fan.number)), "speed": .number(steps * 10)])
                : .gcode("M106 P\(fan.number) S\(Int(steps * 25.5)) \n")]

        case .light(let isOn):
            guard report.isLightOn != nil else { throw .forbidden("This printer cannot do that.") }
            return report.lights.map { light in
                .init(section: "system", command: "ledctrl", values: [
                    "led_node": .text(light), "led_mode": isOn ? "on" : "off",
                    // Only for a flashing light, and wanted for every other too.
                    "led_on_time": 500, "led_off_time": 500, "loop_times": 1, "interval_time": 1000,
                ])
            }

        case .speed(let speed):
            try checkSpeed()
            return [.init(command: "print_speed", values: ["param": .text(String(speed.rawValue))])]

        case .home:
            try checkRest()
            return [report.can(.homing) ? .init(command: "back_to_center", values: [:]) : .gcode("G28 \n")]

        case .move(let axis, let distance): return [try move(axis, distance)]

        case .extrude(let length, let nozzle):
            let number = try checkFilament(nozzle)
            guard abs(length) >= 1, abs(length) <= Self.longestFilament, length == length.rounded() else {
                throw .forbidden("Filament can be moved by 1 to \(Int(Self.longestFilament)) mm at a time, without decimals.")
            }
            return [report.isNew ? .init(command: "set_extrusion_length", values: ["extruder_index": .number(Double(number)), "length": .number(length)])
                : .gcode("M83 \nG0 E\(Self.text(length)) F900\n")]
        }
    }

    /// The state says that the order is carried out. Nobody has written down whether newer models answer all of their new
    /// commands, and this is as good as an answer. Moves leave nothing behind that could be told from other moves.
    static func isDone(_ command: PrinterCommand, _ state: PrinterState) -> Bool {
        switch command {
        case .nozzleTemperature(let degrees, let nozzle): state.nozzles.indices.contains(nozzle) && state.nozzles[nozzle].temperature.target == degrees.rounded()
        case .bedTemperature(let degrees): state.bed?.target == degrees.rounded()
        case .chamberTemperature(let degrees): state.chamber?.target == degrees.rounded()
        case .fan(let fan, let speed): state.fans[fan].map { Self.steps($0) == Self.steps(speed) } ?? false
        case .light(let isOn): state.isLightOn == isOn
        case .speed(let speed): state.speed == speed
        case .home, .move, .extrude: false
        }
    }

    // MARK: Moving

    /// Coordinates are the same on all models: with more Z the nozzle is farther from the plate. On the X1 and P1 the plate goes
    /// down for it, on the A1 the head goes up. Upstream turns the sign of Y and Z around for the A1, because there its buttons
    /// say where the moving part goes: "up" is -10 for the plate of an X1 and +10 for the head of an A1.
    private func move(_ axis: PrinterAxis, _ distance: Double) throws(PrinterError) -> BambuMessage {
        try checkRest()
        // Upstream asks the person before X and Y, and warns too late for Z. Only after homing the printer knows where its ends are.
        guard report.isHome(axis) else { throw .forbidden("Home the printer first. Until then it does not know where its nozzle is.") }
        let limit = Self.longest[axis] ?? 0
        guard abs(distance) >= 0.1, abs(distance) <= limit else { throw .forbidden("This axis can be moved by 0.1 to \(Int(limit)) mm at a time.") }
        let name = switch axis { case .x: "X" case .y: "Y" case .z: "Z" }
        if report.can(.moving) {
            guard abs(distance) == 1 || abs(distance) == 10 else { throw .forbidden("This printer can be moved by 1 or 10 mm at a time.") }
            return .init(command: "xyz_ctrl", values: ["axis": .text(name), "dir": distance > 0 ? 1 : -1, "mode": abs(distance) == 10 ? 1 : 0])
        }
        // M211: the printer stops at the ends of its axes, and afterwards has the setting it had before.
        return .gcode("M211 S \nM211 X1 Y1 Z1\nM1002 push_ref_mode\nG91 \nG1 \(name)\(Self.text(distance)) F\(axis == .z ? 900 : 3000)\nM1002 pop_ref_mode\nM211 R\n")
    }

    /// Nothing moves that a person has not asked for. Upstream lets people move a paused printer; here it stays where the print
    /// left it, because the nozzle is hot and a few millimetres above the part.
    private func checkRest() throws(PrinterError) {
        switch report.print["gcode_state"]?.text {
        case "IDLE", "FINISH", "FAILED": break
        case "RUNNING", "PAUSE", "PREPARE", "SLICING": throw .forbidden(PrinterError.busy.message)
        default: throw .forbidden("The printer is not ready.")
        }
        if report.isOccupied { throw .forbidden("The printer is busy with another task.") }
    }

    /// Returns the printer's number of the nozzle.
    private func checkFilament(_ nozzle: Int) throws(PrinterError) -> Int {
        try checkRest()
        let number = try number(nozzle)
        // Upstream names a nozzle in this order too, but only ever the one in use. What the other one would do is not known.
        if model.nozzles.count > 1 {
            guard let used = report.extruder else { throw .forbidden("The printer does not say which nozzle is in use.") }
            guard used == number else { throw .forbidden("Filament can only be moved in the nozzle that is in use. Choose the other nozzle at the printer first.") }
        }
        // How warm it is, not how warm it shall get.
        guard report.nozzles[nozzle].temperature.current >= Self.warmEnough else {
            throw .forbidden("The nozzle is too cold to move filament. Heat it to \(Int(Self.warmEnough)) °C or more first.")
        }
        return number
    }

    // MARK: Temperatures

    private var hottest: Double { report.lowered(model.nozzle, by: "nozzle_temp_range") }

    /// The printer's number of a nozzle that is counted from the left. Only for one that the printer reports.
    private func number(_ nozzle: Int) throws(PrinterError) -> Int {
        guard report.nozzles.indices.contains(nozzle), model.nozzles.indices.contains(nozzle) else { throw .forbidden("The printer does not tell about this nozzle.") }
        return model.nozzles[nozzle]
    }

    private func bed() throws(PrinterError) -> Double {
        guard report.bed != nil else { throw .forbidden("This printer cannot do that.") }
        // Without the voltage the lower one.
        let limit = report.isAt220V == false ? model.bed : model.bedAt220V ?? model.bed
        return min(report.lowered(limit, by: "bed_temp_range"), report.print["bed_temperature_limit"]?.number ?? limit)
    }

    private func chamber() throws(PrinterError) -> Double {
        guard let limit = model.chamber else { throw .forbidden("This printer cannot heat its chamber.") }
        // Upstream asks the person whether the printer may change the mode, and does not do it during a print. Orders here have no
        // way to ask, so the person does it at the printer.
        if model.hasAirModes, report.air?.mode != BambuReport.heatingMode {
            throw .forbidden("The chamber can only be heated while its air is in the heating mode. Choose this mode at the printer.")
        }
        return limit
    }

    /// Refuses what does not fit instead of taking the next best, also what is no number.
    private static func whole(_ degrees: Double, upTo limit: Double) throws(PrinterError) -> Int {
        guard degrees >= 0, degrees <= limit else { throw .forbidden("Choose a temperature from 0 to \(Int(limit)) °C.") }
        return Int(degrees.rounded())
    }

    // MARK: The rest

    private func check(_ fan: PrinterFan) throws(PrinterError) {
        guard model.fans.contains(fan), report.fans[fan] != nil else { throw .forbidden("This printer does not have this fan.") }
        if let air = report.air, !air.free.contains(fan.number) { throw .forbidden("The printer sets this fan by itself at the moment.") }
    }

    private func checkSpeed() throws(PrinterError) {
        guard report.speed != nil, ["RUNNING", "PAUSE"].contains(report.print["gcode_state"]?.text) else { throw .forbidden("The printer is not printing.") }
    }

    /// Fans go in steps of 10 %, like upstream's.
    private static func steps(_ speed: Double) -> Double { (speed * 10).rounded() }

    private static func text(_ millimetres: Double) -> String { String(format: "%.1f", millimetres) }
}

private extension PrinterError {
    static func forbidden(_ reason: String) -> PrinterError { PrinterError(.notAllowed, reason) }
}

extension PrinterFan {
    /// In orders, in `device.airduct` and as P of M106. Number 10 is a second one beside the plate of the P2S and X2D, which
    /// orders of this app cannot name.
    var number: Int {
        switch self {
        case .part: 1
        case .auxiliary: 2
        case .chamber: 3
        }
    }
}
