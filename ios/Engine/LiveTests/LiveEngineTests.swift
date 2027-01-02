import CSlicerCore
import Foundation
import Metal
import Testing
@testable import SlicerEngine

/// The real core behind the Swift protocol. What the core itself does is tested in ios/Core/tests.
@Suite(.serialized) struct LiveEngineTests {
    /// The core allows one engine at a time, so all tests share it. Its folder is new in every run.
    private static let folder = URL.temporaryDirectory.appending(path: "LiveEngineTests-\(UUID().uuidString)")
    private static let shared = Result {
        let resources = try #require(Bundle(for: EngineHandle.self).url(forResource: "EngineResources", withExtension: nil))
        return LiveEngine(resources: resources, data: folder.appending(path: "data"), temporary: folder.appending(path: "temp"))
    }

    /// The shared engine with an X1 Carbon selected.
    private func engine() async throws -> LiveEngine {
        let engine = try Self.shared.get()
        if try await !engine.vendors().contains(where: { $0.id == "BBL" && $0.installed }) {
            try await engine.installVendor(id: "BBL")
        }
        try await engine.selectPreset(.printer, slot: 0, name: "Bambu Lab X1 Carbon 0.4 nozzle")
        try await engine.selectPreset(.process, slot: 0, name: "0.20mm Standard @BBL X1C")
        return engine
    }

