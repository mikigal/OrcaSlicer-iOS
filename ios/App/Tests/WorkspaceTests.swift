import Foundation
import simd
import SlicerEngine
import SlicerRenderer
import Testing
@testable import SlicerApp

@MainActor
struct WorkspaceTests {
    private func workspace(_ behavior: MockBehavior = .instant, store: SelectionStore? = nil) async throws -> Workspace {
        try await Workspace(engine: try MockEngine(behavior: behavior), store: store)
    }

    private func model(_ name: String) throws -> URL { try #require(MockFixtures.modelURL(name)) }

    @Test func aModelBecomesGCode() async throws {
        let w = try await workspace()
        await w.open([try model("cube-20mm.stl")])
        #expect(w.models.map(\.object.name) == ["cube-20mm.stl"])
        #expect(w.models.first?.object.size == [20, 20, 20])
        var isFinished = false
        w.slice { isFinished = true }
        #expect(w.isSlicing)
        await w.finishSlicing()
        #expect(isFinished && !w.isSlicing && !w.isOutdated)
        let output = try #require(w.output)
        #expect(output.summary.layers == 100 && output.scene?.layerCount == 100)
        #expect(output.file.lastPathComponent == output.summary.filename)
        #expect(try String(contentsOf: output.file, encoding: .utf8).contains(";LAYER_CHANGE"))
    }

    @Test(arguments: BasicShape.allCases) func shapesAreClosedAndStandOnThePlate(shape: BasicShape) async throws {
        // Each edge belongs to two triangles, once in each direction. So there is no hole, and the outside is outside.
        var edges: [[SIMD3<Float>]: Int] = [:]
        for t in shape.triangles { for i in 0..<3 { edges[[t[i], t[(i + 1) % 3]], default: 0] += 1 } }
        #expect(edges.allSatisfy { $0.value == 1 && edges[$0.key.reversed()] == 1 })
        let volume = shape.triangles.map { simd_dot($0[0], simd_cross($0[1], $0[2])) / 6 }.reduce(0, +)
        #expect(volume > 1500 && volume <= 8001)

        let w = try await workspace()
        await w.add(shape)
        let object = try #require(w.models.first).object
        #expect(w.failure == nil && object.size.allSatisfy { abs($0 - 20) < 0.02 })
        #expect(object.name == shape.title + ".stl")
        await w.add(shape)
        #expect(w.models.count == 2 && w.canUndo)
    }

    // MARK: Placement

    @Test func newModelsFindAFreeSpot() async throws {
        let w = try await workspace()
        for _ in 0..<4 { await w.open([try model("cube-20mm.stl")]) }
        let boxes = try w.models.map { try #require($0.footprint) }
        #expect(boxes.count == 4)
        for (i, a) in boxes.enumerated() {
            #expect(w.isInsidePlate(w.models[i]))
            for b in boxes[(i + 1)...] { #expect(!a.overlaps(b, gap: 1), "\(a) \(b)") }
        }
        // The first one stays in the middle.
        #expect(simd_distance(boxes[0].center, [128, 128]) < 0.01)
    }

    @Test func aModelCanBeMovedTurnedAndScaled() async throws {
        let w = try await workspace()
        await w.open([try model("plate-40x30x4mm.obj")])
        let id = try #require(w.models.first).id
        func placement() throws -> ObjectPlacement { try #require(w.models.first).object.placement }
        let focus = w.focus

        var p = try placement()
        p.position = [60, 70, 0]
        w.place(id, at: p)
        await w.finishPlacing()
        #expect(simd_distance(try #require(w.models.first?.footprint).center, [60, 70]) < 0.01)

        w.place(id, at: try placement().rotated(by: 90, around: [0, 0, 1]))
        await w.finishPlacing()
        var box = try #require(w.models.first?.footprint)
        #expect(simd_distance(box.max - box.min, [30, 40]) < 0.01)

        p = try placement()
        p.scale = [2, 2, 2]
        w.place(id, at: p)
        await w.finishPlacing()
        box = try #require(w.models.first?.footprint)
        #expect(simd_distance(box.max - box.min, [60, 80]) < 0.01)
        // The view stays where it is while a model moves.
        #expect(w.focus == focus)

        w.center(try #require(w.models.first))
        await w.finishPlacing()
        #expect(simd_distance(try #require(w.models.first?.footprint).center, [128, 128]) < 0.01)
    }

    @Test func manyStepsOfAGestureEndAtTheLastOne() async throws {
        let w = try await workspace()
        await w.open([try model("cube-20mm.stl")])
        let model = try #require(w.models.first)
        for x in stride(from: 100.0, through: 150, by: 0.5) {
            var p = model.object.placement
            p.position.x = x
            w.place(model.id, at: p)
        }
        await w.finishPlacing()
        #expect(w.models.first?.object.placement.position.x == 150)
    }

    @Test func aModelOutsideThePlateIsNoticed() async throws {
        let w = try await workspace()
        await w.open([try model("cube-20mm.stl")])
        let model = try #require(w.models.first)
        #expect(w.isInsidePlate(model))
        var p = model.object.placement
        p.position.x = 250
        w.place(model.id, at: p)
        w.slice { Issue.record("must not finish") } // waits for the placement
        await w.finishSlicing()
        #expect(!w.isInsidePlate(try #require(w.models.first)))
        guard case .failed(let error) = w.slicing else { Issue.record("\(w.slicing)"); return }
        #expect(error.kind == .validationError)
    }

    // MARK: Changed settings

    @Test func changesAreListedSavedAndTransferred() async throws {
        let w = try await workspace(), standard = "0.20mm Standard @BBL X1C", optimal = "0.16mm Optimal @BBL X1C"
        await w.addFilament()
        #expect(w.settings.unsaved.isEmpty)
        await w.settings.change(.init(kind: .filament, key: "filament_cost", index: 0), to: "9")
        await w.settings.change(.init(kind: .process, key: "wall_loops", index: 0), to: "7")
        await w.settings.change(.init(kind: .process, key: "layer_height", index: 0), to: "0.22")
        await w.settings.change(.init(kind: .printer, key: "machine_end_gcode", index: 0), to: "M84")
        // Both slots have the same filament.
        #expect(w.settings.unsaved.map(\.kind) == [.process, .filament, .printer] && w.settings.unsaved.map(\.changes.count) == [2, 1, 1])
        let height = try #require(w.settings.unsaved[0].changes.first { $0.id == "layer_height" })
        #expect(height.old == ["0.2"] && height.new == ["0.22"] && height.definition.title == "Layer height")
        await w.settings.reset(height.definition, in: .process, slot: 0)
        #expect(w.settings.unsaved[0].changes.map(\.id) == ["wall_loops"] && w.settings.changeCount == 3)

        await w.select(.process, optimal, transferring: true)
        #expect(w.selection.process == optimal && w.settings.unsaved[0].preset == optimal && w.settings.unsaved[0].values == ["wall_loops": .text("7")] && w.failure == nil)
        await w.select(.process, standard)
        #expect(!w.settings.unsaved.contains { $0.kind == .process })
        // A filament in a slot that is not shown.
        let filament = try #require(w.settings.unsaved.first { $0.kind == .filament })
        w.settings.showFilament(1)
        await w.settings.reset(filament.changes[0].definition, in: .filament, slot: filament.slot)
        #expect(w.settings.unsaved.map(\.kind) == [.printer])
    }

    // MARK: Plates

    @Test func platesHaveTheirOwnModelsAndSlices() async throws {
        let store = plateStore()
        defer { store.clear() }
        let w = try await launch(store)
        await w.open([try model("cube-20mm.stl"), try model("plate-40x30x4mm.obj")])
        w.slice()
        await w.finishSlicing()
        #expect(w.output != nil && !w.isOutdated && w.beds.count == 1 && w.title(w.beds[0]) == "Plate 1")
        let first = state(w), file = w.output?.file

        await w.addBed()
        #expect(w.beds.count == 2 && w.shown == 1 && w.models.isEmpty && w.output == nil && w.failure == nil)
        await w.open([try model("tower-20x20x200mm.stl")])
        w.slice()
        await w.finishSlicing()
        w.slice()
        await w.finishSlicing()
        w.slice()
        await w.finishSlicing()
        let second = state(w)
        await w.show(w.beds[0].id)
        #expect(state(w) == first && w.output?.file == file && !w.isOutdated, "the slice is still there")
        #expect(FileManager.default.fileExists(atPath: try #require(file).path(percentEncoded: false)))
        #expect(w.modelCount(w.beds[0]) == 2 && w.modelCount(w.beds[1]) == 1)
        // A setting is for all plates.
        await w.settings.change(.init(kind: .process, key: "wall_loops", index: 0), to: "7")
        await w.show(w.beds[1].id)
        #expect(state(w) == second && w.isOutdated)
        await w.renameBed(w.beds[1].id, to: " Lids ")
        #expect(w.title(w.beds[1]) == "Lids")

        // The next launch.
        w.savePlate()
        let next = try await launch(store)
        #expect(next.failure == nil && next.notice == nil && next.beds.map(next.title) == ["Plate 1", "Lids"] && next.shown == 1 && state(next) == second)
        await next.show(next.beds[0].id)
        #expect(state(next) == first)
    }

    @Test func whoUndoesGoesOnWithTheSameModel() async throws {
        let w = try await workspace()
        await w.open([try model("cube-20mm.stl"), try model("plate-40x30x4mm.obj")])
        w.selected = w.models[0].id
        var placement = w.models[0].object.placement
        placement.position.x += 7
        w.place(w.models[0].id, at: placement)
        await w.finishPlacing()
        await w.undo()
        #expect(w.selected == w.models[0].id)
        await w.redo()
        #expect(w.selected == w.models[0].id)
    }

    @Test func plateStepsCanBeUndone() async throws {
        let w = try await workspace()
        await w.open([try model("cube-20mm.stl"), try model("plate-40x30x4mm.obj")])
        let before = state(w), cube = w.models[0].id
        await w.move(cube, toBed: nil)
        #expect(w.beds.count == 2 && w.shown == 1 && w.models.map(\.object.name) == ["cube-20mm.stl"] && w.failure == nil)
        #expect(w.selected == w.models[0].id && w.modelCount(w.beds[0]) == 1)
        let moved = state(w)
        await w.undo()
        #expect(w.beds.count == 1 && state(w) == before && w.failure == nil)
        await w.redo()
        #expect(w.beds.count == 2 && w.shown == 1 && state(w) == moved && w.failure == nil)
        await w.show(w.beds[0].id)
        #expect(w.models.map(\.object.name) == ["plate-40x30x4mm.obj"])
        // Back to the first one.
        await w.show(w.beds[1].id)
        await w.move(w.models[0].id, toBed: w.beds[0].id)
        #expect(w.shown == 0 && w.models.count == 2 && w.modelCount(w.beds[1]) == 0)
        let boxes = try w.models.map { try #require($0.footprint) }
        #expect(!boxes[0].overlaps(boxes[1]))

        // Undo shows the plate it changes.
        await w.show(w.beds[1].id)
        await w.undo()
        #expect(w.shown == 1 && w.models.count == 1)
        await w.show(w.beds[0].id)
        await w.removeBed(w.beds[1].id)
        #expect(w.beds.count == 1 && w.shown == 0 && w.models.count == 1)
        await w.undo()
        #expect(w.beds.count == 2 && w.failure == nil)
        await w.show(w.beds[1].id)
        #expect(w.models.map(\.object.name) == ["cube-20mm.stl"])
        await w.removeBed(w.beds[1].id)
        #expect(w.shown == 0 && w.models.map(\.object.name) == ["plate-40x30x4mm.obj"])
        await w.removeBed(w.beds[0].id)
        #expect(w.beds.count == 1, "one has to stay")
    }

    /// Another printer, and filaments that come and go, while a plate is not on the screen.
    @Test func hiddenPlatesFollowThePrinterAndTheFilaments() async throws {
        let w = try await workspace(), x1c = "Bambu Lab X1 Carbon 0.4 nozzle", mini = "Bambu Lab A1 mini 0.4 nozzle"
        await w.select(.printer, mini)
        await w.select(.printer, x1c)
        for _ in 0..<2 { await w.addFilament() }
        await w.open([try model("cube-20mm.stl")])
        try await giveFilament(2, w)
        try await paint(w, .filaments, at: fromAbove)
        w.selected = nil
        await w.addBed()
        await w.open([try model("plate-40x30x4mm.obj")])
        try await giveFilament(1, w)

        await w.select(.printer, mini)
        w.closeNotice()
        await w.show(w.beds[0].id)
        #expect(w.models[0].object.filament == 0 && w.models[0].object.placement.position.x == w.plate.bounds.max.x / 2, "in the middle of the smaller plate")
        while w.notice != nil { w.closeNotice() }
        await w.show(w.beds[1].id)
        while w.notice != nil { w.closeNotice() }
        await w.select(.printer, x1c)
        #expect(w.models[0].object.filament == 1)
        await w.show(w.beds[0].id)
        #expect(w.models[0].object.filament == 2 && w.models[0].object.painted == [.filaments] && w.models[0].object.placement.position.x == 128 && w.failure == nil)

        // The first filament goes, and the numbers on both plates follow, also in the files.
        await w.removeFilament(slot: 0)
        #expect(w.models[0].object.filament == 1 && !w.canUndo)
        await w.show(w.beds[1].id)
        #expect(w.models[0].object.filament == 0 && w.failure == nil && w.notice == nil)
        await w.select(.printer, mini)
        await w.select(.printer, x1c)
        while w.notice != nil { w.closeNotice() }
        await w.show(w.beds[0].id)
        #expect(w.models[0].object.filament == 1 && w.models[0].object.painted == [.filaments])
    }

    /// Right after a launch no earlier step holds the plate.
    @Test func aRemovedPlateComesBackWithItsFiles() async throws {
        let store = plateStore()
        defer { store.clear() }
        var w = try await launch(store)
        await w.open([try model("cube-20mm.stl")])
        await w.addBed()
        await w.open([try model("plate-40x30x4mm.obj")])
        w.savePlate()
        w = try await launch(store)
        #expect(w.shown == 1 && !w.canUndo)
        await w.removeBed(w.beds[1].id)
        await w.undo()
        #expect(w.failure == nil && w.beds.count == 2 && w.shown == 1 && w.models.map(\.object.name) == ["plate-40x30x4mm.obj"])
        w.savePlate()
        w = try await launch(store)
        #expect(w.notice == nil && w.failure == nil && w.models.count == 1 && w.modelCount(w.beds[0]) == 1)
    }

    /// Redo of a step on a plate that is not the one on the screen.
    @Test func redoShowsThePlateItChangesAndKeepsItsFiles() async throws {
        let store = plateStore()
        defer { store.clear() }
        let w = try await launch(store)
        await w.open([try model("cube-20mm.stl")])
        await w.addBed()
        await w.open([try model("plate-40x30x4mm.obj")])
        let (one, two) = (w.beds[0].id, w.beds[1].id)
        await w.show(one)
        try await paint(w, .seam, at: fromAbove)
        await w.show(two)
        await w.undo()
        #expect(w.beds[w.shown].id == one && w.models[0].object.painted.isEmpty)
        await w.show(two)
        await w.redo()
        #expect(w.beds[w.shown].id == one && w.models[0].object.painted == [.seam] && w.failure == nil)
        await w.undo()
        #expect(w.beds[w.shown].id == one && w.models[0].object.painted.isEmpty)
        await w.redo()
        await w.show(two)
        await w.show(one)
        w.savePlate()
        let next = try await launch(store)
        #expect(next.notice == nil && next.failure == nil && next.models[0].object.painted == [.seam])
    }

    @Test func allPlatesOfAProjectComeBesideWhatIsThere() async throws {
        let w = try await workspace()
        await w.open([try model("cube-20mm.stl"), try model("mock-parts.3mf")])
        await w.openAll(try #require(w.offeredPlates.first))
        #expect(w.failure == nil && w.beds.count == 3 && w.shown == 1 && w.models.count == 2 && w.modelCount(w.beds[0]) == 1 && w.modelCount(w.beds[2]) == 1)
        await w.undo()
        #expect(w.beds.count == 1 && w.models.count == 1)
        await w.redo()
        #expect(w.beds.count == 3 && w.shown == 1 && w.failure == nil)
    }

    /// What a smaller printer took away from a plate that is not shown comes back before it is written anywhere.
    @Test(arguments: [false, true]) func hiddenPlatesAreCompleteInFiles(removes: Bool) async throws {
        let w = try await workspace(), x1c = "Bambu Lab X1 Carbon 0.4 nozzle", mini = "Bambu Lab A1 mini 0.4 nozzle"
        await w.select(.printer, mini)
        await w.select(.printer, x1c)
        for _ in 0..<2 { await w.addFilament() }
        await w.open([try model("cube-20mm.stl")])
        try await giveFilament(2, w)
        try await paint(w, .filaments, at: fromAbove)
        await w.addBed()
        await w.select(.printer, mini)
        await w.select(.printer, x1c)
        while w.notice != nil { w.closeNotice() }
        if removes {
            await w.removeFilament(slot: 0)
            await w.show(w.beds[0].id)
            #expect(w.models[0].object.filament == 1 && w.models[0].object.painted == [.filaments] && w.failure == nil)
            return
        }
        let saved = try await w.exportProject()
        #expect(w.shown == 1)
        let next = try await workspace()
        await next.open([saved])
        await next.openAll(try #require(next.offeredPlates.first))
        await next.useSettings(of: try #require(next.offeredSettings.first))
        #expect(next.models[0].object.filament == 2 && next.models[0].object.painted == [.filaments])
    }

    @Test func aPlateHasSettingsOfItsOwn() async throws {
        let store = plateStore()
        defer { store.clear() }
        let w = try await launch(store)
        await w.open([try model("cube-20mm.stl")])
        await w.addBed()
        #expect(await w.changeBed(.printSequence, to: .text("by object")) == nil)
        #expect(await w.changeBed(.plateType, to: .text("no such type")) != nil)
        let type = try #require(w.plate.types.last).id
        #expect(await w.changeBed(.plateType, to: .text(type)) == nil)
        #expect(w.beds.map(\.settings) == [[:], ["print_sequence": .text("by object"), "curr_bed_type": .text(type)]] && w.failure == nil)
        await w.undo()
        #expect(w.beds[1].settings == ["print_sequence": .text("by object")])
        await w.redo()
        await w.show(w.beds[0].id)
        await w.show(w.beds[1].id)
        #expect(await w.bedSettings()?.values["curr_bed_type"] == .text(type))
        w.savePlate()
        let next = try await launch(store)
        #expect(next.beds.map(\.settings) == w.beds.map(\.settings) && next.failure == nil)
        #expect(await next.changeBed(.plateType, to: nil) == nil)
        #expect(next.beds[1].settings.count == 1)
    }

    @Test func allPlatesAreSliced() async throws {
        let w = try await workspace()
        await w.open([try model("cube-20mm.stl")])
        await w.addBed()
        await w.addBed()
        await w.open([try model("plate-40x30x4mm.obj")])
        await w.show(w.beds[0].id)
        var isDone = false
        w.sliceAll { isDone = true }
        await w.finishSlicing()
        #expect(isDone && w.shown == 0 && w.output != nil && !w.isOutdated && !w.slicesAll)
        await w.show(w.beds[2].id)
        #expect(w.output != nil && !w.isOutdated)
        // Cancelling stops the rest too.
        await w.settings.change(.init(kind: .process, key: "wall_loops", index: 0), to: "7")
        await w.show(w.beds[0].id)
        isDone = false
        w.sliceAll { isDone = true }
        while !w.isSlicing { await Task.yield() }
        w.cancelSlicing()
        await w.finishSlicing()
        #expect(!isDone && !w.slicesAll && !w.isSlicing)
    }

    @Test func aSliceBelongsToItsPlate() async throws {
        let w = try await workspace()
        await w.open([try model("cube-20mm.stl")])
        await w.addBed()
        await w.open([try model("plate-40x30x4mm.obj")])
        await w.show(w.beds[0].id)
        w.slice()
        await w.undo()
        await w.openAll(.init(file: URL(filePath: "/"), plates: []))
        #expect(w.shown == 0, "plates do not change while one is sliced")
        await w.finishSlicing()
        #expect(w.output != nil && !w.isOutdated)
        // Only the slice after the new name has it.
        await w.show(w.beds[1].id)
        await w.renameBed(w.beds[1].id, to: "Lid")
        w.slice()
        await w.finishSlicing()
        #expect(!w.isOutdated)
        await w.undo()
        #expect(w.isOutdated)
        // A preset that is saved can be another one for hidden plates too.
        await w.settings.change(.init(kind: .process, key: "wall_loops", index: 0), to: "7")
        await w.show(w.beds[0].id)
        w.slice()
        await w.finishSlicing()
        await w.show(w.beds[1].id)
        try await w.savePreset(.process, slot: 0, as: "Mine", replacing: false)
        await w.show(w.beds[0].id)
        #expect(w.isOutdated)
        w.dropHiddenSlices()
        await w.show(w.beds[1].id)
        w.dropHiddenSlices()
        await w.show(w.beds[0].id)
        #expect(w.output == nil)
    }

    @Test func aProjectWithPlatesIsOpenedAndSaved() async throws {
        let w = try await workspace()
        await w.open([try model("mock-parts.3mf")])
        await w.openAll(try #require(w.offeredPlates.first))
        #expect(w.beds.map(w.title) == ["Box and lid", "Second lid"] && w.shown == 0 && w.models.count == 2 && w.failure == nil && w.offeredPlates.isEmpty)
        #expect(w.offeredSettings.count == 1)
        await w.useSettings(of: try #require(w.offeredSettings.first))
        #expect(w.selection.filaments.count == 3 && !w.models[0].object.painted.isEmpty && w.failure == nil && w.shown == 0)
        await w.show(w.beds[1].id)
        #expect(w.models.count == 1)
        let all = [w.models.map(\.object.name)]
        let saved = try await w.exportProject()
        let next = try await workspace()
        await next.open([saved])
        let choice = try #require(next.offeredPlates.first)
        #expect(choice.plates.map(\.name) == ["Box and lid", "Second lid"])
        await next.openAll(choice)
        await next.show(next.beds[1].id)
        #expect([next.models.map(\.object.name)] == all)
        // All of it is one step.
        await next.undo()
        #expect(next.beds.count == 1 && next.models.isEmpty)
    }

    // MARK: Splitting and cutting

    @Test func aModelCanBeCutInTwo() async throws {
        let store = plateStore()
        defer { store.clear() }
        let w = try await launch(store)
        await w.open([try model("cube-20mm.stl")])
        w.startCut(w.models[0].id)
        var session = try #require(w.cutting)
        await session.finish()
        #expect(session.isPossible && session.problem == nil && session.position == 10 && session.outlines.count == 2)
        #expect(w.isBusy && !w.canUndo)
        w.cancelCut()
        #expect(w.models.count == 1 && !w.isBusy)

        w.startCut(w.models[0].id)
        session = try #require(w.cutting)
        session.joint = .connectors(.plug)
        session.touch(fromAbove)
        await session.finish()
        #expect(session.connectors == [[128, 128, 10]] && session.isPossible)
        session.touch(Ray(origin: [5, 5, 100], direction: [0, 0, -1]))
        await session.finish()
        #expect(!session.isPossible && session.problem != nil)
        session.joint = .none
        session.position = 5
        await session.finish()
        await w.finishCut()
        #expect(w.failure == nil && w.cutting == nil && w.models.count == 2)
        #expect(w.models.map { $0.object.size[2].rounded() }.sorted() == [5, 15])
        let boxes = try w.models.map { try #require($0.footprint) }
        #expect(!boxes[0].overlaps(boxes[1]))
        let halves = state(w)

        await w.undo()
        #expect(w.models.count == 1 && w.models[0].object.size == [20, 20, 20])
        await w.redo()
        #expect(state(w) == halves)
        w.savePlate()
        let next = try await launch(store)
        #expect(next.models.count == 2 && next.models.map { $0.object.size[2].rounded() }.sorted() == [5, 15] && next.failure == nil)

        // Only one half.
        w.startCut(w.models[0].id)
        session = try #require(w.cutting)
        session.axis = .x
        session.kept = .lower
        await session.finish()
        await w.finishCut()
        #expect(w.models.count == 2 && w.failure == nil)
    }

    /// For example because the storage is full.
    @Test func aCutThatCannotBeKeptChangesNothing() async throws {
        let store = plateStore()
        let folder = store.modelsFolder.path(percentEncoded: false)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder); store.clear() }
        let w = try await launch(store)
        await w.open([try model("cube-20mm.stl")])
        let before = state(w)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder)
        w.startCut(w.models[0].id)
        await w.finishCut()
        #expect(w.failure != nil && state(w) == before && w.models.count == 1)
        w.slice()
        await w.finishSlicing()
        #expect(w.output != nil)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder)
        w.startCut(w.models[0].id)
        await w.finishCut()
        #expect(w.models.count == 2)
    }

    @Test func connectorsAndGroovesHaveToBeThere() async throws {
        let w = try await workspace()
        await w.open([try model("plate-40x30x4mm.obj")])
        w.startCut(w.models[0].id)
        let session = try #require(w.cutting)
        session.joint = .connectors(.dowel)
        await session.finish()
        #expect(!session.isPossible, "no connector yet")
        // The sides of the plate are 4 mm high: a groove has to stand.
        for axis in [CutSession.Axis.x, .y] {
            session.axis = axis
            session.joint = .groove
            await session.finish()
            #expect(session.isPossible, "\(axis)")
        }
        // The newest wish counts.
        session.joint = .none
        session.position = -50
        await w.finishCut()
        #expect(w.cutting != nil && w.models.count == 1)
        w.cancelCut()
    }

    @Test func aModelInPiecesCanBeSplit() async throws {
        let w = try await workspace()
        await w.open([try model("cube-20mm.stl")])
        await w.split(w.models[0].id)
        #expect(w.models.count == 1 && w.notice != nil && !w.canRedo)
        w.closeNotice()
        let file = try twoBoxes()
        defer { try? FileManager.default.removeItem(at: file) }
        await w.open([file])
        await w.split(w.models[1].id)
        #expect(w.models.count == 3 && w.failure == nil && w.notice == nil)
        await w.undo()
        #expect(w.models.count == 2)
        await w.redo()
        #expect(w.models.count == 3)
    }

    @Test func whatIsNotPrintedIsDrawnToo() async throws {
        let w = try await workspace()
        await w.open([try model("mock-parts.3mf")])
        await w.open(try #require(w.offeredPlates.first), plate: .some(1))
        let others = w.models.flatMap(\.object.parts).filter { $0.type != .part }
        #expect(!others.isEmpty && w.helpers.count == others.count && w.helpers.allSatisfy { $0.isGlass && $0.color != nil })
        let before = w.helpers.map(\.bounds.min.x), id = try #require(w.models.first { $0.object.parts.contains { $0.type != .part } }).id
        var placement = try #require(w.models.first { $0.id == id }).object.placement
        placement.position.x += 10
        w.place(id, at: placement)
        await w.finishPlacing()
        #expect(zip(before, w.helpers.map(\.bounds.min.x)).contains { abs($1 - $0 - 10) < 0.01 }, "they move along")
    }

    @Test func aModifierIsAddedAndPlaced() async throws {
        let store = plateStore()
        defer { store.clear() }
        let w = try await launch(store)
        await w.open([try model("cube-20mm.stl")])
        let id = w.models[0].id, alone = w.models[0].object
        await w.addPart(.cube, as: .modifier, to: id)
        var session = try #require(w.placingPart)
        #expect(w.isBusy && !w.canUndo && w.models[0].object.parts.map(\.type) == [.part, .modifier] && w.models[0].object.size == alone.size && w.failure == nil)
        #expect(w.helpers.count == 1 && w.distance(to: session, Ray(origin: [5, 5, 100], direction: [0, 0, -1])) == nil)
        // Into the middle of the cube, twice as high and turned.
        var placement = session.placement
        placement.position = [128, 128, 10]
        placement.scale.z = 30 / session.length.z
        placement.rotation.z = 45
        for x in 120..<128 {
            placement.position.x = Double(x)
            w.placePart(at: placement)
        }
        placement.position.x = 128
        w.placePart(at: placement)
        #expect(session.placement == placement, "at once")
        await w.saveEverything()
        await w.finishPlacing(keeps: true)
        func modifier(_ w: Workspace) throws -> ModelPart { try #require(w.models[0].object.parts.last) }
        #expect(w.placingPart == nil && w.failure == nil)
        #expect(try abs(modifier(w).size[2] - 30) < 0.01 && abs(modifier(w).placement.position.x - 128) < 0.01)
        let box = try #require(w.helpers.first).bounds
        #expect(abs(box.min.z + 5) < 0.01 && abs(box.max.z - 25) < 0.01, "it is drawn where it is")

        // Cancelling leaves it there, and undo takes back one step after the other.
        await w.startPlacing(try modifier(w).id, of: id)
        session = try #require(w.placingPart)
        placement = session.placement
        placement.position.z = 50
        w.placePart(at: placement)
        await w.finishPlacing(keeps: false)
        #expect(try abs(modifier(w).placement.position.z - 10) < 0.01)
        w.savePlate()
        let next = try await launch(store)
        #expect(next.failure == nil && next.models[0].object.parts.map(\.type) == [.part, .modifier])
        #expect(try abs(modifier(next).placement.position.z - 10) < 0.01)
        // Adding and placing are one step.
        await w.undo()
        #expect(w.models[0].object.parts.count == 1 && w.helpers.isEmpty && !w.models.isEmpty)
        await w.redo()
        await w.removePart(try modifier(w).id, of: id)
        #expect(w.models[0].object.parts.count == 1 && w.failure == nil)
        await w.undo()
        #expect(w.models[0].object.parts.count == 2)

        // Moved and put back is no step.
        await w.startPlacing(try modifier(w).id, of: id)
        session = try #require(w.placingPart)
        let start = session.placement
        placement = start
        placement.position.x += 5
        w.placePart(at: placement)
        w.placePart(at: start)
        await w.finishPlacing(keeps: true)
        #expect(w.canRedo, "a step would have ended redo")
        // Cancelling takes a new part away again, also a printed one that was saved and moved meanwhile.
        for type in [ModelPart.PartType.part, .negative] {
            let before = state(w), triangles = w.models[0].geometry?.bounds(w.models[0].transform).max.x
            await w.addPart(.cube, as: type, to: id)
            session = try #require(w.placingPart)
            placement = session.placement
            placement.position.x = 200
            w.placePart(at: placement)
            await w.saveEverything()
            if type == .part { #expect(abs((w.models[0].geometry?.bounds(w.models[0].transform).max.x ?? 0) - 200) < 30, "the model is drawn with it") }
            await w.finishPlacing(keeps: false)
            #expect(state(w) == before && w.models[0].geometry?.bounds(w.models[0].transform).max.x == triangles && w.failure == nil)
        }
        await w.addPart(.cube, as: .part, to: id)
        // Printed ones come first.
        await w.removePart(try #require(w.placingPart).part, of: id)
        #expect(w.models[0].object.parts.map(\.type) == [.part, .modifier] && w.failure == nil && w.placingPart == nil, "\(w.models[0].object.parts.map(\.type)) \(w.failure ?? "")")
    }

    @Test func kindsOfPartsAndHeightRangesChangeInTheSettings() async throws {
        let store = plateStore()
        defer { store.clear() }
        let w = try await launch(store)
        await w.open([try model("cube-20mm.stl")])
        let id = w.models[0].id
        await w.addPart(.sphere, as: .modifier, to: id)
        await w.finishPlacing(keeps: true)
        await w.openSettings(of: id)
        var session = try #require(w.objectSettings)
        let sphere = try #require(w.models[0].object.parts.last).id
        #expect(await w.changeType(of: sphere, to: .supportBlocker, in: session) == nil)
        #expect(w.models[0].object.parts.last?.type == .supportBlocker && w.helpers.count == 1)
        #expect(await w.removePart(w.models[0].object.parts[0].id, in: session) != nil, "something has to be printed")

        #expect(await w.addLayerRange(in: session) == nil)
        #expect(await w.addLayerRange(in: session) == nil)
        func ranges(_ w: Workspace) -> [[Double]] { w.models[0].object.layerRanges.map { [$0.from, $0.to] } }
        #expect(ranges(w) == [[0, 2], [2, 4]])
        let upper = w.models[0].object.layerRanges[1].id
        #expect(await w.moveLayerRange(upper, from: 5, to: 5, in: session) != nil)
        #expect(await w.moveLayerRange(upper, from: 5, to: 12, in: session) == nil)
        let settings = try #require(await w.settings(of: upper, in: session))
        await settings.change(settings.field("layer_height", in: .process), to: "0.12")
        #expect(settings.refusals.isEmpty)
        #expect(await w.removeLayerRange(w.models[0].object.layerRanges[0].id, in: session) == nil)
        // The part is placed after the sheet has closed.
        session.placesNext = sphere
        await w.closeObjectSettings()
        #expect(w.placingPart?.part == sphere)
        await w.finishPlacing(keeps: true)
        #expect(ranges(w) == [[5, 12]] && w.failure == nil)
        w.savePlate()
        let next = try await launch(store)
        #expect(ranges(next) == [[5, 12]] && next.models[0].object.parts.last?.type == .supportBlocker)
        await next.openSettings(of: next.models[0].id)
        session = try #require(next.objectSettings)
        #expect(await next.settings(of: next.models[0].object.layerRanges[0].id, in: session)?.presets[.process]?.values["layer_height"] == .text("0.12"))
        await next.closeObjectSettings()
        // All of it is one step.
        await w.undo()
        #expect(ranges(w).isEmpty && w.models[0].object.parts.last?.type == .modifier)
    }

    @Test func aPartComesFromAFileAndHasAName() async throws {
        let w = try await workspace()
        await w.open([try model("cube-20mm.stl")])
        let id = w.models[0].id
        await w.addPart(try model("plate-40x30x4mm.obj"), as: .part, to: id)
        await w.finishPlacing(keeps: true)
        #expect(w.models[0].object.parts.map(\.type) == [.part, .part] && w.failure == nil)
        await w.addPart(try model("damaged.stl"), as: .part, to: id)
        #expect(w.failure != nil && w.placingPart == nil && w.models[0].object.parts.count == 2)
        w.failure = nil

        await w.openSettings(of: id)
        let session = try #require(w.objectSettings), part = w.models[0].object.parts[1].id
        #expect(await w.rename(nil, to: "Box", in: session) == nil)
        #expect(await w.rename(part, to: "a/b", in: session) != nil)
        await w.closeObjectSettings()
        // The last name comes after the settings have closed.
        #expect(await w.rename(part, to: "Lid", in: session) == nil)
        #expect(w.models[0].object.name == "Box" && w.models[0].object.parts[1].name == "Lid" && w.failure == nil)
        await w.undo()
        #expect(w.models[0].object.name == "Box" && w.models[0].object.parts[1].name != "Lid")
        await w.undo()
        #expect(w.models[0].object.name == "cube-20mm.stl")
    }

    @Test func partsHaveTheirOwnFilamentAndSettings() async throws {
        let suite = "test-\(UUID().uuidString)", store = plateStore(), selection = SelectionStore(defaults: try #require(UserDefaults(suiteName: suite)))
        defer { UserDefaults.standard.removePersistentDomain(forName: suite); store.clear() }
        let w = try await launch(store, selection), file = try twoBoxes()
        defer { try? FileManager.default.removeItem(at: file) }
        await w.addFilament()
        await w.open([file])
        let id = w.models[0].id
        await w.splitIntoParts(id)
        #expect(w.models.count == 1 && w.models[0].id == id && w.models[0].object.parts.count == 2 && w.notice != nil && w.failure == nil)
        w.closeNotice()
        await w.splitIntoParts(id)
        #expect(w.notice != nil, "every part is in one piece")
        w.closeNotice()

        await w.openSettings(of: id)
        let session = try #require(w.objectSettings), part = w.models[0].object.parts[1].id
        await session.settings.change(session.settings.field("wall_loops", in: .process), to: "5")
        let settings = try #require(await w.settings(of: part, in: session))
        #expect(settings.presets[.process]?.values["wall_loops"] == .text("5") && settings.presets[.process]?.changed.isEmpty == true, "it follows its model")
        await settings.change(settings.field("wall_loops", in: .process), to: "9")
        await w.selectFilament(1, part: part, in: session)
        #expect(w.paintedSurfaces.count == 1, "the part has its colour")
        await w.closeObjectSettings()
        func isRight(_ w: Workspace) -> Bool {
            let object = w.models[0].object
            return object.changed == ["wall_loops"] && object.filament == 0 && object.parts.map(\.changed) == [[], ["wall_loops"]] && object.parts.map(\.filament) == [nil, 1]
        }
        #expect(isRight(w))
        await w.undo()
        #expect(w.models[0].object.parts.map(\.changed) == [[], []] && w.paintedSurfaces.isEmpty)
        await w.redo()
        #expect(isRight(w) && w.paintedSurfaces.count == 1)
        w.savePlate()
        #expect(isRight(try await launch(store, selection)))

        // One step back is the split itself.
        await w.undo()
        await w.undo()
        #expect(w.models[0].object.parts.count == 1)
    }

    @Test func aCutCanLeaveOneModelWithTwoParts() async throws {
        let w = try await workspace()
        await w.open([try model("cube-20mm.stl")])
        let id = w.models[0].id
        w.startCut(id)
        let session = try #require(w.cutting)
        session.joint = .parts
        await session.finish()
        #expect(session.isPossible)
        await w.finishCut()
        #expect(w.models.count == 1 && w.models[0].id == id && w.models[0].object.parts.count == 2 && w.selected == id && w.failure == nil)
        await w.undo()
        #expect(w.models[0].object.parts.count == 1)
    }

    /// In one file and one object, beside each other.
    private func twoBoxes() throws -> URL {
        var text = ""
        for (n, x) in [0, 30].enumerated() {
            for c in 0..<8 { text += "v \(x + (c & 1) * 10) \((c >> 1 & 1) * 10) \((c >> 2 & 1) * 10)\n" }
            for f in [[0, 2, 3, 1], [4, 5, 7, 6], [0, 1, 5, 4], [2, 6, 7, 3], [0, 4, 6, 2], [1, 3, 7, 5]] { text += "f " + f.map { "\($0 + 1 + 8 * n)" }.joined(separator: " ") + "\n" }
        }
        let file = URL.temporaryDirectory.appending(path: "two-\(UUID().uuidString).obj")
        try text.write(to: file, atomically: true, encoding: .utf8)
        return file
    }

    // MARK: Filaments of models

    private func giveFilament(_ slot: Int, _ w: Workspace) async throws {
        await w.openSettings(of: w.models[0].id)
        await w.selectFilament(slot, in: try #require(w.objectSettings))
        await w.closeObjectSettings()
    }

    /// The numbers in our files are those from before.
    @Test func modelsKeepTheirFilamentWhenAnotherSlotGoes() async throws {
        let suite = "test-\(UUID().uuidString)", store = plateStore(), selection = SelectionStore(defaults: try #require(UserDefaults(suiteName: suite)))
        defer { UserDefaults.standard.removePersistentDomain(forName: suite); store.clear() }
        let w = try await launch(store, selection)
        await w.open([try model("cube-20mm.stl"), try model("plate-40x30x4mm.obj")])
        for _ in 0..<2 { await w.addFilament() }
        try await giveFilament(1, w)
        await w.removeFilament(slot: 0)
        #expect(w.models[0].object.filament == 0 && !w.canUndo, "earlier steps have the old numbers")
        await w.duplicate(w.models[0].id)
        #expect(w.models.last?.object.filament == 0)
        w.savePlate()
        let next = try await launch(store, selection)
        #expect(next.models.map(\.object.filament) == [0, 0, 0] && next.failure == nil && next.notice == nil)
    }

    @Test func modelsGetTheirFilamentsBackWithThePrinter() async throws {
        let w = try await workspace(), x1c = "Bambu Lab X1 Carbon 0.4 nozzle", mini = "Bambu Lab A1 mini 0.4 nozzle"
        await w.select(.printer, mini)
        await w.select(.printer, x1c)
        for _ in 0..<2 { await w.addFilament() }
        await w.open([try model("cube-20mm.stl")])
        try await giveFilament(2, w)
        try await paint(w, .filaments, at: fromAbove)
        #expect(w.models[0].object.painted == [.filaments])
        w.selected = w.models[0].id

        await w.select(.printer, mini)
        #expect(w.selection.filaments.count == 1 && w.models[0].object.filament == 0 && w.models[0].object.painted.isEmpty)
        #expect(w.notice?.text.contains("cube-20mm.stl") == true && w.failure == nil)
        w.closeNotice()
        // Another model that changes here writes a file with all of them.
        await w.add(.cube)
        w.selected = w.models[1].id
        let place = w.models[1].object.placement.position
        try await paint(w, .seam, at: Ray(origin: [Float(place.x), Float(place.y), 100], direction: [0, 0, -1]))
        await w.select(.printer, x1c)
        #expect(w.models.first?.object.filament == 2 && w.models.first?.object.painted.contains(.filaments) == true)
        #expect(w.notice == nil && w.failure == nil)
    }

    /// A step from before the other printer has lost what that one could not hold.
    @Test(arguments: [false, true]) func undoAfterAnotherPrinterKeepsTheFilaments(moving: Bool) async throws {
        let w = try await workspace(), x1c = "Bambu Lab X1 Carbon 0.4 nozzle", mini = "Bambu Lab A1 mini 0.4 nozzle"
        await w.select(.printer, mini)
        await w.select(.printer, x1c)
        for _ in 0..<2 { await w.addFilament() }
        await w.open([try model("cube-20mm.stl"), try model("plate-40x30x4mm.obj")])
        try await giveFilament(2, w)
        try await paint(w, .filaments, at: fromAbove)
        func move() async {
            var placement = w.models[0].object.placement
            placement.position.x += 20
            w.place(w.models[0].id, at: placement)
            await w.finishPlacing()
        }
        if !moving { await move() }
        await w.select(.printer, mini)
        w.closeNotice()
        if moving { await move() }
        await w.select(.printer, x1c)
        // Several times, because the order of a dictionary is another one each time.
        for _ in 0..<6 {
            await w.undo()
            #expect(w.failure == nil && w.models.count == 2)
            #expect(w.models[0].object.filament == 2 && w.models[0].object.painted == [.filaments])
            #expect(abs(w.models[0].object.placement.position.x - w.plate.bounds.max.x / 2) < 60)
            await w.redo()
            #expect(w.failure == nil && w.models[0].object.filament == 2 && w.models[0].object.painted == [.filaments])
        }
    }

    @Test func everyPaintedModelFollowsWhenASlotGoes() async throws {
        let w = try await workspace()
        for _ in 0..<2 { await w.addFilament() }
        await w.open([try model("cube-20mm.stl"), try model("plate-40x30x4mm.obj")])
        for model in w.models {
            w.selected = model.id
            let place = model.object.placement.position
            try await paint(w, .filaments, at: Ray(origin: [Float(place.x), Float(place.y), 100], direction: [0, 0, -1]))
        }
        let before = try w.models.map { try #require($0.paint?.surfaces.map(\.slot)) }
        #expect(before[0] == before[1] && before[0].count == 1)
        await w.removeFilament(slot: 0)
        #expect(w.models.map { $0.paint?.surfaces.map(\.slot) } == [[before[0][0] - 1], [before[0][0] - 1]])
    }

    /// A file from another app can come at any time.
    @Test func aFileThatArrivesWhilePaintingIsOpenedAfterwards() async throws {
        let store = plateStore()
        defer { store.clear() }
        for keeps in [true, false] {
            let w = try await launch(store)
            for model in w.models { await w.remove(model.id) }
            await w.open([try model("cube-20mm.stl")])
            await w.startPainting(.seam, on: w.models[0].id)
            await w.saveEverything()
            // Who dropped it deletes it at once.
            let dropped = URL.temporaryDirectory.appending(path: "dropped-\(UUID().uuidString).obj")
            try FileManager.default.copyItem(at: try model("plate-40x30x4mm.obj"), to: dropped)
            await w.open([dropped])
            try FileManager.default.removeItem(at: dropped)
            #expect(w.models.count == 1)
            await w.finishPainting(keeps: keeps)
            #expect(w.models.count == 2 && w.failure == nil)
            await w.openSettings(of: w.models[0].id)
            await w.open([try model("cube-20mm.stl")])
            #expect(w.models.count == 2)
            await w.closeObjectSettings()
            #expect(w.models.count == 3)
            w.startCut(w.models[0].id)
            await w.open([try model("cube-20mm.stl")])
            #expect(w.models.count == 4 && w.cutting == nil)
            w.savePlate()
        }
    }

    @Test func aMissingFilamentDoesNotTakeTheLaterOnesAlong() async throws {
        let w = try await workspace(), x1c = "Bambu Lab X1 Carbon 0.4 nozzle", petg = "Bambu PETG HF @BBL X1C"
        await w.settings.change(.init(kind: .filament, key: "filament_cost", index: 0), to: "9")
        try await w.savePreset(.filament, slot: 0, as: "Mine", replacing: false)
        await w.select(.filament, slot: 1, "Mine")
        await w.select(.filament, slot: 0, "Bambu PLA Basic @BBL X1C")
        await w.select(.filament, slot: 2, petg)
        await w.select(.printer, "Bambu Lab A1 mini 0.4 nozzle")
        while w.selection.filaments.count > 1 { await w.removeFilament(slot: 1) }
        await w.deletePreset(.filament, "Mine")
        #expect(w.failure == nil)
        await w.select(.printer, x1c)
        #expect(w.selection.filaments.count == 3 && w.selection.filaments.last == petg, "\(w.selection.filaments)")
        #expect(w.notice?.text.contains("Mine") == true)
    }

    @Test func aDeletedPrinterGivesTheOneBeforeItsSettingsBack() async throws {
        let w = try await workspace(), x1c = "Bambu Lab X1 Carbon 0.4 nozzle"
        await w.select(.process, "0.16mm Optimal @BBL X1C")
        await w.settings.change(.init(kind: .process, key: "wall_loops", index: 0), to: "6")
        await w.settings.change(.init(kind: .printer, key: "machine_end_gcode", index: 0), to: "M84")
        try await w.savePreset(.printer, slot: 0, as: "Workshop", replacing: false)
        await w.select(.process, "0.28mm Extra Draft @BBL X1C")
        await w.deletePreset(.printer, "Workshop")
        #expect(w.failure == nil && w.selection.printer == x1c && w.selection.process == "0.16mm Optimal @BBL X1C")
        #expect(w.settings.presets[.process]?.values["wall_loops"] == .text("6"))
        // The change of the printer itself went into the other one.
        #expect(w.settings.presets[.printer]?.changed.isEmpty == true)
    }

    // MARK: What a project says about its models

    @Test func aProjectKeepsItsPlacesPaintAndSettings() async throws {
        let suite = "test-\(UUID().uuidString)", store = plateStore(), selection = SelectionStore(defaults: try #require(UserDefaults(suiteName: suite)))
        defer { UserDefaults.standard.removePersistentDomain(forName: suite); store.clear() }
        let w = try await launch(store, selection)
        await w.open([try model("mock-parts.3mf")])
        #expect(w.models.isEmpty && w.failure == nil, "a person chooses the plate first")
        let choice = try #require(w.offeredPlates.first)
        #expect(choice.plates.map(\.name) == ["Box and lid", "Second lid"])
        await w.open(choice, plate: .some(1))
        #expect(w.models.map(\.object.name) == ["Box", "Lid"] && w.offeredPlates.isEmpty && w.failure == nil)
        #expect(w.models.allSatisfy { $0.object.painted.isEmpty && $0.object.changed.isEmpty }, "only the shapes until somebody wants more")
        await w.useSettings(of: try #require(w.offeredSettings.first))
        let box = w.models[0].object
        #expect(w.selection.filaments.count == 3 && !box.painted.isEmpty && w.failure == nil)
        let all = state(w), filaments = w.models.map(\.object.filament), changed = w.models.map(\.object.changed)

        // Undo, and the next launch.
        await w.remove(w.models[0].id)
        await w.undo()
        #expect(state(w) == all && w.models[0].object.painted == box.painted && w.models.map(\.object.filament) == filaments)
        w.savePlate()
        let next = try await launch(store, selection)
        #expect(state(next) == all && next.models.map(\.object.changed) == changed && next.models[0].object.painted == box.painted)

        // Nothing is opened, and its file does not stay.
        await w.open([try model("mock-parts.3mf")])
        await w.open(try #require(w.offeredPlates.first), plate: nil)
        #expect(w.models.count == 2 && w.offeredPlates.isEmpty)
    }

    @Test func aSimplifiedModelCanComeBack() async throws {
        let w = try await workspace()
        await w.add(.sphere)
        let before = try #require(w.models.first).object.triangles
        w.selected = w.models[0].id
        await w.simplify(w.models[0].id, to: SimplifyLimit(keep: 0.25))
        let after = try #require(w.models.first).object.triangles
        #expect(after < before && w.notice != nil && w.selected == w.models[0].id && w.failure == nil)
        await w.undo()
        #expect(w.models.first?.object.triangles == before)
        await w.redo()
        #expect(w.models.first?.object.triangles == after)
    }

    // MARK: Settings of one model

    @Test func aModelCanHaveSettingsAndAFilamentOfItsOwn() async throws {
        let store = plateStore()
        defer { store.clear() }
        let w = try await launch(store)
        await w.open([try model("cube-20mm.stl"), try model("plate-40x30x4mm.obj")])
        await w.addFilament()
        w.slice()
        await w.finishSlicing()

        // Only a look changes nothing.
        await w.openSettings(of: w.models[0].id)
        #expect(w.objectSettings != nil)
        await w.closeObjectSettings()
        #expect(!w.isOutdated && w.objectSettings == nil)

        await w.openSettings(of: w.models[0].id)
        var session = try #require(w.objectSettings)
        #expect(session.settings.missing.contains("enable_prime_tower") && !session.settings.missing.contains("wall_loops"))
        await session.settings.change(session.settings.field("wall_loops", in: .process), to: "9")
        #expect(session.settings.presets[.process]?.values["wall_loops"] == .text("9"))
        await w.selectFilament(1, in: session)
        #expect(w.isOutdated)
        await w.closeObjectSettings()
        #expect(w.models[0].object.changed == ["wall_loops"] && w.models[0].object.filament == 1)
        #expect(w.models[1].object.changed.isEmpty && w.models[1].object.filament == 0)
        #expect(w.settings.changeCount == 0, "the process stays as it is")
        #expect(w.color(of: w.models[0]) != w.color(of: w.models[1]))

        await w.undo()
        #expect(w.models[0].object.changed.isEmpty && w.models[0].object.filament == 0)
        await w.redo()
        #expect(w.models[0].object.changed == ["wall_loops"] && w.models[0].object.filament == 1)
        await w.openSettings(of: w.models[0].id)
        session = try #require(w.objectSettings)
        #expect(session.settings.presets[.process]?.values["wall_loops"] == .text("9"))
        await session.settings.reset(nil, in: .process)
        await w.closeObjectSettings()
        #expect(w.models[0].object.changed.isEmpty && w.models[0].object.filament == 1)
        await w.undo()

        w.savePlate()
        let next = try await launch(store)
        #expect(next.failure == nil && next.models[0].object.changed == ["wall_loops"])
    }

    // MARK: Painting

    private func paint(_ w: Workspace, _ kind: PaintKind, at ray: Ray, keeps: Bool = true) async throws {
        await w.startPainting(kind, on: try #require(w.selected ?? w.models.first?.id))
        let session = try #require(w.painting)
        #expect(w.isBusy, "everything else waits")
        session.tool = .fill
        #expect(!session.touch(Ray(origin: [5, 5, 100], direction: [0, 0, -1]), isNew: true), "beside the model the finger turns the view")
        #expect(session.touch(ray, isNew: true))
        await session.finish()
        #expect(!session.surfaces.isEmpty && session.surfaces.allSatisfy { $0.color != nil && $0.isOnSurface })
        await w.finishPainting(keeps: keeps)
        #expect(w.painting == nil && !w.isBusy && w.failure == nil)
    }

    private let fromAbove = Ray(origin: [128, 128, 100], direction: [0, 0, -1])

    @Test func strokesStayApartAndInOrder() async throws {
        let w = try await workspace()
        await w.open([try model("cube-20mm.stl")])
        await w.startPainting(.supports, on: w.models[0].id)
        #expect(!w.canUndo && w.isBusy)
        await w.undo()
        #expect(w.models.count == 1, "the step before belongs to the plate without the painting")
        let session = try #require(w.painting)
        session.tool = .fill
        // All before the engine has answered once.
        session.touch(fromAbove, isNew: true)
        session.clear()
        session.value = 2
        session.touch(Ray(origin: [128, 0, 10], direction: [0, 1, 0]), isNew: true)
        session.value = 1
        await session.finish()
        #expect(session.surfaces.count == 1)
        let box = try #require(session.surfaces.first).bounds
        #expect(session.surfaces[0].color == session.color(of: 2) && abs(box.max.y - 118) < 0.01 && abs(box.min.y - 118) < 0.01)
        await w.finishPainting(keeps: true)
        #expect(w.models[0].object.painted == [.supports])
    }

    /// iOS can end the app while somebody paints.
    @Test func anUnfinishedPaintingIsSavedToo() async throws {
        let store = plateStore()
        defer { store.clear() }
        let w = try await launch(store)
        await w.open([try model("cube-20mm.stl")])
        for keeps in [false, true] {
            await w.startPainting(.seam, on: w.models[0].id)
            let session = try #require(w.painting)
            session.tool = .fill
            session.touch(fromAbove, isNew: true)
            await w.saveEverything()
            #expect(w.painting != nil)
            // In a folder of its own, because a launch deletes what it does not need.
            let copy = plateStore()
            defer { copy.clear() }
            try FileManager.default.copyItem(at: store.folder, to: copy.folder)
            #expect(try await launch(copy).models.first?.object.painted == [.seam])
            await w.finishPainting(keeps: keeps)
            #expect(w.models.first?.object.painted == (keeps ? [.seam] : []) && w.failure == nil)
        }
        await w.undo()
        #expect(w.models.first?.object.painted.isEmpty == true)
    }

    /// Several colours are seen all the time, and move with the model.
    @Test func paintedFilamentsAreShown() async throws {
        let w = try await workspace()
        await w.open([try model("cube-20mm.stl")])
        await w.addFilament()
        #expect(w.paintedSurfaces.isEmpty)
        try await paint(w, .filaments, at: fromAbove)
        var surface = try #require(w.paintedSurfaces.first)
        #expect(w.paintedSurfaces.count == 1 && surface.isOnSurface && surface.color != w.color(of: w.models[0]))
        #expect(abs(surface.bounds.min.z - 20) < 0.01)
        var p = w.models[0].object.placement
        p.position.x = 60
        w.place(w.models[0].id, at: p)
        await w.finishPlacing()
        surface = try #require(w.paintedSurfaces.first)
        #expect(abs(surface.bounds.min.x - 50) < 0.01 && abs(surface.bounds.max.x - 70) < 0.01)
        await w.undo()
        await w.undo()
        #expect(w.paintedSurfaces.isEmpty)
        await w.redo()
        #expect(w.paintedSurfaces.count == 1)
        // A slot that is gone takes its paint along.
        await w.removeFilament(slot: 1)
        #expect(w.paintedSurfaces.isEmpty && w.failure == nil)
    }

    @Test func paintIsKeptByUndoCopiesAndTheNextLaunch() async throws {
        let store = plateStore()
        defer { store.clear() }
        let w = try await launch(store)
        await w.open([try model("cube-20mm.stl")])
        func painted() -> [Set<PaintKind>] { w.models.map(\.object.painted) }

        try await paint(w, .seam, at: fromAbove, keeps: false)
        #expect(painted() == [[]])
        try await paint(w, .seam, at: fromAbove)
        #expect(painted() == [[.seam]])
        w.slice()
        await w.finishSlicing()
        try await paint(w, .supports, at: fromAbove)
        #expect(painted() == [[.seam, .supports]] && w.isOutdated)

        await w.undo()
        #expect(painted() == [[.seam]])
        await w.undo()
        #expect(painted() == [[]])
        for _ in 0..<2 { await w.redo() }
        #expect(painted() == [[.seam, .supports]])

        await w.duplicate(w.models[0].id)
        #expect(painted() == [[.seam, .supports], [.seam, .supports]])
        var p = w.models[0].object.placement
        p.position = [60, 70, 0]
        w.place(w.models[0].id, at: p)
        await w.finishPlacing()
        await w.remove(w.models[0].id)
        await w.undo()
        #expect(painted() == [[.seam, .supports], [.seam, .supports]])
        #expect(simd_distance(w.models[0].object.placement.position, [60, 70, 0]) < 0.01)
        let all = state(w)

        w.savePlate()
        let next = try await launch(store)
        #expect(next.models.map(\.object.painted) == [[.seam, .supports], [.seam, .supports]] && state(next) == all)
        #expect(w.failure == nil && next.failure == nil)
    }

    // MARK: Between launches

    private func plateStore() -> PlateStore { PlateStore(folder: .temporaryDirectory.appending(path: "PlateStore-\(UUID().uuidString)")) }

    private func launch(_ store: PlateStore, _ selection: SelectionStore? = nil) async throws -> Workspace {
        store.removeUnused()
        let w = try await Workspace(engine: try MockEngine(behavior: .instant), store: selection, plateStore: store, firstRun: false)
        await w.restorePlate()
        return w
    }

    @Test func thePlateComesBack() async throws {
        let store = plateStore()
        defer { store.clear() }
        let first = try await launch(store)
        #expect(first.models.isEmpty && first.notice == nil)
        await first.open([try model("mock-project.3mf"), try model("plate-40x30x4mm.obj")])
        await first.duplicate(first.models[1].id)
        var p = first.models[1].object.placement.rotated(by: 30, around: [1, 1, 0])
        p.scale = [1, 2, 1]
        first.place(first.models[1].id, at: p)
        await first.finishPlacing()
        await first.remove(first.models[0].id)
        await first.settings.change(.init(kind: .process, key: "wall_loops", index: 0), to: "7")
        await first.addFilament()
        first.savePlate()

        let second = try await launch(store)
        #expect(second.failure == nil && second.notice == nil && second.offeredSettings.isEmpty)
        #expect(state(second) == state(first) && second.models.count == 2)
        #expect(second.models[0].object.placement.rotation == first.models[0].object.placement.rotation)
        #expect(second.settings.presets[.process]?.values["wall_loops"] == .text("7") && second.settings.changeCount == 1)
        #expect(!second.canUndo && !second.isBusy)
        // Only files the plate needs are left.
        #expect(try FileManager.default.contentsOfDirectory(atPath: store.modelsFolder.path(percentEncoded: false)).count == 1)

        // Changes are saved by themselves.
        await second.remove(second.models[0].id)
        for _ in 0..<1000 where store.load()?.models.count != 1 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(store.load()?.models.count == 1)
    }

    @Test func aPlateThatEndedTheAppIsNotOpenedAgain() async throws {
        let store = plateStore()
        defer { store.clear() }
        let first = try await launch(store)
        await first.open([try model("cube-20mm.stl")])
        first.savePlate()
        // Once can be a person who did not want to wait.
        store.beginOpening()
        #expect(try await launch(store).models.count == 1)
        store.beginOpening()
        store.beginOpening()
        let second = try await launch(store)
        #expect(second.models.isEmpty && second.notice != nil)
        let third = try await launch(store)
        #expect(third.models.isEmpty && third.notice == nil)
    }

    @Test func changedSettingsSurviveALostPlate() async throws {
        let suite = "test-\(UUID().uuidString)", defaults = try #require(UserDefaults(suiteName: suite)), store = plateStore()
        defer { UserDefaults.standard.removePersistentDomain(forName: suite); store.clear() }
        func launch() async throws -> Workspace {
            store.removeUnused()
            let w = try await Workspace(engine: try MockEngine(behavior: .instant), store: SelectionStore(defaults: defaults), plateStore: store, firstRun: false)
            await w.restorePlate()
            return w
        }
        let first = try await launch()
        await first.open([try model("cube-20mm.stl")])
        await first.settings.change(.init(kind: .process, key: "wall_loops", index: 0), to: "7")
        first.savePlate()
        store.beginOpening()
        store.beginOpening()
        let second = try await launch()
        #expect(second.models.isEmpty && second.settings.presets[.process]?.values["wall_loops"] == .text("7"))
        #expect(second.printers.map(\.changeCount) == [1])
    }

    /// The size of the plate is a setting, which comes back after the presets.
    @Test func modelsStayWhereTheyAreOnAPlateWithAnotherSize() async throws {
        let store = plateStore()
        defer { store.clear() }
        let first = try await launch(store)
        let definition = try #require(first.settings.definitions["printable_area"])
        await first.settings.replace(definition, in: .printer, with: ["0x0", "300x0", "300x300", "0x300"])
        for _ in 0..<1000 where first.plate.bounds.max.x != 300 { try await Task.sleep(for: .milliseconds(5)) }
        await first.open([try model("cube-20mm.stl")])
        #expect(first.models.first?.object.placement.position.x == 150)
        first.savePlate()
        for _ in 0..<2 {
            let next = try await launch(store)
            #expect(next.plate.bounds.max.x == 300 && next.models.first?.object.placement.position.x == 150)
            next.savePlate()
        }
    }

    @Test func whatIsMissingIsNamed() async throws {
        let store = plateStore()
        defer { store.clear() }
        let first = try await launch(store)
        await first.open([try model("cube-20mm.stl"), try model("plate-40x30x4mm.obj")])
        await first.settings.change(.init(kind: .process, key: "wall_loops", index: 0), to: "7")
        first.savePlate()
        var plate = try #require(store.load())
        try FileManager.default.removeItem(at: store.url(of: plate.models[0]))
        plate.settings[0].changes["gone_setting"] = .text("1")
        try store.save(plate)
        let second = try await launch(store)
        #expect(second.models.map(\.object.name) == ["plate-40x30x4mm.obj"])
        #expect(second.settings.changeCount == 1)
        #expect(second.notice?.text.contains("cube-20mm.stl") == true && second.notice?.text.contains("gone_setting") == true)
    }

    // MARK: My printers

    /// The engine keeps the changes of a preset that fits the next printer too.
    @Test func printersWithTheSameFilamentDoNotShareChanges() async throws {
        let w = try await workspace(), voron = "Voron 2.4 350 0.4 nozzle", prusa = "Prusa MK4 0.4 nozzle", pla = "Generic PLA @System"
        for vendor in ["Prusa", "Voron"] { await w.installVendor(vendor) }
        await w.select(.printer, prusa)
        await w.select(.filament, pla)
        await w.select(.printer, voron)
        #expect(w.selection.filaments == [pla])
        await w.settings.change(.init(kind: .filament, key: "filament_cost", index: 0), to: "77")
        #expect(w.settings.changeCount == 1)
        await w.select(.printer, prusa)
        #expect(w.selection.filaments == [pla] && w.settings.changeCount == 0)
        #expect(w.printers.map(\.changeCount).reduce(0, +) == 1)
        await w.select(.printer, voron)
        #expect(w.settings.presets[.filament]?.values["filament_cost"]?.texts.first == "77")
        // Also for a printer that is new here.
        w.forgetPrinter(prusa)
        await w.select(.printer, prusa)
        #expect(w.settings.changeCount == 0)
        #expect(w.failure == nil)
    }

    @Test func everyPrinterKeepsWhatWasChosenForIt() async throws {
        let suite = "test-\(UUID().uuidString)", x1c = "Bambu Lab X1 Carbon 0.4 nozzle", mini = "Bambu Lab A1 mini 0.4 nozzle"
        let store = SelectionStore(defaults: try #require(UserDefaults(suiteName: suite)))
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let w = try await workspace(store: store)
        #expect(w.isFirstRun && w.printers.isEmpty, "nobody has chosen the stand-in")
        await w.finishFirstRun(printer: x1c)
        #expect(w.printers.map(\.id) == [x1c])

        await w.select(.process, "0.16mm Optimal @BBL X1C")
        await w.select(.filament, slot: 1, "Bambu PETG HF @BBL X1C")
        await w.selectPlateType("Textured PEI Plate")
        await w.settings.change(.init(kind: .process, key: "wall_loops", index: 0), to: "6")
        let before = w.selection
        await w.select(.printer, mini)
        #expect(w.printers.map(\.id) == [mini, x1c] && w.settings.changeCount == 0)
        await w.removeFilament(slot: 1)
        await w.settings.change(.init(kind: .process, key: "wall_loops", index: 0), to: "3")

        await w.select(.printer, x1c)
        #expect(w.failure == nil && w.notice == nil && w.selection == before && w.plate.type == "Textured PEI Plate")
        #expect(w.settings.presets[.process]?.values["wall_loops"] == .text("6") && w.settings.changeCount == 1)
        await w.select(.printer, mini)
        #expect(w.selection.filaments.count == 1 && w.settings.presets[.process]?.values["wall_loops"] == .text("3"))

        // Also after the next launch.
        w.savePlate()
        let next = try await workspace(store: store)
        #expect(next.selection.printer == mini && next.printers.map(\.id) == [mini, x1c])
        await next.select(.printer, x1c)
        #expect(next.selection == before && next.settings.presets[.process]?.values["wall_loops"] == .text("6"))

        next.forgetPrinter(x1c)
        #expect(next.printers.count == 2, "the selected one stays")
        next.forgetPrinter(mini)
        #expect(next.printers.map(\.id) == [x1c] && store.loadPrinters().map(\.id) == [x1c])
    }

    // MARK: Own presets

    @Test func changedSettingsBecomeAnOwnPreset() async throws {
        let w = try await workspace(), standard = "0.20mm Standard @BBL X1C"
        await w.settings.change(.init(kind: .process, key: "wall_loops", index: 0), to: "6")
        #expect(try await w.checkPresetName(standard, for: .process, slot: 0).problem != nil)
        await #expect(throws: EngineError.self) { try await w.savePreset(.process, slot: 0, as: standard, replacing: false) }
        #expect(w.failure == nil && !w.isBusy, "the sheet shows the problem itself")
        try await w.savePreset(.process, slot: 0, as: "Strong", replacing: false)
        #expect(w.selection.process == "Strong" && w.settings.changeCount == 0)
        #expect(w.settings.presets[.process]?.values["wall_loops"] == .text("6"))
        #expect(w.presets[.process]?.first { $0.name == "Strong" }?.system == false)
        #expect(w.printers.first?.selection.process == "Strong")

        // Into the preset itself.
        await w.settings.change(.init(kind: .process, key: "wall_loops", index: 0), to: "7")
        try await w.savePreset(.process, slot: 0, as: "Strong", replacing: false)
        #expect(w.settings.changeCount == 0)
        await w.select(.process, standard)
        #expect(w.settings.presets[.process]?.values["wall_loops"] != .text("7"))

        #expect(try await w.checkPresetName("Strong", for: .process, slot: 0).exists)
        await w.select(.process, "Strong")
        await w.deletePreset(.process, "Strong")
        #expect(w.failure == nil && w.selection.process == standard)
        #expect(w.presets[.process]?.contains { $0.name == "Strong" } == false)
    }

    @Test func presetsTravelInFiles() async throws {
        let w = try await workspace()
        await w.settings.change(.init(kind: .process, key: "wall_loops", index: 0), to: "6")
        try await w.savePreset(.process, slot: 0, as: "Strong", replacing: false)
        let file = try await w.exportPreset(.process, "Strong", as: "Strong.zip")
        #expect(PresetFile.isOne(file))

        let other = try await workspace()
        await other.open([file, try model("cube-20mm.stl")])
        #expect(other.models.count == 1 && other.failure == nil)
        var found = try #require(other.presetImport)
        #expect(found.presets.map(\.name) == ["Strong"] && found.presets[0].problem == nil && !found.presets[0].exists)
        #expect(other.presets[.process]?.contains { $0.name == "Strong" } == false, "nothing happens before somebody agrees")
        await other.importPresets(found, replacing: PresetNames())
        other.closePresetImport()
        #expect(other.failure == nil && other.notice?.text == "Strong" && other.presetImport == nil)
        await other.select(.process, "Strong")
        #expect(other.settings.presets[.process]?.values["wall_loops"] == .text("6"))

        // Again, only when it may replace the one that is there. Two files are two questions.
        await other.open([file, file])
        other.closePresetImport()
        found = try #require(other.presetImport)
        #expect(found.presets[0].exists)
        other.closePresetImport()
        await other.open([try model("damaged.stl").deletingLastPathComponent().appending(path: "missing.zip")])
        #expect(other.presetImport == nil && other.failure != nil)
    }

    @Test func aDeletedPrinterIsNoLongerMine() async throws {
        let w = try await workspace(), x1c = "Bambu Lab X1 Carbon 0.4 nozzle"
        await w.settings.change(.init(kind: .printer, key: "machine_end_gcode", index: 0), to: "M84")
        try await w.savePreset(.printer, slot: 0, as: "Workshop X1C", replacing: false)
        #expect(w.selection.printer == "Workshop X1C" && w.printers.map(\.id).contains("Workshop X1C"))
        await w.deletePreset(.printer, "Workshop X1C")
        #expect(w.failure == nil && w.selection.printer == x1c && w.printers.map(\.id) == [x1c])
    }

    // MARK: Undo

    private func state(_ w: Workspace) -> [String] {
        w.models.map { "\($0.object.name) \($0.object.placement.position.x) \($0.object.placement.scale.x)" }
    }

    @Test func everyStepCanBeUndoneAndRedone() async throws {
        let w = try await workspace()
        #expect(!w.canUndo && !w.canRedo)
        var states = [state(w)]
        await w.open([try model("cube-20mm.stl")])
        states.append(state(w))
        await w.open([try model("cylinder-ascii.stl"), try model("plate-40x30x4mm.obj")])
        states.append(state(w))
        var p = w.models[1].object.placement
        p.position.x = 40
        p.scale = [2, 2, 2]
        w.place(w.models[1].id, at: p)
        await w.finishPlacing()
        states.append(state(w))
        await w.remove(w.models[1].id)
        states.append(state(w))
        await w.remove(w.models[0].id)
        states.append(state(w))
        #expect(states.map(\.count) == [0, 1, 3, 3, 2, 1])

        for expected in states.dropLast().reversed() {
            #expect(w.canUndo)
            await w.undo()
            #expect(state(w) == expected)
        }
        #expect(!w.canUndo)
        for expected in states.dropFirst() {
            await w.redo()
            #expect(state(w) == expected)
        }
        #expect(!w.canRedo && w.failure == nil)
    }

    /// The mesh is not read again, so it has to end up where the engine has the object.
    @Test func aModelThatComesBackIsDrawnInItsPlace() async throws {
        let w = try await workspace()
        await w.open([try model("plate-40x30x4mm.obj")])
        w.place(w.models[0].id, at: w.models[0].object.placement.rotated(by: 90, around: [0, 0, 1]))
        await w.finishPlacing()
        let before = try #require(w.models.first?.footprint)
        await w.remove(w.models[0].id)
        await w.undo()
        let after = try #require(w.models.first?.footprint)
        #expect(simd_distance(before.min, after.min) < 0.001 && simd_distance(before.max, after.max) < 0.001)
        w.slice()
        await w.finishSlicing()
        #expect(w.output != nil)
    }

    @Test func aGestureIsOneStep() async throws {
        let w = try await workspace()
        await w.open([try model("cube-20mm.stl")])
        var p = w.models[0].object.placement
        for i in 0..<30 {
            p.position.x = 100 + Double(i)
            w.place(w.models[0].id, at: p, continuing: i > 0)
        }
        await w.finishPlacing()
        await w.undo()
        #expect(w.models.first?.object.placement.position.x == 128)
        await w.redo()
        #expect(w.models.first?.object.placement.position.x == 129)
        // A new change ends redo; one that changes nothing is no step.
        await w.undo()
        w.place(w.models[0].id, at: w.models[0].object.placement)
        #expect(w.canRedo)
        w.center(w.models[0])
        #expect(w.canRedo)
        p.position.x = 90
        w.place(w.models[0].id, at: p)
        #expect(!w.canRedo)
    }

    @Test func undoMakesTheSliceOutdated() async throws {
        let w = try await workspace()
        await w.open([try model("cube-20mm.stl"), try model("cylinder-ascii.stl")])
        await w.remove(w.models[0].id)
        w.slice()
        await w.finishSlicing()
        #expect(!w.isOutdated)
        await w.undo()
        #expect(w.isOutdated && w.models.count == 2)
    }

    @Test func historyForgetsOldSteps() {
        var history = PlateHistory<Int>()
        history.limit = 3
        for i in 0..<10 { history.record(i) }
        #expect(history.undoStates == [7, 8, 9])
        #expect(history.undo(from: 10) == 9 && history.undo(from: 9) == 8 && history.redo(from: 8) == 9)
    }

    @Test func aFullPlateHasNoFreeSpot() {
        let plate = PlateLayout.Box(min: [0, 0], max: [100, 100])
        #expect(PlateLayout.freeSpot(size: [20, 20], occupied: [], plate: plate) == [50, 50])
        #expect(PlateLayout.freeSpot(size: [120, 20], occupied: [], plate: plate) == nil)
        #expect(PlateLayout.freeSpot(size: [60, 60], occupied: [.init(center: [50, 50], size: [20, 20])], plate: plate) == nil)
    }

    @Test func thePictureFollowsTheModels() async throws {
        let w = try await workspace()
        #expect(w.picture == nil)
        await w.open([try model("cube-20mm.stl")])
        let first = try #require(w.picture?.dataProvider?.data as Data?)
        var p = try #require(w.models.first).object.placement
        p.scale = [1, 1, 3]
        w.place(w.models[0].id, at: p)
        await w.finishPlacing()
        #expect(w.picture?.dataProvider?.data as Data? != first)
        await w.remove(w.models[0].id)
        #expect(w.picture == nil)
    }

    @Test func fileNamesCannotLeaveTheirFolder() {
        #expect(Workspace.fileName("Left/Right bracket.3mf") == "Left-Right bracket.3mf")
        #expect(Workspace.fileName("../x.3mf") == "Plate..-x.3mf")
        #expect(Workspace.fileName("cube_PLA_5m.gcode") == "cube_PLA_5m.gcode")
    }

    @Test func theEngineOrientsAndArranges() async throws {
        let w = try await workspace()
        await w.open([try model("plate-40x30x4mm.obj"), try model("cube-20mm.stl")])
        let plate = try #require(w.models.first)
        w.place(plate.id, at: plate.object.placement.rotated(by: 90, around: [1, 0, 0]))
        await w.finishPlacing()
        let standing = state(w)
        #expect(abs(w.models[0].object.size[2] - 30) < 0.01)
        w.slice()
        await w.finishSlicing()

        await w.run(.orient, on: w.models[1].id)
        #expect(state(w) == standing && !w.isOutdated, "the cube stands well already")
        await w.run(.orient)
        #expect(abs(w.models[0].object.size[2] - 4) < 0.01 && w.isOutdated)
        await w.undo()
        #expect(abs(w.models[0].object.size[2] - 30) < 0.01)

        for model in w.models {
            var p = model.object.placement
            p.position = [100, 100, 0]
            w.place(model.id, at: p)
            await w.finishPlacing()
        }
        await w.run(.arrange)
        let boxes = try w.models.map { try #require($0.footprint) }
        #expect(!boxes[0].overlaps(boxes[1]) && w.models.allSatisfy(w.isInsidePlate))
        #expect(w.runningTool == nil && w.notice == nil && w.failure == nil)
        await w.undo()
        #expect(w.models.allSatisfy { $0.object.placement.position.x == 100 })
    }

    @Test func aModelLiesOnTheChosenSide() async throws {
        let w = try await workspace()
        await w.open([try model("plate-40x30x4mm.obj")])
        let id = try #require(w.models.first).id
        // From the side: this one is 40 x 4 mm, so the plate stands on it afterwards.
        let ray = Ray(origin: [128, 0, 2], direction: [0, 1, 0])
        w.selected = id
        w.picksSide = true
        w.touch(Ray(origin: [20, 0, 2], direction: [0, 1, 0]))
        #expect(w.picksSide, "nothing was there")
        w.touch(ray)
        await w.finishPlacing()
        #expect(!w.picksSide)
        #expect(abs(w.models[0].object.size[2] - 30) < 0.01 && w.models[0].object.placement.position.z == 0)
        // Its top, which faces the other way.
        w.picksSide = true
        w.touch(Ray(origin: [128, 128, 200], direction: [0, 0, -1]))
        await w.finishPlacing()
        #expect(abs(w.models[0].object.size[2] - 30) < 0.01)
        await w.undo()
        await w.undo()
        #expect(abs(w.models[0].object.size[2] - 4) < 0.01)
        w.picksSide = true
        w.selected = nil
        #expect(!w.picksSide)
    }

    @Test func aModelCanBeDuplicated() async throws {
        let w = try await workspace()
        await w.open([try model("mock-project.3mf"), try model("plate-40x30x4mm.obj")])
        let plate = w.models[1]
        var p = plate.object.placement.rotated(by: 90, around: [1, 0, 0])
        p.scale = [2, 1, 1]
        w.place(plate.id, at: p)
        await w.finishPlacing()
        for count in 3...4 {
            await w.duplicate(w.models[1].id)
            #expect(w.failure == nil && w.models.count == count && w.selected == w.models.last?.id)
        }
        let boxes = try w.models.map { try #require($0.footprint) }
        for (i, a) in boxes.enumerated() { for b in boxes[(i + 1)...] { #expect(!a.overlaps(b)) } }
        #expect(w.models[3].object.name == "plate-40x30x4mm.obj")
        #expect(simd_distance(SIMD3(w.models[3].object.size), [80, 4, 30]) < 0.01)
        let all = state(w)
        for count in [3, 2] { await w.undo(); #expect(w.models.count == count) }
        for _ in 0..<2 { await w.redo() }
        #expect(state(w) == all)

        // The file stays as long as one copy needs it.
        await w.remove(w.models[1].id)
        await w.duplicate(w.models[2].id)
        #expect(w.failure == nil && w.models.count == 4)
    }

    @Test func theEngineMeasures() async throws {
        let w = try await workspace()
        await w.open([try model("cube-20mm.stl")])
        await w.startMeasuring()
        let session = try #require(w.measuring)
        func down(_ x: Float, _ y: Float) async { w.touch(Ray(origin: [x, y, 100], direction: [0, 0, -1])); await session.finish() }
        await down(10, 10)
        #expect(session.features.isEmpty, "nothing was there")
        await down(128, 137.9)
        #expect(session.lines == ["Edge: 20 mm"] && session.outlines.count == 1)
        await down(128, 118.2)
        #expect(session.lines.first == "20 mm" && session.marks.count == 2, "\(session.lines)")
        // The flat top and nothing else: a third touch starts again.
        await down(128, 128)
        #expect(session.features.count == 1 && session.surfaces.count == 1 && session.result == nil)
        #expect(w.selected == nil)
        await w.run(.arrange)
        w.center(w.models[0])
        await w.add(.cube)
        #expect(session.features.isEmpty, "the points do not move with the models")
        w.picksSide = true
        #expect(w.measuring == nil)
    }

    @Test func modelsWithoutRoomAreNamed() async throws {
        let w = try await workspace()
        await w.open([try model("cube-20mm.stl")])
        var p = try #require(w.models.first).object.placement
        p.scale = [12, 12, 1]
        w.place(w.models[0].id, at: p)
        await w.finishPlacing()
        await w.open([try model("plate-40x30x4mm.obj")])
        #expect(w.notice?.text.contains("plate-40x30x4mm.obj") == true)
        #expect(w.notice?.text.contains("cube") == false)
        // Nobody has read the first one yet.
        await w.open([try model("cylinder-ascii.stl")])
        #expect(w.notices.count == 2)
        w.closeNotice()
        #expect(w.notice?.text.contains("cylinder-ascii.stl") == true)
    }

    /// Four turns by 90 degrees are no turn, so the sizes can be edited again.
    @Test func aFullTurnIsNoTurn() {
        var placement = ObjectPlacement(position: .zero)
        for i in 1...4 {
            placement = placement.rotated(by: 90, around: [1, 0, 0])
            #expect(placement.isTurned == (i < 4), "\(placement.rotation)")
        }
    }

    @Test func theProjectIsSavedUnderTheModelsName() async throws {
        let w = try await workspace()
        await w.open([try model("cube-20mm.stl")])
        let file = try await w.exportProject()
        #expect(file.lastPathComponent == "cube-20mm.3mf")
        #expect(try Data(contentsOf: file).count > 0)
    }

    @Test func printersOfBambuLabGetA3MF() async throws {
        let w = try await workspace()
        await w.open([try model("cube-20mm.stl")])
        w.slice()
        await w.finishSlicing()
        var output = try #require(w.output)
        #expect(output.needs3MF)
        let file = try await output.printerFile()
        #expect(try await output.printerFile(for: .bambuLAN) == file)
        #expect(try await output.printerFile(for: .octoprint) == file)
        #expect(file.lastPathComponent == output.summary.filename + ".3mf" && output.printerFileName == file.lastPathComponent)
        let data = try Data(contentsOf: file)
        for name in ["Metadata/plate_1.gcode", "Metadata/plate_1.png", "Metadata/plate_no_light_1.png", "Metadata/top_1.png", "Metadata/pick_1.png"] {
            #expect(data.range(of: Data(name.utf8)) != nil, "\(name)")
        }
        #expect(try await output.printerFile() == file)

        // Also for a preset of one's own, and not for others.
        await w.settings.change(.init(kind: .printer, key: "machine_end_gcode", index: 0), to: "M84")
        try await w.savePreset(.printer, slot: 0, as: "Workshop X1C", replacing: false)
        w.slice()
        await w.finishSlicing()
        #expect(w.output?.needs3MF == true)
        await w.installVendor("Prusa")
        await w.select(.printer, "Prusa MK4 0.4 nozzle")
        w.slice()
        await w.finishSlicing()
        output = try #require(w.output)
        #expect(!output.needs3MF)
        #expect(try await output.printerFile() == output.file)
        #expect(try await output.printerFile(for: .octoprint) == output.file)
        #expect(try await output.printerFile(for: .bambuLAN) != output.file)
    }

    // MARK: Settings of a project

    @Test func theSettingsOfAProjectAreOnlyOffered() async throws {
        let w = try await workspace()
        let before = w.selection
        await w.open([try model("mock-project.3mf"), try model("plate-40x30x4mm.obj")])
        #expect(w.failure == nil && w.models.count == 2)
        #expect(w.selection == before && w.settings.changeCount == 0 && w.notice == nil)
        let offer = try #require(w.offeredSettings.first)
        #expect(w.offeredSettings.count == 1 && offer.name == "mock-project.3mf")
        #expect(offer.saved.printer == "Bambu Lab A1 mini 0.4 nozzle")
        w.declineSettings(of: offer)
        #expect(w.offeredSettings.isEmpty && w.selection == before)
    }

    @Test func theSettingsOfAProjectReplaceTheOwnOnes() async throws {
        let w = try await workspace()
        await w.settings.change(.init(kind: .process, key: "top_shell_layers", index: 0), to: "9")
        await w.open([try model("mock-project.3mf")])
        w.slice()
        await w.finishSlicing()
        #expect(!w.isOutdated)
        await w.useSettings(of: try #require(w.offeredSettings.first))
        #expect(w.failure == nil && w.offeredSettings.isEmpty)
        #expect(w.selection.printer == "Bambu Lab A1 mini 0.4 nozzle" && w.selection.process == "0.12mm Fine @BBL A1M")
        #expect(w.selection.filaments == ["Bambu PETG HF @BBL A1M"] && w.plate.type == "Textured PEI Plate")
        #expect(w.settings.presets[.process]?.values["wall_loops"] == .text("5"))
        #expect(w.settings.changeCount == 2)
        #expect(w.isOutdated)
        // It comes from someone else and moves the printer.
        #expect(w.notice?.text.contains("End G-code") == true, "\(String(describing: w.notice))")
    }

    /// The plate of an X1 Carbon is 256 mm wide, that of an A1 mini 180 mm.
    @Test func modelsStayAroundTheMiddleOfAnotherPlate() async throws {
        let w = try await workspace()
        await w.open([try model("cube-20mm.stl")])
        func x() throws -> Double { try #require(w.models.first).object.placement.position.x }
        var p = try #require(w.models.first).object.placement
        p.position.x = 148
        w.place(w.models[0].id, at: p)
        await w.finishPlacing()
        await w.select(.printer, "Bambu Lab A1 mini 0.4 nozzle")
        #expect(try x() == 110)
        // Undo knows the plate has changed.
        await w.undo()
        #expect(try x() == 90)
        await w.redo()
        #expect(try x() == 110)
        #expect(w.failure == nil)
    }

    /// The mock names the pictures a real file would have.
    @Test func filesHaveAPictureOfThePlate() async throws {
        let w = try await workspace()
        await w.installVendor("Prusa")
        await w.select(.printer, "Prusa MK4 0.4 nozzle")
        #expect(w.failure == nil)
        await w.open([try model("cube-20mm.stl")])
        w.slice()
        await w.finishSlicing()
        #expect(try String(contentsOf: try #require(w.output).file, encoding: .utf8).contains("; thumbnail begin "))
        #expect(try String(contentsOf: try await w.exportProject(), encoding: .utf8).contains("Metadata/plate_1.png"))
    }

    // MARK: Slicing

    @Test func changesMakeTheSliceOutdated() async throws {
        let w = try await workspace()
        await w.open([try model("cube-20mm.stl")])
        func slice() async { w.slice(); await w.finishSlicing(); #expect(!w.isOutdated) }
        await slice()
        await w.settings.change(.init(kind: .process, key: "layer_height", index: 0), to: "0.1")
        #expect(w.isOutdated)
        await slice()
        #expect(w.output?.summary.layers == 200)
        await w.select(.process, "0.28mm Extra Draft @BBL X1C")
        #expect(w.isOutdated)
        await slice()
        await w.open([try model("cylinder-ascii.stl")])
        #expect(w.isOutdated)
        await slice()
        await w.remove(try #require(w.models.first).id)
        #expect(w.isOutdated && w.models.count == 1)
    }

    /// A value the engine refuses changes nothing.
    @Test func aRefusedSettingKeepsTheSlice() async throws {
        let w = try await workspace()
        await w.open([try model("cube-20mm.stl")])
        w.slice()
        await w.finishSlicing()
        await w.settings.change(.init(kind: .process, key: "layer_height", index: 0), to: "thick")
        #expect(!w.isOutdated)
    }

    @Test func aFailedSliceSaysWhy() async throws {
        let w = try await workspace()
        // PETG does not fit the plate an X1 Carbon starts with.
        await w.select(.filament, "Bambu PETG HF @BBL X1C")
        await w.open([try model("cube-20mm.stl")])
        w.slice { Issue.record("must not finish") }
        await w.finishSlicing()
        guard case .failed(let error) = w.slicing else { Issue.record("\(w.slicing)"); return }
        #expect(error.kind == .validationError && !error.message.isEmpty)
        let other = try #require(w.plate.types.first { $0.label.contains("PEI") })
        await w.selectPlateType(other.id)
        #expect(w.plate.type == other.id)
        w.slice()
        await w.finishSlicing()
        #expect(w.output != nil)
    }

    @Test func slicingCanBeCanceled() async throws {
        let w = try await workspace(MockBehavior(stepDelay: .milliseconds(200)))
        await w.open([try model("cube-20mm.stl")])
        w.slice { Issue.record("must not finish") }
        try await Task.sleep(for: .milliseconds(100))
        w.cancelSlicing()
        await w.finishSlicing()
        #expect(w.output == nil)
        if case .idle = w.slicing {} else { Issue.record("\(w.slicing)") }
    }

    @Test func filesThatCannotBeOpenedAreReported() async throws {
        let w = try await workspace()
        await w.open([try model("damaged.stl"), try model("cube-20mm.stl")])
        #expect(w.failure?.contains("damaged.stl") == true)
        #expect(w.models.count == 1)
    }

    @Test func filamentSlotsCanBeAddedAndRemoved() async throws {
        let w = try await workspace()
        await w.addFilament()
        #expect(w.selection.filaments == ["Bambu PLA Basic @BBL X1C", "Bambu PLA Basic @BBL X1C"])
        await w.select(.filament, slot: 1, "Bambu PETG HF @BBL X1C")
        await w.removeFilament(slot: 0)
        #expect(w.selection.filaments == ["Bambu PETG HF @BBL X1C"])
    }

    @Test func theFirstRunAsksUntilAPrinterIsChosen() async throws {
        let suite = "test-\(UUID().uuidString)"
        let store = SelectionStore(defaults: try #require(UserDefaults(suiteName: suite)))
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        #expect(try await workspace(store: store).isFirstRun)
        let w = try await workspace(store: store)
        #expect(w.isFirstRun && store.load() == nil)
        await w.installVendor("Prusa")
        #expect(w.isFirstRun)
        await w.finishFirstRun(printer: "Prusa MK4 0.4 nozzle")
        #expect(!w.isFirstRun && store.load()?.printer == "Prusa MK4 0.4 nozzle")
        #expect(try await !workspace(store: store).isFirstRun)
        // Without a store, as in tests, nobody is asked.
        #expect(try await !workspace().isFirstRun)
    }

    /// Not presets that merely fit what was selected before.
    @Test func theFirstRunUsesWhatTheManufacturerRecommends() async throws {
        let w = try await workspace()
        await w.select(.filament, "Bambu PETG HF @BBL X1C")
        await w.select(.process, "0.16mm Optimal @BBL X1C")
        await w.finishFirstRun(printer: "Bambu Lab X1 Carbon 0.4 nozzle")
        #expect(w.selection.filaments == ["Bambu PLA Basic @BBL X1C"])
        #expect(w.selection.process == "0.20mm Standard @BBL X1C")
    }

    @Test func theSelectionIsRemembered() async throws {
        let suite = "test-\(UUID().uuidString)"
        let store = SelectionStore(defaults: try #require(UserDefaults(suiteName: suite)))
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let first = try await workspace(store: store)
        await first.finishFirstRun(printer: "Bambu Lab A1 mini 0.4 nozzle")
        await first.select(.process, "0.12mm Fine @BBL A1M")
        let second = try await workspace(store: store)
        #expect(second.selection == first.selection)
        #expect(second.plate.height == 180)

        // A printer that is gone falls back to the default.
        store.save(.init(printer: "Gone", process: "Gone", filaments: ["Gone"]))
        #expect(try await workspace(store: store).selection.printer == "Bambu Lab X1 Carbon 0.4 nozzle")
    }
}
