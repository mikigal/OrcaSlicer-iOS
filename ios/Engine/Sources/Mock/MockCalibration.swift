import Foundation
import simd

/// The calibrations of MockEngine's printers, as the core returned them to ios/scripts/core/record_fixture.py. What follows the chosen
/// values is calculated here, by the rules of ios/Core/src/calibration.cpp. Boxes stand for the models.
struct MockCalibration: Decodable, Sendable {
    struct Object: Decodable, Sendable {
        let name: String
        let size: [Double]
        let position: [Double]
    }

    let calibration: Calibration
    /// For the usual values. Nil when the printer cannot do it.
    let info: CalibrationInfo?
    let objects: [Object]?

    private static let bundled = Result {
        guard let url = MockFixtures.url("mock-calibrations.json") else { throw CocoaError(.fileNoSuchFile) }
        return try JSONDecoder().decode([String: [MockCalibration]].self, from: Data(contentsOf: url))
    }

    static func recorded(for printer: String) throws(EngineError) -> [MockCalibration] {
        do {
            return try bundled.get()[printer] ?? []
        } catch {
            throw EngineError(.presetError, "The mock calibrations are missing or damaged: \(error)")
        }
    }
}

/// The settings of the selected presets that matter here.
struct MockCalibrationPresets {
    let printer: [String: SettingValue]
    let filament: [String: SettingValue]
    let plate: BuildPlate

    func number(_ key: String, in settings: KeyPath<Self, [String: SettingValue]>) -> Double {
        self[keyPath: settings][key]?.texts.first.flatMap(Double.init) ?? 0
    }
}

// MARK: What there is to choose

extension Calibration {
    /// With what the filament and the extruder usually need. The recording has that of the printer's first filament.
    func adjusted(to presets: MockCalibrationPresets) -> Calibration {
        var fields = fields
        func choose(_ value: String, in key: String, adding values: CalibrationValues = [:]) {
            guard let index = fields.firstIndex(where: { $0.key == key }), var choices = fields[index].choices else { return }
            if !values.isEmpty, let choice = choices.firstIndex(where: { $0.value == value }) { choices[choice] = choices[choice].with(values) }
            fields[index] = fields[index].with(value: .text(value), choices: choices)
            for (key, value) in choices.first(where: { $0.value == value })?.values ?? [:] {
                if let other = fields.firstIndex(where: { $0.key == key }) { fields[other] = fields[other].with(value: value) }
            }
        }
        if kind == .temperature {
            let type = presets.filament["filament_type"]?.texts.first ?? ""
            let ids = ["PLA": "pla", "ABS": "abs", "ASA": "abs", "PETG": "petg", "PCTG": "pctg", "PA-CF": "paCf", "PET-CF": "petCf"]
            let high = Int(presets.number("nozzle_temperature_range_high", in: \.filament)) / 5 * 5
            let low = (Int(presets.number("nozzle_temperature_range_low", in: \.filament)) + 4) / 5 * 5
            let usable = high <= 500 && low >= 155 && high >= low + 5
            choose("custom", in: "material", adding: ["start": .text(String(usable ? high : 230)), "end": .text(String(usable ? low : 190))])
            choose(ids[type] ?? (type.hasPrefix("TPU") ? "tpu" : "custom"), in: "material")
        }
        if [.pressureAdvanceTower, .pressureAdvanceLine, .pressureAdvancePattern].contains(kind) {
            choose(presets.printer["extruder_type"]?.texts.first == "Bowden" ? "bowden" : "direct", in: "extruderType")
        }
        return Calibration(kind: kind, name: name, group: group, guide: guide, problem: problem, notes: notes, fields: fields)
    }
}

extension CalibrationField {
    func with(value: SettingValue?, choices: [Choice]? = nil, min: Double? = nil, max: Double? = nil, step: Double? = nil) -> CalibrationField {
        CalibrationField(key: key, label: label, type: type, value: value, unit: unit, min: min ?? self.min, max: max ?? self.max,
                         step: step ?? self.step, note: note, choices: choices ?? self.choices)
    }
}

