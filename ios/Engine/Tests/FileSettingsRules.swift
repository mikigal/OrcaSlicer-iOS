import Foundation
import Testing
@testable import SlicerEngine

/// What the contract promises about taking over the settings of a 3MF project, for MockEngine and the real core. Needs an
/// engine with the X1 Carbon and its usual presets selected, and leaves it that way.
func checkFileSettingsRules(_ engine: any SlicerEngine) async throws {
    struct Everything: Equatable {
        let selection: PresetSelection, plate: BuildPlate, settings: [PresetSettings]
    }
    func everything() async throws -> Everything {
        let selection = try await engine.selection()
        var settings = [try await engine.settings(.printer, slot: 0), try await engine.settings(.process, slot: 0)]
        for slot in selection.filaments.indices { settings.append(try await engine.settings(.filament, slot: slot)) }
        return try await Everything(selection: selection, plate: engine.plate(), settings: settings)
    }
    let x1c = "Bambu Lab X1 Carbon 0.4 nozzle", a1mini = "Bambu Lab A1 mini 0.4 nozzle", petg = "Bambu PETG HF @BBL X1C"
    let folder = URL.temporaryDirectory.appending(path: "FileSettings-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let original = try await everything()

    try await engine.selectPreset(.filament, slot: 1, name: petg)
    try await engine.selectPlateType("Textured PEI Plate")
    try await engine.changeSetting("wall_loops", to: .text("5"), in: .process, slot: 0)
    try await engine.changeSetting("machine_end_gcode", to: .text("M84\n; \"end\""), in: .printer, slot: 0)
    try await engine.changeSetting("filament_cost", to: .list(["77"]), in: .filament, slot: 1)
    let saved = try await everything()
    let project = try await engine.createProject()
    try await engine.addFile(#require(MockFixtures.modelURL("cube-20mm.stl")), to: project)
    let url = folder.appending(path: "Zażółć & co.3mf")
    try await engine.exportProject(project, to: url)
    await engine.destroyProject(project)

    // Another selection, with changes of its own.
    try await engine.removeFilament(slot: 1)
    try await engine.resetSetting(nil, in: .printer, slot: 0)
    try await engine.changeSetting("wall_loops", to: .text("7"), in: .process, slot: 0)
    try await engine.changeSetting("top_shell_layers", to: .text("9"), in: .process, slot: 0)
    if try await engine.presets(.printer).contains(where: { $0.name == a1mini }) {
        try await engine.selectPreset(.printer, slot: 0, name: a1mini)
    }
    let other = try await everything()

    let settings = try #require(try await engine.fileSettings(url))
    #expect(settings.printer == x1c && settings.process == saved.selection.process && settings.filaments == saved.selection.filaments)
    #expect(settings.vendor == "BBL" && settings.installed)
    #expect(try await everything() == other)

    // Files without settings change nothing.
    let model = try #require(MockFixtures.modelURL("cube-20mm.stl")), damaged = folder.appending(path: "damaged.3mf")
    try Data("This is not a 3MF file.".utf8).write(to: damaged)
    #expect(try await engine.fileSettings(model) == nil)
    await #expect { try await engine.applyFileSettings(model) } throws: { ($0 as? EngineError)?.kind == .unsupported }
    for broken in [damaged, folder.appending(path: "missing.3mf")] {
        await #expect { _ = try await engine.fileSettings(broken) } throws: { ($0 as? EngineError)?.kind == .fileError }
        await #expect { try await engine.applyFileSettings(broken) } throws: { ($0 as? EngineError)?.kind == .fileError }
    }
    #expect(try await everything() == other)

    let applied = try await engine.applyFileSettings(url)
    #expect(try await everything() == saved)
    #expect(applied.printer == .init(name: x1c, preset: x1c))
    #expect(applied.filaments.map(\.preset) == saved.selection.filaments)
    #expect(applied.gcode == ["machine_end_gcode"])
    #expect(applied.warnings.isEmpty)

    try await engine.removeFilament(slot: 1)
    for kind in PresetKind.allCases { try await engine.resetSetting(nil, in: kind, slot: 0) }
    try await engine.selectPlateType(original.plate.type)
    #expect(try await everything() == original)
}
