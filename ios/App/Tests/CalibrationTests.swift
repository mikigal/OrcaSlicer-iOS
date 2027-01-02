import Foundation
import SlicerEngine
import Testing
@testable import SlicerApp

@MainActor
struct CalibrationTests {
    private let defaults = UserDefaults(suiteName: "calibration-\(UUID().uuidString)")!

    private func workspace(_ plates: PlateStore? = nil) async throws -> Workspace {
        let w = try await Workspace(engine: try MockEngine(behavior: .instant), store: SelectionStore(defaults: defaults), plateStore: plates, firstRun: false)
        await w.restorePlate()
        return w
    }

    private func cube() throws -> URL { try #require(MockFixtures.modelURL("cube-20mm.stl")) }

    @Test func aTestPrintGetsAPlateOfItsOwn() async throws {
        let w = try await workspace()
        await w.open([try cube()])
        #expect(await w.addCalibration(.temperature, [:]) == nil)
        #expect(w.beds.count == 2 && w.shown == 1 && w.models.count == 1 && w.calibration?.kind == .temperature)
        #expect(w.title(w.beds[1]) == w.calibration?.name.translated && w.failure == nil)
        // It can be printed like any other.
        w.slice()
        await w.finishSlicing()
        #expect(w.output != nil && !w.isOutdated)
        #expect(w.calibrationPrints.map(\.info.kind) == [.temperature])
    }

    @Test func itsModelsStayAsTheyAre() async throws {
        let w = try await workspace()
        _ = await w.addCalibration(.retraction, [:])
        let model = try #require(w.models.first)
        w.selected = model.id
        #expect(w.selected == nil)
        await w.remove(model.id)
        await w.duplicate(model.id)
        await w.move(model.id, toBed: w.beds[0].id)
        #expect(w.models.map(\.id) == [model.id] && w.beds.count == 2 && w.failure == nil)
        // A file goes to the plate that takes models.
        await w.open([try cube()])
        #expect(w.shown == 0 && w.models.map(\.object.name) == ["cube-20mm.stl"] && w.beds[1].calibration != nil && w.failure == nil)
        // And no model goes to the test.
        await w.move(w.models[0].id, toBed: w.beds[1].id)
        #expect(w.shown == 0 && w.models.count == 1)
    }

    @Test func undoTakesItAwayAndRedoBringsItBack() async throws {
        let w = try await workspace()
        await w.open([try cube()])
        _ = await w.addCalibration(.flowRatio, [:])
        let count = w.models.count
        #expect(count > 1)
        await w.undo()
        #expect(w.beds.count == 1 && w.calibration == nil && w.models.count == 1)
        await w.redo()
        #expect(w.beds.count == 2 && w.calibration?.kind == .flowRatio && w.models.count == count && w.failure == nil)
        w.slice()
        await w.finishSlicing()
        #expect(w.output != nil)
    }

    @Test func itComesBackAtTheNextLaunch() async throws {
        let store = PlateStore(folder: .temporaryDirectory.appending(path: "PlateStore-\(UUID().uuidString)"))
        let w = try await workspace(store)
        let problem = await w.addCalibration(.temperature, ["material": .text("petg"), "start": .text("250"), "end": .text("230"), "scale": .text("1")])
        #expect(problem == nil)
        await w.open([try cube()])
        await w.saveEverything()
        let again = try await workspace(store)
        #expect(again.beds.count == 2 && again.beds[1].calibration?.values["start"] == .text("250") && again.failure == nil && again.notices.isEmpty)
        #expect(again.models.map(\.object.name) == ["cube-20mm.stl"] && again.calibrationPrints.count == 1)
        await again.show(again.beds[1].id)
        #expect(again.models.count == 1 && again.calibration != nil)
    }

    @Test func aProjectHasTheOtherPlatesOnly() async throws {
        let w = try await workspace()
        await w.open([try cube()])
        _ = await w.addCalibration(.temperature, [:])
        // The test alone can be a file too.
        #expect(try await w.exportProject().pathExtension == "3mf")
        await w.show(w.beds[0].id)
        #expect(try await w.exportProject().pathExtension == "3mf")
        #expect(w.failure == nil)
    }

    @Test func aResultBecomesAChangeOfThePreset() async throws {
        let w = try await workspace()
        _ = await w.addCalibration(.temperature, [:])
        let print = try #require(w.calibrationPrints.first), field = try #require(print.info.reading.fields.first)
        await #expect(throws: EngineError.self) { _ = try await w.results(of: print, [:]) }
        let results = try await w.results(of: print, [field.key: .text("215")])
        #expect(!results.isEmpty && results.allSatisfy { $0.kind == .filament && $0.value != $0.before })
        await w.use(results, of: print)
        for result in results { #expect(w.settings.filaments.first?.values[result.key] == result.value, "\(result.key)") }
        #expect(w.settings.changeCount > 0 && w.calibrationPrints.isEmpty && w.failure == nil)
    }

    @Test func anotherPrinterSaysWhyItCannotBeSliced() async throws {
        let w = try await workspace()
        _ = await w.addCalibration(.temperature, [:])
        #expect(w.calibration?.problem == nil)
        let other = try #require(w.presets[.printer]?.first { $0.name != w.selection.printer })
        await w.select(.printer, other.name)
        #expect(w.calibration?.problem != nil && w.models.count == 1 && w.failure == nil)
    }
}
