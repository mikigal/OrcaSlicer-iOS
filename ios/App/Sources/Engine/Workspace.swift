import CoreGraphics
import Foundation
import Metal
import Observation
import simd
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
        var object: ModelObject
        let geometry: MeshGeometry?
        /// Where the object stood when its mesh was read.
        let meshMatrix: simd_double4x4
        var id: ObjectID { object.id }

        /// Moves the mesh to where the object stands now.
        var transform: simd_float4x4 {
            let m = object.matrix * meshMatrix.inverse
            return simd_float4x4(columns: (SIMD4<Float>(m[0]), SIMD4<Float>(m[1]), SIMD4<Float>(m[2]), SIMD4<Float>(m[3])))
        }

        /// The exact box around it, seen from above.
        var footprint: PlateLayout.Box? {
            geometry.map { let b = $0.bounds(transform); return .init(min: SIMD2(Double(b.min.x), Double(b.min.y)), max: SIMD2(Double(b.max.x), Double(b.max.y))) }
        }
    }

    let settings: SettingsModel
    private(set) var selection: PresetSelection
    private(set) var presets: [PresetKind: [Preset]] = [:]
    private(set) var vendors: [Vendor] = []
    private(set) var plate: BuildPlate
    private(set) var plateGeometry: PlateGeometry?
    private(set) var models: [Model] = []
    /// The model that can be moved.
    var selected: ObjectID?
    /// What the 3D views show at first. Changes with the models, not while one is moved.
    private(set) var focus = SceneCanvas.Focus(min: .zero, max: .one)
    /// A small picture of the models, for the share sheet.
    private(set) var picture: CGImage?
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
    /// The latest wish for each object, while the engine is busy with an earlier one.
    private var wanted: [ObjectID: ObjectPlacement] = [:]
    private var placing: Task<Void, Never>?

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

    var engineVersion: String { engine.engineVersion }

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
        updateFocus()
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
                let known = Set(models.map(\.id))
                try await engine.addFile(url, to: project)
                isOutdated = true
                try await reloadModels()
                try await spread(models.filter { !known.contains($0.id) })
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
        let known = Dictionary(uniqueKeysWithValues: models.map { ($0.id, $0) })
        var list: [Model] = []
        for object in try await engine.objects(in: project) {
            if var model = known[object.id] {
                model.object = object
                list.append(model)
            } else {
                let mesh = try await engine.mesh(of: object.id, in: project)
                list.append(Model(object: object, geometry: Graphics.shared.flatMap { MeshGeometry(mesh: mesh, device: $0.device) }, meshMatrix: object.matrix))
            }
        }
        models = list
        if !list.contains(where: { $0.id == selected }) { selected = nil }
        updateFocus()
        await updatePicture()
    }

    private func updateFocus() {
        let boxes = models.compactMap { m in m.geometry.map { $0.bounds(m.transform) } }
        if let first = boxes.first {
            let all = boxes.dropFirst().reduce(first) { (simd_min($0.min, $1.min), simd_max($0.max, $1.max)) }
            focus = .init(min: all.min - SIMD3(15, 15, 0), max: all.max + SIMD3(15, 15, 0))
        } else {
            let area = plateBox
            focus = .init(min: SIMD3(Float(area.min.x), Float(area.min.y), 0), max: SIMD3(Float(area.max.x), Float(area.max.y), 0))
        }
    }

    // MARK: Placement

    private var plateBox: PlateLayout.Box {
        let (lo, hi) = plate.bounds
        return .init(min: SIMD2(lo.x, lo.y), max: SIMD2(hi.x, hi.y))
    }

    /// Whether the plate holds the model, seen from above. The engine checks the exact shape when it slices.
    func isInsidePlate(_ model: Model) -> Bool { model.footprint.map { plateBox.contains($0) } ?? true }

    /// The engine puts new models in the middle, on top of the ones that are there. Moves them to free spots.
    private func spread(_ added: [Model]) async throws {
        let others = models.filter { m in !added.contains { $0.id == m.id } }
        guard !others.isEmpty, let first = added.first?.footprint else { return }
        // The objects of one file stay together.
        let group = added.dropFirst().compactMap(\.footprint).reduce(first) { .init(min: simd_min($0.min, $1.min), max: simd_max($0.max, $1.max)) }
        guard let spot = PlateLayout.freeSpot(size: group.max - group.min, occupied: others.compactMap(\.footprint), plate: plateBox) else { return }
        let shift = spot - group.center
        for model in added {
            var placement = model.object.placement
            placement.position += SIMD3(shift, 0)
            try await engine.placeObject(model.id, at: placement, in: project)
        }
        try await reloadModels()
    }

    func center(_ model: Model) {
        guard let footprint = model.footprint else { return }
        var placement = model.object.placement
        placement.position += SIMD3(plateBox.center - footprint.center, 0)
        place(model.id, at: placement)
    }

    /// Moves, rotates or scales a model. Can be called for every step of a gesture: steps the engine has no time for are
    /// left out.
    func place(_ id: ObjectID, at placement: ObjectPlacement) {
        wanted[id] = placement
        isOutdated = true
        guard placing == nil else { return }
        placing = Task {
            while let (id, placement) = wanted.popFirst() {
                do {
                    try await engine.placeObject(id, at: placement, in: project)
                    let objects = try await engine.objects(in: project)
                    for object in objects {
                        if let i = models.firstIndex(where: { $0.id == object.id }) { models[i].object = object }
                    }
                } catch {
                    report(error)
                }
            }
            placing = nil
            await updatePicture()
        }
    }

    private func updatePicture() async {
        let meshes = models.compactMap { model in model.geometry.map { PlacedMesh($0, transform: model.transform) } }
        guard let graphics = Graphics.shared else { return }
        let renderer = graphics.renderer, queue = graphics.queue
        picture = await Task.detached { renderer.picture(of: meshes, width: 256, height: 256, queue: queue)?.cgImage }.value
    }

    /// Waits until the engine has all placements.
    func finishPlacing() async { await placing?.value }

    // MARK: Project

    /// Writes the plate with its presets as a 3MF project.
    func exportProject() async throws -> URL {
        await finishPlacing()
        let folder = URL.temporaryDirectory.appending(path: "Project")
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: projectName)
        try await engine.exportProject(project, to: file)
        return file
    }

    var projectName: String {
        ((models.first?.object.name ?? "Plate") as NSString).deletingPathExtension + ".3mf"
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
                await finishPlacing()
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
