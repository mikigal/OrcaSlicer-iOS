import Foundation
import Testing
@testable import SlicerEngine

/// What the contract promises about the objects of a 3MF project: plates, settings, filaments and places. For MockEngine and the real
/// core. Needs an engine with the X1 Carbon and its usual presets selected, and leaves it that way.
func checkFileObjectRules(_ engine: any SlicerEngine) async throws {
    let folder = URL.temporaryDirectory.appending(path: "FileObjects-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let url = folder.appending(path: "project.3mf"), model = try #require(MockFixtures.modelURL("cube-20mm.stl"))
    let selection = try await engine.selection()

    /// Two cubes. The first has a setting and the second filament.
    let saved = try await engine.createProject()
    for _ in 0..<2 { try await engine.addFile(model, to: saved) }
    try await engine.selectPreset(.filament, slot: 1, name: selection.filaments[0])
    let first = try await engine.objects(in: saved)[0], second = try await engine.objects(in: saved)[1]
    try await engine.changeSetting("wall_loops", to: .text("6"), of: first.id, part: nil, in: saved)
    try await engine.selectFilament(1, for: first.id, part: nil, in: saved)
    try await engine.placeObject(first.id, at: ObjectPlacement(position: [60, 70, 0]), in: saved)
    try await engine.placeObject(second.id, at: ObjectPlacement(position: [190, 100, 0]), in: saved)
    try await engine.exportProject(saved, to: url)
    await engine.destroyProject(saved)
    try await engine.removeFilament(slot: 1)

    func refuses(_ kind: EngineError.Kind, at location: SourceLocation = #_sourceLocation, _ call: () async throws -> Void) async {
        await #expect(sourceLocation: location) { try await call() } throws: { ($0 as? EngineError)?.kind == kind }
    }
    func near(_ object: ModelObject, _ x: Double, _ y: Double) -> Bool {
        abs(object.placement.position.x - x) < 1e-3 && abs(object.placement.position.y - y) < 1e-3
    }

    // Plates
    let plates = try await engine.filePlates(url)
    #expect(plates.map(\.number) == [1] && plates[0].objects == ["cube-20mm.stl", "cube-20mm.stl"])
    #expect(try await engine.filePlates(model).isEmpty)
    let missing = folder.appending(path: "missing.3mf")
    await refuses(.fileError) { _ = try await engine.filePlates(missing) }

    // Only the shape at first.
    let project = try await engine.createProject()
    func objects() async throws -> [ModelObject] { try await engine.objects(in: project) }
    for plate in [0, -1, 2] { await refuses(.invalidArgument) { try await engine.addFile(url, plate: plate, to: project) } }
    await refuses(.invalidArgument) { try await engine.addFile(model, plate: 1, to: project) }
    #expect(try await objects().isEmpty)
    try await engine.addFile(url, plate: 1, to: project)
    var all = try await objects()
    #expect(all.map(\.fileContent) == [[.settings, .places], [.places]])
    #expect(all.allSatisfy { $0.filament == 0 && $0.changed.isEmpty })
    #expect(near(all[0], 63, 113) && near(all[1], 193, 143)) // together in the middle
    let ids = all.map(\.id)

    // Without the filaments of the file
    #expect(try await engine.takeOver(.places, for: ids[0], in: project).isEmpty)
    all = try await objects()
    #expect(near(all[0], 60, 70) && near(all[1], 193, 143) && all[0].changed.isEmpty)
    let warnings = try await engine.takeOver(.settings, for: ids[0], in: project)
    #expect(warnings.count == 1 && warnings.first?.text.isEmpty == false)
    all = try await objects()
    #expect(all[0].filament == 0 && all[0].changed == ["wall_loops"])
    await refuses(.invalidArgument) { try await engine.takeOver(.settings, for: 987654, in: project) }

    // With them
    try await engine.applyFileSettings(url)
    for id in ids { #expect(try await engine.takeOver([.settings, .painting, .places], for: id, in: project).isEmpty) }
    all = try await objects()
    #expect(all.map(\.filament) == [1, 0] && all.map(\.changed) == [["wall_loops"], []])
    #expect(near(all[0], 60, 70) && near(all[1], 190, 100))
    #expect(try await engine.settings(of: ids[0], part: nil, in: project).values["wall_loops"] == .text("6"))

    // Again after changes, as for undo
    try await engine.changeSetting("wall_loops", to: .text("1"), of: ids[0], part: nil, in: project)
    try await engine.takeOver(.settings, for: ids[0], in: project)
    #expect(try await engine.settings(of: ids[0], part: nil, in: project).values["wall_loops"] == .text("6"))

    await engine.destroyProject(project)
    try await engine.removeFilament(slot: 1)
    #expect(try await engine.selection() == selection)
}