extension CalibrationField.Choice {
    func with(_ values: CalibrationValues) -> Self { Self(value: value, label: label, values: values) }
}

// MARK: Checking

/// Values of a person, over the usual ones.
struct MockCalibrationValues {
    private(set) var all: CalibrationValues = [:]
    private(set) var numbers: [String: Double] = [:]
    /// About a single field.
    private(set) var problem: String?
    /// Whether all numbers are numbers.
    private(set) var isReadable = true

    init(_ fields: [CalibrationField], given: CalibrationValues, allNeeded: Bool = false) throws(EngineError) {
        for key in given.keys.sorted() where !fields.contains(where: { $0.key == key }) {
            throw EngineError(.invalidArgument, "This calibration has no value \"\(key)\".", settingKey: key)
        }
        var usual = fields.reduce(into: CalibrationValues()) { $0[$1.key] = $1.value }
        for field in fields {
            guard let value = given[field.key] ?? usual[field.key] else {
                if allNeeded { refuse("\(field.label): enter a value.") }
                continue
            }
            switch (field.type, value) {
            case (.numbers, .list), (.number, .text), (.toggle, .text), (.choice, .text): break
            default:
                throw EngineError(.invalidArgument, "The value \"\(field.key)\" needs \(field.type == .numbers ? "an array of texts." : "a text.")",
                                  settingKey: field.key)
            }
            all[field.key] = value
            if field.type == .toggle, value != .text("0"), value != .text("1") {
                throw EngineError(.invalidArgument, "The value \"\(field.key)\" is neither 0 nor 1.", settingKey: field.key)
            }
            if field.type == .choice {
                if let choice = field.choices?.first(where: { .text($0.value) == value }) {
                    usual.merge(choice.values ?? [:]) { $1 }
                } else {
                    refuse("\(field.label): there is no choice \"\(value.texts[0])\".")
                }
            }
            if field.type == .number {
                if let number = Self.number(value.texts[0]) { set(field.key, number) } else { isReadable = false }
            }
        }
    }

    private mutating func refuse(_ text: String) {
        isReadable = false
        problem = problem ?? text
    }

    static func number(_ text: String) -> Double? {
        text.count <= 30 && text.wholeMatch(of: /[+-]?([0-9]+\.?[0-9]*|\.[0-9]+)/) != nil ? Double(text) : nil
    }

    static func text(_ number: Double) -> String {
        let rounded = (number * 1e6).rounded() / 1e6 + 0
        return rounded == rounded.rounded() ? String(Int(rounded)) : String(rounded)
    }

    mutating func set(_ key: String, _ value: Double) {
        numbers[key] = value
        all[key] = .text(Self.text(value))
    }

    /// 0 for one that cannot be read.
    subscript(key: String) -> Double { numbers[key] ?? 0 }
    func text(_ key: String) -> String { all[key]?.texts.first ?? "" }
    func isOn(_ key: String) -> Bool { text(key) == "1" }
}

extension MockCalibration {
    private static let wrongRange = "Please input valid values:\nstart > 0\nstep >= 0\nend > start + step"

