import CSlicerCore
import Foundation
import simd
import Testing
@testable import SlicerEngine

struct MockEngineTests {
    private func model(_ name: String) throws -> URL {
        try #require(MockFixtures.modelURL(name))
    }

    private func kind(of error: any Error) -> EngineError.Kind? { (error as? EngineError)?.kind }

    // MARK: Presets

    @Test func startsWithInstalledVendorsAndASelection() async throws {
        let engine = try MockEngine(behavior: .instant)
        #expect(engine.contractVersion == SC_CONTRACT_VERSION)
        #expect(engine.engineVersion == "2.5.5")
        #expect(try await engine.vendors().filter(\.installed).map(\.id) == ["BBL"])
        let selection = try await engine.selection()
        #expect(selection.printer == "Bambu Lab X1 Carbon 0.4 nozzle")
        let printers = try await engine.presets(.printer)
        #expect(printers.filter(\.selected).map(\.name) == [selection.printer])
        #expect(!printers.contains { $0.vendor == "Prusa" })
    }

    @Test func installingAVendorAddsItsPresets() async throws {
        let engine = try MockEngine(behavior: .instant)
        try await engine.installVendor(id: "Prusa")
        #expect(try await engine.presets(.printer).contains { $0.name == "Prusa MK4 0.4 nozzle" })
        await #expect { try await engine.installVendor(id: "Nobody") } throws: { kind(of: $0) == .invalidArgument }
    }

    @Test func choosingAPrinterReplacesWhatDoesNotFit() async throws {
        let engine = try MockEngine(behavior: .instant)
        try await engine.selectPreset(.printer, slot: 0, name: "Bambu Lab A1 mini 0.4 nozzle")
        let selection = try await engine.selection()
        #expect(selection.process == "0.20mm Standard @BBL A1M")
        #expect(selection.filaments == ["Bambu PLA Basic @BBL A1M"])
        #expect(try await engine.plate().height == 180)
        let processes = try await engine.presets(.process)
        #expect(processes.filter(\.compatible).allSatisfy { $0.name.hasSuffix("@BBL A1M") })
    }

    @Test func filamentSlotsCanBeAddedButNotSkipped() async throws {
        let engine = try MockEngine(behavior: .instant)
        try await engine.selectPreset(.filament, slot: 1, name: "Bambu PETG HF @BBL X1C")
        #expect(try await engine.selection().filaments.count == 2)
        await #expect { try await engine.selectPreset(.filament, slot: 5, name: "Bambu PETG HF @BBL X1C") }
            throws: { kind(of: $0) == .invalidArgument }
        await #expect { try await engine.selectPreset(.filament, slot: 0, name: "Bambu PLA Basic @BBL A1M") }
            throws: { kind(of: $0) == .presetError }
    }

    // MARK: Settings

    @Test func settingsFollowTheContract() async throws {
        try await checkSettingsRules(MockEngine(behavior: .instant))
    }

    @Test func savingPresetsFollowsTheContract() async throws {
        try await checkUserPresetRules(MockEngine(behavior: .instant))
    }

    @Test func filesWithPresetsFollowTheContract() async throws {
        try await checkPresetFileRules(MockEngine(behavior: .instant))
    }

    @Test func importedPresetsInstallTheVendor() async throws {
        let url = URL.temporaryDirectory.appending(path: "\(UUID().uuidString).orca_printer")
        defer { try? FileManager.default.removeItem(at: url) }
        let first = try MockEngine(behavior: .instant)
        try await first.installVendor(id: "Prusa")
        try await first.selectPreset(.printer, slot: 0, name: "Prusa MK4 0.4 nozzle")
        try await first.savePreset(.printer, slot: 0, as: "My MK4", replacing: false)
        #expect(try await first.exportPresets(PresetNames(printers: ["My MK4"]), to: url).printers == ["My MK4"])

        let engine = try MockEngine(behavior: .instant)
        #expect(try await engine.presetsInFile(url).map(\.vendor) == ["Prusa"])
        #expect(try await engine.vendors().first { $0.id == "Prusa" }?.installed == false)
        #expect(try await engine.importPresets(url, replacing: PresetNames()).map(\.vendor) == ["Prusa"])
        #expect(try await engine.vendors().first { $0.id == "Prusa" }?.installed == true)
        try await engine.selectPreset(.printer, slot: 0, name: "My MK4")
    }

