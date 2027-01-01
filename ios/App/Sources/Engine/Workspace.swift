import Foundation
import Metal
import Observation
import SlicerEngine
import SlicerRenderer

/// The plate a person works on: models, presets, and the last slice. Everything goes through the one engine.
@Observable
final class Workspace {
    enum Slicing {
        case idle
        case running(SliceProgress)
        case failed(EngineError)
    }

    /// A finished slice.
    struct Output {
        let result: any SliceResult
        let preview: PreviewData
        /// nil where Metal is missing.
        let scene: ToolpathScene?
        /// The G-code, ready to share.
        let file: URL
        var summary: SliceSummary { result.summary }
        /// Why the G-code must not be printed.
        var blockingWarnings: [SliceSummary.Warning] { summary.warnings.filter(\.blocking) }
    }

    struct Model: Identifiable {
        let object: ModelObject
        let mesh: ObjectMesh
        let geometry: MeshGeometry?
        var id: ObjectID { object.id }
    }

    let settings: SettingsModel
    private(set) var selection: PresetSelection
    private(set) var presets: [PresetKind: [Preset]] = [:]
    private(set) var vendors: [Vendor] = []
    private(set) var plate: BuildPlate
    private(set) var plateGeometry: PlateGeometry?
    private(set) var models: [Model] = []
    private(set) var slicing = Slicing.idle
    private(set) var output: Output?
    /// The plate or a setting has changed since the last slice.
    private(set) var isOutdated = false
    /// Something else than slicing went wrong. The screens show it once.
    var failure: String?
    private(set) var isOpening = false
    /// Nobody has chosen a printer yet.
    private(set) var isFirstRun: Bool

    private let engine: any SlicerEngine
    private let store: SelectionStore?
    private let project: ProjectID
    private var job: Task<Void, Never>?

    /// - Parameters:
    ///   - store: remembers the selection between launches; nil forgets it.
    ///   - firstRun: whether to ask for the printer; nil asks when the store is empty.
    init(engine: any SlicerEngine, store: SelectionStore?, firstRun: Bool? = nil) async throws {
        self.engine = engine
        self.store = store
        isFirstRun = firstRun ?? (store.map { $0.load() == nil } ?? false)
        try await Self.restoreSelection(engine, store)
        settings = SettingsModel(engine: engine)
        project = try await engine.createProject()
        selection = try await engine.selection()
        plate = try await engine.plate()
        try await reload()
        settings.changed = { [weak self] in self?.isOutdated = true }
    }

    // MARK: Presets

    /// The core forgets the selection. Without an earlier one a common printer is selected, because nothing works
    /// without any; the first-run screen then asks for the right one.
    private static func restoreSelection(_ engine: any SlicerEngine, _ store: SelectionStore?) async throws {
        if let saved = store?.load(), (try? await engine.selectPreset(.printer, slot: 0, name: saved.printer)) != nil {
            // A preset can be gone after an update. The engine has then chosen one that fits.
            try? await engine.selectPreset(.process, slot: 0, name: saved.process)
            for (slot, name) in saved.filaments.enumerated() { try? await engine.selectPreset(.filament, slot: slot, name: name) }
            if let type = saved.plateType { try? await engine.selectPlateType(type) }
            return
        }
        if try await !engine.vendors().contains(where: { $0.id == "BBL" && $0.installed }) {
            try await engine.installVendor(id: "BBL")
        }
        try await engine.selectPreset(.printer, slot: 0, name: "Bambu Lab X1 Carbon 0.4 nozzle")
    }

    /// Reads everything that depends on the selection.
    private func reload() async throws {
        selection = try await engine.selection()
        vendors = try await engine.vendors()
        for kind in PresetKind.allCases { presets[kind] = try await engine.presets(kind) }
        plate = try await engine.plate()
        plateGeometry = Graphics.shared.flatMap { PlateGeometry(plate: plate, device: $0.device) }
        try await settings.load()
        try await reloadModels()
        // An unfinished first run asks again at the next launch.
        if !isFirstRun { saveSelection() }
    }

    private func saveSelection() {
        store?.save(.init(printer: selection.printer, process: selection.process, filaments: selection.filaments, plateType: plate.type))
    }

    /// Selects the printer and does not ask again. nil keeps the selected one.
    func finishFirstRun(printer: String?) async {
        if let printer {
            await select(.printer, printer)
            guard failure == nil else { return }
            await selectRecommendedPresets()
        }
        isFirstRun = false
        saveSelection()
    }

