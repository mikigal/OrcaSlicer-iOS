import Foundation
import Testing
@testable import SlicerEngine

/// What the contract promises about settings. MockEngine and the real core must both pass, so the app can rely on the
/// mock. Needs an engine with the X1 Carbon and its usual presets selected, without changes.
func checkSettingsRules(_ engine: any SlicerEngine) async throws {
    func refuses(_ kind: EngineError.Kind, _ key: String, _ value: SettingValue, in preset: PresetKind = .process, slot: Int = 0,
                 at location: SourceLocation = #_sourceLocation) async {
        await #expect(sourceLocation: location) {
            try await engine.changeSetting(key, to: value, in: preset, slot: slot)
        } throws: { error in
            guard let error = error as? EngineError, error.kind == kind else { return false }
            return kind != .validationError || (error.settingKey == key && !error.message.isEmpty)
        }
    }

    let original = try await engine.settings(.process, slot: 0)
    #expect(original.preset == "0.20mm Standard @BBL X1C")
    #expect(original.values["layer_height"] == .text("0.2"))
    #expect(original.changed.isEmpty)
    #expect(original.variants.map(\.name) == ["Direct Drive Standard", "Direct Drive High Flow"])
    #expect(original.variants.map(\.extruder) == [0, 0])

    // Change and reset
    try await engine.changeSetting("layer_height", to: .text("0.280"), in: .process, slot: 0)
    try await engine.changeSetting("outer_wall_speed", to: .list(["100", "120"]), in: .process, slot: 0)
    var now = try await engine.settings(.process, slot: 0)
    #expect(now.values["layer_height"] == .text("0.28"))
    #expect(now.values["outer_wall_speed"] == .list(["100", "120"]))
    #expect(now.changed == ["layer_height": .text("0.2"), "outer_wall_speed": original.values["outer_wall_speed"]!])
    try await engine.changeSetting("layer_height", to: .text("0.2"), in: .process, slot: 0) // the same as a reset
    #expect(try await engine.settings(.process, slot: 0).changed.keys.sorted() == ["outer_wall_speed"])
    try await engine.resetSetting("outer_wall_speed", in: .process, slot: 0)
    #expect(try await engine.settings(.process, slot: 0) == original)
    let code = "G28 ; home\nM117 \"a\\b\"\n"
    try await engine.changeSetting("machine_start_gcode", to: .text(code), in: .printer, slot: 0)
    #expect(try await engine.settings(.printer, slot: 0).values["machine_start_gcode"] == .text(code))
    try await engine.resetSetting(nil, in: .printer, slot: 0)
    #expect(try await engine.settings(.printer, slot: 0).changed.isEmpty)
    try await engine.changeSetting("sparse_infill_density", to: .text("20"), in: .process, slot: 0)
    #expect(try await engine.settings(.process, slot: 0).values["sparse_infill_density"] == .text("20%"))
    try await engine.resetSetting(nil, in: .process, slot: 0)

    // Refused
    for text in ["thick", "0.2mm", "0,2", "", "-1", "20%", "nan"] { await refuses(.validationError, "layer_height", .text(text)) }
    await refuses(.validationError, "wall_loops", .text("2.5"))
    await refuses(.validationError, "wall_loops", .text("99999999999"))
    await refuses(.validationError, "sparse_infill_density", .text("101%"))
    await refuses(.validationError, "sparse_infill_pattern", .text("spaghetti"))
    await refuses(.validationError, "enable_support", .text("yes"))
    await refuses(.validationError, "outer_wall_speed", .list(["200", "nil"]))
    await refuses(.validationError, "printable_area", .list(["0x0", "10"]), in: .printer)
    await refuses(.invalidArgument, "no_such_setting", .text("1"))
    await refuses(.invalidArgument, "nozzle_temperature", .list(["220", "220"])) // a filament's
    await refuses(.invalidArgument, "printhost_apikey", .text("secret"), in: .printer)
    await refuses(.invalidArgument, "layer_height", .list(["0.2"]))
    await refuses(.invalidArgument, "outer_wall_speed", .text("100"))
    await refuses(.invalidArgument, "outer_wall_speed", .list(["100"]))
    await refuses(.invalidArgument, "layer_height", .text("0.2"), slot: 1)
    await #expect(throws: EngineError.self) { try await engine.resetSetting("no_such_setting", in: .process, slot: 0) }
    #expect(try await engine.settings(.process, slot: 0) == original)

    // Filament slots
    let petg = "Bambu PETG HF @BBL X1C"
    try await engine.selectPreset(.filament, slot: 1, name: petg)
    try await engine.selectPreset(.filament, slot: 2, name: petg)
    try await engine.changeSetting("nozzle_temperature", to: .list(["241", "241"]), in: .filament, slot: 1)
    try await engine.changeSetting("filament_z_hop", to: .list(["0.5", "nil"]), in: .filament, slot: 0)
    #expect(try await engine.settings(.filament, slot: 0).changed.keys.sorted() == ["filament_z_hop"])
    #expect(try await engine.settings(.filament, slot: 2).values["nozzle_temperature"] == .list(["241", "241"]))
    try await engine.removeFilament(slot: 0)
    #expect(try await engine.selection().filaments == [petg, petg])
    try await engine.removeFilament(slot: 1)
    #expect(try await engine.settings(.filament, slot: 0).changed.keys.sorted() == ["nozzle_temperature"])
    for slot in [0, 1, -1] {
        await #expect { try await engine.removeFilament(slot: slot) } throws: { ($0 as? EngineError)?.kind == .invalidArgument }
    }

    // Any preset can be read as it is stored, selected or not, to compare it with another one.
    #expect(try await engine.presetSettings(.process, name: original.preset) == original)
    let changed = try await engine.settings(.filament, slot: 0), storedPETG = try await engine.presetSettings(.filament, name: petg)
    #expect(storedPETG.preset == petg)
    #expect(storedPETG.changed.isEmpty)
    #expect(storedPETG.variants == changed.variants)
    #expect(storedPETG.values == changed.values.merging(changed.changed) { $1 })
    let storedPLA = try await engine.presetSettings(.filament, name: "Bambu PLA Basic @BBL X1C")
    #expect(storedPLA.values["filament_type"] == .list(["PLA"]))
    #expect(storedPLA.values.keys.sorted() == storedPETG.values.keys.sorted())
    #expect(try await engine.settings(.filament, slot: 0) == changed)
    for name in ["No such preset", "", original.preset] {
        await #expect { try await engine.presetSettings(.filament, name: name) } throws: { ($0 as? EngineError)?.kind == .presetError }
    }

    // Another preset starts without changes, and so does this one when it comes back.
    try await engine.selectPreset(.filament, slot: 0, name: "Bambu PLA Basic @BBL X1C")
    try await engine.selectPreset(.filament, slot: 0, name: petg)
    #expect(try await engine.settings(.filament, slot: 0).changed.isEmpty)
    try await engine.selectPreset(.filament, slot: 0, name: "Bambu PLA Basic @BBL X1C")
    now = try await engine.settings(.process, slot: 0)
    #expect(now == original)
}