    @Test func plateTypesFollowTheContract() async throws {
        try await checkPlateTypeRules(MockEngine(behavior: .instant))
    }

    @Test func everyPresetHasItsSettings() async throws {
        let engine = try MockEngine(behavior: .instant)
        let definitions = try await engine.settingDefinitions()
        #expect(definitions.count > 650)
        for vendor in try await engine.vendors() { try await engine.installVendor(id: vendor.id) }
        for printer in try await engine.presets(.printer) {
            try await engine.selectPreset(.printer, slot: 0, name: printer.name)
            #expect(try await engine.plate().height > 0)
            for kind in PresetKind.allCases {
                for preset in try await engine.presets(kind) where preset.compatible {
                    try await engine.selectPreset(kind, slot: 0, name: preset.name)
                    let values = try await engine.settings(kind, slot: 0).values
                    #expect(Set(values.keys) == Set(definitions.filter { $0.presets.contains(kind) }.map(\.key)), "\(preset.name)")
                }
                // Choosing printers above ended with another one.
                if kind == .printer { try await engine.selectPreset(.printer, slot: 0, name: printer.name) }
            }
        }
    }

    @Test func aChangedLayerHeightChangesTheSlice() async throws {
        let engine = try MockEngine(behavior: .instant)
        let project = try await engine.createProject()
        try await engine.addFile(model("cube-20mm.stl"), to: project)
        try await engine.changeSetting("layer_height", to: .text("0.4"), in: .process, slot: 0)
        #expect(try await engine.slice(project) { _ in }.summary.layers == 50)
    }

    // MARK: Projects

    @Test func modelsLandTogetherInTheMiddleOfThePlate() async throws {
        let engine = try MockEngine(behavior: .instant)
        let project = try await engine.createProject()
        try await engine.addFile(model("cube-20mm.stl"), to: project)
        try await engine.addFile(model("plate-40x30x4mm.obj"), to: project)
        try await engine.addFile(model("cylinder-ascii.stl"), to: project)
        let objects = try await engine.objects(in: project)
        #expect(objects.map(\.name) == ["cube-20mm.stl", "plate-40x30x4mm.obj", "cylinder-ascii.stl"])
        #expect(objects[0].triangles == 12 && objects[0].size == [20, 20, 20])
        #expect(objects[1].size == [40, 30, 4])

        var lo = SIMD2(Float.infinity, .infinity), hi = SIMD2(-Float.infinity, -.infinity)
        for object in objects {
            let mesh = try await engine.mesh(of: object.id, in: project)
            #expect(mesh.triangleCount == object.triangles)
            #expect(mesh.indices.allSatisfy { Int($0) < mesh.vertexCount })
            for i in stride(from: 0, to: mesh.positions.count, by: 3) {
                lo = pointwiseMin(lo, SIMD2(mesh.positions[i], mesh.positions[i + 1]))
                hi = pointwiseMax(hi, SIMD2(mesh.positions[i], mesh.positions[i + 1]))
            }
        }
        // The X1 Carbon plate is 256 x 256 mm.
        #expect(abs((lo.x + hi.x) / 2 - 128) < 0.01)
        #expect(abs((lo.y + hi.y) / 2 - 128) < 0.01)
    }

    @Test func placingFollowsTheContract() async throws {
        try await checkPlacementRules(MockEngine(behavior: .instant))
    }

    @Test func orientingFollowsTheContract() async throws {
        try await checkOrientRules(MockEngine(behavior: .instant))
    }

    @Test func arrangingFollowsTheContract() async throws {
        try await checkArrangeRules(MockEngine(behavior: .instant))
    }

    @Test func splittingFollowsTheContract() async throws {
        try await checkSplitRules(MockEngine(behavior: .instant))
    }

    @Test func snapshotsFollowTheContract() async throws {
        try await checkSnapshotRules(MockEngine(behavior: .instant))
    }

    @Test func cuttingFollowsTheContract() async throws {
        try await checkCutRules(MockEngine(behavior: .instant))
    }

    @Test func partsOfObjectsFollowTheContract() async throws {
        try await checkModifierRules(MockEngine(behavior: .instant))
    }

    @Test func rangesOfLayersFollowTheContract() async throws {
        try await checkLayerRangeRules(MockEngine(behavior: .instant))
    }

    @Test func textsAndDrawingsFollowTheContract() async throws {
        try await checkEmbossRules(MockEngine(behavior: .instant))
    }

