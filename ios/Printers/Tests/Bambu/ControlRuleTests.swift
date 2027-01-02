@testable import BambuPrinters
import Foundation
import SlicerEngine
import Testing

/// What can be set by hand in which state, and what is sent for it. Without a connection.
struct ControlRuleTests {
    private static let root = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../..").standardized

    private static func read(_ path: String) throws -> JSON { try #require(JSON(Data(contentsOf: root.appending(path: path)))) }

    // MARK: Samples

    /// As the samples that ha-bambulab keeps of an A1 and a P1P at rest, which are homed here.
    private static let old: JSON = [
        "command": "push_status", "msg": 0, "gcode_state": "IDLE", "print_type": "idle", "stg_cur": 255, "ams_status": 0, "home_flag": 0x0D61_4117,
        "spd_lvl": 2, "cooling_fan_speed": "9", "big_fan1_speed": "0", "big_fan2_speed": "15", "lights_report": [["node": "chamber_light", "mode": "on"]],
        "nozzle_type": "stainless_steel", "nozzle_diameter": "0.4", "nozzle_temper": 200, "nozzle_target_temper": 200, "bed_temper": 24, "bed_target_temper": 0,
        "upgrade_state": ["status": "UPGRADE_SUCCESS", "dis_state": 3],
    ]

    /// As its samples of a P2S, H2S, H2D and X2D, with the numbers that belong to all of them. They want commands of their own.
    private static let new: JSON = [
        "command": "push_status", "gcode_state": "IDLE", "stg_cur": -1, "ams_status": 768, "ams": [:], "home_flag": -1_066_934_785,
        "cfg": "3C5FDA99", "fun": "60029FD183FF9CB7", "aux": "2801004", "stat": "10002080F0", "fan_gear": 142,
        "lights_report": [["node": "chamber_light", "mode": "on"], ["node": "work_light", "mode": "flashing"]],
        "nozzle_temper": 200, "nozzle_target_temper": 200, "nozzle_diameter": "0.4", "nozzle_type": "HS01", "upgrade_state": ["status": "IDLE", "dis_state": 0],
        "device": [
            "type": 1, "bed_temp": 4_587_590, "ctc": ["info": ["temp": 35], "state": 0],
            "airduct": [
                "modeCur": 0, "modeList": [["ctrl": [16, 32, 48], "modeId": 0, "off": [96]], ["ctrl": [16], "modeId": 1, "off": [32, 48]], ["ctrl": [48], "modeId": 2, "off": []]],
                "parts": [["func": 0, "id": 16, "state": 30], ["func": 1, "id": 32, "state": 0], ["func": 2, "id": 48, "state": 100], ["func": 3, "id": 96, "state": 70]],
            ],
        ],
    ]

    /// Number 0 has 245 degrees and 0.4 mm, number 1 has 47 and 0.6. Packed as by a real H2D; `state` says which one is in use.
    private static func twoNozzles(_ state: Int) -> JSON {
        ["device": ["extruder": ["state": .number(Double(state)), "info": [["id": 0, "temp": 16_056_565], ["id": 1, "temp": 47]]],
                    "nozzle": ["info": [["id": 0, "diameter": .number(0.4), "type": "HS01"], ["id": 1, "diameter": .number(0.6), "type": "HH00"]]]]]
    }

    private static let twoNozzleModels = ["Bambu Lab H2C", "Bambu Lab H2D", "Bambu Lab H2D Pro", "Bambu Lab X2D"]
    private static let newModels = ["Bambu Lab P2S", "Bambu Lab H2S"] + twoNozzleModels
    private static let moves: [PrinterCommand] = [.home, .move(.x, 1), .move(.y, 1), .move(.z, 1), .extrude(1, nozzle: 0)]

    private func report(_ model: String?, _ changes: JSON...) -> BambuReport {
        var report = BambuReport()
        var state = model.map(Self.newModels.contains) ?? false ? Self.new : Self.old
        if let model, Self.twoNozzleModels.contains(model) { state.merge(Self.twoNozzles(0x002)) }
        _ = report.take(["print": state])
        if let model { _ = report.take(Self.version(model)) }
        for change in changes { take(change, &report) }
        return report
    }

    private static func version(_ model: String) -> JSON { ["info": ["command": "get_version", "module": [["name": "ota", "product_name": .text(model)]]]] }

    /// Like the changes of a P1S.
    private func take(_ change: JSON, _ report: inout BambuReport) {
        var message = change
        message.merge(["command": "push_status", "msg": 1])
        _ = report.take(["print": message])
    }

    private func state(_ report: BambuReport) -> PrinterState { report.state(BambuErrorTexts(), serialNumber: nil) }
    private func controls(_ report: BambuReport) -> PrinterControls { state(report).controls }

    private func message(_ command: PrinterCommand, _ report: BambuReport) throws -> BambuMessage {
        let messages = try BambuControls(report).messages(for: command)
        try #require(messages.count == 1)
        return messages[0]
    }

    /// The sentence, which has to be of the kind that the app expects. nil when nothing speaks against the order.
    private func refusal(_ command: PrinterCommand, _ report: BambuReport) -> String? {
        do { _ = try BambuControls(report).messages(for: command) } catch {
            #expect(error.kind == .notAllowed)
            return error.message
        }
        return nil
    }

    // MARK: Models

    /// Fails after an upgrade that brings a model or changes a limit. A person then decides what it means.
    @Test func theModelsAreThoseOfUpstream() throws {
        func setting(_ key: String, of name: String) throws -> JSON? {
            let profile = try Self.read("resources/profiles/BBL/machine/\(name).json")
            if let value = profile[key] { return value }
            guard let parent = profile["inherits"]?.text else { return nil }
            return try setting(key, of: parent)
        }
        var models: [String: BambuModel] = [:]
        for name in try FileManager.default.contentsOfDirectory(atPath: Self.root.appending(path: "resources/printers").path) where name.hasSuffix(".json") {
            guard let entry = try Self.read("resources/printers/\(name)")["00.00.00.00"], let printer = entry["display_name"]?.text, let values = entry["print"] else { continue }
            let range = values["bed_temp_range"]?.list?[1].number
            let limit = range ?? values["bed_temperature_limit"]?.number ?? 120
            // `get_bed_temperature_limit` asks for the voltage in this series, but a range counts more.
            let hasVoltage = entry["printer_series"]?.text == "series_x1" && range == nil && limit > 110
            var model = BambuModel(nozzle: try #require(values["nozzle_temp_range"]?.list?[1].number), bed: limit, bedAt220V: hasVoltage ? 110 : nil)
            if values["support_chamber_temp_edit"] == true { model.chamber = values["support_chamber_temp_edit_range"]?.list?[1].number }
            model.hasAirModes = values["support_chamber_temp_switch_heating"] != nil
            if let change = values["support_chamber_temp_switch_heating"]?.number { #expect(change == BambuControls.lowestChamber) }
            model.fans = values["support_aux_fan"] == true && values["support_chamber_fan"] == true ? [.part, .auxiliary, .chamber] : [.part]
            let map = try setting("physical_extruder_map", of: "\(printer) 0.4 nozzle")
            model.nozzles = try #require(map?.list?.compactMap { $0.int })
            #expect(models[printer] == nil || models[printer] == model)
            models[printer] = model
        }
        #expect(models == BambuModel.all)
    }

    @Test func whatOlderModelsOffer() {
        for (model, bed) in [("Bambu Lab P1S", 100.0), ("Bambu Lab P1P", 100), ("Bambu Lab X1 Carbon", 120), ("Bambu Lab A1", 100), ("Bambu Lab A1 mini", 80)] {
            let report = report(model)
            let offered = controls(report), state = state(report)
            let hasFans = !model.contains("A1")
            #expect(offered.nozzle == 300 && offered.bed == bed && offered.chamber == nil, "\(model)")
            #expect(offered.fans == (hasFans ? [.part, .auxiliary, .chamber] : [.part]), "\(model)")
            #expect(offered.hasLight && !offered.hasSpeed && offered.canMove && offered.extruding == [0], "\(model)")
            #expect(state.fans == (hasFans ? [.part: 0.6, .auxiliary: 0, .chamber: 1] : [.part: 0.6]), "\(model)")
            #expect(state.isLightOn == true && state.speed == .standard, "\(model)")
            #expect(state.nozzles == [.init(.init(current: 200, target: 200), kind: "0.4 mm, stainless steel")] && state.nozzle == state.nozzles[0].temperature)
        }
    }

    @Test func whatNewerModelsOffer() {
        for (model, nozzle, bed) in [("Bambu Lab P2S", 300.0, 110.0), ("Bambu Lab H2S", 350, 120), ("Bambu Lab H2D", 350, 120), ("Bambu Lab X2D", 300, 120)] {
            let report = report(model)
            let offered = controls(report), state = state(report)
            #expect(offered.nozzle == nozzle && offered.bed == bed && offered.chamber == nil, "\(model)")
            #expect(offered.fans == [.part, .auxiliary, .chamber] && offered.hasLight && offered.canMove && offered.extruding.count == 1, "\(model)")
            #expect(state.fans == [.part: 0.3, .auxiliary: 0, .chamber: 1] && state.isLightOn == true && state.speed == .standard, "\(model)")
        }
        #expect(state(report("Bambu Lab H2S")).nozzles.map(\.kind) == ["0.4 mm, hardened steel"])
        // A P2S has no fan for its chamber in this list, whatever upstream's file says.
        let parts: JSON = ["device": ["airduct": ["parts": [["id": 16, "state": 90], ["id": 32, "state": 0]], "modeList": [["ctrl": [16, 32, 160], "modeId": 0, "off": []]]]]]
        #expect(controls(report("Bambu Lab P2S", parts)).fans == [.part, .auxiliary])
    }

    @Test func whatIsNotKnownIsNotOffered() {
        #expect(controls(report(nil)).isEmpty)
        #expect(controls(report("Bambu Lab Z9")).isEmpty && state(report("Bambu Lab Z9")).nozzles.isEmpty)
        #expect(refusal(.light(true), report("Bambu Lab Z9")) == "This app does not know this model well enough to control it by hand.")
        // Changes only, before the whole state came.
        var early = BambuReport()
        _ = early.take(Self.version("Bambu Lab P1S"))
        take(Self.old, &early)
        #expect(controls(early).isEmpty && refusal(.light(true), early) != nil)

        var bare = BambuReport()
        _ = bare.take(["print": ["command": "push_status", "msg": 0, "gcode_state": "IDLE"]])
        _ = bare.take(Self.version("Bambu Lab P1S"))
        #expect(controls(bare).isEmpty)
        for command in [.light(true), .bedTemperature(0), .fan(.part, 0), .nozzleTemperature(0, nozzle: 0), .speed(.silent)] as [PrinterCommand] { #expect(refusal(command, bare) != nil) }
    }

    @Test func whenNothingCanBeSetAtAll() {
        let cases: [(JSON, String)] = [
            (["fun": "3EC1AFFF9CFF"], PrinterError.notAllowed.message),
            (["upgrade_state": ["dis_state": 2]], "The printer is updating its firmware."),
            (["upgrade_state": ["status": "FLASHING", "dis_state": 0]], "The printer is updating its firmware."),
            (["device": ["type": 2]], "The printer is not set up for printing, but for its laser or cutter."),
        ]
        for (change, reason) in cases {
            for model in ["Bambu Lab P1S", "Bambu Lab H2S"] {
                let report = report(model, change)
                #expect(controls(report).isEmpty && refusal(.light(true), report) == reason && refusal(.home, report) == reason, "\(change)")
            }
        }
    }

    // MARK: Temperatures

    @Test func temperaturesOutsideOfTheLimitsAreRefused() throws {
        let p1s = report("Bambu Lab P1S"), h2s = report("Bambu Lab H2S")
        for wrong in [-1, -0.1, 300.1, 301, 1000, .infinity, -.infinity, .nan] { #expect(refusal(.nozzleTemperature(wrong, nozzle: 0), p1s) == "Choose a temperature from 0 to 300 °C.") }
        for wrong in [-1, 100.1, 120, .infinity, .nan] { #expect(refusal(.bedTemperature(wrong), p1s) == "Choose a temperature from 0 to 100 °C.") }
        #expect(refusal(.nozzleTemperature(351, nozzle: 0), h2s) == "Choose a temperature from 0 to 350 °C." && refusal(.bedTemperature(121), h2s) != nil)
        #expect(try message(.nozzleTemperature(300, nozzle: 0), p1s) == .gcode("M104 S300\n"))
        #expect(try message(.nozzleTemperature(0, nozzle: 0), p1s) == .gcode("M104 S0\n"))
        #expect(try message(.nozzleTemperature(219.6, nozzle: 0), p1s) == .gcode("M104 S220\n"))
        #expect(try message(.nozzleTemperature(350, nozzle: 0), h2s) == .gcode("M104 S350\n"))
        #expect(try message(.bedTemperature(100), p1s) == .gcode("M140 S100\n"))
        #expect(try message(.bedTemperature(110), h2s) == .init(command: "set_bed_temp", values: ["temp": 110]))
        // Without the newer fields, or without this bit, there is no such command.
        #expect(try message(.bedTemperature(60), report("Bambu Lab P1S", ["fun": "3EC18FFF9CFF"])) == .gcode("M140 S60\n"))
        #expect(try message(.bedTemperature(60), report("Bambu Lab H2S", ["fun": "1830F9CFB"])) == .gcode("M140 S60\n"))
    }

    @Test func thePrinterCanLowerALimitButNotRaiseIt() {
        #expect(controls(report("Bambu Lab P1S", ["nozzle_temp_range": [0, 280]])).nozzle == 280)
        #expect(controls(report("Bambu Lab P1S", ["bed_temp_range": [0, 90]])).bed == 90)
        #expect(controls(report("Bambu Lab P1S", ["bed_temperature_limit": 80])).bed == 80)
        let higher = controls(report("Bambu Lab P1S", ["nozzle_temp_range": [0, 500], "bed_temp_range": [0, 200], "bed_temperature_limit": 200]))
        #expect(higher.nozzle == 300 && higher.bed == 100)
    }

    @Test func theBedOfAnX1DependsOnTheMains() {
        // Bit 3 of this field, and with the newer fields bit 2 of `fun`.
        #expect(controls(report("Bambu Lab X1 Carbon", ["home_flag": 0x0D61_411F])).bed == 110)
        #expect(controls(report("Bambu Lab X1 Carbon", ["home_flag": 0x0D61_4117])).bed == 120)
        #expect(controls(report("Bambu Lab X1 Carbon", ["home_flag": .null])).bed == 110)
        #expect(controls(report("Bambu Lab X1", ["cfg": "FB299", "aux": "0", "stat": "0", "fun": "1830F9CFB"])).bed == 120)
        #expect(controls(report("Bambu Lab X1", ["cfg": "FB299", "aux": "0", "stat": "0", "fun": "1830F9CFF"])).bed == 110)
        #expect(controls(report("Bambu Lab X1E")).bed == 110)
    }

    /// Upstream asks before the printer changes the mode of its air. Here it has to be in the right one.
    @Test func theChamberIsHeatedOnlyWhereThatIsPossible() throws {
        for model in ["Bambu Lab P1S", "Bambu Lab X1 Carbon", "Bambu Lab A1", "Bambu Lab P2S"] { #expect(refusal(.chamberTemperature(50), report(model)) == "This printer cannot heat its chamber.") }
        let x1e = report("Bambu Lab X1E")
        #expect(controls(x1e).chamber == 60)
        #expect(try message(.chamberTemperature(60), x1e) == .init(command: "set_ctt", values: ["ctt_val": 60]))
        #expect(try message(.chamberTemperature(40), x1e) == .init(command: "set_ctt", values: ["ctt_val": 40]))
        #expect(try message(.chamberTemperature(0), x1e) == .init(command: "set_ctt", values: ["ctt_val": 0]))
        #expect(refusal(.chamberTemperature(61), x1e) == "Choose a temperature from 0 to 60 °C.")
        // The printer would turn the heater off instead.
        #expect(refusal(.chamberTemperature(39), x1e) == "The chamber can be heated to 40 to 60 °C. 0 turns the heater off.")
        #expect(refusal(.chamberTemperature(0.4), x1e) != nil && refusal(.chamberTemperature(.nan), x1e) != nil)

        for model in ["Bambu Lab H2S", "Bambu Lab H2D", "Bambu Lab X2D"] {
            for mode in [0, 2] {
                let other = report(model, ["device": ["airduct": ["modeCur": .number(Double(mode))]]])
                #expect(controls(other).chamber == nil)
                #expect(refusal(.chamberTemperature(50), other) == "The chamber can only be heated while its air is in the heating mode. Choose this mode at the printer.")
            }
            let heating = report(model, ["device": ["airduct": ["modeCur": 1]]])
            #expect(controls(heating).chamber == 65)
            #expect(try message(.chamberTemperature(65), heating) == .init(command: "set_ctt", values: ["ctt_val": 65]))
            #expect(refusal(.chamberTemperature(66), heating) != nil)
        }
    }

    // MARK: Two nozzles

    /// A person sees the left one first. The printer calls it 1, and the right one 0.
    @Test func theLeftNozzleIsTheFirst() throws {
        for model in Self.twoNozzleModels {
            let printer = report(model)
            #expect(state(printer).nozzles == [.init(.init(current: 47, target: 0), kind: "0.6 mm, stainless steel"), .init(.init(current: 245, target: 245), kind: "0.4 mm, hardened steel")], "\(model)")
            // The right one is in use.
            #expect(state(printer).nozzle == .init(current: 245, target: 245))
            for (nozzle, number) in [(0, 1), (1, 0)] {
                #expect(try message(.nozzleTemperature(200, nozzle: nozzle), printer)
                    == .init(command: "set_nozzle_temp", values: ["extruder_index": .number(Double(number)), "target_temp": 200]), "\(model)")
            }
        }
        for (model, wrong) in [("Bambu Lab H2D", 2), ("Bambu Lab H2D", -1), ("Bambu Lab P1S", 1), ("Bambu Lab H2S", 1), ("Bambu Lab P1S", -1)] {
            #expect(refusal(.nozzleTemperature(200, nozzle: wrong), report(model)) == "The printer does not tell about this nozzle.")
            #expect(refusal(.extrude(1, nozzle: wrong), report(model)) == "The printer does not tell about this nozzle.")
        }
        // One that is missing in the report: nobody knows which one is left.
        let one = report("Bambu Lab H2D", ["device": ["extruder": ["info": [["id": 0, "temp": 30]]]]])
        #expect(state(one).nozzles.isEmpty && controls(one).nozzle == nil && controls(one).extruding.isEmpty)
    }

    /// Upstream's order for filament names a nozzle, but always the one in use.
    @Test func filamentOnlyInTheNozzleInUse() throws {
        let warm: JSON = ["device": ["extruder": ["info": [["id": 0, "temp": 200], ["id": 1, "temp": 200]]]]]
        let other = "Filament can only be moved in the nozzle that is in use. Choose the other nozzle at the printer first."
        // Bits 4 to 7.
        for (state, used, number) in [(0x002, 1, 0), (0x112, 0, 1), (0x8112, 0, 1)] {
            let printer = report("Bambu Lab H2D", Self.twoNozzles(state), warm)
            #expect(controls(printer).extruding == [used], "\(state)")
            #expect(try message(.extrude(-10, nozzle: used), printer) == .init(command: "set_extrusion_length", values: ["extruder_index": .number(Double(number)), "length": -10]))
            #expect(refusal(.extrude(-10, nozzle: 1 - used), printer) == other)
        }
        // The one in use is cold, and the warm one is not in use.
        #expect(controls(report("Bambu Lab H2D", Self.twoNozzles(0x112))).extruding.isEmpty)
        // None in use, and one that does not exist.
        for state in [0x0F2, 0x022] {
            let printer = report("Bambu Lab H2D", Self.twoNozzles(state), warm)
            #expect(controls(printer).extruding.isEmpty && controls(printer).nozzle == 350, "\(state)")
            #expect(refusal(.extrude(1, nozzle: 1), printer) == "The printer does not say which nozzle is in use.")
        }
        // A change that waits, goes on or has failed.
        for state in [0x1002, 0x2112, 0x3002] { #expect(refusal(.extrude(1, nozzle: 1), report("Bambu Lab H2D", Self.twoNozzles(state), warm)) == "The printer is busy with another task.") }
    }

    // MARK: Fans, light, speed

    @Test func fans() throws {
        let p1s = report("Bambu Lab P1S"), h2s = report("Bambu Lab H2S")
        // P and S of upstream's `command_control_fan`: 1 part, 2 beside the plate, 3 chamber.
        for (fan, number) in [(PrinterFan.part, 1), (.auxiliary, 2), (.chamber, 3)] {
            #expect(try message(.fan(fan, 0.7), p1s) == .gcode("M106 P\(number) S178 \n"))
            #expect(try message(.fan(fan, 0.7), h2s) == .init(command: "set_fan", values: ["fan_index": .number(Double(number)), "speed": 70]))
        }
        #expect(try message(.fan(.part, 1), p1s) == .gcode("M106 P1 S255 \n") && message(.fan(.part, 0), p1s) == .gcode("M106 P1 S0 \n"))
        for wrong in [-0.1, 1.1, 50, .infinity, .nan] { #expect(refusal(.fan(.part, wrong), p1s) == "Choose a speed from 0 to 100 %.") }
        for fan in [PrinterFan.auxiliary, .chamber] { #expect(refusal(.fan(fan, 1), report("Bambu Lab A1")) == "This printer does not have this fan.") }
        // In the heating mode the printer needs the other two for itself.
        let heating = report("Bambu Lab H2S", ["device": ["airduct": ["modeCur": 1]]])
        #expect(controls(heating).fans == [.part] && state(heating).fans.count == 3)
        #expect(refusal(.fan(.chamber, 1), heating) == "The printer sets this fan by itself at the moment.")
        // A mode that is not in the list.
        #expect(controls(report("Bambu Lab H2S", ["device": ["airduct": ["modeCur": 7]]])).fans.isEmpty)
        // What is switched off in a mode counts more than what can be set in it.
        #expect(controls(report("Bambu Lab H2S", ["device": ["airduct": ["modeList": [["ctrl": [16, 32], "modeId": 0, "off": [32]]]]]])).fans == [.part])
        // Not built in.
        #expect(controls(report("Bambu Lab P1P", ["aux_part_fan": false])).fans == [.part, .chamber])
        #expect(controls(report("Bambu Lab P1P", ["support_chamber_fan": false])).fans == [.part, .auxiliary])
        // One number for all three, which upstream prefers.
        #expect(state(report("Bambu Lab P1S", ["fan_gear": 0x66_00FF])).fans == [.part: 1, .auxiliary: 0, .chamber: 0.4])
    }

    @Test func light() throws {
        func order(_ name: String, _ mode: String) -> BambuMessage {
            .init(section: "system", command: "ledctrl", values: ["led_node": .text(name), "led_mode": .text(mode), "led_on_time": 500, "led_off_time": 500,
                                                                  "loop_times": 1, "interval_time": 1000])
        }
        #expect(try message(.light(true), report("Bambu Lab A1")) == order("chamber_light", "on"))
        #expect(try message(.light(false), report("Bambu Lab H2S")) == order("chamber_light", "off"))
        let two: JSON = ["lights_report": [["node": "chamber_light", "mode": "on"], ["node": "chamber_light2", "mode": "on"]]]
        #expect(try BambuControls(report("Bambu Lab H2S", two)).messages(for: .light(false)) == [order("chamber_light", "off"), order("chamber_light2", "off")])
        #expect(state(report("Bambu Lab A1", ["lights_report": [["node": "chamber_light", "mode": "off"]]])).isLightOn == false)
        #expect(state(report("Bambu Lab A1", ["lights_report": [["node": "chamber_light", "mode": "flashing"]]])).isLightOn == true)
        #expect(state(report("Bambu Lab H2S", ["cfg": "3C5FDA19"])).isLightOn == false)
        #expect(!controls(report("Bambu Lab A1", ["lights_report": []])).hasLight)
    }

    @Test func speedOnlyDuringAPrint() throws {
        for (state, isPrinting) in [("IDLE", false), ("FINISH", false), ("FAILED", false), ("PREPARE", false), ("RUNNING", true), ("PAUSE", true)] {
            for model in ["Bambu Lab P1S", "Bambu Lab H2S"] {
                let report = report(model, ["gcode_state": .text(state)])
                #expect(controls(report).hasSpeed == isPrinting)
                if isPrinting { #expect(try message(.speed(.ludicrous), report) == .init(command: "print_speed", values: ["param": "4"])) }
                else { #expect(refusal(.speed(.ludicrous), report) == "The printer is not printing.") }
            }
        }
        #expect(state(report("Bambu Lab P1S", ["spd_lvl": 1])).speed == .silent)
        #expect(state(report("Bambu Lab H2S", ["cfg": "3C5FDB99"])).speed == .sport)
        #expect(state(report("Bambu Lab P1S", ["spd_lvl": 9])).speed == nil)
    }

    // MARK: Moving

    @Test func nothingMovesDuringAPrint() {
        let busy = "The printer is busy. Wait until its print is done."
        // Upstream lets people move a paused printer. This is stricter.
        for (state, reason) in [("RUNNING", busy), ("PREPARE", busy), ("SLICING", busy), ("PAUSE", busy), ("DREAMING", "The printer is not ready.")] {
            for model in ["Bambu Lab P1S", "Bambu Lab H2S"] {
                let report = report(model, ["gcode_state": .text(state)])
                #expect(!controls(report).canMove && controls(report).extruding.isEmpty)
                for move in Self.moves { #expect(refusal(move, report) == reason, "\(state)") }
                // Heaters, fans and light go on working.
                #expect(controls(report).nozzle != nil && controls(report).bed != nil && controls(report).hasLight && controls(report).fans.contains(.part))
            }
        }
        for state in ["IDLE", "FINISH", "FAILED"] { #expect(controls(report("Bambu Lab P1S", ["gcode_state": .text(state)])).canMove) }
    }

    @Test func nothingMovesWhileThePrinterDoesSomethingElse() {
        for change in [
            ["stg_cur": 13], ["stg_cur": 1], ["stg_cur": 24], ["stg_cur": .null],
            // 1 filament, 2 the chip of a spool, 4 calibration, 7 cold pull, 16 self check.
            ["ams_status": 0x0102], ["ams_status": 0x0204], ["ams_status": 0x0400], ["ams_status": 0x0700], ["ams_status": 0x1000],
            ["device": ["extruder": ["state": 0x2001]]], ["device": ["extruder": ["state": 0x80001]]],
        ] as [JSON] {
            let report = report("Bambu Lab P1S", change)
            #expect(!controls(report).canMove && controls(report).extruding.isEmpty, "\(change)")
            for move in Self.moves { #expect(refusal(move, report) == "The printer is busy with another task.", "\(change)") }
        }
        for stage in [-1, 0, 255] { #expect(controls(report("Bambu Lab P1S", ["stg_cur": .number(Double(stage))])).canMove) }
        for status in [768, .null] as [JSON] { #expect(controls(report("Bambu Lab P1S", ["ams_status": status])).canMove) }
    }

    /// After a stopped print the printer keeps the name of the last stage.
    @Test func theStageOfAStoppedPrintDoesNotCount() {
        #expect(controls(report("Bambu Lab P1S", ["gcode_state": "RUNNING", "stg_cur": 14], ["gcode_state": "FAILED"])).canMove)
        #expect(controls(report("Bambu Lab P1S", ["gcode_state": "FAILED", "stg_cur": 14])).canMove)
        // Now it does something again.
        #expect(!controls(report("Bambu Lab P1S", ["gcode_state": "FAILED", "stg_cur": 14], ["stg_cur": 13])).canMove)
        #expect(!controls(report("Bambu Lab P1S", ["gcode_state": "FAILED", "stg_cur": 14], ["gcode_state": "IDLE"])).canMove)
        #expect(!controls(report("Bambu Lab P1S", ["gcode_state": "FINISH", "stg_cur": 14])).canMove)
    }

    @Test func movingNeedsHomingFirst() {
        let first = "Home the printer first. Until then it does not know where its nozzle is."
        // Bits 0 to 2 are X, Y and Z.
        for (flag, home) in [(0x0D61_4110, []), (0x0D61_4111, [.x]), (0x0D61_4112, [.y]), (0x0D61_4114, [.z]), (0x0D61_4117, [.x, .y, .z]), (0, [])] as [(Int, Set<PrinterAxis>)] {
            for model in ["Bambu Lab P1S", "Bambu Lab H2S"] {
                let report = report(model, ["home_flag": .number(Double(flag))])
                for axis in PrinterAxis.allCases { #expect(refusal(.move(axis, 1), report) == (home.contains(axis) ? nil : first), "\(flag)") }
                // Homing is how to get there, and filament has nothing to do with it.
                #expect(controls(report).canMove && refusal(.home, report) == nil && refusal(.extrude(1, nozzle: 0), report) == nil)
            }
        }
        // Upstream takes a printer that does not say it for homed.
        #expect(refusal(.move(.z, 1), report("Bambu Lab P1S", ["home_flag": .null])) == first)
    }

    @Test func homing() throws {
        #expect(try message(.home, report("Bambu Lab P1S")) == .gcode("G28 \n"))
        #expect(try message(.home, report("Bambu Lab H2S")) == .init(command: "back_to_center", values: [:]))
        // Newer fields, but not this command.
        #expect(try message(.home, report("Bambu Lab H2S", ["fun": "830F9CFB"])) == .gcode("G28 \n"))
        // The bit counts only with the newer fields.
        #expect(try message(.home, report("Bambu Lab P1S", ["fun": "3EC18FFF9CFF"])) == .gcode("G28 \n"))
    }

    /// Upstream's buttons send 10 or -10, and the sign then depends on the model. What goes to the printer is a coordinate.
    @Test func moreZIsMoreDistanceOnEveryModel() throws {
        /// `BBLPrinterAgent::command_axis_control`.
        func upstream(_ axis: String, button value: Double, isCoreXY: Bool) -> BambuMessage {
            let value = !isCoreXY && axis != "X" ? -value : value
            return .gcode("M211 S \nM211 X1 Y1 Z1\nM1002 push_ref_mode\nG91 \nG1 \(axis)\(String(format: "%.1f", value)) F\(axis == "Z" ? 900 : 3000)\nM1002 pop_ref_mode\nM211 R\n")
        }
        // "Bed down" is 10 on an X1 or P1, where the plate moves away from the nozzle.
        for model in ["Bambu Lab P1S", "Bambu Lab X1 Carbon", "Bambu Lab X1E"] {
            for distance in [10.0, -10] { #expect(try message(.move(.z, distance), report(model)) == upstream("Z", button: distance, isCoreXY: true)) }
        }
        // "Up" is -10 on an A1, where the head moves away from the plate.
        for model in ["Bambu Lab A1", "Bambu Lab A1 mini", "Bambu Lab A2L"] {
            for distance in [10.0, -10] { #expect(try message(.move(.z, distance), report(model)) == upstream("Z", button: -distance, isCoreXY: false)) }
        }
        let gcode = { (axis: PrinterAxis, distance: Double, model: String) in try message(.move(axis, distance), report(model)).values["param"]?.text ?? "" }
        #expect(try gcode(.z, 10, "Bambu Lab A1").contains("G1 Z10.0 F900") && gcode(.z, 10, "Bambu Lab P1S").contains("G1 Z10.0 F900"))
        #expect(try gcode(.x, -2.5, "Bambu Lab A1").contains("G1 X-2.5 F3000") && gcode(.y, 50, "Bambu Lab P1S").contains("G1 Y50.0 F3000"))
        // Newer models: a direction and one of two distances, with the same sign.
        for (distance, direction, mode) in [(10, 1, 1), (-10, -1, 1), (1, 1, 0), (-1, -1, 0)] {
            for (axis, name) in [(PrinterAxis.x, "X"), (.y, "Y"), (.z, "Z")] {
                #expect(try message(.move(axis, Double(distance)), report("Bambu Lab H2S"))
                    == .init(command: "xyz_ctrl", values: ["axis": .text(name), "dir": .number(Double(direction)), "mode": .number(Double(mode))]))
            }
        }
        // An H2D with older firmware has the newer fields, but not this command.
        #expect(try message(.move(.z, 5), report("Bambu Lab H2S", ["fun": "1830F9CFB"])).values["param"]?.text?.contains("G1 Z5.0 F900") == true)
    }

    @Test func oneOrderMovesOnlyALittle() {
        let p1s = report("Bambu Lab P1S"), h2s = report("Bambu Lab H2S")
        for wrong in [0, 0.05, -0.05, 50.1, -51, 1000, .infinity, -.infinity, .nan] {
            for axis in [PrinterAxis.x, .y] { #expect(refusal(.move(axis, wrong), p1s) == "This axis can be moved by 0.1 to 50 mm at a time.") }
        }
        for wrong in [0, 10.1, -11, 50, .nan] { #expect(refusal(.move(.z, wrong), p1s) == "This axis can be moved by 0.1 to 10 mm at a time.") }
        for right in [0.1, -50, 50] { #expect(refusal(.move(.x, right), p1s) == nil) }
        for wrong in [0.5, 5, -50, 50] { #expect(refusal(.move(.x, wrong), h2s) == "This printer can be moved by 1 or 10 mm at a time.") }
        for wrong in [0, 0.5, 2.5, 10.1, 11, -11, .infinity, .nan] {
            #expect(refusal(.extrude(wrong, nozzle: 0), p1s) == "Filament can be moved by 1 to 10 mm at a time, without decimals.")
        }
    }

    @Test func filamentOnlyInAWarmNozzle() throws {
        for model in ["Bambu Lab P1S", "Bambu Lab H2S"] {
            // What counts is how warm it is, not how warm it shall get.
            let heating = report(model, ["nozzle_temper": 169, "nozzle_target_temper": 220])
            #expect(controls(heating).extruding.isEmpty && controls(heating).canMove)
            #expect(refusal(.extrude(10, nozzle: 0), heating) == "The nozzle is too cold to move filament. Heat it to 170 °C or more first.")
            #expect(controls(report(model, ["nozzle_temper": 170, "nozzle_target_temper": 0])).extruding == [0])
        }
        #expect(refusal(.extrude(10, nozzle: 0), report("Bambu Lab P1S", ["nozzle_temper": .null])) != nil)
        // More than 0 pushes, like upstream's button that points down.
        #expect(try message(.extrude(10, nozzle: 0), report("Bambu Lab P1S")) == .gcode("M83 \nG0 E10.0 F900\n"))
        #expect(try message(.extrude(-10, nozzle: 0), report("Bambu Lab P1S")) == .gcode("M83 \nG0 E-10.0 F900\n"))
        #expect(try message(.extrude(10, nozzle: 0), report("Bambu Lab H2S")) == .init(command: "set_extrusion_length", values: ["extruder_index": 0, "length": 10]))
    }

    /// An H2C takes its right nozzle from a rack. Each place names the nozzle that is in it.
    @Test func whichNozzleIsInWhichPlace() {
        let places: JSON = ["device": ["extruder": ["info": [["id": 0, "temp": 30, "hnow": 3], ["id": 1, "temp": 30, "hnow": 1]]],
                                       "nozzle": ["info": [["id": 0, "diameter": .number(0.8), "type": "HS00"], ["id": 1, "diameter": .number(0.6), "type": "HS01"], ["id": 3, "diameter": .number(0.2), "type": "HS05"]]]]]
        #expect(state(report("Bambu Lab H2C", places)).nozzles.map(\.kind) == ["0.6 mm, hardened steel", "0.2 mm, tungsten carbide"])
    }

    @Test func kindsOfNozzles() {
        func kind(_ changes: JSON) -> String? { state(report("Bambu Lab P1S", changes)).nozzles.first?.kind }
        for (type, name) in [("stainless_steel", "0.4 mm, stainless steel"), ("HH00", "0.4 mm, stainless steel"), ("hardened_steel", "0.4 mm, hardened steel"), ("HX01", "0.4 mm, hardened steel"),
                             ("tungsten_carbide", "0.4 mm, tungsten carbide"), ("HS05", "0.4 mm, tungsten carbide"), ("", "0.4 mm"), ("HS99", "0.4 mm")] {
            #expect(kind(["nozzle_type": .text(type)]) == name)
        }
        #expect(kind(["nozzle_diameter": .null]) == nil && kind(["nozzle_diameter": .number(0.6000000238)]) == "0.6 mm, stainless steel")
    }

    /// Messages of a P1S with one field each. What is missing stays as it was.
    @Test func changesInPieces() {
        var report = report("Bambu Lab P1S")
        func after(_ change: JSON) -> PrinterControls {
            take(change, &report)
            return controls(report)
        }
        let all = controls(report)
        #expect(after(["nozzle_temper": 100]).extruding.isEmpty && controls(report).canMove)
        #expect(!after(["stg_cur": 2]).canMove)
        #expect(after(["gcode_state": "RUNNING"]).hasSpeed)
        #expect(after(["spd_lvl": 3]).hasSpeed && state(report).speed == .sport)
        #expect(!after(["stg_cur": 0]).canMove)
        #expect(after(["gcode_state": "FINISH"]).canMove)
        #expect(after(["cooling_fan_speed": "15"]).fans == all.fans && state(report).fans == [.part: 1, .auxiliary: 0, .chamber: 1])
        #expect(after(["nozzle_temper": 170]) == all)
    }
}
