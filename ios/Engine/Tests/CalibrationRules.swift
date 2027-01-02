import Foundation
import Testing
@testable import SlicerEngine

/// What the contract promises about calibrations. For MockEngine and the real core. Needs an engine with the X1 Carbon and its usual
/// presets selected, and leaves it that way. What a test does to the G-code is tested in ios/Core/tests.
func checkCalibrationRules(_ engine: any SlicerEngine) async throws {
    let pla = "Bambu PLA Basic @BBL X1C", petg = "Bambu PETG HF @BBL X1C"
    let selection = try await engine.selection()
    func presets() async throws -> [PresetSettings] {
        var all: [PresetSettings] = []
        for kind in PresetKind.allCases { all.append(try await engine.settings(kind, slot: 0)) }
        return all
    }
    func refuses(_ kind: EngineError.Kind, _ text: String = "", at location: SourceLocation = #_sourceLocation, _ call: () async throws -> Void) async {
        await #expect(sourceLocation: location) { try await call() } throws: {
            ($0 as? EngineError)?.kind == kind && (text.isEmpty || ($0 as? EngineError)?.message == text)
        }
    }

    // What there is
    let all = try await engine.calibrations()
    #expect(all.map(\.kind) == Calibration.Kind.allCases)
    #expect(all.filter { $0.problem != nil }.map(\.kind) == [.inputShapingFrequency, .inputShapingDamping]) // as its firmware is Marlin
    for calibration in all {
        let keys = calibration.fields.map(\.key)
        #expect(calibration.fields.isEmpty == (calibration.problem != nil) && Set(keys).count == keys.count, "\(calibration.kind)")
        #expect(calibration.guide.scheme == "https" && !calibration.name.isEmpty)
        for field in calibration.fields {
            let value = try #require(field.value, "\(calibration.kind) \(field.key)")
            if case .list = value { #expect(field.type == .numbers) } else { #expect(field.type != .numbers) }
            #expect((field.type == .choice) == (field.choices != nil))
            if let choices = field.choices { #expect(choices.contains { .text($0.value) == value }) }
            for values in field.choices?.compactMap(\.values) ?? [] { #expect(Set(values.keys).isSubset(of: keys)) }
        }
    }
    func field(_ key: String, _ kind: Calibration.Kind) async throws -> SettingValue? {
        try await engine.calibrations().first { $0.kind == kind }?.fields.first { $0.key == key }?.value
    }
    #expect(try await field("material", .temperature) == .text("pla"))
    #expect(try await field("start", .temperature) == .text("230"))
    try await engine.selectPreset(.filament, slot: 0, name: petg)
    #expect(try await field("material", .temperature) == .text("petg"))
    #expect(try await field("start", .temperature) == .text("250"))
    try await engine.selectPreset(.filament, slot: 0, name: pla)

    // What a person chooses
    func check(_ kind: Calibration.Kind, _ values: CalibrationValues) async throws -> CalibrationCheck { try await engine.checkCalibration(kind, values: values) }
    for calibration in all where calibration.problem == nil {
        let usual = try await check(calibration.kind, [:])
        #expect(usual.problem == nil && usual.values == calibration.fields.reduce(into: [:]) { $0[$1.key] = $1.value }, "\(calibration.kind)")
    }
    #expect(try await check(.inputShapingFrequency, [:]).problem == all.first { $0.kind == .inputShapingFrequency }?.problem)
    let rounded = try await check(.temperature, ["start": .text("238.5"), "end": .text("207")])
    #expect(rounded.problem == nil && rounded.values["start"] == .text("235") && rounded.values["end"] == .text("205"))
    #expect(try await check(.temperature, ["material": .text("abs")]).values["start"] == .text("270"))
    #expect(try await check(.temperature, ["material": .text("abs")]).notes.contains { $0.contains("190 to 240 °C") })
    #expect(try await check(.temperature, ["start": .text("190"), "end": .text("190")]).problem?.contains("Start temp >= End temp + 5") == true)
    #expect(try await check(.retraction, ["step": .text("0")]).problem == "Please input valid values:\nstart > 0\nstep >= 0\nend > start + step")
    #expect(try await check(.retraction, ["step": .text("much")]).problem != nil)
    #expect(try await check(.retraction, ["end": .text("2"), "step": .text("0.0001")]).problem == "These are too many steps. Use a larger step.")
    #expect(try await check(.flowRatio, ["type": .text("pass3")]).problem != nil)
    #expect(try await check(.pressureAdvancePattern, ["accelerations": .list(["100"]), "speeds": .list(["200"])]).problem?.contains("greater than speed") == true)
    #expect(try await check(.pressureAdvancePattern, ["speeds": .list(["fast"])]).problem != nil)
    await refuses(.invalidArgument) { _ = try await check(.temperature, ["begin": .text("230")]) }
    await refuses(.invalidArgument) { _ = try await check(.temperature, ["start": .list(["230"])]) }
    await refuses(.invalidArgument) { _ = try await check(.pressureAdvancePattern, ["speeds": .text("100")]) }
    await refuses(.invalidArgument) { _ = try await check(.temperature, ["scale": .text("yes")]) }

    // Making one. Nothing that is selected changes.
    try await engine.changeSetting("layer_height", to: .text("0.1"), in: .process, slot: 0)
    let before = try await presets()
    let wrong = try await check(.temperature, ["end": .text("300")]).problem!
    await refuses(.validationError, wrong) { _ = try await engine.createCalibration(.temperature, values: ["end": .text("300")]) }
    await refuses(.unsupported, all.first { $0.problem != nil }!.problem!) { _ = try await engine.createCalibration(.inputShapingFrequency, values: [:]) }
    let tower = try await engine.createCalibration(.temperature, values: ["start": .text("220"), "end": .text("200")])
    let blocks = try await engine.createCalibration(.flowRatio, values: [:]), plain = try await engine.createProject()
    let cube = try #require(MockFixtures.modelURL("cube-20mm.stl"))
    try await engine.addFile(cube, to: plain)
    #expect(try await presets() == before)
    #expect(try await engine.selection() == selection)
    let object = try #require(try await engine.objects(in: tower).first)
    #expect(try await engine.objects(in: tower).count == 1 && abs(object.size[2] - 50) < 0.01)
    #expect(try await engine.objects(in: blocks).count == 11)
    let info = try #require(try await engine.calibration(of: tower))
    #expect(info.kind == .temperature && info.printer == selection.printer && info.filament == pla && info.process == selection.process && info.problem == nil)
    #expect(info.values["start"] == .text("220") && info.values["end"] == .text("200") && info.values["scale"] != nil)
    #expect(info.settings.filament["nozzle_temperature"]?.texts.first == "220")
    #expect(info.reading.fields.map(\.key) == ["temperature"] && info.reading.fields[0].value == nil)
    #expect(info.reading.fields[0].min == 200 && info.reading.fields[0].max == 220 && info.reading.fields[0].step == 5)
    #expect(try await engine.plateName(of: tower) == info.name && !info.name.isEmpty)
    #expect(try await engine.calibration(of: plain) == nil)
    await refuses(.invalidArgument) { _ = try await engine.calibration(of: ProjectID(rawValue: 987654)) }

    // Its settings count for this project alone.
    let block = try await engine.objects(in: blocks)[5].id, ordinary = try await engine.objects(in: plain)[0].id
    #expect(try await engine.settings(of: block, part: nil, in: blocks).values["layer_height"] == .text("0.2"))
    #expect(try await engine.settings(of: ordinary, part: nil, in: plain).values["layer_height"] == .text("0.1"))
    #expect(try await engine.slice(blocks) { _ in }.summary.layers == 10)
    #expect(try await engine.slice(plain) { _ in }.summary.layers > 190)
    let vase = try await engine.createCalibration(.maxFlowrate, values: [:])
    #expect(try await engine.plateSettings(of: vase).values["spiral_mode"] == .text("1"))
    #expect(try await engine.plateSettings(of: vase).changed.isEmpty)
    #expect(try await engine.plateSettings(of: plain).values["spiral_mode"] == .text("0"))

    // Nothing else can be in it.
    let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let plainFile = folder.appending(path: "plain.3mf"), file = folder.appending(path: "blocks.3mf")
    try await engine.exportProject(plain, to: plainFile)
    let objects = try await engine.objects(in: tower)
    await refuses(.unsupported, "Nothing can be added to a calibration.") { try await engine.addFile(cube, to: tower) }
    let drawing = folder.appending(path: "drawing.svg")
    try Data("<svg xmlns=\"http://www.w3.org/2000/svg\"><rect width=\"8\" height=\"2\"/></svg>".utf8).write(to: drawing)
    let logo = Emboss(.drawing(try await engine.openDrawing(drawing), width: 8, height: 2), depth: 1)
    await refuses(.unsupported, "Nothing can be added to a calibration.") { _ = try await engine.emboss(logo, on: .newObject, in: tower) }
    await refuses(.unsupported, "Nothing can be added to a calibration.") { _ = try await engine.moveObject(ordinary, from: plain, to: tower) }
    await refuses(.unsupported, "Nothing can be added to a calibration.") { _ = try await engine.copyObject(ordinary, from: plain, to: tower) }
    await refuses(.unsupported, "Objects cannot be taken from a calibration.") { _ = try await engine.moveObject(object.id, from: tower, to: plain) }
    await refuses(.unsupported, "Objects cannot be taken from a calibration.") { _ = try await engine.copyObject(object.id, from: tower, to: plain) }
    await refuses(.unsupported) { _ = try await engine.takeOverPlate(1, of: plainFile, in: tower) }
    await refuses(.unsupported) { try await engine.exportProjects([plain, tower], to: file, pictures: nil) }
    #expect(!FileManager.default.fileExists(atPath: file.path))
    #expect(try await engine.objects(in: tower) == objects)
    #expect(try await engine.objects(in: plain).map(\.id) == [ordinary])
    #expect(try await engine.arrange(nil, in: tower, options: ArrangeOptions()).isEmpty)
    let pattern = try await engine.createCalibration(.pressureAdvancePattern, values: [:])
    await refuses(.unsupported) { _ = try await engine.arrange(nil, in: pattern, options: ArrangeOptions()) }

    // Undo
    let made = try await engine.snapshot(of: tower)
    try await engine.setPlateName("Mine", of: tower)
    try await engine.removeObject(object.id, from: tower)
    #expect(try await engine.calibration(of: tower) == info)
    try await engine.restore(made, in: tower)
    #expect(try await engine.calibration(of: tower) == info)
    #expect(try await engine.plateName(of: tower) == info.name)
    #expect(try await engine.objects(in: tower).count == 1)

    // It is for one filament. More of them can be loaded.
    try await engine.selectPreset(.filament, slot: 1, name: petg)
    #expect(try await engine.calibration(of: tower) == info)
    try await engine.selectPreset(.filament, slot: 0, name: petg)
    let problem = try #require(try await engine.calibration(of: blocks)?.problem)
    #expect(problem.contains(pla))
    await refuses(.presetError, problem) { _ = try await engine.slice(blocks) { _ in } }
    await refuses(.presetError, problem) { try await engine.exportProject(blocks, to: file) }
    #expect(!FileManager.default.fileExists(atPath: file.path))
    try await engine.selectPreset(.filament, slot: 0, name: pla)
    try await engine.removeFilament(slot: 1)
    #expect(try await engine.calibration(of: blocks)?.problem == nil)

    // A file has the settings as changes of the presets, and is no calibration any more.
    try await engine.exportProject(blocks, to: file)
    #expect(try await presets() == before)
    try await engine.applyFileSettings(file)
    let opened = try await engine.createProject()
    try await engine.addFile(file, to: opened)
    #expect(try await engine.calibration(of: opened) == nil)
    #expect(try await engine.objects(in: opened).count == 11)
    let process = try await engine.settings(.process, slot: 0)
    #expect(process.values["layer_height"] == .text("0.2") && process.values["reduce_crossing_wall"] == .text("1"))
    for kind in PresetKind.allCases { try await engine.resetSetting(nil, in: kind, slot: 0) }

    for project in [tower, blocks, plain, vase, pattern, opened] { await engine.destroyProject(project) }
    try await checkCalibrationResultRules(engine, info)
    #expect(try await engine.selection() == selection)
    for settings in try await presets() { #expect(settings.changed.isEmpty) }
}

/// What a person found, with a description of a temperature tower from 220 to 200 °C whose project is gone.
private func checkCalibrationResultRules(_ engine: any SlicerEngine, _ info: CalibrationInfo) async throws {
    func refuses(_ kind: EngineError.Kind, at location: SourceLocation = #_sourceLocation, _ reading: CalibrationValues, _ info: CalibrationInfo) async {
        await #expect(sourceLocation: location) { _ = try await engine.calibrationResult(info, reading: reading) } throws: { ($0 as? EngineError)?.kind == kind }
    }
    let kept = try JSONDecoder().decode(CalibrationInfo.self, from: JSONEncoder().encode(info))
    #expect(kept == info)
    let found = try await engine.calibrationResult(kept, reading: ["temperature": .text("205")]), result = try #require(found.first)
    let now = try await engine.settings(.filament, slot: 0)
    #expect(found.count == 1 && result.kind == .filament && result.preset == info.filament && result.key == "nozzle_temperature")
    #expect(result.before == now.values["nozzle_temperature"] && result.value.texts.first == "205" && result.value.texts.count == result.before.texts.count)
    #expect(try await engine.settings(.filament, slot: 0) == now)
    try await engine.changeSetting(result.key, to: result.value, in: result.kind, slot: 0)
    #expect(try await engine.settings(.filament, slot: 0).values[result.key] == result.value)
    #expect(try await engine.calibrationResult(kept, reading: ["temperature": .text("200")]).first?.before == result.value)
    try await engine.resetSetting(nil, in: .filament, slot: 0)

    await refuses(.validationError, [:], info)
    await refuses(.validationError, ["temperature": .text("195")], info)
    await refuses(.validationError, ["temperature": .text("225")], info)
    await refuses(.validationError, ["temperature": .text("hot")], info)
    await refuses(.invalidArgument, ["height": .text("10")], info)
    let gone = CalibrationInfo(kind: info.kind, name: info.name, values: info.values, printer: info.printer, filament: "Nobody's PLA", process: info.process,
                               settings: info.settings, problem: nil, reading: info.reading, data: info.data)
    await refuses(.presetError, ["temperature": .text("205")], gone)
}

/// With a printer that knows input shaping. Leaves the X1 Carbon selected.
func checkInputShapingRules(_ engine: any SlicerEngine) async throws {
    let old = try await engine.selection()
    try await engine.installVendor(id: "Prusa")
    try await engine.selectPreset(.printer, slot: 0, name: "Prusa MK4 0.4 nozzle")
    #expect(try await engine.calibrations().allSatisfy { $0.problem == nil && !$0.fields.isEmpty })
    let values: CalibrationValues = ["startX": .text("20"), "endX": .text("80"), "startY": .text("30"), "endY": .text("60")]
    let project = try await engine.createCalibration(.inputShapingFrequency, values: values), info = try #require(try await engine.calibration(of: project))
    #expect(info.reading.fields.map(\.key) == ["heightX", "heightY"])
    let found = try await engine.calibrationResult(info, reading: ["heightX": .text("30"), "heightY": .text("20")])
    let shaper = try #require(info.values["shaper"])
    #expect(found.allSatisfy { $0.kind == .printer && $0.preset == "Prusa MK4 0.4 nozzle" })
    #expect(found.map(\.key) == ["input_shaping_emit", "input_shaping_type", "input_shaping_freq_x", "input_shaping_freq_y"])
    #expect(found.map(\.value) == [.text("1"), shaper, .text("50"), .text("40")])
    await engine.destroyProject(project)
    try await engine.selectPreset(.printer, slot: 0, name: old.printer)
    try await engine.selectPreset(.filament, slot: 0, name: old.filaments[0])
    try await engine.selectPreset(.process, slot: 0, name: old.process)
    #expect(try await engine.selection() == old)
}

/// What an engine makes of these values and readings. The mock calculates it on its own, so LiveEngineTests compares it with the core.
struct CalibrationOutcome: Equatable {
    let kind: Calibration.Kind
    let check: CalibrationCheck
    let name: String
    let objects: [String]
    let fields: [CalibrationField]
    let results: [CalibrationResult]

    private static func texts(_ values: [String: String]) -> CalibrationValues { values.mapValues { .text($0) } }

    static func all(_ engine: any SlicerEngine) async throws -> [CalibrationOutcome] {
        let cases: [(Calibration.Kind, CalibrationValues, [String: String])] = [
            (.temperature, texts(["start": "250", "end": "215"]), ["temperature": "225"]),
            (.temperature, texts(["material": "petg"]), ["temperature": "230"]),
            (.maxFlowrate, [:], ["height": "13.3"]),
            (.maxFlowrate, texts(["start": "10", "end": "30", "step": "1"]), ["height": "21"]),
            (.pressureAdvanceTower, [:], ["height": "17.5"]),
            (.pressureAdvanceTower, texts(["extruderType": "bowden"]), ["height": "0"]),
            (.pressureAdvanceTower, texts(["end": "0.05", "step": "0.005"]), ["height": "11"]),
            (.pressureAdvanceLine, [:], ["value": "0.034"]),
            (.pressureAdvanceLine, texts(["end": "1"]), ["value": "0.05"]),
            (.pressureAdvancePattern, [:], ["value": "0.025"]),
            (.pressureAdvancePattern, ["accelerations": .list(["2000", "4000"]), "speeds": .list(["100", "200"])], ["value": "0.03"]),
            (.flowRatio, [:], ["block": "-0.02"]),
            (.flowRatio, texts(["type": "pass1"]), ["block": "5"]),
            (.flowRatio, texts(["type": "pass2"]), ["block": "-3"]),
            (.flowRatio, texts(["type": "yoloFine"]), ["block": "0.015"]),
            (.retraction, [:], ["height": "7.9"]),
            (.retraction, texts(["start": "0.5", "end": "1.5", "step": "0.2"]), ["height": "0.3"]),
            (.cornering, [:], ["height": "31"]),
            (.cornering, texts(["start": "5", "end": "25"]), ["height": "60"]),
            (.vfa, texts(["end": "120"]), ["from": "60", "to": "80"]),
        ]
        var all: [CalibrationOutcome] = []
        for (kind, values, reading) in cases {
            let check = try await engine.checkCalibration(kind, values: values), project = try await engine.createCalibration(kind, values: values)
            let info = try #require(try await engine.calibration(of: project))
            let objects = try await engine.objects(in: project).map { object in
                "\(object.name) " + object.size.map { String(format: "%.2f", $0) }.joined(separator: " x ")
            }.sorted()
            all.append(CalibrationOutcome(kind: kind, check: check, name: info.name, objects: objects, fields: info.reading.fields,
                                          results: try await engine.calibrationResult(info, reading: texts(reading))))
            await engine.destroyProject(project)
        }
        return all
    }
}