    @Test func exportingAProjectFollowsTheContract() async throws {
        try await checkProjectExportRules(MockEngine(behavior: .instant))
    }

    @Test func exportingASlicedPlateFollowsTheContract() async throws {
        try await checkSlicedExportRules(MockEngine(behavior: .instant))
    }

    @Test func valuesOfThePreviewFollowTheContract() async throws {
        try await checkPreviewValueRules(MockEngine(behavior: .instant))
    }

    @Test func paintingFollowsTheContract() async throws {
        try await checkPaintingRules(MockEngine(behavior: .instant))
    }

    @Test func simplifyingFollowsTheContract() async throws {
        try await checkSimplifyRules(MockEngine(behavior: .instant))
    }

    @Test func measuringFollowsTheContract() async throws {
        try await checkMeasuringRules(MockEngine(behavior: .instant))
    }

    @Test func rulesForSettingsFollowTheContract() async throws {
        try await checkSettingRuleRules(MockEngine(behavior: .instant))
    }

    @Test func takingOverFileSettingsFollowsTheContract() async throws {
        try await checkFileSettingsRules(MockEngine(behavior: .instant))
    }

    @Test func settingsOfObjectsFollowTheContract() async throws {
        try await checkObjectSettingsRules(MockEngine(behavior: .instant))
    }

    @Test func objectsOfFilesFollowTheContract() async throws {
        try await checkFileObjectRules(MockEngine(behavior: .instant))
    }

    /// For the app's tests and previews: a project of the mock with two plates, parts, settings, painting and a range of layers.
    @Test func theMockHasAProjectWithParts() async throws {
        let engine = try MockEngine(behavior: .instant), url = try model("mock-parts.3mf")
        #expect(try await engine.filePlates(url).map(\.objects) == [["Box", "Lid"], ["Lid"]])
        let project = try await engine.createProject()
        try await engine.addFile(url, plate: 1, to: project)
        try await engine.applyFileSettings(url)
        for object in try await engine.objects(in: project) {
            #expect(object.painted.isEmpty && object.layerRanges.isEmpty)
            #expect(try await engine.takeOver(object.fileContent, for: object.id, in: project).isEmpty)
        }
        let box = try await engine.objects(in: project)[0]
        #expect(box.parts.map(\.type) == [.part, .part, .modifier, .supportBlocker] && box.parts.map(\.filament) == [nil, 2, 1, nil])
        #expect(box.triangles == 24 && box.size == [40, 20, 20])
        #expect(box.painted == [.supports, .filaments] && box.layerRanges.map(\.to) == [5])
        #expect(box.fileContent == [.settings, .painting, .places])
        #expect(box.placement.position == [100, 120, 0])
        #expect(try await engine.mesh(of: box.id, part: box.parts[2].id, in: project).triangleCount == 12)
        await #expect { _ = try await engine.settings(of: box.id, part: box.parts[3].id, in: project) } throws: { kind(of: $0) == .invalidArgument }
        #expect(try await engine.slice(project) { _ in }.summary.filaments.map(\.slot) == [0, 2])

        // The filament of the object replaces that of its parts, but not of the modifier.
        try await engine.selectFilament(1, for: box.id, part: nil, in: project)
        #expect(try await engine.objects(in: project)[0].parts.map(\.filament) == [nil, nil, 1, nil])

        // Saving keeps everything.
        let copy = URL.temporaryDirectory.appending(path: "\(UUID().uuidString).3mf"), expected = try await engine.objects(in: project)[0]
        defer { try? FileManager.default.removeItem(at: copy) }
        try await engine.exportProject(project, to: copy)
        let opened = try await engine.createProject()
        try await engine.addFile(copy, to: opened)
        for object in try await engine.objects(in: opened) { try await engine.takeOver(object.fileContent, for: object.id, in: opened) }
        let object = try await engine.objects(in: opened)[0]
        #expect(object.parts.map(\.filament) == expected.parts.map(\.filament) && object.parts.map(\.changed) == expected.parts.map(\.changed))
        #expect(object.changed == expected.changed && object.painted == expected.painted)
        func values(_ range: LayerRange) -> LayerRange { LayerRange(id: 0, from: range.from, to: range.to, filament: range.filament, changed: range.changed) }
        #expect(object.layerRanges.map(values) == expected.layerRanges.map(values))
        #expect(object.placement == expected.placement)
    }

