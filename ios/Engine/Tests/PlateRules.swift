import Foundation
import os
import simd
import Testing
@testable import SlicerEngine

/// What the contract promises about several plates: their names and settings, objects that change the plate, and files with all of them.
/// For MockEngine and the real core. Needs an engine with the X1 Carbon and its usual presets selected, and leaves it that way. What the
/// settings do to the G-code is tested in ios/Core/tests.
func checkPlateRules(_ engine: any SlicerEngine) async throws {
    let cube = try #require(MockFixtures.modelURL("cube-20mm.stl")), pla = "Bambu PLA Basic @BBL X1C"
    let selection = try await engine.selection(), type = try await engine.plate().type, process = try await engine.settings(.process, slot: 0)
    let first = try await engine.createProject(), second = try await engine.createProject()
    try await engine.addFile(cube, to: first)

    func settings(_ project: ProjectID) async throws -> ObjectSettings { try await engine.plateSettings(of: project) }
    func value(_ key: PlateSetting, _ project: ProjectID) async throws -> SettingValue? { try await settings(project).values[key.rawValue] }
    func set(_ key: PlateSetting, _ value: SettingValue, _ project: ProjectID) async throws {
        try await engine.changePlateSetting(key.rawValue, to: value, of: project)
    }
    func refuses(_ kind: EngineError.Kind, at location: SourceLocation = #_sourceLocation, _ call: () async throws -> Void) async {
        await #expect(sourceLocation: location) { try await call() } throws: { ($0 as? EngineError)?.kind == kind }
    }

    // A plate follows the process and the selected type until it has settings of its own.
    let original = try await settings(first)
    #expect(Set(original.values.keys) == Set(PlateSetting.allCases.map(\.rawValue)))
    #expect(original.changed.isEmpty && original.variants == process.variants)
    #expect(original.values["curr_bed_type"] == .text(type) && original.values["print_sequence"] == process.values["print_sequence"])
    #expect(original.values["first_layer_print_sequence"] == .list([]) && original.values["other_layers_print_sequence"] == .list([]))
    try await set(.printSequence, .text("by object"), first)
    try await set(.skirtStartAngle, .text("45.0"), first)
    try await set(.plateType, .text("Engineering Plate"), first)
    try await engine.changeSetting("skirt_start_angle", to: .text("10"), in: .process, slot: 0)
    #expect(try await settings(first).changed == ["print_sequence": .text("by layer"), "skirt_start_angle": .text("10"), "curr_bed_type": .text(type)])
    #expect(try await value(.skirtStartAngle, first) == .text("45"))
    #expect(try await value(.plateType, first) == .text("Engineering Plate"))
    #expect(try await value(.skirtStartAngle, second) == .text("10"))
    #expect(try await settings(second).changed.isEmpty)
    #expect(try await engine.plate().type == type)
    #expect(try await engine.settings(.process, slot: 0).values["print_sequence"] == .text("by layer"))

    // The type of this plate counts, here one that the filament does not hold on.
    try await engine.addFile(cube, to: second)
    await refuses(.validationError) { _ = try await engine.slice(first) { _ in } }
    #expect(try await engine.slice(second) { _ in }.summary.layers == 100)
    try await engine.resetPlateSetting("curr_bed_type", of: first)
    #expect(try await engine.slice(first) { _ in }.summary.layers == 100)

    // Values that it cannot have
    let before = try await settings(first)
    await refuses(.validationError) { try await set(.plateType, .text("Glass"), first) }
    await refuses(.validationError) { try await set(.printSequence, .text("by chance"), first) }
    await refuses(.validationError) { try await set(.skirtStartAngle, .text("1000"), first) }
    await refuses(.validationError) { try await set(.firstLayerOrder, .list(["2"]), first) }
    await refuses(.validationError) { try await set(.otherLayersOrder, SettingValue([FilamentOrder(layers: 1...5, slots: [0])]), first) }
    await refuses(.validationError) { try await set(.otherLayersOrder, .list(["2", "5"]), first) }
    await refuses(.invalidArgument) { try await set(.firstLayerOrder, .text("1"), first) }
    await refuses(.invalidArgument) { try await set(.spiralMode, .list(["1"]), first) }
    await refuses(.invalidArgument) { try await engine.changePlateSetting("wall_loops", to: .text("3"), of: first) }
    await refuses(.invalidArgument) { try await engine.resetPlateSetting("wall_loops", of: first) }
    #expect(try await settings(first) == before)
    #expect(try await engine.plateSettingRules(of: first).allSatisfy { original.values[$0.key] != nil })
    try await engine.resetPlateSetting(nil, of: first)
    try await engine.resetSetting(nil, in: .process, slot: 0)
    #expect(try await settings(first) == original)

    // Orders of filaments follow the slots.
    for slot in 1...2 { try await engine.selectPreset(.filament, slot: slot, name: pla) }
    let orders = [FilamentOrder(layers: 2...9, slots: [2, 0, 1]), FilamentOrder(layers: 10...FilamentOrder.top, slots: [1, 2, 0])]
    try await set(.firstLayerOrder, .list(["3", "1", "2"]), first)
    try await set(.otherLayersOrder, SettingValue(orders), first)
    #expect(try await value(.otherLayersOrder, first)?.filamentOrders(filaments: 3) == orders)
    await refuses(.validationError) { try await set(.firstLayerOrder, .list(["3", "1"]), first) }
    let withOrders = try await engine.snapshot(of: first)
    try await engine.removeFilament(slot: 0)
    #expect(try await value(.firstLayerOrder, first) == .list(["2", "1"]))
    #expect(try await value(.otherLayersOrder, first)?.filamentOrders(filaments: 2)?.map(\.slots) == [[1, 0], [0, 1]])
    try await engine.selectPreset(.filament, slot: 2, name: pla)
    #expect(try await value(.firstLayerOrder, first) == .list(["2", "1", "3"]))
    #expect(try await value(.otherLayersOrder, first)?.filamentOrders(filaments: 3)?.map(\.slots) == [[1, 0, 2], [0, 1, 2]])
    try await set(.firstLayerOrder, .list([]), first) // as a reset
    #expect(try await settings(first).changed.keys.sorted() == ["other_layers_print_sequence"])
    try await engine.restore(withOrders, in: first)
    #expect(try await value(.firstLayerOrder, first) == .list(["2", "1", "3"]))

    // Names, and undo
    #expect(try await engine.plateName(of: first).isEmpty)
    try await engine.setPlateName("Zażółć & <1/2> 🦕", of: first)
    #expect(try await engine.plateName(of: first) == "Zażółć & <1/2> 🦕")
    for name in ["two\nlines", String(repeating: "x", count: 251), "a\0b"] { await refuses(.validationError) { try await engine.setPlateName(name, of: first) } }
    let named = try await engine.snapshot(of: first)
    try await engine.setPlateName("", of: first)
    try await engine.resetPlateSetting(nil, of: first)
    try await engine.restore(named, in: first)
    #expect(try await engine.plateName(of: first) == "Zażółć & <1/2> 🦕")
    #expect(try await settings(first).changed.count == 2)
    #expect(try await engine.plateName(of: second).isEmpty)

    // Objects change the plate.
    func objects(_ project: ProjectID) async throws -> [ModelObject] { try await engine.objects(in: project) }
    let id = try await objects(first)[0].id
    try await engine.changeSetting("wall_loops", to: .text("6"), of: id, part: nil, in: first)
    try await engine.selectFilament(2, for: id, part: nil, in: first)
    try await engine.placeObject(id, at: ObjectPlacement(position: [60, 70, 0], rotation: [0, 0, 30]), in: first)
    let range = try await engine.addLayerRange(from: 2, to: 5, of: id, in: first)
    let object = try await objects(first)[0], undo = try await engine.snapshot(of: first)
    let painting = try await engine.openPainting(.supports, of: id, in: first)
    #expect(try await engine.moveObject(id, from: first, to: second) == id)
    #expect(try await objects(first).isEmpty)
    #expect(try await objects(second).last == object)
    #expect(try await engine.settings(of: id, part: nil, in: second).values["wall_loops"] == .text("6"))
    await refuses(.invalidArgument) { try await engine.applyPainting(painting) }
    await engine.closePainting(painting)
    await refuses(.invalidArgument) { try await engine.moveObject(id, from: first, to: second) }
    await refuses(.invalidArgument) { try await engine.moveObject(id, from: second, to: second) }
    await refuses(.invalidArgument) { try await engine.moveObject(id, from: second, to: ProjectID(rawValue: 987654)) }
    let copied = try await engine.copyObject(id, from: second, to: first)
    let copy = try await objects(first)[0]
    #expect(copied != id && copy.id == copied && copy.placement.position == object.placement.position && copy.filament == 2)
    #expect(copy.changed == ["wall_loops"] && copy.parts[0].id != object.parts[0].id)
    #expect(object.layerRanges.map(\.id) == [range] && copy.layerRanges.map(\.from) == [2] && copy.layerRanges[0].id != range)
    try await engine.changeSetting("wall_loops", to: .text("7"), of: copied, part: copy.layerRanges[0].id, in: first)
    #expect(try await engine.settings(of: id, part: range, in: second).values["wall_loops"] == .text("6"))
    // The object is in both projects after an undo in only one of them.
    try await engine.restore(undo, in: first)
    let again = try await engine.moveObject(id, from: first, to: second), all = try await objects(second)
    #expect(again != id && all.map(\.id).suffix(2) == [id, again] && Set(all.flatMap { [$0.id] + $0.parts.map(\.id) + $0.layerRanges.map(\.id) }).count == 8)
    try await engine.removeObject(again, from: second)

    try await checkPlateFileRules(engine, first, second)

    for project in [first, second] { await engine.destroyProject(project) }
    while try await engine.selection().filaments.count > 1 { try await engine.removeFilament(slot: 1) }
    #expect(try await engine.selection() == selection)
    #expect(try await engine.plate().type == type)
    #expect(try await engine.settings(.process, slot: 0) == process)
}