    private func project(_ model: String, in engine: LiveEngine) async throws -> ProjectID {
        let project = try await engine.createProject()
        try await engine.addFile(#require(MockFixtures.modelURL(model)), to: project)
        return project
    }

    private func kind(of error: any Error) -> EngineError.Kind? { (error as? EngineError)?.kind }

    @Test func factoryUsesTheCore() throws {
        #expect(Engines.hasCore)
        #expect(try Engines.make() is LiveEngine)
    }

    @Test func versionsMatchTheHeader() throws {
        let engine = try Self.shared.get()
        #expect(engine.contractVersion == SC_CONTRACT_VERSION)
        #expect(engine.engineVersion == "2.5.5")
    }

    @Test func presets() async throws {
        let engine = try await engine()
        #expect(try await engine.vendors().count > 50)
        #expect(try await engine.selection().process == "0.20mm Standard @BBL X1C")
        #expect(try await engine.plate().height == 250)
        let printers = try await engine.presets(.printer)
        #expect(printers.filter(\.selected).map(\.model) == ["Bambu Lab X1 Carbon"])

        let other = try #require(try await engine.presets(.filament).first { !$0.compatible })
        await #expect { try await engine.selectPreset(.filament, slot: 0, name: other.name) } throws: { kind(of: $0) == .presetError }
        await #expect { try await engine.selectPreset(.filament, slot: .max, name: "") } throws: { kind(of: $0) == .invalidArgument }
    }

    @Test func settingsFollowTheContract() async throws {
        try await checkSettingsRules(engine())
    }

    @Test func savingPresetsFollowsTheContract() async throws {
        try await checkUserPresetRules(engine())
    }

    @Test func filesWithPresetsFollowTheContract() async throws {
        try await checkPresetFileRules(engine())
    }

    @Test func plateTypesFollowTheContract() async throws {
        try await checkPlateTypeRules(engine())
    }

    @Test func placingFollowsTheContract() async throws {
        try await checkPlacementRules(engine())
    }

    @Test func orientingFollowsTheContract() async throws {
        try await checkOrientRules(engine())
    }

    @Test func arrangingFollowsTheContract() async throws {
        try await checkArrangeRules(engine())
    }

    @Test func splittingFollowsTheContract() async throws {
        try await checkSplitRules(engine())
    }

    @Test func snapshotsFollowTheContract() async throws {
        try await checkSnapshotRules(engine())
    }

    @Test func cuttingFollowsTheContract() async throws {
        try await checkCutRules(engine())
    }

    @Test func partsOfObjectsFollowTheContract() async throws {
        try await checkModifierRules(engine())
    }

    @Test func rangesOfLayersFollowTheContract() async throws {
        try await checkLayerRangeRules(engine())
    }

    @Test func textsAndDrawingsFollowTheContract() async throws {
        try await checkEmbossRules(engine())
    }

    @Test func exportingAProjectFollowsTheContract() async throws {
        try await checkProjectExportRules(engine())
    }

    @Test func exportingASlicedPlateFollowsTheContract() async throws {
        try await checkSlicedExportRules(engine())
    }

    @Test func valuesOfThePreviewFollowTheContract() async throws {
        try await checkPreviewValueRules(engine())
    }

    @Test func paintingFollowsTheContract() async throws {
        try await checkPaintingRules(engine())
    }

    @Test func simplifyingFollowsTheContract() async throws {
        try await checkSimplifyRules(engine())
    }

    @Test func measuringFollowsTheContract() async throws {
        try await checkMeasuringRules(engine())
    }

    @Test func rulesForSettingsFollowTheContract() async throws {
        try await checkSettingRuleRules(engine())
    }

    /// This rule needs a file about the printer, which the app must bring along.
    @Test func theAppHasWhatTheRulesForSettingsRead() async throws {
        let engine = try await engine(), key = "enable_wrapping_detection"
        #expect(try await engine.settingRules(.process, slot: 0).first { $0.key == key }?.isVisible == false)
        try await engine.selectPreset(.printer, slot: 0, name: "Bambu Lab H2D 0.4 nozzle")
        #expect(try await engine.settingRules(.process, slot: 0).first { $0.key == key } == nil)
    }

    @Test func takingOverFileSettingsFollowsTheContract() async throws {
        try await checkFileSettingsRules(engine())
    }

    @Test func settingsOfObjectsFollowTheContract() async throws {
        try await checkObjectSettingsRules(engine())
    }

    @Test func objectsOfFilesFollowTheContract() async throws {
        try await checkFileObjectRules(engine())
    }

    @Test func platesFollowTheContract() async throws {
        try await checkPlateRules(engine())
    }

    @Test func actionsAtLayersFollowTheContract() async throws {
        let file = URL.temporaryDirectory.appending(path: "LayerActions-\(UUID().uuidString).3mf")
        defer { try? FileManager.default.removeItem(at: file) }
        try LayerActionFile.write(to: file)
        try await checkLayerActionRules(engine(), file: file)
    }

    @Test func calibrationsFollowTheContract() async throws {
        try await checkCalibrationRules(engine())
        try await checkInputShapingRules(engine())
    }

    /// The first part fails when the mock's recording is out of date: run ios/scripts/core/record_fixture.py.
    @Test func mockHasTheSameCalibrations() async throws {
        let engine = try await engine(), mock = try MockEngine(behavior: .instant), calibrations = try await engine.calibrations()
        #expect(try await mock.calibrations() == calibrations)
        for kind in calibrations.filter({ $0.problem == nil }).map(\.kind) {
            let real = try await engine.createCalibration(kind, values: [:]), mocked = try await mock.createCalibration(kind, values: [:])
            let info = try #require(try await engine.calibration(of: real)), other = try #require(try await mock.calibration(of: mocked))
            #expect(info.settings == other.settings && info.reading == other.reading && info.values == other.values, "\(kind)")
            await engine.destroyProject(real)
        }
        for (real, mocked) in zip(try await CalibrationOutcome.all(engine), try await CalibrationOutcome.all(mock)) {
            #expect(real.check == mocked.check)
            #expect(real.name == mocked.name && real.objects == mocked.objects)
            #expect(real.fields == mocked.fields)
            #expect(real.results == mocked.results)
        }
    }

    @Test func picturesFollowTheContract() async throws {
        try await checkPictureRules(engine())
    }

    @Test func anExportedProjectOpensAgain() async throws {
        let engine = try await engine()
        let project = try await project("cube-20mm.stl", in: engine)
        let cube = try #require(try await engine.objects(in: project).first)
        try await engine.placeObject(cube.id, at: ObjectPlacement(position: [50, 60, 0], rotation: [0, 0, 30], scale: [1, 2, 1]), in: project)
        let url = Self.folder.appending(path: "project.3mf")
        try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        try await engine.exportProject(project, to: url)
        let opened = try await engine.createProject()
        try await engine.addFile(url, to: opened)
        let object = try #require(try await engine.objects(in: opened).first)
        #expect(object.name == "cube-20mm.stl" && object.triangles == 12)
        #expect(abs(object.placement.rotation.z - 30) < 1e-4 && abs(object.placement.scale.y - 2) < 1e-6)
    }

    /// The mock's recording is out of date when this fails: run ios/scripts/core/record_fixture.py.
    @Test func mockHasTheSameSettings() async throws {
        let engine = try await engine(), mock = try MockEngine(behavior: .instant)
        #expect(try await engine.settingDefinitions() == mock.settingDefinitions())
        #expect(try await engine.plate() == mock.plate())
        for kind in PresetKind.allCases {
            #expect(try await engine.settings(kind, slot: 0) == mock.settings(kind, slot: 0))
        }
        let cube = try #require(MockFixtures.modelURL("cube-20mm.stl"))
        func ownSettings(_ engine: any SlicerEngine) async throws -> [ObjectSettings] {
            let project = try await engine.createProject()
            try await engine.addFile(cube, to: project)
            let object = try await engine.objects(in: project)[0]
            return [try await engine.settings(of: object.id, part: nil, in: project),
                    try await engine.settings(of: object.id, part: object.parts[0].id, in: project)]
        }
        let (real, mocked) = (try await ownSettings(engine), try await ownSettings(mock))
        #expect(real == mocked)
    }

    @Test func aChangedLayerHeightChangesTheSlice() async throws {
        let engine = try await engine()
        let project = try await project("cube-20mm.stl", in: engine)
        try await engine.changeSetting("layer_height", to: .text("0.25"), in: .process, slot: 0)
        let result = try await engine.slice(project) { _ in }
        try await engine.resetSetting(nil, in: .process, slot: 0)
        #expect(result.summary.layers == 80) // one of 0.2 mm and 79 of 0.25 mm
    }

    @Test func objects() async throws {
        let engine = try await engine()
        let project = try await project("cube-20mm.stl", in: engine)
        let object = try #require(try await engine.objects(in: project).first)
        #expect(object.triangles == 12)
        #expect(object.size == [20, 20, 20])
        let mesh = try await engine.mesh(of: object.id, in: project)
        #expect(mesh.triangleCount == 12)
        #expect(mesh.indices.allSatisfy { $0 < mesh.vertexCount })

        try await engine.removeObject(object.id, from: project)
        #expect(try await engine.objects(in: project).isEmpty)
        await #expect { try await engine.mesh(of: object.id, in: project) } throws: { kind(of: $0) == .invalidArgument }

        await engine.destroyProject(project)
        await #expect { try await engine.objects(in: project) } throws: { kind(of: $0) == .invalidArgument }
    }

    @Test func damagedFile() async throws {
        let engine = try await engine()
        let project = try await engine.createProject()
        let url = try #require(MockFixtures.modelURL("damaged.stl"))
        await #expect { try await engine.addFile(url, to: project) } throws: { kind(of: $0) == .fileError }
    }

    @Test func slice() async throws {
        let engine = try await engine()
        let project = try await project("cube-20mm.stl", in: engine)
        let log = ProgressLog()
        let result = try await engine.slice(project) { log.add($0) }
        await engine.destroyProject(project) // the result must not need it

        let steps = log.all
        #expect(steps.first?.percent == 0)
        #expect(steps.last?.percent == 100)
        #expect(zip(steps, steps.dropFirst()).allSatisfy { $0.percent <= $1.percent })

        #expect(result.summary.layers == 100)
        #expect(result.summary.time > 300)
        #expect(result.summary.filaments.count == 1)
        #expect(result.summary.filename.hasSuffix(".gcode"))

        let preview = try result.preview()
        #expect(preview.layers.count == 100)
        #expect(preview.moves.count > 1000)
        #expect(preview.layers.reduce(0) { $0 + Int($1.move_count) } == preview.moves.count)
        #expect(Int(bitPattern: preview.moves.baseAddress) % Int(getpagesize()) == 0)

        let url = Self.folder.appending(path: "cube.gcode")
        try result.exportGCode(to: url)
        #expect(try String(contentsOf: url, encoding: .utf8).contains("; generated by OrcaSlicer 2.5.5"))
        #expect { try result.exportGCode(to: URL(filePath: "/nowhere/cube.gcode")) } throws: { kind(of: $0) == .fileError }
    }

    /// The GPU reads the moves where the core left them. With memory from the heap this crashes in the simulator.
    @Test func metalUsesThePreviewWithoutACopy() async throws {
        let engine = try await engine()
        let project = try await project("cube-20mm.stl", in: engine)
        let preview = try await engine.slice(project) { _ in }.preview()
        let source = UnsafeRawBufferPointer(preview.moves), page = Int(getpagesize())
        let length = (source.count + page - 1) / page * page

        let device = try #require(MTLCreateSystemDefaultDevice())
        let shared = try #require(device.makeBuffer(bytesNoCopy: UnsafeMutableRawPointer(mutating: source.baseAddress!),
                                                    length: length, options: .storageModeShared))
        #expect(shared.contents() == UnsafeMutableRawPointer(mutating: source.baseAddress))
        let target = try #require(device.makeBuffer(length: length, options: .storageModeShared))
        let commands = try #require(device.makeCommandQueue()?.makeCommandBuffer())
        let encoder = try #require(commands.makeBlitCommandEncoder())
        encoder.copy(from: shared, sourceOffset: 0, to: target, destinationOffset: 0, size: length)
        encoder.endEncoding()
        commands.commit()
        await commands.completed()
        #expect(commands.error == nil)
        #expect(memcmp(target.contents(), source.baseAddress, source.count) == 0)
        withExtendedLifetime(preview) {}
    }

    @Test func emptyPlateIsRefused() async throws {
        let engine = try await engine()
        let project = try await engine.createProject()
        await #expect { _ = try await engine.slice(project) { _ in } } throws: { kind(of: $0) == .validationError }
    }

    @Test func cancelingTheTaskCancelsTheSlice() async throws {
        let engine = try await engine()
        let project = try await project("tower-20x20x200mm.stl", in: engine)
        let (started, start) = AsyncStream.makeStream(of: Void.self)
        let slice = Task { try await engine.slice(project) { _ in start.yield() } }
        for await _ in started { break }
        // The engine answers while it slices, and refuses a second slice.
        #expect(try await engine.objects(in: project).count == 1)
        await #expect { _ = try await engine.slice(project) { _ in } } throws: { kind(of: $0) == .busy }
        slice.cancel()
        await #expect { _ = try await slice.value } throws: { kind(of: $0) == .canceled }
        // The next slice works.
        let cube = try await self.project("cube-20mm.stl", in: engine)
        #expect(try await engine.slice(cube) { _ in }.summary.layers == 100)
    }
}

private final class ProgressLog: @unchecked Sendable {
    private let lock = NSLock()
    private var steps: [SliceProgress] = []
    var all: [SliceProgress] { lock.withLock { steps } }
    func add(_ step: SliceProgress) { lock.withLock { steps.append(step) } }
}
