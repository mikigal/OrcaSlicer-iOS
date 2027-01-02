import Foundation
import simd
import Testing
@testable import SlicerEngine

/// What the contract promises about measuring, for MockEngine and the real core. Needs an engine with the X1 Carbon selected.
/// Circles are tested in ios/Core/tests.
func checkMeasuringRules(_ engine: any SlicerEngine) async throws {
    let project = try await engine.createProject()
    try await engine.addFile(#require(MockFixtures.modelURL("cube-20mm.stl")), to: project)
    let object = try #require(try await engine.objects(in: project).first), middle = object.placement.position
    let mesh = try await engine.mesh(of: object.id, in: project)
    let measuring = try await engine.openMeasuring(in: project)

    /// The point at this place on the cube, whose middle is 0, 0, 0.
    func hit(_ x: Double, _ y: Double, _ z: Double) throws -> SurfaceHit {
        let point = SIMD3<Float>(middle + [x, y, z + 10])
        let triangle = try #require(stride(from: 0, to: mesh.indices.count, by: 3).first { start in
            let c = (0..<3).map { let i = Int(mesh.indices[start + $0]) * 3; return SIMD3(mesh.positions[i..<i + 3]) }
            let area = length(cross(c[1] - c[0], c[2] - c[0]))
            let parts = (0..<3).reduce(Float(0)) { $0 + length(cross(c[$1] - point, c[($1 + 1) % 3] - point)) }
            return parts < area * 1.0001 + 0.0001
        })
        return SurfaceHit(triangle: triangle / 3, point: point)
    }
    func find(_ x: Double, _ y: Double, _ z: Double, within distance: Double = 0.5) async throws -> MeasuredFeature {
        try await engine.findFeature(at: hit(x, y, z), within: distance, on: object.id, in: measuring)
    }
    func isNear(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Bool { simd_distance(a, middle + b + [0, 0, 10]) < 0.01 }

    let corner = try await find(9.9, 9.95, 10), edge = try await find(0, 9.8, 10), top = try await find(0, 2, 10), side = try await find(10, 2, 0)
    if case .point(let point) = corner.shape { #expect(isNear(point, [10, 10, 10])) } else { Issue.record("\(corner)") }
    if case .edge(let from, let to, let center) = edge.shape {
        #expect(isNear(from.x < to.x ? from : to, [-10, 10, 10]) && isNear(from.x < to.x ? to : from, [10, 10, 10]) && center == nil)
    } else { Issue.record("\(edge)") }
    if case .plane(let point, let normal) = top.shape {
        #expect(simd_distance(normal, [0, 0, 1]) < 0.001 && abs(point.z - middle.z - 20) < 0.01)
    } else { Issue.record("\(top)") }
    #expect(try await find(0, 9.8, 10, within: 0).shape == top.shape)

    // The triangles of the flat surface, and none for other things.
    let surface = try await engine.surface(of: top.id, in: measuring)
    #expect(surface.indices.count == 6)
    #expect(stride(from: 2, to: surface.positions.count, by: 3).allSatisfy { abs(Double(surface.positions[$0]) - middle.z - 20) < 0.01 })
    #expect(try await engine.surface(of: corner.id, in: measuring).indices.isEmpty)

    func measure(_ a: MeasuredFeature, _ b: MeasuredFeature) async throws -> MeasuringResult { try await engine.measure(from: a.id, to: b.id, in: measuring) }
    let bottom = try await find(0, 2, -10), height = try await measure(top, bottom)
    #expect(try abs(#require(height.distance).value - 20) < 0.01)
    #expect(height.angle == nil && height.direct == nil)
    let opposite = try await find(-10, -10, -10), diagonal = try #require(try await measure(corner, opposite).distance)
    #expect(abs(diagonal.value - 20 * 3.0.squareRoot()) < 0.01 && isNear(diagonal.from, [10, 10, 10]) && isNear(diagonal.to, [-10, -10, -10]))
    let angle = try #require(try await measure(top, side).angle)
    #expect(abs(angle.degrees - 90) < 0.01)
    #expect(abs(dot(angle.from - angle.center, angle.to - angle.center)) < 0.01 && simd_distance(angle.from, angle.center) > 0.1)

    // A point of one's own, beside the end of the edge.
    let point = try await engine.addPoint(middle + [13, 14, 20], in: measuring), beside = try await measure(point, edge)
    #expect(point.shape == .point(middle + [13, 14, 20]))
    #expect(try abs(#require(beside.distance).value - 4) < 0.01)
    #expect(try abs(#require(beside.direct).value - 5) < 0.01)

    func isInvalid(_ error: any Error) -> Bool { (error as? EngineError)?.kind == .invalidArgument }
    await #expect { _ = try await measure(point, MeasuredFeature(id: 1000, shape: point.shape)) } throws: { isInvalid($0) }
    await #expect { try await engine.surface(of: 0, in: measuring) } throws: { isInvalid($0) }
    await #expect { try await engine.findFeature(at: SurfaceHit(triangle: 12, point: .zero), within: 1, on: object.id, in: measuring) } throws: { isInvalid($0) }
    await #expect { try await engine.findFeature(at: hit(0, 2, 10), within: -1, on: object.id, in: measuring) } throws: { isInvalid($0) }
    await #expect { try await engine.addPoint([.nan, 0, 0], in: measuring) } throws: { isInvalid($0) }
    await engine.closeMeasuring(measuring)
    await #expect { _ = try await measure(top, bottom) } throws: { isInvalid($0) }
}