    /// As the core, but for a VFA test that is too fast for the filament.
    func check(_ given: CalibrationValues, _ presets: MockCalibrationPresets) throws(EngineError) -> (values: MockCalibrationValues, check: CalibrationCheck) {
        let fields = calibration.adjusted(to: presets).fields
        if let problem = calibration.problem {
            return (try MockCalibrationValues(fields, given: [:]), CalibrationCheck(values: given, problem: problem, notes: []))
        }
        var values = try MockCalibrationValues(fields, given: given), problem = values.problem, notes: [String] = []
        func refuse(_ wrong: Bool, _ text: String) { if wrong { problem = problem ?? text } }
        let isReadable = values.isReadable, start = values["start"], end = values["end"], step = values["step"]
        func refuseManySteps() { refuse(isReadable && (end - start) / step > 10000, "These are too many steps. Use a larger step.") }

        switch calibration.kind {
        case .temperature:
            if isReadable {
                for key in ["start", "end"] { values.set(key, min(max((values[key] / 5).rounded(.down) * 5, 155), 500)) }
            }
            refuse(!isReadable || values["end"] > values["start"] - 5, "Please input valid values:\nStart temp: <= 500\nEnd temp: >= 155\nStart temp >= End temp + 5")
            let low = presets.number("nozzle_temperature_range_low", in: \.filament), high = presets.number("nozzle_temperature_range_high", in: \.filament)
            if low < high, values["start"] > high || values["end"] < low {
                notes.append("The preset of this filament recommends \(Int(low)) to \(Int(high)) °C. "
                             + "Make sure that the filament and the printer can take the other temperatures of this test.")
            }
        case .maxFlowrate, .retraction:
            refuse(!isReadable || (calibration.kind == .maxFlowrate ? start <= 0 : start < 0) || step <= 0 || end < start + step, Self.wrongRange)
            refuseManySteps()
        case .pressureAdvanceTower, .pressureAdvanceLine, .pressureAdvancePattern:
            refuse(!isReadable || start < 0 || step < 0.001 || end < start + step,
                   "Please input valid values:\nStart PA: >= 0.0\nEnd PA: > Start PA\nPA step: >= 0.001")
            refuseManySteps()
            if calibration.kind == .pressureAdvanceLine, problem == nil {
                let lines = Self.steps(values), room = Self.linesOnPlate(presets.plate)
                if lines > room {
                    notes.append("Only \(room) of the \(lines) lines fit on the plate. The last one has a pressure advance of "
                                 + "\(MockCalibrationValues.text(start + Double(room - 1) * step)).")
                }
            }
            if calibration.kind == .pressureAdvancePattern, problem == nil {
                let lists = ["accelerations", "speeds"].map { key in
                    values.all[key]?.texts.map { text in MockCalibrationValues.number(text).flatMap { $0 >= 1 && $0 == $0.rounded() ? $0 : nil } } ?? []
                }
                refuse(lists.joined().contains { $0 == nil }, "Accelerations and speeds are whole numbers above 0.")
                let accelerations = lists[0].compactMap(\.self), speeds = lists[1].compactMap(\.self)
                refuse(!accelerations.isEmpty && !speeds.isEmpty && accelerations.min()! <= speeds.max()!,
                       "Acceleration values must be greater than speed values.\nPlease verify the inputs.")
            }
        case .flowRatio: break
        case .cornering:
            let isDeviation = info?.data["junctionDeviation"] == .flag(true), most = isDeviation ? 0.3 : 100, risky = isDeviation ? 0.25 : 20
            refuse(!isReadable || start < 0 || end > most || start >= end, String(format: "Please input valid values:\n(0 <= Cornering <= %.3f)", most))
            if end > risky { notes.append(String(format: "NOTE: High values may cause Layer shift (>%.3f)", risky)) }
        case .inputShapingFrequency:
            let axes = calibration.fields.contains { $0.key == "startY" } ? ["X", "Y"] : ["X"]
            refuse(!isReadable || axes.contains { values["start" + $0] < 0 || values["end" + $0] > 500 || values["start" + $0] >= values["end" + $0] },
                   "Please input valid values:\n(0 < FreqStart < FreqEnd < 500)")
            refuse(!(0..<1).contains(values["damping"]), "Please input a valid damping factor (0 < Damping/zeta factor <= 1)")
        case .inputShapingDamping:
            refuse(!isReadable || ["frequencyX", "frequencyY"].contains { !(0...500).contains(values[$0]) }, "Please input valid values:\n(0 < Freq < 500)")
            refuse(start < 0 || end > 1 || start >= end, "Please input a valid damping factor (0 <= DampingStart < DampingEnd <= 1)")
        case .vfa:
            refuse(!isReadable || start <= 10 || step <= 0 || end < start + step, "Please input valid values:\nstart > 10\nstep >= 0\nend > start + step")
            refuseManySteps()
        }
        return (values, CalibrationCheck(values: values.all, problem: problem, notes: problem == nil ? notes : []))
    }

    private static func steps(_ values: MockCalibrationValues) -> Int {
        Int(((values["end"] - values["start"]) / values["step"] - 1e-9).rounded(.up)) + 1
    }