    @Test func fileSettingsInstallTheVendor() async throws {
        let url = URL.temporaryDirectory.appending(path: "\(UUID().uuidString).3mf")
        defer { try? FileManager.default.removeItem(at: url) }
        let first = try MockEngine(behavior: .instant)
        try await first.installVendor(id: "Prusa")
        try await first.selectPreset(.printer, slot: 0, name: "Prusa MK4 0.4 nozzle")
        try await first.exportProject(first.createProject(), to: url)

        let second = try MockEngine(behavior: .instant)
        let settings = try #require(try await second.fileSettings(url))
        #expect(settings.vendor == "Prusa" && !settings.installed)
        try await second.applyFileSettings(url)
        #expect(try await second.selection() == first.selection())
        #expect(try await second.vendors().contains { $0.id == "Prusa" && $0.installed })
    }

    @Test func platesFollowTheContract() async throws {
        try await checkPlateRules(MockEngine(behavior: .instant))
    }

    @Test func actionsAtLayersFollowTheContract() async throws {
        let engine = try MockEngine(behavior: .instant), file = URL.temporaryDirectory.appending(path: "LayerActions-\(UUID().uuidString).3mf")
        defer { try? FileManager.default.removeItem(at: file) }
        let first = try await engine.createProject(), second = try await engine.createProject()
        try await engine.setLayerActions(fileLayerActions.reversed(), of: first)
        try await engine.exportProjects([first, second], to: file, pictures: nil)
        try await checkLayerActionRules(engine, file: file)
    }

