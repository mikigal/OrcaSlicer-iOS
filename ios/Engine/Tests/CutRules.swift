import Foundation
import simd
import Testing
@testable import SlicerEngine

/// What the contract promises about cutting, for MockEngine and the real core. Needs an engine with the X1 Carbon selected.
func checkCutRules(_ engine: any SlicerEngine) async throws {
    let file = try boxesFile([([0, 0, 0], [40, 20, 20])])
    defer { try? FileManager.default.removeItem(at: file) }
    let project = try await engine.createProject()
    try await engine.addFile(#require(MockFixtures.modelURL("cube-20mm.stl")), to: project)
    try await engine.addFile(file, to: project)
    let id = try await engine.objects(in: project)[1].id
    try await engine.placeObject(id, at: .init(position: [100, 90, 0], rotation: [0, 0, 90], scale: [1, 1, 2]), in: project)
    let start = try await engine.objects(in: project), before = try await engine.snapshot(of: project)
    let mesh = try await engine.mesh(of: id, in: project)
    #expect(near(try await extent(of: id, in: project, engine), ([90, 70, 0], [110, 110, 40])))

    // A plane that misses, or only touches.
    for plane in [CutPlane(point: [0, 0, 50]), .init(point: [0, 0, 40]), .init(point: [0, 0, 0]), .init(point: [110, 110, 40], normal: [1, 2, 3])] {
        #expect(!plane.cuts(mesh))
        let check = try await engine.checkCut(id, with: ObjectCut(plane), in: project)
        #expect(!check.hits && check.section.isEmpty)
        #expect(try await engine.cut(id, with: ObjectCut(plane), in: project) == nil)
    }
    #expect(try await engine.objects(in: project) == start)

    // Two halves, which stand where the object was.
    let level = CutPlane(point: [0, 0, 30], normal: [0, 0, 5])
    #expect(level.cuts(mesh))
    let check = try await engine.checkCut(id, with: ObjectCut(level), in: project)
    #expect(check.hits && check.section.count == 1 && check.connectors.isEmpty)
    for corner in [SIMD3<Double>(90, 70, 30), [110, 70, 30], [110, 110, 30], [90, 110, 30]] {
        #expect(check.section[0].contains { simd_distance($0, corner) < 1e-3 })
    }
    #expect(try await engine.objects(in: project) == start) // nothing has changed
    let halves = try #require(try await engine.cut(id, with: ObjectCut(level), in: project))
    let objects = try await engine.objects(in: project), upper = try #require(halves.upper), lower = try #require(halves.lower)
    #expect(objects.map(\.id) == [start[0].id, upper, lower] && objects[0] == start[0] && upper != id && lower != id)
    #expect(halves.dowels.isEmpty && halves.open.isEmpty)
    #expect(near(try await extent(of: upper, in: project, engine), ([90, 70, 0], [110, 110, 10])))
    #expect(near(try await extent(of: lower, in: project, engine), ([90, 70, 0], [110, 110, 30])))
    for object in objects.dropFirst() {
        #expect(object.name == start[1].name && object.placement.position.z == 0)
        #expect(simd_length(object.placement.rotation) < 1e-6 && simd_distance(object.placement.scale, [1, 1, 1]) < 1e-6)
    }
    await #expect { try await engine.cut(id, with: ObjectCut(level), in: project) } throws: { ($0 as? EngineError)?.kind == .invalidArgument }

    // As parts of the same object.
    try await engine.restore(before, in: project)
    let parts = try #require(try await engine.cut(id, with: ObjectCut(level, upper: .discard, lower: .discard, asParts: true), in: project))
    #expect(parts.upper == id && parts.lower == id)
    let whole = try await engine.objects(in: project)
    #expect(whole.map(\.id) == start.map(\.id) && whole[1].name == start[1].name)
    #expect(simd_distance(whole[1].placement.position, start[1].placement.position) < 1e-4)
    #expect(simd_distance(whole[1].placement.scale, start[1].placement.scale) < 1e-4)
    #expect(near(try await extent(of: id, in: project, engine), ([90, 70, 0], [110, 110, 40])))
    #expect(whole[1].parts.count == 2 && Set(whole[1].parts.map(\.id)).isDisjoint(with: start[1].parts.map(\.id)))
    #expect(try await engine.splitIntoParts(id, in: project) == nil)
    let split = try await engine.splitIntoObjects(id, in: project)
    #expect(split.objects.count == 2 && split.dropped.count == 1)

    // The halves have the settings of the object and of its parts.
    try await engine.restore(before, in: project)
    try await engine.changeSetting("wall_loops", to: .text("5"), of: id, part: nil, in: project)
    try await engine.changeSetting("wall_loops", to: .text("7"), of: id, part: start[1].parts[0].id, in: project)
    let same = try #require(try await engine.cut(id, with: ObjectCut(level), in: project))
    for half in try await engine.objects(in: project).dropFirst() {
        #expect([same.upper, same.lower].contains(half.id) && half.parts.count == 1)
        #expect(try await engine.settings(of: half.id, part: nil, in: project).values["wall_loops"] == .text("5"))
        #expect(try await engine.settings(of: half.id, part: half.parts[0].id, in: project).values["wall_loops"] == .text("7"))
    }

    // An inclined plane, along the long side. One half is thrown away and the other one is turned.
    try await engine.restore(before, in: project)
    let inclined = CutPlane(point: [100, 90, 20], normal: [0, 1, 1]), half = 20 * 2.0.squareRoot()
    var result = try #require(try await engine.cut(id, with: ObjectCut(inclined, upper: .onCut, lower: .discard), in: project))
    #expect(result.lower == nil)
    #expect(near(try await extent(of: #require(result.upper), in: project, engine), ([90, 90 - half, 0], [110, 90 + half, half])))
    #expect(try await engine.objects(in: project).count == 2)
    try await engine.restore(before, in: project)
    result = try #require(try await engine.cut(id, with: ObjectCut(inclined, upper: .discard, lower: .flip), in: project))
    #expect(result.upper == nil)
    let flipped = try await engine.mesh(of: #require(result.lower), in: project).positions
    for i in stride(from: 0, to: flipped.count, by: 3) where flipped[i + 2] < 1e-3 { #expect(abs(flipped[i + 1] - 110) < 1e-3) }

    try await checkConnectorRules(engine, project, id, before)
    try await checkGrooveRules(engine, project, id, before)
    await engine.destroyProject(project)
}

/// The object stands from (90, 70, 0) to (110, 110, 40).
private func checkConnectorRules(_ engine: any SlicerEngine, _ project: ProjectID, _ id: ObjectID, _ before: any ProjectSnapshot) async throws {
    try await engine.restore(before, in: project)
    let start = try await engine.objects(in: project)
    func pin(_ x: Double, _ y: Double, _ kind: CutConnector.Kind = .plug, _ shape: CutConnector.Shape = .circle, depth: Double = 4) -> CutConnector {
        CutConnector(position: [x, y, 0], kind: kind, shape: shape, diameter: 6, depth: depth)
    }
    var cut = ObjectCut(CutPlane(point: [0, 0, 20]))
    cut.connectors = [pin(100, 80), pin(100, 84), pin(100, 100, .dowel, .square), pin(91, 90), pin(130, 90), pin(100, 92, depth: 21)]
    let check = try await engine.checkCut(id, with: cut, in: project)
    #expect(check.connectors.map(\.problem) == [.overlap, .overlap, nil, .outside, .outside, .tooDeep])
    #expect(check.connectors[2].outline.count == 4)
    for connector in zip(cut.connectors, check.connectors) {
        #expect(connector.1.outline.allSatisfy { abs($0.z - 20) < 1e-6 && abs(simd_distance($0, connector.0.position + [0, 0, 20]) - 3) < 1e-6 })
    }

    func expectRefusal(_ cut: ObjectCut, _ location: SourceLocation = #_sourceLocation) async {
        await #expect(sourceLocation: location) { try await engine.cut(id, with: cut, in: project) } throws: { ($0 as? EngineError)?.kind == .invalidArgument }
    }
    await expectRefusal(cut)
    cut.connectors = [pin(100, 80)]
    for change: (inout ObjectCut) -> Void in [
        { $0.plane.normal = .zero }, { $0.plane.point.x = .nan }, { $0.upper = .discard }, { $0.asParts = true },
        { ($0.upper, $0.lower, $0.connectors) = (.discard, .discard, []) }, { $0.connectors[0].diameter = 0 }, { $0.connectors[0].depthTolerance = -1 },
        { ($0.connectors[0].kind, $0.connectors[0].depth) = (.snap, 5) },
    ] {
        var wrong = cut
        change(&wrong)
        await expectRefusal(wrong)
    }
    #expect(try await engine.objects(in: project) == start)

    // A pin on the lower half, and one of its own.
    cut.connectors += [pin(100, 100, .dowel, .square), pin(100, 90, .snap, depth: 7)]
    let result = try #require(try await engine.cut(id, with: cut, in: project))
    #expect(try await engine.objects(in: project).map(\.id) == [start[0].id, #require(result.upper), #require(result.lower)] + result.dowels)
    #expect(near(try await extent(of: #require(result.upper), in: project, engine), ([90, 70, 0], [110, 110, 20])))
    #expect(near(try await extent(of: #require(result.lower), in: project, engine), ([90, 70, 0], [110, 110, 27])))
    try #require(result.dowels.count == 1)
    let side = 3 / 2.0.squareRoot(), dowel = try await extent(of: result.dowels[0], in: project, engine)
    #expect(abs(dowel.min.z) < 1e-3 && abs(dowel.max.z - 8) < 1e-3 && dowel.max.x - dowel.min.x > 2 * side - 1e-3)
}

/// With the same object. Its long side is along y, and so is the groove.
private func checkGrooveRules(_ engine: any SlicerEngine, _ project: ProjectID, _ id: ObjectID, _ before: any ProjectSnapshot) async throws {
    try await engine.restore(before, in: project)
    let start = try await engine.objects(in: project)
    var cut = ObjectCut(CutPlane(point: [100, 90, 20]), groove: CutGroove(depth: 4, width: 8, flapAngle: 60, depthTolerance: 0.5, widthTolerance: 0.5))
    #expect(try await engine.checkCut(id, with: cut, in: project).grooveFits)
    for (change, fits): ((inout ObjectCut) -> Void, Bool?) in [
        ({ $0.groove!.width = 16 }, false), ({ $0.groove!.count = 2 }, false), ({ $0.groove!.depth = 41 }, false), ({ $0.asParts = true }, true),
        ({ $0.groove!.flapAngle = 20 }, nil), ({ $0.groove!.count = 0 }, nil), ({ $0.groove!.widthTolerance = 8 }, nil),
    ] {
        var wrong = cut
        change(&wrong)
        if let fits { #expect(try await engine.checkCut(id, with: wrong, in: project).grooveFits == fits) }
        await #expect { try await engine.cut(id, with: wrong, in: project) } throws: { ($0 as? EngineError)?.kind == .invalidArgument }
    }
    #expect(try await engine.objects(in: project) == start)

    let result = try #require(try await engine.cut(id, with: cut, in: project)), upper = try #require(result.upper), lower = try #require(result.lower)
    #expect(near(try await extent(of: upper, in: project, engine), ([90, 70, 0], [110, 110, 21.5])))
    #expect(near(try await extent(of: lower, in: project, engine), ([90, 70, 0], [110, 110, 22])))
    #expect(try await engine.objects(in: project).dropFirst().map(\.name) == [start[1].name + "_A", start[1].name + "_B"])
    // The lower half is in two pieces where the groove is, and runs through from one side to the other.
    let section = try await engine.checkCut(lower, with: ObjectCut(CutPlane(point: [0, 0, 20])), in: project).section
    try #require(section.count == 2)
    for line in section { #expect(line.map(\.y).min()! < 70.001 && line.map(\.y).max()! > 109.999) }

    // Across, the groove goes through the short side. Two of them have room on the long one.
    try await engine.restore(before, in: project)
    (cut.groove!.direction, cut.groove!.count, cut.groove!.gap) = (90, 2, 5)
    #expect(try await engine.cut(id, with: cut, in: project) != nil)
}