/// Saves the two plates with an empty one between them, and opens all again. Needs 3 filaments.
private func checkPlateFileRules(_ engine: any SlicerEngine, _ first: ProjectID, _ second: ProjectID) async throws {
    let folder = URL.temporaryDirectory.appending(path: "Plates-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let url = folder.appending(path: "plates.3mf"), empty = try await engine.createProject()
    func refuses(_ kind: EngineError.Kind, at location: SourceLocation = #_sourceLocation, _ call: () async throws -> Void) async {
        await #expect(sourceLocation: location) { try await call() } throws: { ($0 as? EngineError)?.kind == kind }
    }
    try await engine.addFile(#require(MockFixtures.modelURL("cube-20mm.stl")), to: first)
    try await engine.setPlateName("Nothing yet", of: empty)
    try await engine.changePlateSetting("spiral_mode", to: .text("1"), of: empty)
    try await engine.changePlateSetting("curr_bed_type", to: .text("High Temp Plate"), of: second)

    let asked = OSAllocatedUnfairLock(initialState: [ProjectID: [ObjectID]]())
    let projects = [first, empty, second]
    try await engine.exportProjects(projects, to: url) { project, picture in
        asked.withLock { $0[project, default: []] += picture.objects.map(\.id) }
        return picture.view == .front ? [UInt8](repeating: 200, count: picture.width * picture.height * 4) : nil
    }
    // Each picture shows its plate alone. There is none of an empty one.
    #expect(try await asked.withLock(\.self) == [first: engine.objects(in: first).map(\.id), second: engine.objects(in: second).map(\.id)])
    let data = try Data(contentsOf: url)
    #expect([1, 2, 3].map { data.range(of: Data("Metadata/plate_\($0).png".utf8)) != nil } == [true, false, true])

    let plates = try await engine.filePlates(url)
    #expect(plates.map(\.number) == [1, 2, 3] && plates.map(\.name) == ["Zażółć & <1/2> 🦕", "Nothing yet", ""])
    #expect(plates.map(\.objects.count) == [1, 0, 2])
    #expect(plates.map(\.settings) == [["first_layer_print_sequence", "other_layers_print_sequence"], ["spiral_mode"], ["curr_bed_type"]])

    try await engine.applyFileSettings(url)
    for (plate, project) in zip(plates, projects) {
        let opened = try await engine.createProject()
        if !plate.objects.isEmpty { try await engine.addFile(url, plate: plate.number, to: opened) }
        // Nothing is used before the app asks for it.
        #expect(try await engine.plateName(of: opened).isEmpty)
        #expect(try await engine.plateSettings(of: opened).changed.isEmpty)
        for object in try await engine.objects(in: opened) {
            #expect(try await engine.takeOver([.settings, .painting, .places], for: object.id, in: opened).isEmpty)
        }
        #expect(try await engine.takeOverPlate(plate.number, of: url, in: opened).isEmpty)
        #expect(try await engine.plateName(of: opened) == plate.name)
        #expect(try await engine.plateSettings(of: opened) == engine.plateSettings(of: project))
        let (was, now) = (try await engine.objects(in: project), try await engine.objects(in: opened))
        #expect(now.map(\.name) == was.map(\.name) && now.map(\.filament) == was.map(\.filament) && now.map(\.changed) == was.map(\.changed))
        #expect(zip(now, was).allSatisfy { simd_distance($0.placement.position, $1.placement.position) < 1e-3 })
        await engine.destroyProject(opened)
    }

    // With other filaments than in the file, and another printer
    try await engine.removeFilament(slot: 2)
    let warnings = try await engine.takeOverPlate(1, of: url, in: empty)
    #expect(warnings.map(\.setting) == ["first_layer_print_sequence", "other_layers_print_sequence"] && warnings.allSatisfy { !$0.text.isEmpty })
    #expect(try await engine.plateSettings(of: empty).values["first_layer_print_sequence"] == .list(["2", "1"]))

    // Failures change nothing.
    let before = try await engine.plateSettings(of: empty), model = try #require(MockFixtures.modelURL("cube-20mm.stl"))
    for number in [0, 4, -1, .max] { await refuses(.invalidArgument) { try await engine.takeOverPlate(number, of: url, in: empty) } }
    await refuses(.invalidArgument) { try await engine.takeOverPlate(1, of: model, in: empty) }
    await refuses(.fileError) { try await engine.takeOverPlate(1, of: folder.appending(path: "missing.3mf"), in: empty) }
    #expect(try await engine.plateSettings(of: empty) == before)
    #expect(try await engine.plateName(of: empty) == "Zażółć & <1/2> 🦕")
    let other = folder.appending(path: "other.3mf")
    await refuses(.invalidArgument) { try await engine.exportProjects([], to: other, pictures: nil) }
    await refuses(.invalidArgument) { try await engine.exportProjects([first, first], to: other, pictures: nil) }
    await refuses(.invalidArgument) { try await engine.exportProjects([first, ProjectID(rawValue: 987654)], to: other, pictures: nil) }
    var many: [ProjectID] = []
    for _ in 0..<37 { many.append(try await engine.createProject()) }
    await refuses(.validationError) { try await engine.exportProjects(many, to: other, pictures: nil) }
    #expect(!FileManager.default.fileExists(atPath: other.path(percentEncoded: false)))
    for project in many + [empty] { await engine.destroyProject(project) }

    // One plate has them in its file too.
    try await engine.exportProject(first, to: other)
    #expect(try await engine.filePlates(other).map(\.name) == ["Zażółć & <1/2> 🦕"])
}