    private static func linesOnPlate(_ plate: BuildPlate) -> Int {
        let (least, most) = plate.bounds
        return Int(((most.y - least.y) / (plate.shape.count > 4 ? 1.41421 : 1) - 10) / 3.5)
    }
}

// MARK: Making and reading

extension CalibrationInfo.Settings {
    subscript(kind: PresetKind) -> [String: SettingValue] { kind == .printer ? printer : kind == .filament ? filament : process }
}

extension MockCalibration {
    private static let blocks: [String: [Double]] = [
        "pass1": [-20, -15, -10, -5, 0, 5, 10, 15, 20],
        "pass2": [-9, -8, -7, -6, -5, -4, -3, -2, -1, 0],
        "yolo": [-0.05, -0.04, -0.03, -0.02, -0.01, 0, 0.01, 0.02, 0.03, 0.04, 0.05],
        "yoloFine": [-0.04, -0.035, -0.03, -0.025, -0.02, -0.015, -0.01, -0.005, 0, 0.005, 0.01, 0.015, 0.02, 0.025, 0.03, 0.035],
    ]
    private static let names = [
        "pass1": "Flowrate Test - Pass1", "pass2": "Flowrate Test - Pass2", "yolo": "Orca YOLO Flow Calibration",
        "yoloFine": "Orca YOLO Flow Calibration - Perfectionist version",
    ]

    /// What the project tests, and its objects.
    func make(_ values: MockCalibrationValues, _ presets: MockCalibrationPresets, _ selection: PresetSelection) throws(EngineError) -> (CalibrationInfo, [Object]) {
        guard let info, let objects, let model = objects.first else { throw EngineError(.unsupported, calibration.problem ?? "") }
        let start = values["start"], end = values["end"], step = values["step"]
        var height = model.size[2], name = info.name, made = objects, linear = false, filament = info.settings.filament
        var fields = info.reading.fields
        func limit(_ min: Double, _ max: Double, step: Double? = nil) { fields = fields.map { $0.with(value: nil, min: min, max: max, step: step) } }

        switch calibration.kind {
        case .temperature:
            height = ((start - end) / 5 + 1) * 10
            limit(end, start, step: 5)
            for key in ["nozzle_temperature", "nozzle_temperature_initial_layer"] {
                filament[key] = filament[key].map { .list($0.texts.map { _ in MockCalibrationValues.text(start) }) }
            }
        case .maxFlowrate: height = (end - start + 1) / step
        case .pressureAdvanceTower: height = Double(Self.steps(values))
        case .pressureAdvanceLine: limit(start, start + Double(min(Self.steps(values), Self.linesOnPlate(presets.plate)) - 1) * step, step: step)
        case .pressureAdvancePattern:
            limit(start, start + Double(Self.steps(values) - 1) * step, step: step)
            let usual = model.name.split(separator: "_").suffix(2).map(String.init) // the name has the speed and the acceleration
            let lists = zip(["speeds", "accelerations"], usual).map { key, usual in values.all[key]?.texts.isEmpty == false ? values.all[key]!.texts : [usual] }
            let names = lists[1].flatMap { acceleration in lists[0].map { "pa_pattern_\($0)_\(acceleration)" } }
            made = names.enumerated().map { index, name in
                let place = [Double(index % 10 - 5) * 10, Double(index / 10 - 5) * 10]
                return Object(name: name, size: model.size, position: [presets.plate.middle.x + place[0], presets.plate.middle.y + place[1], 0])
            }
        case .flowRatio:
            let type = values.text("type"), blocks = Self.blocks[type] ?? []
            (name, linear) = (Self.names[type] ?? name, type.hasPrefix("yolo"))
            fields = fields.map { field in
                field.with(value: nil, choices: blocks.map {
                    .init(value: MockCalibrationValues.text($0), label: ($0 > 0 ? "+" : "") + MockCalibrationValues.text($0), values: nil)
                })
            }
            let size = [linear ? 30 : 40, 30, model.size[2]]
            made = blocks.enumerated().map { index, change in
                let place = [Double(index % 4) * (size[0] + 1) - 61.5, Double(index / 4) * 31 - 46.5] // around the middle of the plate
                let text = MockCalibrationValues.text(change).replacing("-", with: "m")
                return Object(name: "flowrate_" + text, size: size, position: [presets.plate.middle.x + place[0], presets.plate.middle.y + place[1], 0])
            }
        case .retraction: height = 1.4 + (end - start) / step
        case .vfa:
            let usual = calibration.fields.reduce(into: [:]) { $0[$1.key] = $1.value?.texts.first.flatMap(Double.init) }
            let blocks = (usual["end"]! - usual["start"]!) / usual["step"]! + 1
            height *= ((end - start) / step + 1).rounded(.down) / blocks
            limit(start, end, step: step)
        case .cornering, .inputShapingFrequency, .inputShapingDamping: break
        }
        if made.count == 1 {
            made = [Object(name: made[0].name, size: [model.size[0], model.size[1], height], position: [presets.plate.middle.x, presets.plate.middle.y, 0])]
        }
        // The fields for a height were recorded for the usual one.
        fields = fields.map { $0.key.hasPrefix("height") ? $0.with(value: nil, max: (height * 100).rounded(.down) / 100) : $0 }

        var data = info.data
        for (key, value) in ["height": height, "start": values.numbers["start"] ?? values["damping"], "end": end, "step": step,
                             "startX": values.numbers["startX"] ?? values["frequencyX"], "endX": values["endX"],
                             "startY": values.numbers["startY"] ?? values.numbers["frequencyY"] ?? values.numbers["startX"] ?? values["frequencyX"],
                             "endY": values.numbers["endY"] ?? values["endX"],
                             "flowRatio": presets.number("filament_flow_ratio", in: \.filament)] { data[key] = .number(value) }
        data["linear"] = .flag(linear)
        return (CalibrationInfo(kind: info.kind, name: name, values: values.all, printer: selection.printer, filament: selection.filaments[0],
                                process: selection.process, settings: .init(printer: info.settings.printer, filament: filament, process: info.settings.process),
                                problem: nil, reading: .init(text: info.reading.text, fields: fields), data: data), made)
    }
}