    /// As sc_project_layer_actions_json() describes it. The real core is tested in ios/Core/tests/test_layer_actions.cpp.
    @Test func slicesDoWhatHappensAtLayers() async throws {
        let engine = try MockEngine(behavior: .instant), project = try await engine.createProject()
        try await engine.addFile(#require(MockFixtures.modelURL("cube-20mm.stl")), to: project)
        try await engine.selectPreset(.filament, slot: 1, name: "Bambu PLA Basic @BBL X1C")
        func slice(_ actions: [LayerAction]) async throws -> any SliceResult {
            try await engine.setLayerActions(actions, of: project)
            return try await engine.slice(project) { _ in }
        }
        #expect(try await slice([.init(height: 6, type: .pause), .init(height: 6, type: .filament, filament: 1)]).summary.warnings.isEmpty)
        let double = try await slice([.init(height: 6, type: .pause), .init(height: 6.05, type: .gcode, text: "M300")]).summary.warnings
        #expect(double.count == 1 && double[0].text.contains("pause at 6 mm"))
        #expect(try await slice([.init(height: 8, type: .template)]).summary.warnings.map(\.setting) == ["template_custom_gcode"])
        try await engine.changePlateSetting("spiral_mode", to: .text("1"), of: project)
        let vase = try await slice([.init(height: 6, type: .pause), .init(height: 8, type: .filament, filament: 1)]).summary
        #expect(vase.warnings.map(\.setting) == ["spiral_mode"] && vase.filaments.map(\.slot) == [0])
    }

    @Test func calibrationsFollowTheContract() async throws {
        let engine = try MockEngine(behavior: .instant)
        try await checkCalibrationRules(engine)
        try await checkInputShapingRules(engine)
    }

    @Test func ordersOfFilamentsConvertBothWays() {
        let orders = [FilamentOrder(layers: 2...9, slots: [1, 0]), FilamentOrder(layers: 10...FilamentOrder.top, slots: [0, 1])]
        #expect(SettingValue(orders) == .list(["2", "9", "2", "1", "10", "2147483646", "1", "2"]))
        #expect(SettingValue(orders).filamentOrders(filaments: 2) == orders)
        #expect(SettingValue([FilamentOrder]()).filamentOrders(filaments: 2) == [])
        for wrong in [["2", "9", "1"], ["2", "9", "1", "x"], ["9", "2", "1", "2"]] { #expect(SettingValue.list(wrong).filamentOrders(filaments: 2) == nil) }
        #expect(SettingValue.list([]).filamentOrders(filaments: 0) == nil)
    }

    @Test func picturesFollowTheContract() async throws {
        try await checkPictureRules(MockEngine(behavior: .instant))
    }

    @Test func anglesDescribeTheSameRotation() {
        for angles in [SIMD3<Double>(0, 0, 0), [10, 20, 30], [-170, 80, 100], [0, 90, 40], [0, -90, -40], [180, 0, 0]] {
            let placement = ObjectPlacement(position: .zero, rotation: angles)
            let read = ObjectPlacement(position: .zero, rotation: ObjectPlacement.angles(of: placement.rotationMatrix))
            for column in 0..<3 {
                #expect(simd_distance(read.rotationMatrix[column], placement.rotationMatrix[column]) < 1e-9, "\(angles): \(read.rotation)")
            }
            #expect(abs(read.rotation.y) <= 90)
        }
    }

    @Test func objectsCanBeRemoved() async throws {
        let engine = try MockEngine(behavior: .instant)
        let project = try await engine.createProject()
        try await engine.addFile(model("cube-20mm.stl"), to: project)
        let id = try #require(try await engine.objects(in: project).first).id
        try await engine.removeObject(id, from: project)
        #expect(try await engine.objects(in: project).isEmpty)
        await #expect { try await engine.removeObject(id, from: project) } throws: { kind(of: $0) == .invalidArgument }
    }

    /// The app's tests open projects with the mock. Its files are not real ones.
    @Test func theMockOpensItsOwnProjects() async throws {
        let engine = try MockEngine(behavior: .instant)
        let project = try await engine.createProject()
        try await engine.addFile(model("mock-project.3mf"), to: project)
        try await engine.addFile(model("plate-40x30x4mm.obj"), to: project)
        for (object, x) in zip(try await engine.objects(in: project), [100.0, 150]) {
            var placement = object.placement
            placement.position.x = x
            try await engine.placeObject(object.id, at: placement, in: project)
        }
        let url = URL.temporaryDirectory.appending(path: "\(UUID().uuidString).3mf")
        defer { try? FileManager.default.removeItem(at: url) }
        try await engine.exportProject(project, to: url)
        let copy = try await engine.createProject()
        try await engine.addFile(url, to: copy)
        let objects = try await engine.objects(in: copy)
        #expect(objects.map(\.name) == ["cube-20mm.stl", "plate-40x30x4mm.obj"])
        #expect(objects.map(\.size) == [[20, 20, 20], [40, 30, 4]])
        // Together in the middle: from 90 to 170 before, from 88 to 168 now.
        #expect(objects.map(\.placement.position.x) == [98, 148])
    }

    @Test func filesThatCannotBeOpenedSayWhy() async throws {
        let engine = try MockEngine(behavior: .instant)
        let project = try await engine.createProject()
        await #expect { try await engine.addFile(model("damaged.stl"), to: project) } throws: { kind(of: $0) == .fileError }
        await #expect { try await engine.addFile(URL(filePath: "/nope/part.3mf"), to: project) } throws: { kind(of: $0) == .unsupported }
        await #expect { try await engine.addFile(URL(filePath: "/nope/part.stl"), to: project) } throws: { kind(of: $0) == .fileError }
        #expect(try await engine.objects(in: project).isEmpty)
    }

    // MARK: Slicing

    @Test func sliceReportsProgressAndGivesAConsistentResult() async throws {
        let engine = try MockEngine(behavior: .instant)
        let project = try await engine.createProject()
        try await engine.addFile(model("cube-20mm.stl"), to: project)
        let recorder = ProgressRecorder()
        let result = try await engine.slice(project) { recorder.add($0) }
        // The result outlives the project.
        await engine.destroyProject(project)

        let percents = recorder.values.map(\.percent)
        #expect(percents == percents.sorted())
        #expect(percents.last == 100)

        let summary = result.summary
        #expect(summary.layers == 100)
        #expect(summary.time > 60)
        #expect(summary.filename.hasPrefix("cube-20mm_PLA_") && summary.filename.hasSuffix(".gcode"))
        let filament = try #require(summary.filaments.first)
        #expect(filament.length > 500 && filament.weight > 1 && filament.weight < 20)

        let preview = try result.preview()
        #expect(preview.layers.count == 100)
        var next: UInt32 = 0
        for (i, layer) in preview.layers.enumerated() {
            #expect(layer.first_move == next)
            next += layer.move_count
            #expect(abs(layer.z - Float(i + 1) * 0.2) < 0.001)
        }
        #expect(Int(next) == preview.moves.count)
        #expect(abs(Double(preview.layers.reduce(0) { $0 + $1.time }) - summary.time) < 1)

        let roles = Set(preview.moves.map(\.role))
        for role: PreviewRole in [.outerWall, .innerWall, .sparseInfill, .solidInfill, .topSurface, .bottomSurface, .skirt] {
            #expect(roles.contains(role.rawValue))
        }
        // Extrusions stay inside the cube, apart from the skirt; the cube sits at 118...138.
        #expect(preview.moves.allSatisfy { m in
            m.role == PreviewRole.skirt.rawValue || m.move != PreviewMoveType.extrude.rawValue
                || (m.x >= 118 && m.x <= 138 && m.y >= 118 && m.y <= 138)
        })
        #expect(preview.moves(inLayer: 99).allSatisfy { $0.layer == 99 })
    }

