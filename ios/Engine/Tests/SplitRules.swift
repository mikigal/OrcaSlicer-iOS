import Foundation
import simd
import Testing
@testable import SlicerEngine

typealias TestBox = (min: SIMD3<Double>, max: SIMD3<Double>)

/// An OBJ file with boxes that do not hang together. The caller deletes it.
func boxesFile(_ boxes: [TestBox]) throws -> URL {
    var text = ""
    for (number, box) in boxes.enumerated() {
        for corner in 0..<8 {
            let p = SIMD3(corner & 1 == 0 ? box.min.x : box.max.x, corner & 2 == 0 ? box.min.y : box.max.y, corner & 4 == 0 ? box.min.z : box.max.z)
            text += "v \(p.x) \(p.y) \(p.z)\n"
        }
        // Each side seen from outside.
        for side in [[0, 2, 3, 1], [4, 5, 7, 6], [0, 1, 5, 4], [2, 6, 7, 3], [0, 4, 6, 2], [1, 3, 7, 5]] {
            for corners in [[side[0], side[1], side[2]], [side[0], side[2], side[3]]] {
                text += "f " + corners.map { String(8 * number + $0 + 1) }.joined(separator: " ") + "\n"
            }
        }
    }
    let url = URL.temporaryDirectory.appending(path: "boxes-\(UUID().uuidString).obj")
    try Data(text.utf8).write(to: url)
    return url
}

func extent(of object: ObjectID, in project: ProjectID, _ engine: any SlicerEngine) async throws -> TestBox {
    let positions = try await engine.mesh(of: object, in: project).positions
    return stride(from: 0, to: positions.count, by: 3).map { SIMD3<Double>(SIMD3(positions[$0..<$0 + 3])) }
        .reduce((SIMD3(repeating: .infinity), SIMD3(repeating: -.infinity))) { (pointwiseMin($0.0, $1), pointwiseMax($0.1, $1)) }
}

func near(_ a: TestBox, _ b: TestBox, _ tolerance: Double = 1e-3) -> Bool {
    simd_reduce_max(simd_abs(a.min - b.min)) < tolerance && simd_reduce_max(simd_abs(a.max - b.max)) < tolerance
}

/// What the contract promises about splitting, for MockEngine and the real core. Needs an engine with the X1 Carbon selected.
func checkSplitRules(_ engine: any SlicerEngine) async throws {
    // 40 mm wide together. The third box floats above the second.
    let file = try boxesFile([([0, 0, 0], [20, 20, 20]), ([30, 0, 0], [40, 10, 10]), ([30, 0, 15], [40, 10, 20])])
    defer { try? FileManager.default.removeItem(at: file) }
    let project = try await engine.createProject()
    try await engine.addFile(#require(MockFixtures.modelURL("cube-20mm.stl")), to: project)
    try await engine.addFile(file, to: project)
    var start = try await engine.objects(in: project)
    try #require(start.count == 2)
    try await engine.placeObject(start[1].id, at: .init(position: [100, 90, -2], rotation: [0, 0, 90], scale: [1, 1, 2]), in: project)
    start = try await engine.objects(in: project)
    let cube = start[0], id = start[1].id, whole = try await extent(of: id, in: project, engine)
    #expect(near(whole, ([90, 70, -2], [110, 110, 38])))

    // In one piece.
    let nothing = try await engine.splitIntoObjects(cube.id, in: project)
    #expect(nothing.objects.isEmpty && nothing.dropped.isEmpty)
    #expect(try await engine.splitIntoParts(cube.id, in: project) == nil)
    #expect(try await engine.objects(in: project) == start)

    // Into parts: still the same object.
    #expect(try await engine.splitIntoParts(id, in: project) == 3)
    let parts = try await engine.objects(in: project)
    #expect(parts.map(\.id) == start.map(\.id) && parts.map(\.triangles) == start.map(\.triangles))
    #expect(simd_reduce_max(simd_abs(parts[1].placement.position - start[1].placement.position)) < 1e-4)
    #expect(near(try await extent(of: id, in: project, engine), whole))
    #expect(try await engine.splitIntoParts(id, in: project) == nil)

    // Into objects, which stand where the pieces were.
    let result = try await engine.splitIntoObjects(id, in: project), objects = try await engine.objects(in: project)
    try #require(result.objects.count == 3)
    #expect(objects.map(\.id) == [cube.id] + result.objects && objects[0] == cube && !result.objects.contains(id))
    #expect(Set(objects.map(\.name)).count == 4)
    #expect(result.dropped == [result.objects[2]])
    for (object, box) in zip(result.objects, [([90, 70, -2], [110, 90, 38]), ([100, 100, -2], [110, 110, 18]), ([100, 100, 0], [110, 110, 10])] as [TestBox]) {
        #expect(near(try await extent(of: object, in: project, engine), box))
    }
    for object in objects.dropFirst() {
        #expect(abs(object.placement.rotation.z - 90) < 1e-4 && abs(object.placement.scale.z - 2) < 1e-6)
    }

    await #expect { try await engine.splitIntoObjects(id, in: project) } throws: { ($0 as? EngineError)?.kind == .invalidArgument }
    await #expect { try await engine.splitIntoParts(id, in: project) } throws: { ($0 as? EngineError)?.kind == .invalidArgument }
    await engine.destroyProject(project)
}

/// What the contract promises about undo with snapshots.
func checkSnapshotRules(_ engine: any SlicerEngine) async throws {
    let file = try boxesFile([([0, 0, 0], [20, 20, 20]), ([30, 0, 0], [40, 10, 10])])
    defer { try? FileManager.default.removeItem(at: file) }
    let project = try await engine.createProject(), empty = try await engine.snapshot(of: project)
    try await engine.addFile(file, to: project)
    try await engine.addFile(#require(MockFixtures.modelURL("cube-20mm.stl")), to: project)
    let start = try await engine.objects(in: project), before = try await engine.snapshot(of: project)

    try await engine.splitIntoObjects(start[0].id, in: project)
    try await engine.removeObject(start[1].id, from: project)
    try await engine.arrange(in: project)
    let end = try await engine.objects(in: project), after = try await engine.snapshot(of: project)
    for _ in 0..<2 {
        try await engine.restore(before, in: project)
        #expect(try await engine.objects(in: project) == start)
        try await engine.restore(after, in: project)
        #expect(try await engine.objects(in: project) == end)
    }
    try await engine.restore(empty, in: project)
    #expect(try await engine.objects(in: project).isEmpty)

    // A new object never gets the ID of an old one.
    try await engine.addFile(file, to: project)
    #expect(try await engine.objects(in: project).allSatisfy { new in !(start + end).contains { $0.id == new.id } })
    await engine.destroyProject(project)
    await #expect { try await engine.restore(before, in: project) } throws: { ($0 as? EngineError)?.kind == .invalidArgument }
    await #expect { try await engine.snapshot(of: project) } throws: { ($0 as? EngineError)?.kind == .invalidArgument }
}