extension CalibrationInfo {
    private func number(_ key: String) throws(EngineError) -> Double {
        guard case .number(let number)? = data[key] else {
            throw EngineError(.invalidArgument, "This is not what sc_project_calibration_json() told about a calibration.")
        }
        return number
    }

    func with(problem: String?) -> CalibrationInfo {
        CalibrationInfo(kind: kind, name: name, values: values, printer: printer, filament: filament, process: process, settings: settings,
                        problem: problem, reading: reading, data: data)
    }

    /// A setting and its new value. Of a list, usually only the value for the printed nozzle changes, which is the first one here.
    struct Change {
        enum Places { case first, all, even }

        let kind: PresetKind
        let key: String
        let value: String
        /// Of the values in a list.
        var which = Places.first
        /// Not for a preset that has a value above 0 already.
        var onlyWithoutValue = false
    }

    func preset(_ kind: PresetKind) -> String { kind == .printer ? printer : kind == .filament ? filament : process }

    func changes(for given: CalibrationValues) throws(EngineError) -> [Change] {
        let found = try MockCalibrationValues(reading.fields, given: given, allNeeded: true)
        if let problem = found.problem { throw EngineError(.validationError, problem) }
        for field in reading.fields where field.type == .number {
            guard let value = found.numbers[field.key], value >= (field.min ?? 0) - 1e-6, value <= (field.max ?? 0) + 1e-6 else {
                let limits = "\(MockCalibrationValues.text(field.min ?? 0)) to \(MockCalibrationValues.text(field.max ?? 0))"
                throw EngineError(.validationError, "\(field.label): use \(limits)\(field.unit.map { " " + $0 } ?? "").")
            }
        }
        let total = try number("height"), step = try number("step")
        func at(_ key: String, _ start: String, _ end: String, step: Double = 0) throws(EngineError) -> Double {
            let from = try number(start), to = try number(end), part = total > 0 ? min(max(found[key] / total, 0), 1) : 0
            guard step > 0 else { return from + (to - from) * part }
            let count = Int((abs(to - from) / step).rounded()) + 1
            return from + step * Double(min(count - 1, Int(part * Double(count))))
        }
        func text(_ value: Double, _ digits: Double = 1e6) -> String { MockCalibrationValues.text((value * digits).rounded() / digits) }

        switch kind {
        case .temperature: return [Change(kind: .filament, key: "nozzle_temperature", value: text(found["temperature"], 1))]
        case .maxFlowrate: return [Change(kind: .filament, key: "filament_max_volumetric_speed", value: text(try number("start") + found["height"] * step, 100))]
        case .pressureAdvanceTower, .pressureAdvanceLine, .pressureAdvancePattern:
            let value = kind == .pressureAdvanceTower ? try at("height", "start", "end", step: step) : found["value"]
            return [Change(kind: .filament, key: "enable_pressure_advance", value: "1"), Change(kind: .filament, key: "pressure_advance", value: text(value))]
        case .flowRatio:
            let before = try number("flowRatio"), change = MockCalibrationValues.number(found.text("block")) ?? 0
            let value = data["linear"] == .flag(true) ? before + change : before * (100 + change) / 100
            return [Change(kind: .filament, key: "filament_flow_ratio", value: text(value, 10000))]
        case .retraction:
            return [Change(kind: .filament, key: "filament_retraction_length", value: text(try number("start") + max(0, found["height"] - 0.4).rounded(.down) * step))]
        case .cornering:
            if data["junctionDeviation"] == .flag(true) {
                return [Change(kind: .printer, key: "machine_max_junction_deviation", value: text(try at("height", "start", "end"), 1000), which: .all)]
            }
            let jerk = text(try at("height", "start", "end"), 100)
            return ["machine_max_jerk_x", "machine_max_jerk_y"].map { Change(kind: .printer, key: $0, value: jerk, which: .even) }
                + (data["klipper"] == .flag(true) ? [Change(kind: .process, key: "default_jerk", value: jerk, which: .all, onlyWithoutValue: true)] : [])
        case .inputShapingFrequency, .inputShapingDamping:
            let other = found.numbers["heightY"] == nil ? "heightX" : "heightY", isFrequency = kind == .inputShapingFrequency
            var all = [Change(kind: .printer, key: "input_shaping_emit", value: "1"),
                       Change(kind: .printer, key: "input_shaping_type", value: values["shaper"]?.texts.first ?? ""),
                       Change(kind: .printer, key: "input_shaping_freq_x", value: text(isFrequency ? try at("heightX", "startX", "endX") : try number("startX"), 10)),
                       Change(kind: .printer, key: "input_shaping_freq_y", value: text(isFrequency ? try at(other, "startY", "endY") : try number("startY"), 10))]
            if !isFrequency {
                all.append(Change(kind: .printer, key: "input_shaping_damp_x", value: text(try at("heightX", "start", "end"), 1000)))
                all.append(Change(kind: .printer, key: "input_shaping_damp_y", value: text(try at(other, "start", "end"), 1000)))
            }
            return all
        case .vfa:
            guard found["from"] <= found["to"] else { throw EngineError(.validationError, "The first speed with lines is above the last one.") }
            return [Change(kind: .printer, key: "resonance_avoidance", value: "1"),
                    Change(kind: .printer, key: "min_resonance_avoidance_speed", value: text(found["from"])),
                    Change(kind: .printer, key: "max_resonance_avoidance_speed", value: text(found["to"]))]
        }
    }
}

extension CalibrationResult {
    init(_ change: CalibrationInfo.Change, preset: String, before: SettingValue) {
        kind = change.kind
        self.preset = preset
        key = change.key
        self.before = before
        switch before {
        case .text: value = .text(change.value)
        case .list(let items):
            value = .list(items.enumerated().map { place, item in
                place == 0 || change.which == .all || change.which == .even && place % 2 == 0 ? change.value : item
            })
        }
    }
}
