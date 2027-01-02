import Foundation
import Testing
@testable import SlicerEngine

/// What the contract promises about simplifying, for MockEngine and the real core. Needs an engine with the X1 Carbon selected.
/// How well the looks are kept is tested in ios/Core/tests.
func checkSimplifyRules(_ engine: any SlicerEngine) async throws {
    let project = try await engine.createProject()
    for name in ["cylinder-ascii.stl", "cylinder-ascii.stl", "cube-20mm.stl"] {
        try await engine.addFile(#require(MockFixtures.modelURL(name)), to: project)
    }
    let before = try await engine.objects(in: project)
    let id = before[0].id, triangles = before[0].triangles

    // A wrong call changes nothing.
    for limit in [SimplifyLimit(), .init(maxError: -1), .init(maxError: .nan, keep: 0.5), .init(maxError: .infinity), .init(keep: 1.1), .init(keep: -0.1)] {
        await #expect { try await engine.simplify(id, in: project, to: limit) } throws: { ($0 as? EngineError)?.kind == .invalidArgument }
    }
    await #expect { try await engine.simplify(before[2].id + 1000, in: project, to: SimplifyLimit(keep: 0.5)) } throws: {
        ($0 as? EngineError)?.kind == .invalidArgument
    }
    #expect(try await engine.simplify(id, in: project, to: SimplifyLimit(keep: 1)) == triangles)
    #expect(try await engine.objects(in: project) == before)

    // With a share of the triangles. The open painting belongs to the old shape.
    let painting = try await engine.openPainting(.seam, of: id, in: project)
    let mesh = try await engine.mesh(of: id, in: project)
    let corner = (0..<3).map { mesh.positions[Int(mesh.indices[0]) * 3 + $0] }
    try await engine.paint([SurfaceHit(triangle: 0, point: SIMD3(corner))], with: PaintBrush(.triangle, value: 1), in: painting)
    try await engine.applyPainting(painting)
    #expect(try await engine.objects(in: project)[0].painted == [.seam])

    let half = try await engine.simplify(id, in: project, to: SimplifyLimit(keep: 0.5))
    #expect(half <= triangles / 2 && half >= 4)
    let after = try await engine.objects(in: project)
    #expect(Array(after.dropFirst()) == Array(before.dropFirst()))
    #expect(after[0].triangles == half && after[0].painted.isEmpty)
    #expect(after[0].id == id && after[0].name == before[0].name)
    #expect(after[0].placement.position.z == 0)
    #expect(try await engine.mesh(of: id, in: project).indices.count == half * 3)
    await #expect { try await engine.applyPainting(painting) } throws: { ($0 as? EngineError)?.kind == .invalidArgument }

    // With an error: the more of it, the fewer triangles. A cube cannot do with fewer, and keeps its paint then.
    var last = triangles
    for limit in SimplifyLimit.levels {
        let count = try await engine.simplify(before[1].id, in: project, to: limit)
        #expect(count <= last)
        last = count
    }
    let cube = before[2].id, paintingOfCube = try await engine.openPainting(.seam, of: cube, in: project)
    let top = try await engine.mesh(of: cube, in: project)
    let point = (0..<3).map { top.positions[Int(top.indices[0]) * 3 + $0] }
    try await engine.paint([SurfaceHit(triangle: 0, point: SIMD3(point))], with: PaintBrush(.triangle, value: 1), in: paintingOfCube)
    try await engine.applyPainting(paintingOfCube)
    #expect(try await engine.simplify(cube, in: project, to: SimplifyLimit(maxError: 0.001)) == 12)
    #expect(try await engine.objects(in: project)[2].painted == [.seam])
}
