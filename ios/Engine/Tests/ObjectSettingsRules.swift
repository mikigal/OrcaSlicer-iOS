import Foundation
import Testing
@testable import SlicerEngine

/// What the contract promises about settings and filaments of objects and parts, for MockEngine and the real core. Needs an engine with
/// the X1 Carbon and its usual presets selected, and leaves it that way. Objects with several parts are tested in ios/Core/tests.
func checkObjectSettingsRules(_ engine: any SlicerEngine) async throws {
    let pla = "Bambu PLA Basic @BBL X1C"
    let project = try await engine.createProject()
    for model in ["cube-20mm.stl", "plate-40x30x4mm.obj"] { try await engine.addFile(#require(MockFixtures.modelURL(model)), to: project) }
    func objects() async throws -> [ModelObject] { try await engine.objects(in: project) }
    let cube = try await objects()[0], plate = try await objects()[1], part = try #require(cube.parts.first)
    for object in [cube, plate] {
        #expect(object.filament == 0 && object.changed.isEmpty && object.layerRanges.isEmpty && object.painted.isEmpty && object.fileContent.isEmpty)
        #expect(object.parts.count == 1 && object.parts[0].type == .part && object.parts[0].triangles == object.triangles)
        #expect(object.parts[0].filament == nil && object.parts[0].changed.isEmpty && object.parts[0].id != object.id)
    }
    #expect(try await engine.mesh(of: cube.id, part: part.id, in: project) == engine.mesh(of: cube.id, in: project))

    func settings(_ object: ModelObject = cube, _ part: PartID? = nil) async throws -> ObjectSettings { try await engine.settings(of: object.id, part: part, in: project) }
    func set(_ key: String, _ value: SettingValue, _ part: PartID? = nil) async throws {
        try await engine.changeSetting(key, to: value, of: cube.id, part: part, in: project)
    }
    func refuses(_ kind: EngineError.Kind, at location: SourceLocation = #_sourceLocation, _ call: () async throws -> Void) async {
        await #expect(sourceLocation: location) { try await call() } throws: { ($0 as? EngineError)?.kind == kind }
    }

    // Objects follow the process, and parts follow their object, until they have a value of their own.
    let process = try await engine.settings(.process, slot: 0), original = try await settings()
    #expect(original.changed.isEmpty && original.variants == process.variants)
    #expect(original.values.allSatisfy { process.values[$0.key] == $0.value })
    #expect(original.values["layer_height"] != nil && original.values["enable_prime_tower"] == nil)
    let ofPart = try await settings(cube, part.id)
    #expect(Set(ofPart.values.keys).isSubset(of: original.values.keys) && ofPart.values["wall_loops"] != nil && ofPart.values["layer_height"] == nil)
    try await engine.changeSetting("wall_loops", to: .text("3"), in: .process, slot: 0)
    #expect(try await settings(cube, part.id).values["wall_loops"] == .text("3"))
    try await set("wall_loops", .text("4"))
    #expect(try await settings().changed == ["wall_loops": .text("3")])
    #expect(try await settings(cube, part.id).values["wall_loops"] == .text("4"))
    try await set("wall_loops", .text("5"), part.id)
    #expect(try await settings(cube, part.id).changed == ["wall_loops": .text("4")])
    let changed = try await objects()[0]
    #expect(changed.changed == ["wall_loops"] && changed.parts[0].changed == ["wall_loops"])
    #expect(try await settings(plate).changed.isEmpty)
    #expect(try await engine.settings(.process, slot: 0).values["wall_loops"] == .text("3"))
    // Unlike a preset, an object keeps a value that is the same as below it.
    try await set("wall_loops", .text("3"))
    #expect(try await settings().changed == ["wall_loops": .text("3")])
    try await engine.resetSetting(nil, of: cube.id, part: part.id, in: project)
    try await engine.resetSetting("wall_loops", of: cube.id, part: nil, in: project)
    try await engine.resetSetting(nil, in: .process, slot: 0)
    #expect(try await settings() == original)
    #expect(try await settings(cube, part.id) == ofPart)

    // Values for one of the nozzles.
    let speeds = try #require(original.values["outer_wall_speed"]).texts
    try await set("outer_wall_speed", .list(["61", "nil"]))
    #expect(try await settings().values["outer_wall_speed"] == .list(["61", speeds[1]]))
    try await set("outer_wall_speed", .list(["nil", "nil"]))
    #expect(try await settings() == original)

    await refuses(.validationError) { try await set("layer_height", .text("thick")) }
    await refuses(.validationError) { try await set("sparse_infill_density", .text("101%")) }
    await refuses(.invalidArgument) { try await set("layer_height", .text("0.1"), part.id) } // only objects have it
    await refuses(.invalidArgument) { try await set("enable_prime_tower", .text("1")) }
    await refuses(.invalidArgument) { try await set("wall_loops", .list(["2"])) }
    await refuses(.invalidArgument) { try await set("outer_wall_speed", .list(["100"])) }
    await refuses(.invalidArgument) { try await engine.resetSetting("enable_prime_tower", of: cube.id, part: nil, in: project) }
    await refuses(.invalidArgument) { _ = try await settings(cube, 987654) }
    await refuses(.invalidArgument) { _ = try await engine.settings(of: 987654, part: nil, in: project) }
    #expect(try await settings() == original)

    // Rules
    func rule(_ key: String, _ part: PartID? = nil) async throws -> SettingRule? {
        try await engine.settingRules(of: cube.id, part: part, in: project).first { $0.key == key }
    }
    #expect(try await engine.settingRules(.process, slot: 0).first { $0.key == "flush_into_objects" }?.isVisible == false)
    #expect(try await rule("flush_into_objects")?.isVisible != false)
    try await set("enable_support", .text("0"))
    #expect(try await rule("support_type")?.isEnabled == false)
    try await set("enable_support", .text("1"))
    #expect(try await rule("support_type")?.isEnabled != false)
    #expect(try await rule("support_type", part.id) == nil) // parts do not have it
    try await engine.resetSetting(nil, of: cube.id, part: nil, in: project)

    // Filaments
    for slot in 1...2 { try await engine.selectPreset(.filament, slot: slot, name: pla) }
    try await engine.selectFilament(2, for: cube.id, part: nil, in: project)
    #expect(try await objects().map(\.filament) == [2, 0])
    try await engine.selectFilament(1, for: cube.id, part: part.id, in: project) // the only part, so the object gets it
    try await engine.selectFilament(nil, for: cube.id, part: part.id, in: project)
    let chosen = try await objects()[0]
    #expect(chosen.filament == 1 && chosen.parts[0].filament == nil)
    try await engine.selectFilament(2, for: plate.id, part: nil, in: project)
    await refuses(.invalidArgument) { try await engine.selectFilament(3, for: cube.id, part: nil, in: project) }
    await refuses(.invalidArgument) { try await engine.selectFilament(-1, for: cube.id, part: nil, in: project) }
    await refuses(.invalidArgument) { try await engine.selectFilament(nil, for: cube.id, part: nil, in: project) }
    for (object, y) in [(cube, 90.0), (plate, 160)] {
        try await engine.placeObject(object.id, at: ObjectPlacement(position: [128, y, 0]), in: project)
    }
    #expect(try await engine.slice(project) { _ in }.summary.filaments.map(\.slot) == [1, 2])

    // Removing a slot moves the later ones up. Objects with the removed one get the first, and settings forget it.
    try await set("support_filament", .text("2"))
    try await engine.changeSetting("support_filament", to: .text("3"), in: .process, slot: 0)
    try await engine.removeFilament(slot: 1)
    #expect(try await objects().map(\.filament) == [0, 1])
    let forgotten = try await settings()
    #expect(forgotten.changed.isEmpty && forgotten.values["support_filament"] == .text("2"))
    try await engine.removeFilament(slot: 1)
    #expect(try await objects().map(\.filament) == [0, 0])
    #expect(try await engine.settings(.process, slot: 0) == process)
    await engine.destroyProject(project)
}
