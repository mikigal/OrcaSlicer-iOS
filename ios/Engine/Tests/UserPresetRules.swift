import Foundation
import Testing
@testable import SlicerEngine

/// What the contract promises about a person's own presets, for MockEngine and the real core. Needs an engine with the X1
/// Carbon and its usual presets selected, without changes, and leaves it that way.
func checkUserPresetRules(_ engine: any SlicerEngine) async throws {
    struct Everything: Equatable {
        let selection: PresetSelection, plate: BuildPlate, settings: [PresetSettings], presets: [[String]]
    }
    func everything() async throws -> Everything {
        let selection = try await engine.selection()
        var settings = [try await engine.settings(.printer, slot: 0), try await engine.settings(.process, slot: 0)], presets: [[String]] = []
        for slot in selection.filaments.indices { settings.append(try await engine.settings(.filament, slot: slot)) }
        for kind in PresetKind.allCases { presets.append(try await engine.presets(kind).map(\.name).sorted()) }
        return try await Everything(selection: selection, plate: engine.plate(), settings: settings, presets: presets)
    }
    func preset(_ kind: PresetKind, _ name: String) async throws -> Preset? {
        try await engine.presets(kind).first { $0.name == name }
    }
    func refuses(_ kind: EngineError.Kind, at location: SourceLocation = #_sourceLocation, _ call: () async throws -> Void) async throws {
        let before = try await everything()
        do {
            try await call()
            Issue.record("Nothing was refused.", sourceLocation: location)
        } catch {
            let error = error as? EngineError
            #expect(error?.kind == kind && error?.message.isEmpty == false, sourceLocation: location)
        }
        #expect(try await everything() == before, sourceLocation: location)
    }
    let x1c = "Bambu Lab X1 Carbon 0.4 nozzle", a1mini = "Bambu Lab A1 mini 0.4 nozzle"
    let standard = "0.20mm Standard @BBL X1C", pla = "Bambu PLA Basic @BBL X1C", petg = "Bambu PETG HF @BBL X1C"
    let strong = "Zażółć 5% & 'strong'"
    let original = try await everything()

    // Names
    for name in ["", " first", "last ", "a/b", "a\\b", "what?", "a:b", "a*", "<a>", "a|b", "\"a\"", "[a]", "tab\there", "new\nline",
                 "con", "NUL.x", "lpt1", "Mine (modified)", "Default Setting", String(repeating: "a", count: 151), "Fast.json",
                 "fast.INI", standard, "0.28mm Extra Draft @BBL X1C", "0.20mm Standard"] {
        let check = try await engine.checkPresetName(name, for: .process, slot: 0)
        #expect(check.problem?.isEmpty == false && !check.exists, "\(name)")
        try await refuses(.validationError) { try await engine.savePreset(.process, slot: 0, as: name, replacing: true) }
    }
    for name in [strong, "0.2", "ąćę 😀", "Mine @X1C, 50% (2)", String(repeating: "a", count: 150), "Console", "COM10"] {
        #expect(try await engine.checkPresetName(name, for: .process, slot: 0) == .init(problem: nil, exists: false), "\(name)")
    }
    #expect(try await engine.checkPresetName("Bambu PLA Basic", for: .filament, slot: 0).problem != nil)
    #expect(try await engine.checkPresetName("Bambu PLA Basic", for: .process, slot: 0).problem == nil) // only among its kind
    await #expect { _ = try await engine.checkPresetName("x", for: .filament, slot: 1) } throws: { ($0 as? EngineError)?.kind == .invalidArgument }

    // Under a new name
    try await engine.changeSetting("wall_loops", to: .text("5"), in: .process, slot: 0)
    try await engine.changeSetting("outer_wall_speed", to: .list(["100", "120"]), in: .process, slot: 0)
    let changed = try await engine.settings(.process, slot: 0)
    try await refuses(.validationError) { try await engine.savePreset(.process, slot: 0, as: standard, replacing: true) }
    try await refuses(.invalidArgument) { try await engine.savePreset(.process, slot: 1, as: strong, replacing: true) }
    try await engine.savePreset(.process, slot: 0, as: strong, replacing: false)
    #expect(try await engine.selection().process == strong)
    var saved = try await engine.settings(.process, slot: 0)
    #expect(saved.preset == strong && saved.values == changed.values && saved.changed.isEmpty && saved.variants == changed.variants)
    let listed = try #require(try await preset(.process, strong))
    #expect(!listed.system && listed.vendor == nil && listed.parent == standard && listed.compatible && listed.selected)
    #expect(listed.attached == nil)
    let old = try #require(try await preset(.process, standard))
    #expect(old.system && old.parent == nil && !old.selected)
    try await engine.selectPreset(.process, slot: 0, name: standard)
    #expect(try await engine.settings(.process, slot: 0) == original.settings[1])
    try await engine.selectPreset(.process, slot: 0, name: strong)
    #expect(try await engine.settings(.process, slot: 0) == saved)

    // Into itself
    #expect(try await engine.checkPresetName(strong, for: .process, slot: 0) == .init(problem: nil, exists: false))
    try await engine.changeSetting("wall_loops", to: .text("6"), in: .process, slot: 0)
    try await engine.savePreset(.process, slot: 0, as: strong, replacing: false)
    saved = try await engine.settings(.process, slot: 0)
    #expect(saved.values["wall_loops"] == .text("6") && saved.values["outer_wall_speed"] == .list(["100", "120"]) && saved.changed.isEmpty)

    // A copy of a copy, and replacing another one
    try await engine.changeSetting("wall_loops", to: .text("7"), in: .process, slot: 0)
    try await engine.savePreset(.process, slot: 0, as: "Second", replacing: false)
    #expect(try await preset(.process, "Second")?.parent == standard)
    #expect(try await engine.checkPresetName(strong, for: .process, slot: 0) == .init(problem: nil, exists: true))
    try await refuses(.presetError) { try await engine.savePreset(.process, slot: 0, as: strong, replacing: false) }
    try await engine.savePreset(.process, slot: 0, as: strong, replacing: true)
    #expect(try await engine.selection().process == strong)
    #expect(try await engine.settings(.process, slot: 0).values["wall_loops"] == .text("7"))
    #expect(try await engine.presets(.process).filter { $0.name == strong }.count == 1)

    // Filament slots
    try await engine.selectPreset(.filament, slot: 1, name: petg)
    try await engine.selectPreset(.filament, slot: 2, name: pla)
    try await engine.changeSetting("filament_cost", to: .list(["77"]), in: .filament, slot: 2)
    try await engine.changeSetting("filament_cost", to: .list(["33"]), in: .filament, slot: 1)
    try await engine.savePreset(.filament, slot: 2, as: "My PLA", replacing: false)
    #expect(try await engine.selection().filaments == ["My PLA", petg, "My PLA"])
    #expect(try await engine.settings(.filament, slot: 0).values["filament_cost"] == .list(["77"]))
    #expect(try await engine.settings(.filament, slot: 0).changed.isEmpty)
    #expect(try await engine.settings(.filament, slot: 1).changed.keys.sorted() == ["filament_cost"])
    #expect(try await preset(.filament, "My PLA")?.parent == pla)

    // Printers keep their plate, and what fits them
    try await engine.selectPlateType("Textured PEI Plate")
    try await engine.changeSetting("printable_height", to: .text("200"), in: .printer, slot: 0)
    let plate = try await engine.plate()
    try await engine.savePreset(.printer, slot: 0, as: "Low", replacing: false)
    #expect(try await engine.selection() == PresetSelection(printer: "Low", process: strong, filaments: ["My PLA", petg, "My PLA"]))
    #expect(try await engine.plate() == plate)
    let low = try #require(try await preset(.printer, "Low"))
    #expect(low.parent == x1c && low.model == "Bambu Lab X1 Carbon" && low.nozzle == "0.4" && low.vendor == nil)
    for (kind, names) in [(PresetKind.process, [standard, strong, "Second"]), (.filament, [pla, petg, "My PLA"])] {
        for name in names { #expect(try await preset(kind, name)?.compatible == true, "\(name)") }
    }

    // A project with them. One slot has the preset that another one is based on.
    try await engine.selectPreset(.filament, slot: 2, name: pla)
    let url = URL.temporaryDirectory.appending(path: "UserPresets-\(UUID().uuidString).3mf")
    defer { try? FileManager.default.removeItem(at: url) }
    try await engine.changeSetting("top_shell_layers", to: .text("8"), in: .process, slot: 0)
    let exported = try await everything()
    let project = try await engine.createProject()
    try await engine.addFile(#require(MockFixtures.modelURL("cube-20mm.stl")), to: project)
    try await engine.exportProject(project, to: url)
    await engine.destroyProject(project)
    try await engine.selectPreset(.printer, slot: 0, name: x1c)
    try await engine.selectPreset(.process, slot: 0, name: standard)
    #expect(try await engine.fileSettings(url)?.vendor == "BBL")
    var applied = try await engine.applyFileSettings(url)
    #expect(applied.printer == .init(name: "Low", preset: "Low") && applied.process == .init(name: strong, preset: strong))
    #expect(try await everything() == exported)

    // Deleting selects what the presets are based on.
    try await refuses(.presetError) { try await engine.deletePreset(.process, name: standard) }
    try await refuses(.presetError) { try await engine.deletePreset(.process, name: "Nobody's") }
    try await engine.deletePreset(.process, name: "Second")
    #expect(try await engine.settings(.process, slot: 0).changed.keys.sorted() == ["top_shell_layers"]) // not the selected one
    try await engine.deletePreset(.printer, name: "Low")
    try await engine.deletePreset(.process, name: strong)
    try await engine.deletePreset(.filament, name: "My PLA")
    #expect(try await engine.selection() == PresetSelection(printer: x1c, process: standard, filaments: [pla, petg, pla]))
    #expect(try await engine.settings(.filament, slot: 0).changed.isEmpty)
    #expect(try await engine.settings(.filament, slot: 1).changed.keys.sorted() == ["filament_cost"])

    // Without them the project has the same values, as changed settings.
    applied = try await engine.applyFileSettings(url)
    #expect(applied.printer == .init(name: "Low", preset: x1c) && applied.process == .init(name: strong, preset: standard))
    #expect(applied.filaments == [.init(name: "My PLA", preset: pla), .init(name: petg, preset: petg), .init(name: pla, preset: pla)])
    let now = try await everything()
    #expect(now.settings.dropLast().map(\.values) == exported.settings.dropLast().map(\.values))
    #expect(now.settings[4] == now.settings[2] && applied.warnings.count == 1) // slots with the same preset share their changes
    #expect(now.settings[1].changed.keys.sorted() == ["outer_wall_speed", "top_shell_layers", "wall_loops"])

    if try await preset(.printer, a1mini) != nil {
        try await engine.savePreset(.process, slot: 0, as: strong, replacing: false)
        try await engine.selectPreset(.printer, slot: 0, name: a1mini)
        #expect(try await preset(.process, strong)?.compatible == false)
        try await refuses(.presetError) { try await engine.selectPreset(.process, slot: 0, name: strong) }
        try await engine.selectPreset(.printer, slot: 0, name: x1c)
        try await engine.deletePreset(.process, name: strong)
        try await engine.selectPreset(.process, slot: 0, name: standard)
    }
    for slot in [2, 1] where try await engine.selection().filaments.count > slot { try await engine.removeFilament(slot: slot) }
    try await engine.selectPreset(.filament, slot: 0, name: pla)
    for kind in PresetKind.allCases { try await engine.resetSetting(nil, in: kind, slot: 0) }
    try await engine.selectPlateType(original.plate.type)
    #expect(try await everything() == original)
}
