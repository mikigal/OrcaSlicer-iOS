import Foundation
import simd
import Testing
@testable import SlicerEngine

private func isNear(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ tolerance: Double = 1e-4) -> Bool { simd_reduce_max(simd_abs(a - b)) < tolerance }

/// The box around a part on the plate.
private func extent(of part: PartID, _ object: ObjectID, in project: ProjectID, _ engine: any SlicerEngine) async throws -> TestBox {
    let positions = try await engine.mesh(of: object, part: part, in: project).positions
    return stride(from: 0, to: positions.count, by: 3).map { SIMD3<Double>(SIMD3(positions[$0..<$0 + 3])) }
        .reduce((SIMD3(repeating: .infinity), SIMD3(repeating: -.infinity))) { (pointwiseMin($0.0, $1), pointwiseMax($0.1, $1)) }
}

/// What the contract promises about the parts of an object, for MockEngine and the real core. Needs an engine with the X1 Carbon
/// selected, and leaves it that way. What parts do to a slice is tested in ios/Core/tests.
func checkModifierRules(_ engine: any SlicerEngine) async throws {
    let project = try await engine.createProject()
    try await engine.addFile(#require(MockFixtures.modelURL("cube-20mm.stl")), to: project) // from 118 to 138
    let start = try await engine.objects(in: project)[0], id = start.id, cube = start.parts[0]
    func object() async throws -> ModelObject { try #require(try await engine.objects(in: project).first { $0.id == id }) }
    func part(_ id: PartID) async throws -> ModelPart { try #require(try await object().parts.first { $0.id == id }) }
    func refuses(_ kind: EngineError.Kind, at location: SourceLocation = #_sourceLocation, _ call: () async throws -> Void) async {
        await #expect(sourceLocation: location) { try await call() } throws: { ($0 as? EngineError)?.kind == kind }
    }
    /// All but the parts.
    func isSame(_ a: ModelObject, _ b: ModelObject) -> Bool {
        a.size == b.size && a.placement == b.placement && a.matrix == b.matrix && a.triangles == b.triangles && a.name == b.name && a.changed == b.changed
    }
    #expect(cube.size == [20, 20, 20] && isNear(cube.placement.position, [128, 128, 10]) && cube.placement.scale == .one)

    // Shapes stand at the right end of the front side.
    for shape in PartShape.allCases {
        let size = try await engine.defaultSize(of: shape, in: project)
        #expect(size.count == shape.dimensions.count && size.allSatisfy { $0 > 0 })
        let added = try await part(engine.addShape(shape, as: .modifier, to: id, in: project))
        #expect(added.name == "Generic-\("\(shape)".capitalized)" && added.type == .modifier && added.filament == nil && added.changed.isEmpty)
        #expect(added.triangles >= 12 && isNear(added.placement.rotation, .zero) && isNear(added.placement.scale, .one))
        if shape == .slab {
            #expect(added.size == [30, 30, 10] && isNear(added.placement.position, [128, 128, 5]))
        } else {
            #expect(isNear(added.placement.position, [138, 118, 0] + SIMD3(added.size) / 2))
        }
        #expect(try await isSame(object(), start))
        try await engine.removePart(added.id, of: id, in: project)
        #expect(try await object() == start)
    }
    #expect(try await engine.defaultSize(of: .cube, in: project) == [25.6, 25.6, 25.6])
    for (shape, size, box) in [(.cube, [3, 4, 5], [3, 4, 5]), (.cylinder, [6, 9], [6, 6, 9]), (.sphere, [7], [7, 7, 7]), (.cone, [6, 9], [6, 6, 9]),
                               (.disc, [6, 1], [6, 6, 1]), (.torus, [10, 3], [16, 16, 3])] as [(PartShape, [Double], SIMD3<Double>)] {
        let added = try await engine.addShape(shape, size: size, as: .negative, to: id, in: project)
        #expect(isNear(SIMD3(try await part(added).size), box, 0.02))
        try await engine.removePart(added, of: id, in: project)
    }
    for size in [[5, 5], [5, 5, 5, 5], [0, 5, 5], [5, .nan, 5], [5, 5, 10001]] {
        await refuses(.invalidArgument) { _ = try await engine.addShape(.cube, size: size, as: .modifier, to: id, in: project) }
    }
    await refuses(.invalidArgument) { _ = try await engine.addShape(.cube, as: .seam, to: id, in: project) }
    await refuses(.invalidArgument) { _ = try await engine.addShape(.cube, as: .part, to: 987654, in: project) }

    // Printed parts come first, then in the order of the types.
    var ids: [PartID] = []
    for type in [ModelPart.PartType.supportEnforcer, .supportBlocker, .modifier, .negative] {
        ids.insert(try await engine.addShape(.cube, size: [4, 6, 8], as: type, to: id, in: project), at: 0)
    }
    #expect(try await object().parts.map(\.type) == [.part, .negative, .modifier, .supportBlocker, .supportEnforcer])
    #expect(try await object().parts.map(\.id) == [cube.id] + ids && Set(ids + [id, cube.id]).count == 6)
    let modifier = ids[1]

    // Placing one leaves the object alone.
    let mesh = try await engine.mesh(of: id, part: modifier, in: project), old = try await part(modifier)
    let wanted = ObjectPlacement(position: [90, 100, -12], rotation: [10, -20, 30], scale: [1, 2, 0.5])
    try await engine.placePart(modifier, of: id, at: wanted, in: project)
    let placed = try await part(modifier)
    #expect(isNear(placed.placement.position, wanted.position) && isNear(placed.placement.rotation, wanted.rotation) && isNear(placed.placement.scale, wanted.scale))
    #expect(try await isSame(object(), start))
    let box = try await extent(of: modifier, id, in: project, engine)
    #expect(isNear((box.min + box.max) / 2, wanted.position, 1e-3) && isNear(box.max - box.min, SIMD3(placed.size), 1e-3))
    // A mesh from before can be drawn with the matrices.
    let drawn = placed.matrix * old.matrix.inverse, now = try await engine.mesh(of: id, part: modifier, in: project)
    #expect(mesh.indices == now.indices && stride(from: 0, to: now.positions.count, by: 3).allSatisfy { i in
        let p = drawn * SIMD4(SIMD3<Double>(SIMD3(mesh.positions[i..<i + 3])), 1)
        return isNear([p.x, p.y, p.z], SIMD3<Double>(SIMD3(now.positions[i..<i + 3])), 1e-3)
    })
    try await engine.placePart(modifier, of: id, at: placed.placement, in: project)
    #expect(try await part(modifier) == placed)
    await refuses(.invalidArgument) { try await engine.placePart(modifier, of: id, at: .init(position: [.nan, 0, 0]), in: project) }
    await refuses(.invalidArgument) { try await engine.placePart(modifier, of: id, at: .init(position: .zero, scale: [1, 0, 1]), in: project) }
    await refuses(.invalidArgument) { try await engine.placePart(modifier, of: id, at: .init(position: [2e7, 0, 0]), in: project) }
    await refuses(.invalidArgument) { try await engine.placePart(987654, of: id, at: wanted, in: project) }

    // It goes along with its object.
    var moved = start.placement
    moved.position += [10, -20, 0]
    try await engine.placeObject(id, at: moved, in: project)
    #expect(isNear(try await part(modifier).placement.position, wanted.position + [10, -20, 0]))
    try await engine.placeObject(id, at: start.placement, in: project)

    // Types, settings and names.
    try await engine.changeSetting("wall_loops", to: .text("5"), of: id, part: modifier, in: project)
    try await engine.changeType(of: modifier, to: .supportBlocker, of: id, in: project)
    let blocker = try await part(modifier)
    #expect(blocker.type == .supportBlocker && blocker.changed.isEmpty)
    await refuses(.invalidArgument) { _ = try await engine.settings(of: id, part: modifier, in: project) }
    try await engine.changeType(of: modifier, to: .modifier, of: id, in: project)
    #expect(try await part(modifier).changed == ["wall_loops"])
    await refuses(.invalidArgument) { try await engine.changeType(of: cube.id, to: .modifier, of: id, in: project) }
    await refuses(.invalidArgument) { try await engine.changeType(of: modifier, to: .seam, of: id, in: project) }
    await refuses(.invalidArgument) { try await engine.removePart(cube.id, of: id, in: project) }
    try await engine.rename(id, part: modifier, to: "  Żebro 1 ", in: project)
    #expect(try await part(modifier).name == "Żebro 1")
    #expect(try await object().name == start.name)
    for name in ["", "  ", "a/b", "a:b", "a\nb"] {
        await refuses(.validationError) { try await engine.rename(id, part: modifier, to: name, in: project) }
        await refuses(.validationError) { try await engine.rename(id, part: nil, to: name, in: project) }
    }

    // Undo
    let before = try await object(), undo = try await engine.snapshot(of: project)
    for part in ids { try await engine.removePart(part, of: id, in: project) }
    #expect(try await object() == start)
    try await engine.restore(undo, in: project)
    #expect(try await object() == before)
    for part in ids { try await engine.removePart(part, of: id, in: project) }
    try await engine.rename(id, part: nil, to: "Cube", in: project) // with its only part
    let renamed = try await object()
    #expect(renamed.name == "Cube" && renamed.parts[0].name == "Cube")

    // A printed part makes the object larger, and it does not float.
    let tower = try await engine.addShape(.cube, size: [5, 5, 50], as: .part, to: id, in: project)
    var larger = try await object()
    #expect(larger.size == [25, 20, 50] && larger.matrix == start.matrix && larger.triangles == 24)
    try await engine.placePart(tower, of: id, at: .init(position: [200, 128, 35]), in: project)
    try await engine.placePart(cube.id, of: id, at: .init(position: [128, 128, 25]), in: project) // everything is 10 or more above the plate
    larger = try await object()
    #expect(abs(larger.placement.position.z) < 1e-6 && abs(larger.size[2] - 50) < 1e-3)
    #expect(isNear(try await part(tower).placement.position, [200, 128, 25]))
    #expect(isNear(try await part(cube.id).placement.position, [128, 128, 15]))
    // What remains goes down, and the object gets its settings.
    try await engine.changeSetting("wall_loops", to: .text("4"), of: id, part: cube.id, in: project)
    try await engine.removePart(tower, of: id, in: project)
    #expect(isNear(try await part(cube.id).placement.position, [128, 128, 10]))
    let left = try await object()
    #expect(left.changed == ["wall_loops"] && left.parts[0].changed.isEmpty)
    try await engine.resetSetting(nil, of: id, part: nil, in: project)

    // What is painted stays on the other parts.
    let painting = try await engine.openPainting(.supports, of: id, in: project)
    try await engine.paint([SurfaceHit(triangle: 0, point: SIMD3(try await engine.mesh(of: id, in: project).positions[0..<3]))],
                           with: PaintBrush(.triangle, value: 1), in: painting)
    #expect(try await engine.applyPainting(painting))
    let helper = try await engine.addShape(.cube, as: .supportEnforcer, to: id, in: project)
    #expect(try await object().painted == [.supports])
    #expect(try await engine.paintedMesh(1, in: painting).triangleCount == 1)
    let other = try await engine.addShape(.cube, as: .part, to: id, in: project)
    #expect(try await object().painted == [.supports])
    await refuses(.invalidArgument) { try await engine.applyPainting(painting) } // another surface now
    try await engine.removePart(helper, of: id, in: project)
    try await engine.removePart(other, of: id, in: project)
    #expect(try await object().painted == [.supports])

    // Files that were drawn together fit together.
    let (body, insert) = (try boxesFile([([100, 50, 5], [120, 70, 25])]), try boxesFile([([105, 55, 20], [109, 59, 28])]))
    defer { for file in [body, insert] { try? FileManager.default.removeItem(at: file) } }
    try await engine.addFile(body, to: project)
    let whole = try await engine.objects(in: project)[1]
    try await engine.placeObject(whole.id, at: .init(position: [60, 60, 0]), in: project)
    let inserted = try await engine.addPart(insert, as: .negative, to: whole.id, in: project)
    let found = try #require(try await engine.objects(in: project)[1].parts.first { $0.id == inserted })
    #expect(found.name == insert.lastPathComponent && found.type == .negative && found.triangles == 12)
    #expect(isNear(found.placement.position, [57, 57, 19]) && isNear(SIMD3(found.size), [4, 4, 8]))
    await refuses(.fileError) { _ = try await engine.addPart(URL.temporaryDirectory.appending(path: "none.stl"), as: .part, to: id, in: project) }
    #expect(try await engine.objects(in: project)[1].parts.count == 2)

    await engine.destroyProject(project)
}
