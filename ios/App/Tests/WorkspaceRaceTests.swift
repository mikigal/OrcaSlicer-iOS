import Foundation
import simd
import SlicerEngine
import Testing
@testable import SlicerApp

/// Things a person can do while the engine is still busy with the last one. What is shown, what the engine has and what
/// can be exported must stay the same.
@MainActor
struct WorkspaceRaceTests {
    private func workspace(_ behavior: MockBehavior = .instant) async throws -> Workspace {
        try await Workspace(engine: try MockEngine(behavior: behavior), store: nil)
    }

    private func model(_ name: String) throws -> URL { try #require(MockFixtures.modelURL(name)) }

    /// The box around all printed lines but the skirt, and the box around the models.
    private func boxes(_ w: Workspace) throws -> (sliced: PlateLayout.Box, shown: PlateLayout.Box) {
        var lo = SIMD2(repeating: Double.infinity), hi = -lo
        for m in try #require(w.output).preview.moves where m.move == PreviewMoveType.extrude.rawValue && m.role != PreviewRole.skirt.rawValue {
            lo = simd_min(lo, SIMD2(Double(m.x), Double(m.y)))
            hi = simd_max(hi, SIMD2(Double(m.x), Double(m.y)))
        }
        let shown = try w.models.map { try #require($0.footprint) }
        return (.init(min: lo, max: hi), .init(min: shown.map(\.min).reduce(SIMD2(repeating: .infinity), simd_min), max: shown.map(\.max).reduce(SIMD2(repeating: -.infinity), simd_max)))
    }

    private func expectExportMatches(_ w: Workspace, at location: SourceLocation = #_sourceLocation) throws {
        guard w.output != nil, !w.isOutdated else { return } // cannot be exported
        let (sliced, shown) = try boxes(w)
        #expect(simd_distance(sliced.min, shown.min) < 1 && simd_distance(sliced.max, shown.max) < 1, "\(sliced) \(shown)", sourceLocation: location)
    }

    @Test func theOldGCodeCannotBeExportedWhileANewSliceRuns() async throws {
        let w = try await workspace(MockBehavior(stepDelay: .milliseconds(20)))
        await w.open([try model("cube-20mm.stl")])
        w.slice()
        await w.finishSlicing()
        await w.settings.change(.init(kind: .process, key: "layer_height", index: 0), to: "0.1")
        w.slice()
        #expect(w.output == nil || w.isOutdated)
        try await Task.sleep(for: .milliseconds(30))
        #expect(w.output == nil || w.isOutdated)
        await w.finishSlicing()
        #expect(w.output?.summary.layers == 200 && !w.isOutdated)
    }

    @Test func slicingDuringUndoUsesTheFinishedPlate() async throws {
        let w = try await workspace()
        await w.open([try model("cube-20mm.stl")])
        await w.open([try model("cylinder-ascii.stl")])
        var p = w.models[0].object.placement
        p.position.x = 50
        p.scale = [2, 2, 2]
        w.place(w.models[0].id, at: p)
        await w.finishPlacing()
        await w.remove(w.models[0].id)
        let undo = Task { await w.undo() }
        while !w.isBusy { await Task.yield() }
        w.slice()
        await undo.value
        await w.finishSlicing()
        #expect(w.models.count == 2)
        try expectExportMatches(w)
    }

    @Test func slicingWhileAFileOpensUsesTheFinishedPlate() async throws {
        for yields in 1...12 {
            let w = try await workspace()
            await w.open([try model("cube-20mm.stl")])
            let second = try model("cylinder-ascii.stl")
            let opening = Task { await w.open([second]) }
            for _ in 0..<yields { await Task.yield() }
            w.slice()
            await opening.value
            await w.finishSlicing()
            #expect(w.models.count == 2)
            try expectExportMatches(w)
        }
    }

    @Test func filesOpenedAtTheSameTimeStayApart() async throws {
        let w = try await workspace()
        let cube = try model("cube-20mm.stl"), plate = try model("plate-40x30x4mm.obj")
        async let first: Void = w.open([cube])
        async let second: Void = w.open([plate])
        _ = await (first, second)
        #expect(Set(w.models.map(\.object.name)) == ["cube-20mm.stl", "plate-40x30x4mm.obj"])
        let boxes = try w.models.map { try #require($0.footprint) }
        #expect(!boxes[0].overlaps(boxes[1]))
        // Removed and brought back, each is still itself.
        for name in ["cube-20mm.stl", "plate-40x30x4mm.obj"] {
            let before = try #require(w.models.first { $0.object.name == name })
            await w.remove(before.id)
            await w.undo()
            let after = try #require(w.models.first { $0.object.name == name })
            #expect(after.object.size == before.object.size)
            let a = try #require(before.footprint), b = try #require(after.footprint)
            #expect(simd_distance(a.min, b.min) < 0.01 && simd_distance(a.max, b.max) < 0.01)
        }
        #expect(w.failure == nil)
    }

    @Test func aFileOpenedDuringUndoStays() async throws {
        let w = try await workspace()
        await w.open([try model("cube-20mm.stl")])
        await w.remove(w.models[0].id)
        let plate = try model("plate-40x30x4mm.obj")
        // The other order is fine too, but then undo takes back the file that was just opened.
        let undo = Task { await w.undo() }
        while !w.isBusy { await Task.yield() }
        await w.open([plate])
        await undo.value
        #expect(w.models.map(\.object.name) == ["cube-20mm.stl", "plate-40x30x4mm.obj"])
        #expect(w.failure == nil)
    }

    @Test func aChangeDuringTheSliceMakesItOutdated() async throws {
        let w = try await workspace(MockBehavior(stepDelay: .milliseconds(20)))
        await w.open([try model("cube-20mm.stl")])
        w.slice()
        try await Task.sleep(for: .milliseconds(50))
        var p = w.models[0].object.placement
        p.position.x = 60
        w.place(w.models[0].id, at: p)
        await w.finishSlicing()
        #expect(w.output != nil && w.isOutdated)
    }
}
