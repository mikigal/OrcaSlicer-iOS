import Foundation
import Testing
@testable import SlicerEngine

/// The first plate of the file for `checkLayerActionRules`. The second has nothing at its layers.
let fileLayerActions = [
    LayerAction(height: 6, type: .pause, text: "Put in the \"magnet\" & wait"), LayerAction(height: 10, type: .filament, filament: 1),
    LayerAction(height: 12.4, type: .gcode, text: "M117 half <way>\nM300"), LayerAction(height: 25, type: .pause),
]

/// What the contract promises about pauses, G-code and changes of the filament at layers. For MockEngine and the real core. `file` has the
/// plates that are described above. Needs an engine with the X1 Carbon and its usual presets selected, and leaves it that way. What they
/// do to the G-code is tested in ios/Core/tests.
func checkLayerActionRules(_ engine: any SlicerEngine, file: URL) async throws {
    func refuses(_ kind: EngineError.Kind, at location: SourceLocation = #_sourceLocation, _ call: () async throws -> Void) async {
        await #expect(sourceLocation: location) { try await call() } throws: { ($0 as? EngineError)?.kind == kind }
    }
    let selection = try await engine.selection(), project = try await engine.createProject(), pla = "Bambu PLA Basic @BBL X1C"
    try await engine.addFile(#require(MockFixtures.modelURL("cube-20mm.stl")), to: project)
    func actions() async throws -> [LayerAction] { try await engine.layerActions(of: project) }

    #expect(try await actions().isEmpty)
    await refuses(.invalidArgument) { try await engine.removeLayerAction(at: 0, of: project) }
    await refuses(.invalidArgument) { _ = try await engine.layerActions(of: ProjectID(rawValue: 987654)) }

    // Without the second filament. The other warning is about the G-code, which can come from a stranger.
    #expect(selection.filaments.count == 1)
    let warnings = try await engine.takeOverPlate(1, of: file, in: project)
    #expect(warnings.count == 2 && warnings.allSatisfy { $0.setting == nil } && warnings[0].text.contains("filament 2 at 10 mm") && warnings[1].text.contains("G-code"))
    #expect(try await actions() == fileLayerActions.filter { $0.type != .filament })
    try await engine.selectPreset(.filament, slot: 1, name: pla)
    #expect(try await engine.takeOverPlate(1, of: file, in: project).count == 1)
    #expect(try await actions() == fileLayerActions)

    // The cube ends at 20 mm.
    let sliced = try await engine.slice(project) { _ in }.summary
    #expect(sliced.warnings.count == 1 && sliced.warnings[0].text.contains("pause at 25 mm") && !sliced.warnings[0].blocking)
    #expect(sliced.filaments.map(\.slot) == [0, 1])
    try await engine.changePlateSetting("print_sequence", to: .text("by object"), of: project)
    let byObject = try await engine.slice(project) { _ in }.summary
    #expect(byObject.warnings.map(\.setting) == ["print_sequence"] && byObject.filaments.map(\.slot) == [0])
    #expect(try await actions() == fileLayerActions)
    try await engine.resetPlateSetting(nil, of: project)

    // Saving and opening again
    let saved = URL.temporaryDirectory.appending(path: "LayerActions-\(UUID().uuidString).3mf")
    defer { try? FileManager.default.removeItem(at: saved) }
    try await engine.exportProject(project, to: saved)
    #expect(try await engine.takeOverPlate(2, of: file, in: project).isEmpty)
    #expect(try await actions().isEmpty)
    try await engine.takeOverPlate(1, of: saved, in: project)
    #expect(try await actions() == fileLayerActions)

    // Removing them, and filaments, and undo
    for index in [-1, 4, .max] { await refuses(.invalidArgument) { try await engine.removeLayerAction(at: index, of: project) } }
    let all = try await engine.snapshot(of: project)
    try await engine.removeLayerAction(at: 0, of: project)
    #expect(try await actions() == Array(fileLayerActions.dropFirst()))
    try await engine.restore(all, in: project)
    #expect(try await actions() == fileLayerActions)
    try await engine.removeFilament(slot: 0)
    #expect(try await actions().map(\.filament) == [nil, 0, nil, nil])
    try await engine.restore(all, in: project)
    #expect(try await actions().map(\.filament) == [nil, 0, nil, nil])

    await engine.destroyProject(project)
    #expect(try await engine.selection() == selection)
}
