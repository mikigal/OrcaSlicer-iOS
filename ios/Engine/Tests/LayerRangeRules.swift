import Foundation
import Testing
@testable import SlicerEngine

/// What the contract promises about ranges of layers, for MockEngine and the real core. Needs an engine with the X1 Carbon and its usual
/// presets selected, and leaves it that way. What ranges do to a slice is tested in ios/Core/tests.
func checkLayerRangeRules(_ engine: any SlicerEngine) async throws {
    let project = try await engine.createProject()
    for _ in 0..<2 { try await engine.addFile(#require(MockFixtures.modelURL("cube-20mm.stl")), to: project) }
    let start = try await engine.objects(in: project), id = start[0].id
    func ranges() async throws -> [LayerRange] { try await engine.objects(in: project)[0].layerRanges }
    func limits() async throws -> [[Double]] { try await ranges().map { [$0.from, $0.to] } }
    func refuses(_ kind: EngineError.Kind, at location: SourceLocation = #_sourceLocation, _ call: () async throws -> Void) async {
        await #expect(sourceLocation: location) { try await call() } throws: { ($0 as? EngineError)?.kind == kind }
    }

    let high = try await engine.addLayerRange(from: 10, to: 15, of: id, in: project), low = try await engine.addLayerRange(from: 0, to: 2, of: id, in: project)
    let first = try await ranges()
    #expect(first == [.init(id: low, from: 0, to: 2, filament: nil, changed: ["layer_height"]), .init(id: high, from: 10, to: 15, filament: nil, changed: ["layer_height"])])
    #expect(Set([low, high, id, start[0].parts[0].id]).count == 4)
    #expect(try await engine.objects(in: project)[1] == start[1])

    // Moving keeps the ID and the settings.
    try await engine.changeSetting("wall_loops", to: .text("5"), of: id, part: high, in: project)
    try await engine.moveLayerRange(high, from: 1, to: 3.5, of: id, in: project)
    try await engine.moveLayerRange(low, from: 4, to: 100, of: id, in: project)
    #expect(try await ranges().map(\.id) == [high, low])
    #expect(try await limits() == [[1, 3.5], [4, 100]])
    #expect(try await engine.settings(of: id, part: high, in: project).values["wall_loops"] == .text("5"))
    for (from, to) in [(.nan, 1), (0, .infinity), (-0.1, 1), (3, 3), (3, 2), (3, 3.07), (4, 100), (0, 1e9)] as [(Double, Double)] {
        await refuses(.invalidArgument) { _ = try await engine.addLayerRange(from: from, to: to, of: id, in: project) }
        await refuses(.invalidArgument) { try await engine.moveLayerRange(high, from: from, to: to, of: id, in: project) }
    }
    await refuses(.invalidArgument) { try await engine.moveLayerRange(high, from: 1, to: 2, of: start[1].id, in: project) }
    await refuses(.invalidArgument) { try await engine.removeLayerRange(start[0].parts[0].id, of: id, in: project) }
    await refuses(.invalidArgument) { _ = try await engine.addLayerRange(after: 987654, of: id, in: project) }
    #expect(try await limits() == [[1, 3.5], [4, 100]])

    // After another one: the gap, half of the next one, or 2 mm.
    let gap = try await engine.addLayerRange(after: high, of: id, in: project)
    #expect(try await limits() == [[1, 3.5], [3.5, 4], [4, 100]])
    #expect(try await ranges().map(\.id) == [high, gap, low])
    let half = try await engine.addLayerRange(after: #require(gap), of: id, in: project)
    #expect(try await limits() == [[1, 3.5], [3.5, 4], [4, 52], [52, 100]])
    #expect(try await ranges().map(\.id) == [high, gap, half, low])
    let last = try await engine.addLayerRange(after: low, of: id, in: project)
    #expect(try await limits().last == [100, 102] && last != nil)
    for range in [gap, half, last].compactMap(\.self) { try await engine.removeLayerRange(range, of: id, in: project) }
    try await engine.moveLayerRange(low, from: 3.55, to: 100, of: id, in: project)
    #expect(try await engine.addLayerRange(after: high, of: id, in: project) == nil)
    #expect(try await limits() == [[1, 3.5], [3.55, 100]])

    // Settings: those of a part, and the layer height.
    let part = try await engine.settings(of: id, part: start[0].parts[0].id, in: project).values
    let values = try await engine.settings(of: id, part: low, in: project).values
    #expect(Set(values.keys) == Set(part.keys).union(["layer_height"]) && values["layer_height"] == .text("0.2"))
    await refuses(.invalidArgument) { try await engine.changeSetting("enable_support", to: .text("1"), of: id, part: low, in: project) }
    for height in ["0.08", "0.28"] { try await engine.changeSetting("layer_height", to: .text(height), of: id, part: low, in: project) }
    for height in ["0", "0.07", "0.29"] {
        await refuses(.validationError) { try await engine.changeSetting("layer_height", to: .text(height), of: id, part: low, in: project) }
    }
    #expect(try await engine.settings(of: id, part: low, in: project).changed == ["layer_height": .text("0.2")])
    #expect(try await engine.settings(of: id, part: low, in: project).values["layer_height"] == .text("0.28"))
    // It goes back to the height of the object, and does not follow it.
    try await engine.changeSetting("layer_height", to: .text("0.16"), of: id, part: nil, in: project)
    try await engine.resetSetting(nil, of: id, part: low, in: project)
    #expect(try await engine.settings(of: id, part: low, in: project).values["layer_height"] == .text("0.16"))
    try await engine.resetSetting(nil, of: id, part: nil, in: project)
    #expect(try await engine.settings(of: id, part: low, in: project).values["layer_height"] == .text("0.16"))
    #expect(try await ranges().map(\.changed) == [["layer_height", "wall_loops"], ["layer_height"]])
    await refuses(.invalidArgument) { try await engine.resetSetting("enable_support", of: id, part: low, in: project) }
    let keys = try await engine.settingRules(of: id, part: low, in: project).map(\.key)
    #expect(!keys.contains("support_type") && keys.allSatisfy { values[$0] != nil })

    // Another printer may not be able to print the layers. The cubes must not stand in each other.
    var aside = start[1].placement
    aside.position.x += 50
    try await engine.placeObject(start[1].id, at: aside, in: project)
    #expect(try await engine.slice(project) { _ in }.summary.warnings.isEmpty)
    try await engine.changeSetting("layer_height", to: .text("0.24"), of: id, part: low, in: project)
    try await engine.changeSetting("max_layer_height", to: .list(["0.2"]), in: .printer, slot: 0)
    let warnings = try await engine.slice(project) { _ in }.summary.warnings
    #expect(warnings.map(\.setting) == ["layer_height"] && warnings.map(\.blocking) == [false])
    try await engine.resetSetting("max_layer_height", in: .printer, slot: 0)

    // Filaments
    for slot in 1...2 { try await engine.selectPreset(.filament, slot: slot, name: "Bambu PLA Basic @BBL X1C") }
    try await engine.selectFilament(2, for: id, part: low, in: project)
    try await engine.selectFilament(1, for: id, part: nil, in: project) // the range keeps its own
    #expect(try await ranges().map(\.filament) == [nil, 2])
    await refuses(.invalidArgument) { try await engine.selectFilament(3, for: id, part: low, in: project) }
    let undo = try await engine.snapshot(of: project)
    try await engine.removeFilament(slot: 0)
    #expect(try await ranges().map(\.filament) == [nil, 1])
    try await engine.selectFilament(nil, for: id, part: low, in: project)
    #expect(try await ranges().map(\.filament) == [nil, nil])
    try await engine.removeLayerRange(high, of: id, in: project)
    try await engine.removeLayerRange(low, of: id, in: project)
    #expect(try await ranges().isEmpty)
    try await engine.restore(undo, in: project)
    #expect(try await ranges().map(\.id) == [high, low])
    #expect(try await ranges().map(\.filament) == [nil, 1])
    try await engine.removeFilament(slot: 1)

    // The halves of a cut have ranges of their own, and an object that is cut into parts keeps them.
    let kept = try await ranges()
    try await engine.cut(id, with: ObjectCut(CutPlane(point: [128, 128, 10]), asParts: true), in: project)
    #expect(try await ranges() == kept)
    let halves = try #require(try await engine.cut(start[1].id, with: ObjectCut(CutPlane(point: [128, 128, 10])), in: project))
    #expect(halves.upper != nil)
    try await engine.cut(id, with: ObjectCut(CutPlane(point: [128, 128, 10])), in: project)
    let new = try await engine.objects(in: project).flatMap(\.layerRanges)
    #expect(new.map(\.from) == [1, 3.55, 1, 3.55] && Set((new + kept).map(\.id)).count == 6)
    await engine.destroyProject(project)
}
