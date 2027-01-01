import Foundation
import simd
import Testing
@testable import SlicerEngine

private func box(_ mesh: ObjectMesh) -> (min: SIMD3<Float>, max: SIMD3<Float>) {
    stride(from: 0, to: mesh.positions.count, by: 3).map { SIMD3(mesh.positions[$0..<$0 + 3]) }
        .reduce((SIMD3(repeating: .infinity), SIMD3(repeating: -.infinity))) { (pointwiseMin($0.0, $1), pointwiseMax($0.1, $1)) }
}

private func near(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ tolerance: Double = 1e-6) -> Bool { simd_reduce_max(abs(a - b)) < tolerance }

/// What the contract promises about moving, rotating and scaling, for MockEngine and the real core. Needs an engine with
/// the X1 Carbon selected.
func checkPlacementRules(_ engine: any SlicerEngine) async throws {
    let project = try await engine.createProject()
    try await engine.addFile(#require(MockFixtures.modelURL("plate-40x30x4mm.obj")), to: project)
    let first = try #require(try await engine.objects(in: project).first), id = first.id
    #expect(near(first.placement.position, [128, 128, 0]))
    #expect(first.placement.rotation == .zero && near(first.placement.scale, .one, 1e-12))
    let mesh = try await engine.mesh(of: id, in: project)

    /// Places the object, and checks what the engine reports against the mesh it gives.
    func place(_ placement: ObjectPlacement, min lo: SIMD3<Double>, max hi: SIMD3<Double>) async throws -> ModelObject {
        try await engine.placeObject(id, at: placement, in: project)
        let object = try #require(try await engine.objects(in: project).first), now = try await engine.mesh(of: id, in: project)
        let bounds = box(now)
        #expect(near(SIMD3(bounds.min), lo, 1e-3) && near(SIMD3(bounds.max), hi, 1e-3), "\(placement): \(bounds)")
        #expect(near(SIMD3(object.size), hi - lo, 1e-3))
        // The mesh from the start with the new matrix is the mesh of now.
        let change = object.matrix * first.matrix.inverse
        for i in stride(from: 0, to: mesh.positions.count, by: 3) {
            let moved = change * SIMD4(SIMD3<Double>(SIMD3(mesh.positions[i..<i + 3])), 1)
            #expect(near([moved.x, moved.y, moved.z], SIMD3<Double>(SIMD3(now.positions[i..<i + 3])), 1e-3))
        }
        return object
    }

    var placement = first.placement
    placement.position = [50, 200.5, 12] // nothing floats
    var object = try await place(placement, min: [30, 185.5, 0], max: [70, 215.5, 4])
    #expect(near(object.placement.position, [50, 200.5, 0]))
    placement.position.z = -1.5
    object = try await place(placement, min: [30, 185.5, -1.5], max: [70, 215.5, 2.5])
    #expect(near(object.placement.position, placement.position))

    placement = ObjectPlacement(position: [128, 128, 0], rotation: [90, 0, 90], scale: [2, 1, 1])
    object = try await place(placement, min: [126, 88, 0], max: [130, 168, 30])
    #expect(near(object.placement.rotation, placement.rotation) && near(object.placement.scale, placement.scale))
    // Around an axis of the plate, whatever the object's own rotation is.
    _ = try await place(object.placement.rotated(by: 90, around: [0, 1, 0]), min: [113, 88, 0], max: [143, 168, 4])

    placement = ObjectPlacement(position: [128, 128, 0], rotation: [0, 0, 200])
    try await engine.placeObject(id, at: placement, in: project)
    #expect(near(try #require(try await engine.objects(in: project).first).placement.rotation, [0, 0, -160]))

    let last = try await engine.objects(in: project)
    for wrong in [ObjectPlacement(position: [128, 128, 0], scale: [1, 0, 1]), ObjectPlacement(position: [.nan, 128, 0]),
                  ObjectPlacement(position: [128, 128, 0], rotation: [0, .infinity, 0])] {
        await #expect { try await engine.placeObject(id, at: wrong, in: project) } throws: { ($0 as? EngineError)?.kind == .invalidArgument }
    }
    #expect(try await engine.objects(in: project) == last)
    await #expect { try await engine.placeObject(id + 1000, at: placement, in: project) } throws: {
        ($0 as? EngineError)?.kind == .invalidArgument
    }

    // The slice follows.
    _ = try await place(ObjectPlacement(position: [60, 60, -1], rotation: [90, 0, 0]), min: [40, 58, -1], max: [80, 62, 29])
    #expect(try await engine.slice(project) { _ in }.summary.layers == 145)
    try await engine.placeObject(id, at: ObjectPlacement(position: [5, 60, 0]), in: project)
    await #expect { _ = try await engine.slice(project) { _ in } } throws: { ($0 as? EngineError)?.kind == .validationError }
    await engine.destroyProject(project)
}
