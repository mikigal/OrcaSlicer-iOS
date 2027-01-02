import Foundation
import simd
import Testing
@testable import SlicerEngine

private func triangles(_ mesh: ObjectMesh) -> [[SIMD3<Float>]] {
    stride(from: 0, to: mesh.indices.count, by: 3).map { start in
        (0..<3).map { let i = Int(mesh.indices[start + $0]) * 3; return SIMD3(mesh.positions[i..<i + 3]) }
    }
}

private func area(_ mesh: ObjectMesh) -> Float {
    triangles(mesh).reduce(0) { $0 + length(cross($1[1] - $1[0], $1[2] - $1[0])) / 2 }
}

/// What the contract promises about painting, for MockEngine and the real core. Needs an engine with the X1 Carbon selected and
/// one filament. Shapes of brushes and their effect on a print are tested in ios/Core/tests.
func checkPaintingRules(_ engine: any SlicerEngine) async throws {
    let project = try await engine.createProject()
    try await engine.addFile(#require(MockFixtures.modelURL("cube-20mm.stl")), to: project)
    let object = try #require(try await engine.objects(in: project).first), id = object.id
    #expect(object.painted.isEmpty)

    let mesh = try await engine.mesh(of: id, in: project)
    let top = try #require(triangles(mesh).firstIndex { $0.allSatisfy { $0.z > 19.99 } })
    let hit = SurfaceHit(triangle: top, point: triangles(mesh)[top].reduce(.zero, +) / 3)

    let painting = try await engine.openPainting(.seam, of: id, in: project)
    func painted(_ value: Int) async throws -> Float { area(try await engine.paintedMesh(value, in: painting)) }
    #expect(try await painted(1) == 0)
    #expect(abs(try await painted(0) - 2400) < 1)
    #expect(try await engine.applyPainting(painting) == false)

    // The whole side, and not around its edges.
    try await engine.paint([hit], with: PaintBrush(.fill(angle: 30), value: 1), in: painting)
    #expect(abs(try await painted(1) - 400) < 1)
    #expect(triangles(try await engine.paintedMesh(1, in: painting)).allSatisfy { $0.allSatisfy { abs($0.z - 20) < 0.01 } })
    #expect(abs(try await painted(0) - 2000) < 1)

    // Nothing reaches the project before it is applied, and the object can be moved meanwhile.
    #expect(try await engine.objects(in: project)[0].painted.isEmpty)
    var placement = object.placement
    placement.position.x += 30
    try await engine.placeObject(id, at: placement, in: project)
    #expect(triangles(try await engine.paintedMesh(1, in: painting)).allSatisfy { $0.allSatisfy { $0.x > 147.9 } })
    #expect(try await engine.applyPainting(painting))
    #expect(try await engine.applyPainting(painting) == false)
    #expect(try await engine.objects(in: project)[0].painted == [.seam])

    // Another painting starts with what is there. Each brush changes something, and 0 takes it away.
    await engine.closePainting(painting)
    await #expect { try await engine.clearPainting(painting) } throws: { ($0 as? EngineError)?.kind == .invalidArgument }
    let again = try await engine.openPainting(.seam, of: id, in: project)
    let moved = SurfaceHit(triangle: top, point: hit.point + [30, 0, 0])
    for shape in [PaintBrush.Shape.triangle, .sphere(radius: 2), .circle(radius: 2, camera: [158, 128, 300]), .band(height: 3)] {
        let low = SurfaceHit(triangle: top, point: moved.point - [0, 0, shape == .band(height: 3) ? 2 : 0])
        try await engine.paint([low], with: PaintBrush(shape, value: 2), in: again)
        #expect(area(try await engine.paintedMesh(2, in: again)) > 1, "\(shape)")
        try await engine.paint([moved], with: PaintBrush(.fill(angle: 180), value: 0), in: again)
        #expect(area(try await engine.paintedMesh(2, in: again)) == 0, "\(shape)")
    }
    try await engine.clearPainting(again)
    #expect(try await engine.applyPainting(again))
    #expect(try await engine.objects(in: project)[0].painted.isEmpty)

    for wrong in [PaintBrush(.sphere(radius: 0), value: 1), PaintBrush(.sphere(radius: .nan), value: 1), PaintBrush(.fill(angle: -1), value: 1),
                  PaintBrush(.triangle, value: 3), PaintBrush(.triangle, value: -1), PaintBrush(.triangle, value: 1, overhangs: 100)] {
        await #expect { try await engine.paint([moved], with: wrong, in: again) } throws: { ($0 as? EngineError)?.kind == .invalidArgument }
    }
    await #expect { try await engine.paint([moved, SurfaceHit(triangle: 12, point: .zero)], with: PaintBrush(.triangle, value: 1), in: again) }
        throws: { ($0 as? EngineError)?.kind == .invalidArgument }
    #expect(area(try await engine.paintedMesh(1, in: again)) == 0)
    // There is one filament slot, so only the values 0 and 1.
    let filaments = try await engine.openPainting(.filaments, of: id, in: project)
    try await engine.paint([moved], with: PaintBrush(.triangle, value: 1), in: filaments)
    await #expect { try await engine.paint([moved], with: PaintBrush(.triangle, value: 2), in: filaments) }
        throws: { ($0 as? EngineError)?.kind == .invalidArgument }

    // After a filament is removed the values mean other filaments.
    try await engine.selectPreset(.filament, slot: 1, name: engine.selection().filaments[0])
    let two = try await engine.openPainting(.filaments, of: id, in: project)
    try await engine.paint([moved], with: PaintBrush(.triangle, value: 2), in: two)
    #expect(try await engine.applyPainting(two))
    try await engine.removeFilament(slot: 1)
    await #expect { _ = try await engine.applyPainting(two) } throws: { ($0 as? EngineError)?.kind == .invalidArgument }
    #expect(try await engine.objects(in: project)[0].painted.isEmpty)

    try await engine.removeObject(id, from: project)
    await #expect { _ = try await engine.applyPainting(again) } throws: { ($0 as? EngineError)?.kind == .invalidArgument }
    await #expect { _ = try await engine.openPainting(.seam, of: id, in: project) } throws: { ($0 as? EngineError)?.kind == .invalidArgument }
}