    @Test func exportWritesCompleteGCode() async throws {
        let engine = try MockEngine(behavior: .instant)
        let project = try await engine.createProject()
        try await engine.addFile(model("cube-20mm.stl"), to: project)
        let result = try await engine.slice(project) { _ in }
        let url = FileManager.default.temporaryDirectory.appending(path: "mock-\(UUID().uuidString).gcode")
        defer { try? FileManager.default.removeItem(at: url) }
        try "old".write(to: url, atomically: true, encoding: .utf8)
        try result.exportGCode(to: url)
        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(text.hasPrefix("; generated by MockEngine"))
        #expect(text.contains("printer: Bambu Lab X1 Carbon"))
        #expect(text.components(separatedBy: ";LAYER_CHANGE").count == 101)
        #expect(text.hasSuffix("; end of print\n"))
        #expect { try result.exportGCode(to: URL(filePath: "/nope/out.gcode")) } throws: { kind(of: $0) == .fileError }
    }

    @Test func cancellingTheTaskCancelsTheSlice() async throws {
        let engine = try MockEngine(behavior: MockBehavior(stepDelay: .milliseconds(200)))
        let project = try await engine.createProject()
        try await engine.addFile(model("cube-20mm.stl"), to: project)
        let task = Task { try await engine.slice(project) { _ in } }
        try await Task.sleep(for: .milliseconds(300))
        task.cancel()
        let outcome = await task.result
        #expect { try outcome.get() } throws: { kind(of: $0) == .canceled }
        // The engine is free again afterwards.
        #expect(try await engine.slice(project) { _ in }.summary.layers == 100)
    }

    @Test func onlyOneSliceRunsAtATime() async throws {
        let engine = try MockEngine(behavior: MockBehavior(stepDelay: .milliseconds(100)))
        let project = try await engine.createProject()
        try await engine.addFile(model("cube-20mm.stl"), to: project)
        let first = Task { try await engine.slice(project) { _ in } }
        try await Task.sleep(for: .milliseconds(150))
        await #expect { _ = try await engine.slice(project) { _ in } } throws: { kind(of: $0) == .busy }
        // Presets and projects can change while the job runs.
        try await engine.selectPreset(.process, slot: 0, name: "0.28mm Extra Draft @BBL X1C")
        #expect(try await first.value.summary.layers == 100)
    }

    @Test func settingsThatCannotPrintAreReported() async throws {
        let engine = try MockEngine(behavior: .instant)
        let project = try await engine.createProject()
        await #expect { _ = try await engine.slice(project) { _ in } } throws: { kind(of: $0) == .validationError }
        try await engine.addFile(model("tower-20x20x200mm.stl"), to: project)
        #expect(try await engine.slice(project) { _ in }.summary.layers == 1000)
        try await engine.selectPreset(.printer, slot: 0, name: "Bambu Lab A1 mini 0.4 nozzle")
        await #expect { _ = try await engine.slice(project) { _ in } } throws: {
            ($0 as? EngineError)?.settingKey == "printable_height"
        }
    }

    @Test func injectedFailuresReachTheCaller() async throws {
        let failure = EngineError(.slicingError, "Injected")
        let engine = try MockEngine(behavior: MockBehavior(stepDelay: .zero, sliceFailure: failure))
        let project = try await engine.createProject()
        try await engine.addFile(model("cube-20mm.stl"), to: project)
        await #expect { _ = try await engine.slice(project) { _ in } } throws: { $0 as? EngineError == failure }
    }

    @Test func printTimesReadLikeUpstream() {
        #expect(MockEngine.printTime(12.4) == "12s")
        #expect(MockEngine.printTime(1234) == "20m34s")
        #expect(MockEngine.printTime(3912) == "1h5m12s")
    }
}

/// Collects progress from whichever thread calls it.
private final class ProgressRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [SliceProgress] = []

    func add(_ progress: SliceProgress) {
        lock.withLock { recorded.append(progress) }
    }

    var values: [SliceProgress] { lock.withLock { recorded } }
}