    /// The filament and process the manufacturer recommends. The engine chooses them only for the very first printer, and
    /// that was the stand-in from `restoreSelection`; for later ones it looks for something close to the old selection.
    private func selectRecommendedPresets() async {
        let values = settings.presets[.printer]?.values
        await changeSelection {
            // Not every profile names presets that exist.
            if let name = values?["default_print_profile"]?.texts.first, !name.isEmpty {
                try? await engine.selectPreset(.process, slot: 0, name: name)
            }
            if let name = values?["default_filament_profile"]?.texts.first, !name.isEmpty {
                try? await engine.selectPreset(.filament, slot: 0, name: name)
            }
        }
    }

    private func changeSelection(_ change: () async throws -> Void) async {
        do {
            try await change()
            isOutdated = true
            try await reload()
        } catch {
            report(error)
        }
    }

    func select(_ kind: PresetKind, slot: Int = 0, _ name: String) async {
        await changeSelection { try await engine.selectPreset(kind, slot: slot, name: name) }
    }

    /// Adds a slot with the filament of the last one.
    func addFilament() async {
        guard let last = selection.filaments.last else { return }
        await select(.filament, slot: selection.filaments.count, last)
    }

    func removeFilament(slot: Int) async {
        await changeSelection { try await engine.removeFilament(slot: slot) }
    }

    func selectPlateType(_ id: PlateType.ID) async {
        await changeSelection { try await engine.selectPlateType(id) }
    }

    func installVendor(_ id: String) async {
        await changeSelection { try await engine.installVendor(id: id) }
    }

    // MARK: Models

    func open(_ urls: [URL]) async {
        isOpening = true
        defer { isOpening = false }
        for url in urls {
            // Files from other apps need permission while they are read.
            let isScoped = url.startAccessingSecurityScopedResource()
            defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
            do {
                try await engine.addFile(url, to: project)
                isOutdated = true
                try await reloadModels()
            } catch {
                report(error)
            }
        }
    }

    func remove(_ id: ObjectID) async {
        do {
            try await engine.removeObject(id, from: project)
            isOutdated = true
            try await reloadModels()
        } catch {
            report(error)
        }
    }

    private func reloadModels() async throws {
        var list: [Model] = []
        for object in try await engine.objects(in: project) {
            let mesh = try await engine.mesh(of: object.id, in: project)
            list.append(Model(object: object, mesh: mesh, geometry: Graphics.shared.flatMap { MeshGeometry(mesh: mesh, device: $0.device) }))
        }
        models = list
    }

    // MARK: Slicing

    var isSlicing: Bool { if case .running = slicing { true } else { false } }

    /// Starts slicing and returns at once. `finished` is called after a slice that worked.
    func slice(finished: @escaping () -> Void = {}) {
        guard !isSlicing else { return }
        slicing = .running(SliceProgress(percent: 0, stage: "Starting"))
        isOutdated = false
        job = Task {
            do {
                let result = try await engine.slice(project) { step in Task { @MainActor in self.show(step) } }
                output = try await Self.prepare(result, device: Graphics.shared?.device)
                slicing = .idle
                finished()
            } catch let error as EngineError where error.kind == .canceled {
                isOutdated = true
                slicing = .idle
            } catch {
                isOutdated = true
                slicing = .failed(error as? EngineError ?? EngineError(.internalError, error.localizedDescription))
            }
        }
    }

    /// Steps can arrive late and out of order.
    private func show(_ step: SliceProgress) {
        if case .running(let shown) = slicing, step.percent >= shown.percent { slicing = .running(step) }
    }

    func cancelSlicing() { job?.cancel() }

    /// Waits for the running slice, for tests.
    func finishSlicing() async { await job?.value }

    /// Writes the G-code and prepares the picture, away from the main thread.
    private nonisolated static func prepare(_ result: any SliceResult, device: (any MTLDevice)?) async throws -> Output {
        try await Task.detached {
            let folder = URL.temporaryDirectory.appending(path: "Export")
            // Only the last G-code is kept: they can be large.
            try? FileManager.default.removeItem(at: folder)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appending(path: result.summary.filename)
            try result.exportGCode(to: file)
            let preview = try result.preview()
            return Output(result: result, preview: preview, scene: device.flatMap { ToolpathScene(preview: preview, device: $0) }, file: file)
        }.value
    }

    private func report(_ error: any Error) {
        failure = (error as? EngineError)?.message ?? error.localizedDescription
    }
}

/// Keeps the selected presets between launches.
struct SelectionStore {
    struct Selection: Codable, Equatable {
        var printer: String
        var process: String
        var filaments: [String]
        var plateType: String?
    }

    var defaults = UserDefaults.standard
    private let key = "selection"

    func load() -> Selection? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(Selection.self, from: $0) }
    }

    func save(_ selection: Selection) {
        defaults.set(try? JSONEncoder().encode(selection), forKey: key)
    }
}
