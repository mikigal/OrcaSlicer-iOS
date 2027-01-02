import Foundation
import Testing
@testable import SlicerEngine

private typealias Outline = (min: SIMD2<Double>, max: SIMD2<Double>)

private func outline(_ object: ModelObject) -> Outline {
    // Only for objects that stand square on the plate; their centre is then the middle of their box.
    let center = SIMD2(object.placement.position.x, object.placement.position.y), half = SIMD2(object.size[0], object.size[1]) / 2
    return (center - half, center + half)
}

private func gap(_ a: Outline, _ b: Outline) -> Double {
    let apart = pointwiseMax(b.min - a.max, a.min - b.max)
    return max(apart.x, apart.y)
}

private func smallestGap(_ objects: [ModelObject]) -> Double {
    let outlines = objects.map(outline)
    var smallest = Double.infinity
    for i in outlines.indices {
        for j in outlines.indices.dropFirst(i + 1) { smallest = min(smallest, gap(outlines[i], outlines[j])) }
    }
    return smallest
}

private func isOnPlate(_ object: ModelObject, _ plate: BuildPlate) -> Bool {
    let (lo, hi) = plate.bounds, outline = outline(object)
    return outline.min.x >= lo.x && outline.min.y >= lo.y && outline.max.x <= hi.x && outline.max.y <= hi.y
}

private func project(_ models: [String], in engine: any SlicerEngine) async throws -> ProjectID {
    let project = try await engine.createProject()
    for model in models { try await engine.addFile(#require(MockFixtures.modelURL(model)), to: project) }
    return project
}

private func expectInvalid(_ call: () async throws -> Void) async {
    await #expect { try await call() } throws: { ($0 as? EngineError)?.kind == .invalidArgument }
}

/// What the contract promises about turning objects for printing, for MockEngine and the real core. Needs an engine with the
/// X1 Carbon selected.
func checkOrientRules(_ engine: any SlicerEngine) async throws {
    let project = try await project(["plate-40x30x4mm.obj", "plate-40x30x4mm.obj"], in: engine)
    let ids = try await engine.objects(in: project).map(\.id)
    for (i, id) in ids.enumerated() {
        let tilted = ObjectPlacement(position: [60 + 100 * Double(i), 90, -2], rotation: [70, 25, 40], scale: [1, 2, 0.5])
        try await engine.placeObject(id, at: tilted, in: project)
    }
    let before = try await engine.objects(in: project)

    await expectInvalid { try await engine.orient([ids[0], ids[1] + 1000], in: project) }
    try await engine.orient([], in: project)
    #expect(try await engine.objects(in: project) == before)

    try await engine.orient([ids[1]], in: project)
    let one = try await engine.objects(in: project)
    #expect(one[0] == before[0])
    #expect(abs(one[1].size[2] - 2) < 1e-3, "It lies on its largest side")

    try await engine.orient(nil, in: project)
    for (i, object) in try await engine.objects(in: project).enumerated() {
        #expect(abs(object.size[2] - 2) < 1e-3)
        let placement = object.placement
        #expect(abs(placement.position.x - before[i].placement.position.x) < 1e-6 && abs(placement.position.y - 90) < 1e-6)
        #expect(placement.position.z == 0)
        #expect(abs(placement.scale.y - 2) < 1e-6 && abs(placement.scale.z - 0.5) < 1e-6)
    }
    await engine.destroyProject(project)
    await expectInvalid { try await engine.orient(nil, in: project) }
}

/// What the contract promises about spreading objects over the plate. Needs an engine with the X1 Carbon selected.
func checkArrangeRules(_ engine: any SlicerEngine) async throws {
    let plate = try await engine.plate()
    let project = try await project(["cube-20mm.stl", "plate-40x30x4mm.obj", "cube-20mm.stl"], in: engine)
    let start = try await engine.objects(in: project), ids = start.map(\.id)
    try #require(ids.count == 3)
    #expect(smallestGap(start) < 0)

    #expect(try await engine.arrange(in: project) == [])
    var objects = try await engine.objects(in: project)
    #expect(smallestGap(objects) > 1)
    #expect(objects.allSatisfy { isOnPlate($0, plate) })
    for (object, old) in zip(objects, start) {
        #expect(object.placement.rotation == old.placement.rotation && object.placement.scale == old.placement.scale)
        #expect(abs(object.placement.position.x - 128) < 60 && abs(object.placement.position.y - 128) < 60, "Near the middle")
    }

    // A new object finds room, and the others stay.
    try await engine.addFile(#require(MockFixtures.modelURL("plate-40x30x4mm.obj")), to: project)
    let new = try #require(try await engine.objects(in: project).last).id
    #expect(try await engine.arrange([new], in: project) == [])
    let more = try await engine.objects(in: project)
    #expect(Array(more.dropLast()) == objects)
    #expect(smallestGap(more) > 1 && more.allSatisfy { isOnPlate($0, plate) })

    #expect(try await engine.arrange(nil, in: project, options: ArrangeOptions(spacing: 20)) == [])
    objects = try await engine.objects(in: project)
    #expect(smallestGap(objects) >= 20 - 1e-3)

    for spacing in [-1, .nan, .infinity] as [Double] {
        await expectInvalid { try await engine.arrange(nil, in: project, options: ArrangeOptions(spacing: spacing)) }
    }
    await expectInvalid { try await engine.arrange([ids[0], new + 1000], in: project) }
    #expect(try await engine.arrange([], in: project) == [])
    #expect(try await engine.objects(in: project) == objects)

    // No room for the third large one: it stands beside the plate and is not printed.
    for (id, scale) in zip(ids, [SIMD3(11, 5, 0.1), SIMD3(5.5, 3.3, 0.5), SIMD3(11, 5, 0.1)]) {
        try await engine.placeObject(id, at: ObjectPlacement(position: [128, 128, 0], scale: scale), in: project)
    }
    try await engine.removeObject(new, from: project)
    let outside = try await engine.arrange(in: project)
    #expect(outside.count == 1)
    for object in try await engine.objects(in: project) {
        #expect(isOnPlate(object, plate) == !outside.contains(object.id))
        if outside.contains(object.id) { #expect(outline(object).min.x > plate.bounds.max.x) }
    }
    #expect(try await engine.slice(project) { _ in }.summary.warnings.count == 1)

    // Larger than the plate.
    let long = ObjectPlacement(position: [128, 128, 0], scale: [14.5, 0.5, 0.5])
    try await engine.placeObject(ids[0], at: long, in: project)
    let before = try await engine.objects(in: project)
    #expect(try await engine.arrange([ids[0]], in: project) == [ids[0]])
    #expect(try await engine.objects(in: project) == before)
    // From corner to corner it fits.
    try await engine.removeObject(ids[1], from: project)
    try await engine.removeObject(ids[2], from: project)
    #expect(try await engine.arrange(nil, in: project, options: ArrangeOptions(allowRotation: true)) == [])
    let turned = try #require(try await engine.objects(in: project).first)
    #expect(turned.size[0] < 256 && turned.size[1] < 256 && turned.placement.rotation.z != 0)
    await engine.destroyProject(project)
}
