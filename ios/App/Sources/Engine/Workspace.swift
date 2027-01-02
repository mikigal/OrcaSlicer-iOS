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
        /// The state of the plate it was made from, see `Workspace.revision`.
        var revision: Int
        /// Whether the printer wants `printerFile` and not the G-code.
        let needs3MF: Bool
        /// Whether its preset says that print hosts get a 3MF too.
        let hostsNeed3MF: Bool
        var summary: SliceSummary { result.summary }

        /// The name of `printerFile`.
        nonisolated var printerFileName: String { file.lastPathComponent + ".3mf" }

        /// What the printer takes. A 3MF is written when it is needed for the first time, because it takes a moment.
        nonisolated func printerFile() async throws -> URL { try await printerFile(needs3MF) }

        /// For a printer that is reached in this way. What print hosts get is a setting of the printer's preset, as in the desktop app.
        nonisolated func printerFile(for link: PrinterLink) async throws -> URL { try await printerFile(link == .bambuLAN || hostsNeed3MF) }

        private nonisolated func printerFile(_ is3MF: Bool) async throws -> URL {
            guard is3MF else { return file }
            let result = result, url = file.appendingPathExtension("3mf")
            return try await Task.detached {
                if !FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) { try result.export3MF(to: url) }
                return url
            }.value
        }
        /// Why the G-code must not be printed.
        var blockingWarnings: [SliceSummary.Warning] { summary.warnings.filter(\.blocking) }
    }

    /// What is drawn on and in a model beside the model itself.
    struct Paint {
        var surfaces: [(slot: Int, geometry: MeshGeometry)] = []
        /// Where the object stood when `surfaces` were read.
        let matrix: simd_double4x4
        /// Parts that are not printed, or have another filament than the object, and where each stood when it was read.
        var parts: [PartID: (geometry: MeshGeometry, matrix: simd_double4x4)] = [:]
    }

    struct Model: Identifiable {
        var object: ModelObject
        /// Stays the same when undo brings a removed model back; the engine then gives it a new ID.
        let key: Int
        let geometry: MeshGeometry?
        /// Where the object stood when its mesh was read.
        let meshMatrix: simd_double4x4
        /// Of its source, when the mesh was read.
        fileprivate let version: Int?
        /// What is painted with each filament, or a part with a filament of its own, and where the object stood then. nil when it has to be read again.
        fileprivate(set) var paint: Paint?
        var id: ObjectID { object.id }

        /// Moves the mesh to where the object stands now.
        var transform: simd_float4x4 { transform(from: meshMatrix) }

        func transform(from matrix: simd_double4x4) -> simd_float4x4 {
            let m = object.matrix * matrix.inverse
            return simd_float4x4(columns: (SIMD4<Float>(m[0]), SIMD4<Float>(m[1]), SIMD4<Float>(m[2]), SIMD4<Float>(m[3])))
        }

        /// The exact box around it, seen from above.
        var footprint: PlateLayout.Box? {
            geometry.map { let b = $0.bounds(transform); return .init(min: SIMD2(Double(b.min.x), Double(b.min.y)), max: SIMD2(Double(b.max.x), Double(b.max.y))) }
        }
    }

    /// Where a model came from: our copy of its file, and its place among the objects of that file.
    fileprivate struct Source: Equatable {
        /// Grows with each change of the model itself. The same one can move to a newer file.
        var version = 0
        var file: URL
        var index: Int
        /// Of a project with several plates; nil for everything in the file.
        var plate: Int?
        /// What to take from the file besides the shape: it is our own 3MF of a model that was painted or changed.
        var content: FileContent = []

        static func == (a: Source, b: Source) -> Bool { a.version == b.version }
    }

    /// A model in an earlier or later state of the plate.
    fileprivate struct Item: Equatable {
        let key: Int
        /// Changes when the model itself does, for example when it is painted.
        let source: Source
        var placement: ObjectPlacement
        /// The engine's, as long as its snapshot exists.
        let id: ObjectID
    }

    /// What is on a plate at one moment. Equal when it looks the same.
    fileprivate struct Content: Equatable {
        /// Everything about the models. Their places are in `items`, which is newer while one is moved. nil only before the first
        /// change.
        var snapshot: (any ProjectSnapshot)?
        var items: [Item] = []
        var filaments = 0
        /// How often a slot was taken away before. The engine does the same to older snapshots.
        var removals = 0
        /// By key.
        var stripped: Set<Int> = []
        /// The middle of the plate. Another printer can have it somewhere else, and the models keep their places around it.
        var middle = SIMD2<Double>.zero

        static func == (a: Content, b: Content) -> Bool { a.items == b.items }
    }

    /// One of the plates a person prints one after the other. What is on the shown one is in `models`, `output` and so on.
    struct Bed: Identifiable {
        let id: Int
        fileprivate let project: ProjectID
        /// Empty for one that is only counted.
        fileprivate(set) var name = ""
        /// The settings that only this plate has, by the keys of `PlateSetting`.
        fileprivate(set) var settings: [String: SettingValue] = [:]
        /// Set for a test print. Its models belong together, so nothing is added, moved or taken away.
        fileprivate(set) var calibration: CalibrationInfo?
        // The rest is up to date only while another one is shown.
        fileprivate var content = Content()
        fileprivate var models: [Model] = []
        fileprivate var output: Output?
        /// The output is from this content, and from the settings of this revision.
        fileprivate var fits: Int?
        /// Grows each time a plate is put away.
        fileprivate var left = 0
    }

    /// All plates at one moment, for undo. Equal when they look the same.
    fileprivate struct State: Equatable {
        struct Bed: Equatable {
            let id: Int
            let project: ProjectID
            let name: String
            let settings: [String: SettingValue]
            let calibration: CalibrationInfo?
            let content: Content
        }

        var beds: [Bed]
        /// The one that was changed after this moment. Undo shows it.
        var shown: Int
        /// The one that is shown when this step is done. Another one when a model or the plate itself goes.
        var after: Int?

        var items: [Item] { beds.flatMap(\.content.items) }
        static func == (a: State, b: State) -> Bool { a.beds == b.beds }
    }

    /// Something a person should know although it worked.
    struct Notice: Equatable {
        let title: String
        let text: String
    }

    /// A tool of the engine that changes how models stand.
    enum PlateTool { case orient, arrange, simplify, split, cut }

    /// A 3MF project that was opened has presets and settings of its own.
    struct ProjectSettings: Identifiable {
        let id = UUID()
        /// Our copy.
        let file: URL
        let saved: FileSettings
        var name: String { file.lastPathComponent }
        /// The models that came from it.
        fileprivate let keys: [Int]
        /// Nothing else was on the plate, so they can have the places they have in the file.
        fileprivate let hasPlaces: Bool
    }

    /// A file with presets, whose content a person has not seen yet.
    struct PresetImport: Identifiable {
        let id = UUID()
        /// Our copy.
        let file: URL
        let presets: [FilePreset]
    }

    /// A 3MF project with several plates. The app has one.
    struct PlateChoice: Identifiable {
        let id = UUID()
        let file: URL
        let plates: [FilePlate]
        var name: String { file.lastPathComponent }
    }

    /// A printer a person has chosen, with everything chosen for it. Going back to it brings all of that back.
    struct PrinterSetup: Codable, Equatable, Identifiable {
        var selection: SelectionStore.Selection
        var settings: [PlateStore.Settings]
        /// The name of the preset.
        var id: String { selection.printer }
        var changeCount: Int { settings.map(\.changes.count).reduce(0, +) }
    }

    let settings: SettingsModel
    /// Sorted by name. The selected one is up to date only after `rememberPrinter`.
    private(set) var printers: [PrinterSetup] = []
    private(set) var selection: PresetSelection
    private(set) var presets: [PresetKind: [Preset]] = [:]
    private(set) var vendors: [Vendor] = []
    private(set) var plate: BuildPlate
    private(set) var plateGeometry: PlateGeometry?
    private(set) var models: [Model] = []
    /// The model that can be moved.
    var selected: ObjectID? {
        didSet {
            if selected != nil, calibration != nil { selected = nil }
            picksSide = false
        }
    }
    /// The next touch on the selected model chooses the side it lies on.
    var picksSide = false { didSet { if picksSide { stopMeasuring() } } }
    /// nil when nobody measures.
    private(set) var measuring: MeasureSession?
    /// What the 3D views show at first. Changes with the models, not while one is moved.
    private(set) var focus = SceneCanvas.Focus(min: .zero, max: .one)
    /// A small picture of the models, for the share sheet.
    private(set) var picture: CGImage?
    private(set) var slicing = Slicing.idle
    private(set) var output: Output?
    /// The plate or a setting has changed since the last slice, so its G-code must not be exported.
    var isOutdated: Bool { output.map { $0.revision != revision } ?? false }
    /// The G-code may leave the app: it is the plate as it is now, and the engine has nothing against printing it.
    var canExport: Bool { output?.blockingWarnings.isEmpty == true && !isOutdated }
    /// Something else than slicing went wrong. The screens show it once.
    var failure: String?
    /// Projects whose settings a person can use instead of the own ones. The screen asks for the first one.
    private(set) var offeredSettings: [ProjectSettings] = []
    private var presetImports: [PresetImport] = []
    /// A person looks at one after the other.
    var presetImport: PresetImport? { presetImports.first }
    /// Projects that are not open yet, because a person has to choose one of their plates.
    private(set) var offeredPlates: [PlateChoice] = []
    /// The screen shows them one after another.
    private(set) var notices: [Notice] = []
    var notice: Notice? { notices.first }
    func closeNotice() { if !notices.isEmpty { notices.removeFirst() } }
    private func tell(_ notice: Notice) { if !notices.contains(notice) { notices.append(notice) } }
    /// The tool at work. Orienting a large model takes seconds.
    private(set) var runningTool: PlateTool?
    /// How many changes of the plate wait or run.
    private var openings = 0
    private var restorings = 0
    private var changes = 0
    var isOpening: Bool { openings > 0 }
    /// The plate is changing. Placing models and slicing have to wait.
    var isBusy: Bool { changes > 0 || hasTool }
    /// Something has the plate and its controls for itself.
    var hasTool: Bool { painting != nil || cutting != nil || placingPart != nil }
    /// Somebody paints on a model. Everything else waits.
    private(set) var painting: PaintSession?
    /// The plate without the painting, when it was saved before it was finished.
    private var beforePainting: State?
    /// Somebody chooses where to cut a model. Everything else waits.
    private(set) var cutting: CutSession?
    /// Somebody moves a part of a model. Everything else waits.
    private(set) var placingPart: PartSession?
    /// Somebody changes the settings of one model.
    private(set) var objectSettings: ObjectSettingsSession?
    /// Nobody has chosen a printer yet.
    private(set) var isFirstRun: Bool

    private let engine: any SlicerEngine
    private let store: SelectionStore?
    private let plateStore: PlateStore?
    private var saving: Task<Void, Never>?
    /// The plates in their order. There is always one.
    private(set) var beds: [Bed]
    /// An index of `beds`: the plate on the screen. Everything else in here is about that one.
    private(set) var shown = 0
    private var project: ProjectID { beds[shown].project }
    /// The test print on the shown plate.
    var calibration: CalibrationInfo? { beds[shown].calibration }
    /// Test prints whose result a person has not entered yet, the newest first.
    private(set) var calibrationPrints: [CalibrationPrint] = []
    private var nextBed = 1
    private var leaves = 0
    /// Every plate of the engine, also those that only undo needs.
    private var projects: Set<ProjectID>
    /// Grows with the changes that matter for all plates: presets and settings.
    private var presetRevision = 0
    private var job: Task<Void, Never>?
    private var continued: ContinuedWork?
    private var all: Task<Void, Never>?
    private(set) var slicesAll = false
    /// The latest wish for each object, while the engine is busy with an earlier one.
    private var wanted: [ObjectID: ObjectPlacement] = [:]
    private var placing: Task<Void, Never>?
    private var history = PlateHistory<State>()
    /// The engine's models after the last change.
    private var latest: (any ProjectSnapshot)?
    private var keys: [ObjectID: Int] = [:]
    private var sources: [Int: Source] = [:]
    /// Our copies and the files of changed models.
    private var files: Set<URL> = []
    private var nextKey = 0
    private var removals = 0
    private var arrived: [URL] = []
    /// Files that are being opened.
    private var openFiles: Set<URL> = []
    /// Where a session or a change of the plates began, until its step is recorded. It may be the only one that needs a file.
    private var ending: State?
    private var nextVersion = 1
    /// Models that lack something of their file, because this printer has fewer filaments. It comes back with them.
    private var stripped: Set<Int> = []
    /// Grows with every change of the plate, the presets and the settings that the engine has taken.
    private var revision = 0 {
        didSet {
            saveSoon()
            // The points do not move with the models.
            measuring?.clear()
        }
    }
    private var lastChange: Task<Void, Never>?
    private var exportFolders: [URL] = []

    /// - Parameters:
    ///   - store: remembers the selection between launches; nil forgets it.
    ///   - plateStore: remembers the plate between launches, see `restorePlate`; nil forgets it.
    ///   - firstRun: whether to ask for the printer; nil asks when the store is empty.
    init(engine: any SlicerEngine, store: SelectionStore?, plateStore: PlateStore? = nil, firstRun: Bool? = nil) async throws {
        self.engine = engine
        self.store = store
        self.plateStore = plateStore
        isFirstRun = firstRun ?? (store.map { $0.load() == nil } ?? false)
        try await Self.restoreSelection(engine, store)
        settings = SettingsModel(engine: engine)
        let first = try await engine.createProject()
        beds = [Bed(id: 0, project: first)]
        projects = [first]
        selection = try await engine.selection()
        plate = try await engine.plate()
        printers = store?.loadPrinters() ?? []
        calibrationPrints = store?.loadCalibrations() ?? []
        try await reload()
        // The changes of a known one come back with the plate, see `restorePlate`.
        if !printers.contains(where: { $0.id == selection.printer }) { rememberPrinter() }
        settings.changed = { [weak self] kind in
            guard let self else { return }
            revision += 1
            presetRevision += 1
            // The size of the plate is a setting, and presets can depend on settings of the printer.
            if kind == .printer { Task { await self.perform { try await self.reloadPrinter(); try await self.reloadModels() } } }
        }
    }

    // MARK: One change after another

    /// Every engine call suspends, so without this two changes would see each other half done. Errors are shown.
    private func perform(_ change: @escaping () async throws -> Void) async {
        changes += 1
        await enqueue { [self] in
            do { try await change() } catch { report(error) }
            changes -= 1
        }.value
    }

    private func enqueue(_ work: @escaping () async -> Void) -> Task<Void, Never> {
        let previous = lastChange
        let task = Task {
            await previous?.value
            await work()
        }
        lastChange = task
        return task
    }

    /// Returns when nothing waits any more.
    private func finishChanges() async {
        while let task = lastChange {
            await task.value
            if lastChange == task { lastChange = nil }
        }
    }

    /// Returns when the engine has every change made so far, also those of settings.
    func finishAllChanges() async {
        await settings.finishChanges()
        await finishChanges()
    }

    /// For example "Bambu Lab X1 Carbon".
    var printerModel: String? { presets[.printer]?.first { $0.name == selection.printer }?.model }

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
        try await reloadPrinter()
        try await settings.load()
        try await reloadModels()
        // An unfinished first run asks again at the next launch.
        if !isFirstRun { saveSelection() }
    }

    private func reloadPrinter() async throws {
        for kind in PresetKind.allCases { presets[kind] = try await engine.presets(kind) }
        let middle = plateBox.center
        plate = try await engine.plate()
        try await moveModels(by: plateBox.center - middle)
        plateGeometry = Graphics.shared.flatMap { PlateGeometry(plate: plate, device: $0.device) }
        if models.isEmpty { updateFocus() }
    }

    private func saveSelection() {
        store?.save(savedSelection)
    }

    private var savedSelection: SelectionStore.Selection {
        .init(printer: selection.printer, process: selection.process, filaments: selection.filaments, plateType: plate.type)
    }

    // MARK: My printers

    /// Keeps what is chosen for the selected printer. Not in the middle of a change.
    private func rememberPrinter() {
        // Nobody has chosen the stand-in of the first run.
        guard !isFirstRun else { return }
        let setup = PrinterSetup(selection: savedSelection, settings: changedSettings)
        guard !printers.contains(setup) else { return }
        printers.removeAll { $0.id == setup.id }
        printers.append(setup)
        printers.sort { $0.id.localizedStandardCompare($1.id) == .orderedAscending }
        store?.savePrinters(printers)
    }

    /// The selected one stays.
    func forgetPrinter(_ id: PrinterSetup.ID) {
        guard id != selection.printer else { return }
        printers.removeAll { $0.id == id }
        store?.savePrinters(printers)
    }

    /// Leaves the presets as they are stored.
    private func resetChanges() async throws {
        for kind in [PresetKind.printer, .process] { try await engine.resetSetting(nil, in: kind, slot: 0) }
        for slot in try await engine.selection().filaments.indices { try await engine.resetSetting(nil, in: .filament, slot: slot) }
    }

    /// Selects a printer. One of `printers` gets back what was chosen for it.
    private func selectPrinter(_ name: String) async {
        // A change on its way belongs to the printer from before.
        await settings.finishChanges()
        await changeSelection { [self] in
            rememberPrinter()
            try await engine.selectPreset(.printer, slot: 0, name: name)
            // Presets that fit both printers keep their changes in the engine, and those belong to the printer from before.
            try await resetChanges()
            try await restoreSetup()
        }
        await perform { [self] in try await completeStripped() }
        if failure == nil { rememberPrinter() }
    }

    /// What was chosen for the printer the engine has now, when it is one of `printers`.
    private func restoreSetup() async throws {
        let name = try await engine.selection().printer, count = try await engine.selection().filaments.count
        guard let setup = printers.first(where: { $0.id == name }) else { return }
        let saved = setup.selection
        // A preset can be gone after an update. The engine has then chosen one that fits.
        try? await engine.selectPreset(.process, slot: 0, name: saved.process)
        var gone: [String] = []
        for (slot, name) in saved.filaments.enumerated() {
            do { try await engine.selectPreset(.filament, slot: slot, name: name) } catch {
                gone.append(name)
                // Something has to be in the slot, or the later ones would be lost too.
                let now = try await engine.selection().filaments
                if slot >= now.count, let last = now.last { try await engine.selectPreset(.filament, slot: slot, name: last) }
            }
        }
        if saved.filaments.count < count {
            // The engine takes the filaments away from models that have them.
            for model in models where sources[model.key]?.content.isEmpty == false { stripped.insert(model.key) }
        }
        for slot in (saved.filaments.count..<max(saved.filaments.count, try await engine.selection().filaments.count)).reversed() {
            try? await engine.removeFilament(slot: slot)
            slotIsGone()
        }
        if let type = saved.plateType { try? await engine.selectPlateType(type) }
        try await resetChanges()
        var lost = gone
        for entry in setup.settings { lost += await restore(entry) }
        tellLost(lost)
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
        rememberPrinter()
    }

    /// The filament and process the manufacturer recommends. The engine chooses them only for the very first printer, and
    /// that was the stand-in from `restoreSelection`; for later ones it looks for something close to the old selection.
    private func selectRecommendedPresets() async {
        let values = settings.presets[.printer]?.values
        await changeSelection { [self] in
            // Not every profile names presets that exist.
            if let name = values?["default_print_profile"]?.texts.first, !name.isEmpty {
                try? await engine.selectPreset(.process, slot: 0, name: name)
            }
            if let name = values?["default_filament_profile"]?.texts.first, !name.isEmpty {
                try? await engine.selectPreset(.filament, slot: 0, name: name)
            }
        }
    }

    private func changeSelection(_ change: @escaping () async throws -> Void) async {
        await perform { [self] in
            try await change()
            revision += 1
            presetRevision += 1
            try await reload()
        }
    }

    /// - Parameter transferring: the new preset takes over the changed settings of the one before.
    func select(_ kind: PresetKind, slot: Int = 0, _ name: String, transferring: Bool = false) async {
        if kind == .printer { return await selectPrinter(name) }
        await settings.finishChanges()
        let old = selectedName(kind, slot: slot), changes = transferring ? settings.unsaved.first { $0.kind == kind && $0.preset == old }?.values ?? [:] : [:]
        await changeSelection { [self] in
            try await engine.selectPreset(kind, slot: slot, name: name)
            // It can have fewer values, or do without a setting.
            if !changes.isEmpty { tellLost(await restore(.init(kind: Int(kind.rawValue), slot: slot, preset: name, changes: changes))) }
        }
    }

    /// Adds a slot with the filament of the last one.
    func addFilament() async {
        guard let last = selection.filaments.last else { return }
        await select(.filament, slot: selection.filaments.count, last)
    }

    func removeFilament(slot: Int) async {
        await changeSelection { [self] in
            // Our files of other plates have the numbers from before too, and they are written again as the plates are then.
            let others = beds.indices.filter { i in i != shown && beds[i].content.items.contains { !$0.source.content.isEmpty } }
            try await completeHidden()
            for i in others { try await bring(i) }
            try await engine.removeFilament(slot: slot)
            slotIsGone()
            for i in others { try await keepOther(i) }
            // The numbers of the filaments in our files, and in earlier steps, mean other ones now.
            if !others.isEmpty || history.states.flatMap(\.items).contains(where: { !$0.source.content.isEmpty }) { history.clear() }
            if let changed = models.first(where: { sources[$0.key]?.content.isEmpty == false && !stripped.contains($0.key) }) {
                try await keep(changed.id)
                history.clear()
            }
        }
    }

    private func slotIsGone() {
        removals += 1
        // The later ones have other numbers now.
        for i in models.indices { models[i].paint = nil }
    }

    func selectPlateType(_ id: PlateType.ID) async {
        await changeSelection { [self] in try await engine.selectPlateType(id) }
    }

    // MARK: Own presets

    func selectedName(_ kind: PresetKind, slot: Int = 0) -> String? {
        switch kind {
        case .printer: selection.printer
        case .process: selection.process
        case .filament: selection.filaments.indices.contains(slot) ? selection.filaments[slot] : nil
        }
    }

    func checkPresetName(_ name: String, for kind: PresetKind, slot: Int) async throws -> PresetNameCheck {
        try await engine.checkPresetName(name, for: kind, slot: slot)
    }

    /// Saves a selected preset with its changed settings. The values stay the same, so the slice stays valid too, but the engine
    /// names the preset in the G-code.
    func savePreset(_ kind: PresetKind, slot: Int, as name: String, replacing: Bool) async throws {
        await settings.finishChanges()
        let old = selectedName(kind, slot: slot)
        var failed: (any Error)?
        await perform { [self] in
            // Going back to this printer brings back what was chosen for it until now.
            if kind == .printer { rememberPrinter() }
            do { try await engine.savePreset(kind, slot: slot, as: name, replacing: replacing) } catch { return failed = error }
            revision += 1
            presetRevision += 1
            try await reload()
        }
        if let failed { throw failed }
        // The printer it was made from is as it was stored again.
        if kind == .printer, name != old, let i = printers.firstIndex(where: { $0.id == old }) { printers[i].settings.removeAll { $0.kind == Int(PresetKind.printer.rawValue) } }
        rememberPrinter()
    }

    /// Deletes one of a person's own presets for good, and for a printer those that were made for it.
    func deletePreset(_ kind: PresetKind, _ name: String) async {
        await settings.finishChanges()
        await changeSelection { [self] in
            try await engine.deletePreset(kind, name: name)
            if kind == .printer {
                printers.removeAll { $0.id == name }
                store?.savePrinters(printers)
                if name == selection.printer { try await restoreSetup() }
            }
        }
        await perform { [self] in try await completeStripped() }
        if failure == nil { rememberPrinter() }
    }

    /// Reads a file with presets, so that a person can decide.
    private func look(into url: URL) async {
        let isScoped = url.startAccessingSecurityScopedResource()
        defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
        let folder = Self.exportFolder.appending(path: UUID().uuidString), file = folder.appending(path: url.lastPathComponent)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: url, to: file)
            presetImports.append(PresetImport(file: file, presets: try await engine.presetsInFile(file)))
        } catch {
            try? FileManager.default.removeItem(at: folder)
            report(error)
        }
    }

    func closePresetImport() {
        guard !presetImports.isEmpty else { return }
        let file = presetImports.removeFirst().file
        try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
    }

    func importPresets(_ wanted: PresetImport, replacing: PresetNames) async {
        await settings.finishChanges()
        await changeSelection { [self] in
            let done = try await engine.importPresets(wanted.file, replacing: replacing).filter(\.imported)
            guard !done.isEmpty else { return }
            tell(Notice(title: String(localized: "Presets Imported"), text: done.map(\.name).formatted(.list(type: .and))))
        }
    }

    /// The settings of a preset as it is stored, to compare it with another one.
    func storedSettings(_ kind: PresetKind, _ name: String) async throws -> PresetSettings { try await engine.presetSettings(kind, name: name) }

    /// Writes one of a person's own presets to a file of the desktop app.
    func exportPreset(_ kind: PresetKind, _ name: String, as fileName: String) async throws -> URL {
        let folder = Self.projectFolder.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: fileName)
        var names = PresetNames()
        names[kind] = [name]
        try await engine.exportPresets(names, to: file)
        return file
    }

    func installVendor(_ id: String) async {
        await changeSelection { [self] in try await engine.installVendor(id: id) }
    }

    // MARK: Models

    private var modelsFolder: URL { plateStore?.modelsFolder ?? Self.temporaryModels }
    private nonisolated static var temporaryModels: URL { .temporaryDirectory.appending(path: "Models") }
    private nonisolated static var arrivedFolder: URL { .temporaryDirectory.appending(path: "Arrived") }
    private nonisolated static var exportFolder: URL { .temporaryDirectory.appending(path: "Export") }
    private nonisolated static var projectFolder: URL { .temporaryDirectory.appending(path: "Project") }

    /// Deletes what earlier launches left behind. Only for the start of the app, before the engine opens.
    static func removeOldFiles() {
        for folder in [temporaryModels, arrivedFolder, exportFolder, projectFolder, DroppedModel.folder, URL.temporaryDirectory.appending(path: "Engine")] {
            try? FileManager.default.removeItem(at: folder)
        }
    }

    /// Opening several files is one step for undo. Files with presets are shown first.
    func open(_ all: [URL]) async {
        for file in all.filter(PresetFile.isOne) { await look(into: file) }
        let urls = all.filter { !PresetFile.isOne($0) }
        guard !urls.isEmpty else { return }
        // Nothing is lost when a cut ends. The others go on, and one step of undo has to stay one.
        cancelCut()
        guard painting == nil, placingPart == nil, objectSettings == nil else {
            // Who sent them can delete them or take the permission away before they are opened.
            for url in urls {
                do { arrived.append(try await Self.copy(url, to: Self.arrivedFolder.appending(path: UUID().uuidString))) } catch { report(error) }
            }
            // It may be over by now.
            if !hasTool, objectSettings == nil { await openArrived() }
            return
        }
        openings += 1
        defer { openings -= 1 }
        await perform { [self] in
            let before = now
            for url in urls {
                do { try await add(url) } catch { report(error) }
            }
            if now != before { record(before) }
        }
    }

    /// Files that came while a person painted or changed the settings of a model.
    private func openArrived() async {
        let urls = arrived
        arrived = []
        guard !urls.isEmpty else { return }
        await open(urls)
        for url in urls { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    }

    /// The only file in the new folder.
    private nonisolated static func copy(_ url: URL, to folder: URL) async throws -> URL {
        // Files from other apps need permission while they are read.
        let isScoped = url.startAccessingSecurityScopedResource()
        defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
        let file = folder.appending(path: url.lastPathComponent)
        return try await Task.detached {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            do { try FileManager.default.copyItem(at: url, to: file) } catch {
                throw EngineError(.fileError, String(localized: "\(url.lastPathComponent) cannot be read."))
            }
            return file
        }.value
    }

    func add(_ shape: BasicShape) async {
        do {
            let file = try shape.write(named: shape.title)
            await open([file])
            try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
        } catch {
            report(error)
        }
    }

    private func add(_ url: URL) async throws {
        // Undo may need the file later, when the other app's permission is gone.
        let file = try await Self.copy(url, to: modelsFolder.appending(path: UUID().uuidString))
        files.insert(file)
        let plates = (try? await engine.filePlates(file)) ?? []
        if plates.count > 1 {
            offeredPlates.append(PlateChoice(file: file, plates: plates))
        } else {
            try await add(file, plate: nil)
        }
    }

    /// Opens one plate of a project, or everything in it. nil for `choice` opens nothing.
    func open(_ project: PlateChoice, plate choice: Int??) async {
        guard offeredPlates.contains(where: { $0.id == project.id }) else { return }
        offeredPlates.removeAll { $0.id == project.id }
        guard let plate = choice else { return forgetUnused() }
        openings += 1
        defer { openings -= 1 }
        await perform { [self] in
            let before = now
            try await add(project.file, plate: plate)
            record(before)
        }
    }

    /// Opens every plate of a project as one of ours. The first goes on the shown one when that is empty.
    func openAll(_ project: PlateChoice) async {
        guard offeredPlates.contains(where: { $0.id == project.id }) else { return }
        await job?.value
        offeredPlates.removeAll { $0.id == project.id }
        openings += 1
        defer { openings -= 1 }
        // No model names it yet.
        openFiles.insert(project.file)
        defer { openFiles.remove(project.file) }
        await perform { [self] in
            let before = now
            ending = before
            defer { ending = nil }
            try await orGoBack(to: before) {
                var added: [Int] = [], first: Int?
                for plate in project.plates {
                    if first != nil || !self.models.isEmpty {
                        try await self.appendBed()
                        self.leave()
                        try await self.enter(self.beds.count - 1)
                    }
                    if first == nil { first = self.shown }
                    if !plate.objects.isEmpty { added += try await self.add(project.file, plate: plate.number, offers: false) }
                    try await self.engine.setPlateName(plate.name, of: self.project)
                    self.beds[self.shown].name = plate.name
                    self.latest = try await self.engine.snapshot(of: self.project)
                }
                if let first, first != self.shown {
                    self.leave()
                    try await self.enter(first)
                }
                self.record(before)
                // The places of a plate fit when nothing else is on it, and nothing is.
                await self.offerSettings(of: project.file, added, hasPlaces: true)
            }
        }
    }

    /// - Parameters:
    ///   - file: our copy.
    ///   - offers: whether to offer its settings.
    /// - Returns: the keys of its models.
    @discardableResult
    private func add(_ file: URL, plate: Int?, offers: Bool = true) async throws -> [Int] {
        if calibration != nil {
            // Changing the plate deletes files that no model is from.
            let wasOpen = !openFiles.insert(file).inserted
            defer { if !wasOpen { openFiles.remove(file) } }
            // To the last plate that takes models, or to a new one.
            let other = beds.lastIndex { $0.calibration == nil }
            if other == nil { try await appendBed() }
            leave()
            try await enter(other ?? beds.count - 1)
        }
        let known = Set(models.map(\.id)), folder = file.deletingLastPathComponent()
        do {
            try await engine.addFile(file, plate: plate, to: project)
            revision += 1
            var added: [Int] = []
            for (index, object) in try await engine.objects(in: project).filter({ !known.contains($0.id) }).enumerated() {
                keys[object.id] = nextKey
                sources[nextKey] = Source(version: nextVersion, file: file, index: index, plate: plate)
                nextVersion += 1
                added.append(nextKey)
                nextKey += 1
            }
            try await reloadModels()
            try await spread(models.filter { !known.contains($0.id) })
            if offers { await offerSettings(of: file, added, hasPlaces: known.isEmpty) }
            return added
        } catch {
            // Nothing may stay in the engine that is not on the screen: it would be sliced too.
            for object in (try? await engine.objects(in: project)) ?? [] where !known.contains(object.id) {
                try? await engine.removeObject(object.id, from: project)
            }
            try? await reloadModels()
            if offers { try? FileManager.default.removeItem(at: folder) }
            throw error
        }
    }

    /// The settings of a project replace everything a person has chosen, so they are only offered.
    private func offerSettings(of file: URL, _ keys: [Int], hasPlaces: Bool) async {
        do {
            guard let saved = try await engine.fileSettings(file) else {
                // Paint belongs to the model, and needs no settings.
                return try await takeOver(.painting, keys)
            }
            if saved.vendor == nil {
                tell(Notice(title: Self.projectTitle, text: String(localized: "The settings of “\(file.lastPathComponent)” are for the printer “\(saved.printer)”, which this app does not know. Only its models were opened.")))
            } else {
                offeredSettings.append(ProjectSettings(file: file, saved: saved, keys: keys, hasPlaces: hasPlaces))
            }
        } catch {
            report(error)
        }
    }

    /// Keeps the presets and settings as they are.
    func declineSettings(of offer: ProjectSettings) { offeredSettings.removeAll { $0.id == offer.id } }

    func useSettings(of offer: ProjectSettings) async {
        declineSettings(of: offer)
        // A change on its way would overwrite a setting of the project.
        await settings.finishChanges()
        await changeSelection { [self] in
            let applied = try await engine.applyFileSettings(offer.file)
            if let text = text(about: applied) { tell(Notice(title: Self.projectTitle, text: text)) }
            // First to the plate of the project, and then to the places there.
            let middle = plateBox.center
            plate = try await engine.plate()
            try await moveModels(by: plateBox.center - middle)
            try await takeOver(offer)
            let other = beds.indices.filter { i in i != shown && beds[i].content.items.contains { offer.keys.contains($0.key) } }, last = shown
            guard !other.isEmpty else { return }
            for i in other {
                leave()
                try await enter(i)
                try await takeOver(offer)
            }
            leave()
            try await enter(last)
        }
    }

    /// For the shown plate.
    private func takeOver(_ offer: ProjectSettings) async throws {
        // Only when nothing else came to the plate meanwhile.
        let isAlone = offer.hasPlaces && models.allSatisfy { offer.keys.contains($0.key) }
        if isAlone, let number = models.compactMap({ sources[$0.key]?.plate }).first {
            let warnings = try await engine.takeOverPlate(number, of: offer.file, in: project)
            if !warnings.isEmpty { tell(Notice(title: Self.projectTitle, text: warnings.map(\.text.translated).joined(separator: "\n\n"))) }
            beds[shown].name = try await engine.plateName(of: project)
            beds[shown].settings = try await ownSettings(of: project)
        }
        try await takeOver(isAlone ? [.settings, .painting, .places] : [.settings, .painting], offer.keys)
    }

    /// Gives models what their file says about them besides the shape.
    private func takeOver(_ content: FileContent, _ wanted: [Int]) async throws {
        var warnings: [String] = []
        for object in try await engine.objects(in: project) {
            guard let key = keys[object.id], wanted.contains(key), !object.fileContent.intersection(content).isEmpty else { continue }
            warnings += try await engine.takeOver(object.fileContent.intersection(content), for: object.id, in: project).map(\.text.translated)
            sources[key]?.content = content
            sources[key]?.version = nextVersion
            nextVersion += 1
            revision += 1
        }
        if !warnings.isEmpty { tell(Notice(title: Self.projectTitle, text: Array(NSOrderedSet(array: warnings)).compactMap { $0 as? String }.joined(separator: "\n\n"))) }
        try await reloadModels()
    }

    private static var projectTitle: String { String(localized: "Settings of the Project") }

    /// nil when everything was taken over as it is in the file.
    private func text(about applied: AppliedFileSettings) -> String? {
        var parts = ([applied.printer, applied.process] + applied.filaments).filter { $0.name != $0.preset }.map {
            String(localized: "“\($0.name)” is not in this app. “\($0.preset)” is selected instead, with the settings that differ.")
        }
        if !applied.gcode.isEmpty {
            let names = applied.gcode.map { settings.definitions[$0]?.label?.translated ?? $0 }.formatted(.list(type: .and))
            parts.append(String(localized: "The project changes G-code that moves the printer: \(names). Check it before you print a file from someone else."))
        }
        parts += applied.warnings.map(\.text.translated)
        return parts.isEmpty ? nil : Array(NSOrderedSet(array: parts)).compactMap { $0 as? String }.joined(separator: "\n\n")
    }

    func remove(_ id: ObjectID) async {
        await perform { [self] in
            guard calibration == nil, models.contains(where: { $0.id == id }) else { return }
            let before = now
            try await engine.removeObject(id, from: project)
            revision += 1
            record(before)
            try await reloadModels()
        }
    }

    /// Puts a copy that stands like the model on a free spot, and selects it.
    func duplicate(_ id: ObjectID) async {
        await perform { [self] in
            guard calibration == nil, let model = models.first(where: { $0.id == id }), let source = sources[model.key] else { return }
            let before = now, key = nextKey
            nextKey += 1
            sources[key] = source
            do {
                try await load(source.file, [key: source])
                revision += 1
                guard let copy = keys.first(where: { $0.value == key })?.key else { return }
                try await engine.placeObject(copy, at: model.object.placement, in: project)
                let outside = try await engine.arrange([copy], in: project)
                record(before)
                try await reloadModels()
                selected = copy
                tellOutside(outside)
            } catch {
                // Nothing may stay in the engine that is not on the screen.
                if let copy = keys.first(where: { $0.value == key })?.key { try? await engine.removeObject(copy, from: project) }
                revision += 1
                try? await reloadModels()
                throw error
            }
        }
    }

    private func reloadModels() async throws {
        let known = Dictionary(uniqueKeysWithValues: models.map { ($0.id, $0) })
        var list: [Model] = []
        for object in try await engine.objects(in: project) {
            guard let key = keys[object.id] else { continue }
            let version = sources[key]?.version
            if var model = known[object.id], model.version == version {
                model.object = object
                list.append(model)
            } else {
                let mesh = try await engine.mesh(of: object.id, in: project)
                list.append(Model(object: object, key: key, geometry: Graphics.shared.flatMap { MeshGeometry(mesh: mesh, device: $0.device) }, meshMatrix: object.matrix, version: version))
            }
        }
        for i in list.indices where list[i].paint == nil { list[i].paint = await readPaint(list[i].object) }
        // Models that undo brought back are last in the engine. Here they get their old place.
        models = list.sorted { $0.key < $1.key }
        // It says whether its printer and its filament are still selected.
        if calibration != nil { beds[shown].calibration = try await engine.calibration(of: project) ?? calibration }
        latest = try await engine.snapshot(of: project)
        forgetUnused()
        if !list.contains(where: { $0.id == selected }) { selected = nil }
        // The plane is where the model was, for example before another printer moved it.
        if let model = cutting?.model, models.first(where: { $0.id == model.id })?.object.matrix != model.object.matrix { cutting = nil }
        updateFocus()
        await updatePicture()
    }

    // MARK: Between launches

    private func saveSoon() {
        guard plateStore != nil || store != nil, saving == nil else { return }
        saving = Task {
            // Many steps of a gesture are saved once.
            try? await Task.sleep(for: .milliseconds(500))
            await finishChanges()
            saving = nil
            savePlate()
        }
    }

    /// For the moment when the app goes to the background: also what a person is still painting, or changing for one model.
    func saveEverything() async {
        if let session = painting {
            await session.finish()
            await perform { [self] in
                guard painting === session else { return }
                if beforePainting == nil { beforePainting = now }
                if try await engine.applyPainting(session.id) {
                    revision += 1
                    try await keep(session.model.id)
                }
            }
        } else if let session = placingPart {
            await session.moving?.value
            if session.hasChanged { await perform { [self] in try await keep(session.object) } }
        } else if let session = objectSettings {
            for settings in [session.settings] + session.parts.values { await settings.finishChanges() }
            if session.hasChanged { await perform { [self] in try await keep(session.id) } }
        }
        savePlate()
    }

    /// Writes the plate at once, before iOS can end the app. Does nothing in the middle of a change, which saves it later.
    func savePlate() {
        guard changes == 0 else { return }
        rememberPrinter()
        guard let plateStore else { return }
        var plate = PlateStore.Plate()
        for (i, bed) in now.beds.enumerated() where bed.calibration == nil {
            for item in bed.content.items {
                let file = item.source.file.deletingLastPathComponent().lastPathComponent + "/" + item.source.file.lastPathComponent
                var placement = item.placement
                placement.position += SIMD3(plateBox.center - bed.content.middle, 0)
                plate.models.append(.init(file: file, index: item.source.index, placement: placement, content: item.source.content, plate: item.source.plate, bed: i))
            }
        }
        // One plate without a name is what earlier versions wrote.
        if beds.contains(where: { $0.calibration != nil }) { plate.calibrations = beds.map { $0.calibration.map { .init(kind: $0.kind, values: $0.values) } } }
        if beds.count > 1 || !beds[0].name.isEmpty || !beds[0].settings.isEmpty {
            plate.beds = beds.map(\.name)
            plate.bedSettings = beds.contains { !$0.settings.isEmpty } ? beds.map(\.settings) : nil
            plate.shown = shown
        }
        plate.settings = changedSettings
        do { try plateStore.save(plate) } catch { report(error) }
    }

    private var changedSettings: [PlateStore.Settings] {
        let presets = [(PresetKind.printer, 0, settings.presets[.printer]), (.process, 0, settings.presets[.process])]
            + settings.filaments.enumerated().map { (.filament, $0, $1) }
        return presets.compactMap { kind, slot, preset in
            guard let preset, !preset.changed.isEmpty else { return nil }
            return .init(kind: Int(kind.rawValue), slot: slot, preset: preset.preset, changes: preset.values.filter { preset.changed[$0.key] != nil })
        }
    }

    private func tellLost(_ names: [String]) {
        guard !names.isEmpty else { return }
        tell(Notice(title: String(localized: "Not Everything Came Back"), text: String(localized: "Missing since the last time: \(names.formatted(.list(type: .and))).")))
    }

    /// Opens the plate of the last launch again, with the changed settings. A plate that keeps ending the app is given up.
    func restorePlate() async {
        guard let plateStore else { return }
        var saved = plateStore.load() ?? PlateStore.Plate()
        if plateStore.isGivenUp {
            tell(Notice(title: String(localized: "The Plate Is Empty"),
                        text: String(localized: "The app was ended twice while it opened the plate of the last time, so it did not try again.")))
            plateStore.clear()
        }
        // The same settings are kept for the printer, in case the plate is gone.
        if saved.settings.isEmpty { saved.settings = printers.first { $0.id == selection.printer }?.settings ?? [] }
        guard saved != PlateStore.Plate() else { return }
        openings += 1
        defer { openings -= 1 }
        await perform { [self] in
            plateStore.beginOpening()
            defer { plateStore.endOpening() }
            var lost: [String] = []
            for entry in saved.settings { lost += await restore(entry) }
            // The models were saved on this plate, and its size can be one of the changes. So they have nothing to follow.
            plate = try await engine.plate()
            var left: [Int: PlateStore.Model] = [:]
            let names = saved.beds ?? [""]
            for (i, name) in names.enumerated() {
                if let wanted = saved.calibrations.flatMap({ $0.indices.contains(i) ? $0[i] : nil }) {
                    // It is made again, because a file does not have everything.
                    do {
                        try await appendCalibration(wanted.kind, wanted.values)
                        if i == 0 { beds.removeFirst() }
                        beds[i].name = name
                        continue
                    } catch { lost.append(name) }
                }
                if i > 0 { try await appendBed() }
                if !name.isEmpty { try await engine.setPlateName(name, of: beds[i].project) }
                beds[i].name = name
                // One can be for another printer.
                for (key, value) in saved.bedSettings.flatMap({ $0.indices.contains(i) ? $0[i] : nil }) ?? [:] { try? await engine.changePlateSetting(key, to: value, of: beds[i].project) }
                beds[i].settings = try await ownSettings(of: beds[i].project)
            }
            for bed in names.indices {
                if bed > 0 {
                    do { try await reloadModels() } catch { report(error) }
                    leave()
                    (shown, models, latest) = (bed, [], nil)
                }
                for model in saved.models where min(model.bed ?? 0, names.count - 1) == bed {
                    sources[nextKey] = Source(version: nextVersion, file: plateStore.url(of: model), index: model.index, plate: model.plate, content: FileContent(rawValue: model.content ?? 0))
                    nextVersion += 1
                    left[nextKey] = model
                    nextKey += 1
                }
                var placements: [Int: ObjectPlacement] = left.mapValues(\.placement)
                while let first = left.min(by: { $0.key < $1.key }) {
                    // Copies of one object need the file once for each.
                    let same = left.filter { $0.value.file == first.value.file && $0.value.plate == first.value.plate }
                    let round = Dictionary(grouping: same, by: \.value.index).compactMap { $0.value.map(\.key).min() }
                    for key in round { left[key] = nil }
                    do { try await load(plateStore.url(of: first.value), sources.filter { round.contains($0.key) }) } catch { for key in round { placements[key] = nil } }
                }
                // An error here must not take the other plates along.
                do {
                    for object in try await engine.objects(in: project) {
                        guard let key = keys[object.id], let placement = placements.removeValue(forKey: key) else { continue }
                        try await engine.placeObject(object.id, at: placement, in: project)
                    }
                } catch { report(error) }
            }
            lost += saved.models.filter { model in !keys.values.contains { sources[$0]?.index == model.index && sources[$0]?.plate == model.plate && sources[$0]?.file == plateStore.url(of: model) } }
                .map { ($0.file as NSString).lastPathComponent }
            revision += 1
            try await reload()
            if let last = saved.shown, last != shown, beds.indices.contains(last) {
                leave()
                try await enter(last)
            }
            tellLost(lost)
        }
    }

    /// Returns the names of settings the engine does not take any more, for example after an update.
    private func restore(_ entry: PlateStore.Settings) async -> [String] {
        guard let kind = PresetKind.allCases.first(where: { Int($0.rawValue) == entry.kind }),
              (try? await engine.settings(kind, slot: entry.slot))?.preset == entry.preset else { return [entry.preset] }
        var lost: [String] = []
        for (key, value) in entry.changes.sorted(by: { $0.key < $1.key }) {
            do { try await engine.changeSetting(key, to: value, in: kind, slot: entry.slot) } catch { lost.append(settings.definitions[key]?.title ?? key) }
        }
        return lost
    }

    /// Only filaments are shown when nobody paints, as in the desktop app.
    private func readPaint(_ object: ModelObject) async -> Paint {
        var paint = Paint(matrix: object.matrix)
        for part in object.parts where part.type != .part || part.filament.map({ $0 != object.filament }) == true {
            paint.parts[part.id] = await readPart(part, of: object.id)
        }
        if object.painted.contains(.filaments), let device = Graphics.shared?.device, let id = try? await engine.openPainting(.filaments, of: object.id, in: project) {
            for slot in selection.filaments.indices {
                if let mesh = try? await engine.paintedMesh(slot + 1, in: id), let geometry = MeshGeometry(mesh: mesh, device: device) { paint.surfaces.append((slot, geometry)) }
            }
            await engine.closePainting(id)
        }
        return paint
    }

    private func readPart(_ part: ModelPart, of object: ObjectID) async -> (geometry: MeshGeometry, matrix: simd_double4x4)? {
        guard let device = Graphics.shared?.device, let mesh = try? await engine.mesh(of: object, part: part.id, in: project) else { return nil }
        return MeshGeometry(mesh: mesh, device: device).map { ($0, part.matrix) }
    }

    /// Modifiers and the like, with the colours of the desktop app.
    var helpers: [PlacedMesh] {
        models.flatMap { model in
            model.object.parts.compactMap { part in
                // The part that is moved now stands out.
                let isMoved = placingPart?.part == part.id && placingPart?.object == model.id
                guard part.type != .part || isMoved, let (geometry, matrix) = isMoved ? placingPart?.mesh : model.paint?.parts[part.id] else { return nil }
                var mesh = PlacedMesh(geometry, transform: (part.matrix * matrix.inverse).asFloat)
                mesh.isGlass = true
                if isMoved {
                    mesh.color = [255, 120, 20, 255]
                    return mesh
                }
                mesh.color = switch part.type {
                case .part, .modifier: [255, 220, 40, 255]
                case .negative: [60, 60, 60, 255]
                case .supportBlocker: [255, 50, 50, 255]
                case .supportEnforcer: [60, 90, 255, 255]
                case .seam: [200, 60, 220, 255]
                }
                return mesh
            }
        }
    }

    /// The painted surfaces and the parts with another filament, of all models, as they stand now.
    var paintedSurfaces: [PlacedMesh] {
        let colors = filamentColors
        return models.flatMap { model -> [PlacedMesh] in
            let parts = model.object.parts.compactMap { part -> PlacedMesh? in
                guard part.type == .part, let slot = part.filament, slot != model.object.filament, colors.indices.contains(slot), let (geometry, matrix) = model.paint?.parts[part.id] else { return nil }
                var mesh = PlacedMesh(geometry, transform: (part.matrix * matrix.inverse).asFloat)
                mesh.color = colors[slot]
                mesh.isOnSurface = true
                return mesh
            }
            // What is painted lies on top of the parts.
            return parts + (model.paint?.surfaces ?? []).filter { colors.indices.contains($0.slot) }.map { slot, geometry in
                var mesh = PlacedMesh(geometry, transform: model.transform(from: model.paint!.matrix))
                mesh.color = colors[slot]
                mesh.isOnSurface = true
                return mesh
            }
        }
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

    // MARK: Splitting and cutting

    /// Makes a model of each piece that does not hang together with the others.
    func split(_ id: ObjectID) async {
        guard !isBusy, let old = models.first(where: { $0.id == id }) else { return }
        runningTool = .split
        defer { runningTool = nil }
        await perform { [self] in
            let before = now, result = try await engine.splitIntoObjects(id, in: project)
            guard !result.objects.isEmpty else {
                return tell(Notice(title: String(localized: "Nothing to Split"), text: String(localized: "“\(old.object.name)” is in one piece.")))
            }
            try await orGoBack(to: before) { try await self.settle(result.objects, moving: result.dropped, before) }
        }
    }

    /// Makes a part of each piece. The model stays one, but each part can have its own filament and settings.
    func splitIntoParts(_ id: ObjectID) async {
        guard !isBusy, let old = models.first(where: { $0.id == id }) else { return }
        runningTool = .split
        defer { runningTool = nil }
        await perform { [self] in
            let before = now
            guard let count = try await engine.splitIntoParts(id, in: project) else {
                return tell(Notice(title: String(localized: "Nothing to Split"), text: String(localized: "“\(old.object.name)” is in one piece.")))
            }
            try await orGoBack(to: before) { try await self.settle([id], moving: [], before) }
            tell(Notice(title: String(localized: "Model in Parts"), text: String(localized: "“\(old.object.name)” has \(count) parts now. In the settings of the model, each of them can have its own filament and settings.")))
        }
    }

    func startCut(_ id: ObjectID) {
        guard !isBusy, let model = models.first(where: { $0.id == id }) else { return }
        stopMeasuring()
        let session = CutSession(model, engine: engine, project: project)
        session.failed = { [weak self] in self?.report($0) }
        cutting = session
        session.look()
    }

    func cancelCut() { cutting = nil }

    func finishCut() async {
        guard let session = cutting else { return }
        // The answer to the newest wish.
        await session.finish()
        guard cutting === session, session.isPossible else { return }
        cutting = nil
        runningTool = .cut
        defer { runningTool = nil }
        await perform { [self] in
            let before = now
            guard let result = try await engine.cut(session.model.id, with: session.cut, in: project) else {
                throw EngineError(.invalidArgument, String(localized: "The plane does not meet the model."))
            }
            let halves = session.joint == .parts ? [session.model.id] : [result.upper, result.lower].compactMap(\.self) + result.dowels
            try await orGoBack(to: before) { try await self.settle(halves, moving: halves.count > 1 ? halves : [], before) }
            if !result.open.isEmpty {
                tell(Notice(title: String(localized: "The Model Has Holes"), text: String(localized: "So the cut has holes too, and can print badly. Check the preview.")))
            }
        }
    }

    /// The engine has changed something already. When the rest fails, for example because the storage is full, it takes that back.
    private func orGoBack(to before: State, _ work: () async throws -> Void) async throws {
        do { try await work() } catch {
            try? await go(to: before)
            throw error
        }
    }

    /// For models that came from another one, or that one itself.
    private func settle(_ new: [ObjectID], moving: [ObjectID], _ before: State) async throws {
        revision += 1
        for id in new where keys[id] == nil {
            keys[id] = nextKey
            nextKey += 1
        }
        let outside = moving.isEmpty ? [] : try await engine.arrange(moving, in: project)
        try await keep(new)
        record(before)
        try await reloadModels()
        selected = new.count == 1 ? new[0] : nil
        tellOutside(outside)
    }

    // MARK: Parts and height ranges

    /// While a person moves, turns and scales one part. All of it is one step for undo.
    @Observable
    final class PartSession {
        let object: ObjectID, part: PartID
        /// As the person wants it. The engine follows.
        fileprivate(set) var placement: ObjectPlacement
        fileprivate var start: ObjectPlacement
        /// The part was added for this. Cancelling takes it away again.
        fileprivate let isNew: Bool
        /// Width, depth and height before it is scaled, in its own directions.
        let length: SIMD3<Double>
        /// To draw it, and where it stood then.
        fileprivate let mesh: (geometry: MeshGeometry, matrix: simd_double4x4)
        fileprivate var before: State
        fileprivate var wanted: ObjectPlacement?
        fileprivate var moving: Task<Void, Never>?
        fileprivate var hasChanged = false

        fileprivate init(_ part: ModelPart, of object: ObjectID, _ mesh: (geometry: MeshGeometry, matrix: simd_double4x4), before: State, isNew: Bool) {
            (self.object, self.part, placement, start, self.mesh, self.before, self.isNew) = (object, part.id, part.placement, part.placement, mesh, before, isNew)
            hasChanged = isNew
            let box = mesh.geometry.bounds(mesh.matrix.inverse.asFloat)
            length = SIMD3<Double>(box.max - box.min)
        }

        var size: SIMD3<Double> { length * placement.scale }
    }

    /// Adds a shape to a model as a part, and lets the person place it.
    func addPart(_ shape: PartShape, as type: ModelPart.PartType, to id: ObjectID) async {
        await addPart(to: id) { [self] in try await engine.addShape(shape, as: type, to: id, in: project) }
    }

    /// Adds what is printed in a file. Files that were drawn together fit together.
    func addPart(_ file: URL, as type: ModelPart.PartType, to id: ObjectID) async {
        // Files from other apps need permission while they are read.
        let isScoped = file.startAccessingSecurityScopedResource()
        defer { if isScoped { file.stopAccessingSecurityScopedResource() } }
        await addPart(to: id) { [self] in try await engine.addPart(file, as: type, to: id, in: project) }
    }

    private func addPart(to id: ObjectID, _ add: @escaping () async throws -> PartID) async {
        guard !isBusy, objectSettings == nil else { return }
        await perform { [self] in
            let before = now
            try await orGoBack(to: before) {
                let part = try await add()
                self.revision += 1
                try await self.reloadShape(of: id)
                try await self.place(part, of: id, before, isNew: true)
            }
        }
    }

    /// Reads a model again whose printed parts have changed, although nothing is kept yet.
    private func reloadShape(of id: ObjectID) async throws {
        if let key = keys[id] {
            sources[key]?.version = nextVersion
            nextVersion += 1
        }
        try await reloadModels()
    }

    func startPlacing(_ part: PartID, of id: ObjectID) async {
        guard !hasTool, objectSettings == nil else { return }
        // After everything that is on its way.
        await perform { [self] in
            guard !hasTool, objectSettings == nil else { return }
            try await place(part, of: id, now, isNew: false)
        }
    }

    private func place(_ part: PartID, of id: ObjectID, _ before: State, isNew: Bool) async throws {
        guard let found = models.first(where: { $0.id == id })?.object.parts.first(where: { $0.id == part }) else { return }
        guard let mesh = await readPart(found, of: id) else { throw EngineError(.internalError, String(localized: "This part cannot be shown.")) }
        stopMeasuring()
        picksSide = false
        selected = id
        placingPart = PartSession(found, of: id, mesh, before: before, isNew: isNew)
    }

    func placePart(at placement: ObjectPlacement) {
        guard let session = placingPart, placement != session.placement else { return }
        session.placement = placement
        session.wanted = placement
        guard session.moving == nil else { return }
        session.moving = enqueue { [self] in
            while let wanted = session.wanted {
                session.wanted = nil
                do {
                    try await engine.placePart(session.part, of: session.object, at: wanted, in: project)
                    session.hasChanged = true
                    revision += 1
                } catch { report(error) }
                for object in (try? await engine.objects(in: project)) ?? [] {
                    guard let i = models.firstIndex(where: { $0.id == object.id }) else { continue }
                    models[i].object = object
                    // A turned part in a scaled model can only come close, and a printed one can move the whole model.
                    if session.wanted == nil, object.id == session.object, let part = object.parts.first(where: { $0.id == session.part }) { session.placement = part.placement }
                }
            }
            // A printed part changes the shape of its model.
            if models.first(where: { $0.id == session.object })?.object.parts.first(where: { $0.id == session.part })?.type == .part { try? await reloadShape(of: session.object) }
            session.moving = nil
            // Something came while the model was read.
            if let wanted = session.wanted {
                session.wanted = nil
                session.placement = session.start
                placePart(at: wanted)
            }
        }
    }

    /// How far along the ray the part is, when it is there.
    func distance(to session: PartSession, _ ray: Ray) -> Float? {
        guard let part = models.first(where: { $0.id == session.object })?.object.parts.first(where: { $0.id == session.part }) else { return nil }
        return session.mesh.geometry.hit(ray, (part.matrix * session.mesh.matrix.inverse).asFloat)
    }

    /// - Parameter keeps: false puts the part back to where it was.
    func finishPlacing(keeps: Bool) async {
        guard let session = placingPart else { return }
        await session.moving?.value
        guard placingPart === session else { return }
        placingPart = nil
        ending = session.before
        defer { ending = nil }
        if session.hasChanged {
            await perform { [self] in
                // Moved and put back is nothing to undo.
                guard keeps, session.isNew || session.placement != session.start else { return try await go(to: session.before) }
                try await orGoBack(to: session.before) { try await self.settle([session.object], moving: [], session.before) }
            }
        }
        await openArrived()
    }

    func removePart(_ part: PartID, of id: ObjectID) async {
        // One that is moved goes as it was before, so that undo brings it back there.
        if placingPart?.part == part { await finishPlacing(keeps: false) }
        // One that was only just added is gone with that.
        guard !isBusy, objectSettings == nil, models.first(where: { $0.id == id })?.object.parts.contains(where: { $0.id == part }) == true else { return }
        await perform { [self] in
            let before = now
            try await orGoBack(to: before) {
                try await self.engine.removePart(part, of: id, in: self.project)
                try await self.settle([id], moving: [], before)
            }
        }
    }

    /// For changes in the settings of a model, which are one step together. Returns why it did not work.
    private func change(_ session: ObjectSettingsSession, _ work: @escaping () async throws -> Void) async -> String? {
        var problem: String?
        await perform { [self] in
            do {
                guard objectSettings === session || ending != nil else {
                    // What was typed last can come when the settings have just closed. Then it is a step of its own.
                    let before = now
                    return try await orGoBack(to: before) {
                        try await work()
                        try await self.settle([session.id], moving: [], before)
                    }
                }
                try await work()
                revision += 1
                session.hasChanged = true
                // Parts can look different, or be gone.
                if let i = models.firstIndex(where: { $0.id == session.id }) { models[i].paint = nil }
                try await reloadModels()
            } catch { problem = (error as? EngineError)?.message.translated ?? error.localizedDescription }
        }
        return problem
    }

    /// - Parameter part: nil for the model itself.
    func rename(_ part: PartID?, to name: String, in session: ObjectSettingsSession) async -> String? {
        await change(session) { [self] in try await engine.rename(session.id, part: part, to: name, in: project) }
    }

    func changeType(of part: PartID, to type: ModelPart.PartType, in session: ObjectSettingsSession) async -> String? {
        await change(session) { [self] in try await engine.changeType(of: part, to: type, of: session.id, in: project) }
    }

    func removePart(_ part: PartID, in session: ObjectSettingsSession) async -> String? {
        await change(session) { [self] in
            try await engine.removePart(part, of: session.id, in: project)
            session.parts[part] = nil
            // The model takes over the settings of the last part.
            try await session.settings.load()
        }
    }

    /// Above the last one, or from the plate. Returns why it did not work.
    func addLayerRange(in session: ObjectSettingsSession) async -> String? {
        let ranges = models.first { $0.id == session.id }?.object.layerRanges ?? []
        return await change(session) { [self] in
            guard let last = ranges.max(by: { $0.to < $1.to }) else {
                _ = try await engine.addLayerRange(from: 0, to: 2, of: session.id, in: project)
                return
            }
            guard try await engine.addLayerRange(after: last.id, of: session.id, in: project) != nil else {
                throw EngineError(.invalidArgument, String(localized: "There is no room above the last height range."))
            }
        }
    }

    func moveLayerRange(_ range: LayerRange.ID, from: Double, to: Double, in session: ObjectSettingsSession) async -> String? {
        await change(session) { [self] in try await engine.moveLayerRange(range, from: from, to: to, of: session.id, in: project) }
    }

    func removeLayerRange(_ range: LayerRange.ID, in session: ObjectSettingsSession) async -> String? {
        await change(session) { [self] in try await engine.removeLayerRange(range, of: session.id, in: project) }
    }

    // MARK: Simplifying

    /// Fewer triangles for a model that looks nearly the same. What is painted on it gets lost.
    func simplify(_ id: ObjectID, to limit: SimplifyLimit) async {
        guard !isBusy, let old = models.first(where: { $0.id == id }) else { return }
        runningTool = .simplify
        defer { runningTool = nil }
        await perform { [self] in
            let before = now, triangles = try await engine.simplify(id, in: project, to: limit)
            guard triangles < old.object.triangles else {
                return tell(Notice(title: String(localized: "Nothing to Simplify"), text: String(localized: "“\(old.object.name)” has \(old.object.triangles) triangles and needs them for this level.")))
            }
            revision += 1
            try await orGoBack(to: before) {
                try await self.keep(id)
                self.record(before)
                try await self.reloadModels()
            }
            tell(Notice(title: String(localized: "Simplified"), text: String(localized: "“\(old.object.name)” has \(triangles) triangles now, before \(old.object.triangles).")))
        }
    }

    // MARK: Settings of one model

    /// While a person changes the settings of a model. All of it is one step for undo.
    final class ObjectSettingsSession: Identifiable {
        let id: ObjectID
        let settings: SettingsModel
        /// Of the parts that were looked at.
        fileprivate var parts: [PartID: SettingsModel] = [:]
        /// The person wants to place this part next.
        var placesNext: PartID?
        fileprivate var before: State
        fileprivate var hasChanged = false

        fileprivate init(id: ObjectID, settings: SettingsModel, before: State) {
            self.id = id
            self.settings = settings
            self.before = before
        }
    }

    func openSettings(of id: ObjectID) async {
        guard !isBusy, objectSettings == nil, models.contains(where: { $0.id == id }) else { return }
        let session = ObjectSettingsSession(id: id, settings: SettingsModel(engine: engine, object: id, in: project), before: now)
        do { try await session.settings.load() } catch { return report(error) }
        watch(session.settings, in: session)
        objectSettings = session
    }

    /// The settings of one part or height range, which follow those of its model. nil when they cannot be read.
    func settings(of part: PartID, in session: ObjectSettingsSession) async -> SettingsModel? {
        // Those of the model may have changed since the last time.
        await session.settings.finishChanges()
        let settings = session.parts[part] ?? SettingsModel(engine: engine, object: session.id, part: part, in: project)
        do { try await settings.load() } catch {
            report(error)
            return nil
        }
        session.parts[part] = settings
        watch(settings, in: session)
        return settings
    }

    private func watch(_ settings: SettingsModel, in session: ObjectSettingsSession) {
        settings.changed = { [weak self, weak session] _ in
            guard let self, let session else { return }
            revision += 1
            session.hasChanged = true
            guard objectSettings !== session, ending == nil else { return }
            // What was typed last can come when the settings have just closed. Then it is a step of its own.
            Task {
                await self.perform {
                    let before = self.now
                    guard self.models.contains(where: { $0.id == session.id }) else { return }
                    try await self.orGoBack(to: before) { try await self.settle([session.id], moving: [], before) }
                }
            }
        }
    }

    /// - Parameter slot: nil for a part that should have the one of its model.
    func selectFilament(_ slot: Int?, part: PartID? = nil, in session: ObjectSettingsSession) async {
        await perform { [self] in
            try await engine.selectFilament(slot, for: session.id, part: part, in: project)
            revision += 1
            session.hasChanged = true
            // Parts have other colours now.
            if let i = models.firstIndex(where: { $0.id == session.id }) { models[i].paint = nil }
            try await reloadModels()
        }
    }

    /// Reads the models again, for what the engine says about them.
    func refresh() async { await perform { [self] in try await reloadModels() } }

    /// Call it when the person is done.
    func closeObjectSettings() async {
        guard let session = objectSettings else { return }
        objectSettings = nil
        ending = session.before
        defer { ending = nil }
        for settings in [session.settings] + session.parts.values { await settings.finishChanges() }
        // A new name can still be on its way.
        await finishChanges()
        if session.hasChanged {
            await perform { [self] in
                guard models.contains(where: { $0.id == session.id }) else { return }
                record(session.before)
                do { try await keep(session.id) } catch {
                    try? await reloadModels()
                    throw error
                }
                try await reloadModels()
            }
        }
        await openArrived()
        if let part = session.placesNext { await startPlacing(part, of: session.id) }
    }

    // MARK: Painting

    /// Starts painting on a model, with what is painted there already.
    func startPainting(_ kind: PaintKind, on id: ObjectID) async {
        guard !isBusy, let model = models.first(where: { $0.id == id }), let device = Graphics.shared?.device else { return }
        do {
            let colors = filamentColors
            let session = PaintSession(kind, on: model, engine: engine, id: try await engine.openPainting(kind, of: id, in: project), device: device, filaments: colors)
            session.failed = { [weak self] in self?.report($0) }
            selected = id
            stopMeasuring()
            painting = session
            await session.show()
        } catch {
            report(error)
        }
    }

    /// - Parameter keeps: false leaves the model as it was.
    func finishPainting(keeps: Bool) async {
        guard let session = painting else { return }
        await session.finish()
        painting = nil
        await perform { [self] in
            let before = beforePainting ?? now, wasSaved = beforePainting != nil
            beforePainting = nil
            var failed: (any Error)?
            if keeps {
                do {
                    if try await engine.applyPainting(session.id) || wasSaved {
                        revision += 1
                        record(before)
                        try await keep(session.model.id)
                        try await reloadModels()
                    }
                } catch { failed = error }
            }
            await engine.closePainting(session.id)
            if !keeps, wasSaved { try await go(to: before) }
            if let failed {
                try? await reloadModels()
                throw failed
            }
        }
        await openArrived()
    }

    /// The colour of its filament, when there are several to tell apart.
    func color(of model: Model) -> SIMD4<UInt8>? {
        let colors = filamentColors
        return colors.count > 1 && colors.indices.contains(model.object.filament) ? colors[model.object.filament] : nil
    }

    /// Painted supports are only printed with this setting.
    var supportsAreOff: Bool { settings.presets[.process]?.values["enable_support"]?.texts.first == "0" }
    func turnSupportsOn() async { await settings.change(settings.field("enable_support", in: .process), to: "1") }

    /// sRGB, for each slot.
    private var filamentColors: [SIMD4<UInt8>] {
        settings.filaments.enumerated().map { slot, filament in
            let text = filament.values["default_filament_colour"]?.texts.first ?? ""
            return SIMD4(hex: text) ?? PaintSession.spare[slot % PaintSession.spare.count]
        }
    }

    // MARK: Plates

    /// "Plate 2", or the name a person has given it.
    func title(_ bed: Bed) -> String {
        bed.name.isEmpty ? String(localized: "Plate \((beds.firstIndex { $0.id == bed.id } ?? 0) + 1)") : bed.name
    }

    func modelCount(_ bed: Bed) -> Int { bed.id == beds[shown].id ? models.count : bed.content.items.count }

    /// Plates cannot change while one is sliced, or while a person works on a model.
    var canChangeBeds: Bool { !isBusy && !isSlicing && objectSettings == nil }

    func show(_ id: Int) async {
        guard canChangeBeds, let i = beds.firstIndex(where: { $0.id == id }), i != shown else { return }
        await perform { [self] in
            leave()
            try await enter(i)
        }
    }

    /// iOS needs memory. They can be made again.
    func dropHiddenSlices() { for i in beds.indices { beds[i].output = nil } }

    func addBed() async {
        guard canChangeBeds else { return }
        await perform { [self] in
            let before = now
            try await appendBed()
            leave()
            try await enter(beds.count - 1)
            record(before)
        }
    }

    /// With everything on it. Undo brings it back.
    func removeBed(_ id: Int) async {
        guard canChangeBeds, beds.count > 1, let i = beds.firstIndex(where: { $0.id == id }) else { return }
        await perform { [self] in
            let before = now
            ending = before
            defer { ending = nil }
            leave()
            let next = i == shown ? (i == beds.count - 1 ? i - 1 : i) : shown - (i < shown ? 1 : 0)
            beds.remove(at: i)
            try await enter(next)
            record(before)
        }
    }

    func renameBed(_ id: Int, to name: String) async {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canChangeBeds, let i = beds.firstIndex(where: { $0.id == id }), name != beds[i].name else { return }
        await perform { [self] in
            let before = now
            try await engine.setPlateName(name, of: beds[i].project)
            beds[i].name = name
            // The name is in the snapshots too.
            if i == shown { latest = try await engine.snapshot(of: project) } else { beds[i].content.snapshot = try await engine.snapshot(of: beds[i].project) }
            revision += 1
            record(before)
        }
    }

    /// Takes a model to another plate, where it gets a free place, and shows that one. nil makes a new plate.
    func move(_ id: ObjectID, toBed target: Int?) async {
        guard canChangeBeds, calibration == nil, let model = models.first(where: { $0.id == id }), target != beds[shown].id else { return }
        guard !beds.contains(where: { $0.id == target && $0.calibration != nil }) else { return }
        await perform { [self] in
            let before = now, from = shown
            ending = before
            defer { ending = nil }
            do {
                if target == nil { try await appendBed() }
                guard let to = target.map({ id in beds.firstIndex { $0.id == id } }) ?? beds.count - 1 else { return }
                leave()
                try await enter(to)
                let moved = try await engine.moveObject(id, from: beds[from].project, to: project)
                beds[from].content.items.removeAll { $0.id == id }
                beds[from].content.snapshot = try await engine.snapshot(of: beds[from].project)
                beds[from].models.removeAll { $0.id == id }
                beds[from].fits = nil
                // The step to undo has the old key on the old plate.
                keys[moved] = nextKey
                sources[nextKey] = sources[model.key]
                if stripped.contains(model.key) { stripped.insert(nextKey) }
                nextKey += 1
                let outside = try await engine.arrange([moved], in: project)
                record(before)
                revision += 1
                try await reloadModels()
                selected = moved
                tellOutside(outside)
            } catch {
                try? await go(to: before)
                throw error
            }
        }
    }

    private func ownSettings(of project: ProjectID) async throws -> [String: SettingValue] {
        let settings = try await engine.plateSettings(of: project)
        return settings.values.filter { settings.changed[$0.key] != nil }
    }

    /// What the shown plate is printed with, and what it would be without settings of its own.
    func bedSettings() async -> ObjectSettings? {
        do { return try await engine.plateSettings(of: project) } catch {
            report(error)
            return nil
        }
    }

    /// - Parameter value: nil follows the process and the chosen type of plate again.
    /// - Returns: why it did not work.
    func changeBed(_ setting: PlateSetting, to value: SettingValue?) async -> String? {
        guard canChangeBeds else { return nil }
        var problem: String?
        await perform { [self] in
            let before = now
            do {
                if let value { try await engine.changePlateSetting(setting.rawValue, to: value, of: project) } else { try await engine.resetPlateSetting(setting.rawValue, of: project) }
                let settings = try await ownSettings(of: project)
                guard settings != beds[shown].settings else { return }
                beds[shown].settings = settings
                latest = try await engine.snapshot(of: project)
                revision += 1
                record(before)
            } catch { problem = (error as? EngineError)?.message.translated ?? error.localizedDescription }
        }
        return problem
    }

    // MARK: Calibrations

    func calibrations() async -> [Calibration] {
        do { return try await engine.calibrations() } catch {
            report(error)
            return []
        }
    }

    func check(_ kind: Calibration.Kind, _ values: CalibrationValues) async -> CalibrationCheck? { try? await engine.checkCalibration(kind, values: values) }

    /// Puts a test print on a plate of its own and shows it.
    /// - Returns: why it did not work.
    func addCalibration(_ kind: Calibration.Kind, _ values: CalibrationValues) async -> String? {
        guard canChangeBeds else { return String(localized: "Wait until the app has finished what it is doing.") }
        await settings.finishChanges()
        var problem: String?
        await perform { [self] in
            let before = now
            do {
                try await appendCalibration(kind, values)
                leave()
                try await enter(beds.count - 1)
                record(before)
                if let info = calibration { keepCalibrations([CalibrationPrint(info: info)] + calibrationPrints) }
            } catch { problem = (error as? EngineError)?.message.translated ?? error.localizedDescription }
        }
        return problem
    }

    /// The settings that follow from what a person has found on the print.
    func results(of print: CalibrationPrint, _ reading: CalibrationValues) async throws -> [CalibrationResult] { try await engine.calibrationResult(print.info, reading: reading) }

    /// Selects the presets of the test and changes their settings. Saving them is another step, as for every change.
    func use(_ results: [CalibrationResult], of print: CalibrationPrint) async {
        for kind in [PresetKind.printer, .process, .filament] {
            let found = results.filter { $0.kind == kind }
            guard let preset = found.first?.preset else { continue }
            if selectedName(kind) != preset { await select(kind, preset) }
            await changeSelection { [self] in
                tellLost(await restore(.init(kind: Int(kind.rawValue), slot: 0, preset: preset, changes: Dictionary(found.map { ($0.key, $0.value) }, uniquingKeysWith: { $1 }))))
            }
        }
        forget(print)
    }

    func forget(_ print: CalibrationPrint) { keepCalibrations(calibrationPrints.filter { $0.id != print.id }) }

    private func keepCalibrations(_ prints: [CalibrationPrint]) {
        calibrationPrints = Array(prints.prefix(20))
        store?.saveCalibrations(calibrationPrints)
    }

    private func appendCalibration(_ kind: Calibration.Kind, _ values: CalibrationValues) async throws {
        let project = try await engine.createCalibration(kind, values: values)
        projects.insert(project)
        var bed = Bed(id: nextBed, project: project)
        nextBed += 1
        bed.calibration = try await engine.calibration(of: project)
        bed.name = bed.calibration?.name.translated ?? ""
        bed.settings = try await ownSettings(of: project)
        // They come from no file, and nobody asks for it: these models are never copied, and the next launch makes the test again.
        for (index, object) in try await engine.objects(in: project).enumerated() {
            let source = Source(version: nextVersion, file: modelsFolder.appending(path: "calibration"), index: index)
            bed.content.items.append(Item(key: nextKey, source: source, placement: object.placement, id: object.id))
            (keys[object.id], sources[nextKey]) = (nextKey, source)
            nextVersion += 1
            nextKey += 1
        }
        bed.content.middle = plateBox.center
        bed.content.filaments = selection.filaments.count
        bed.content.removals = removals
        bed.content.snapshot = try await engine.snapshot(of: project)
        beds.append(bed)
    }

    private func appendBed() async throws {
        let project = try await engine.createProject()
        projects.insert(project)
        var bed = Bed(id: nextBed, project: project)
        nextBed += 1
        bed.content.middle = plateBox.center
        bed.content.filaments = selection.filaments.count
        bed.content.removals = removals
        bed.content.snapshot = try await engine.snapshot(of: project)
        beds.append(bed)
    }

    /// Puts away what is on the screen. `enter` has to follow.
    private func leave() {
        beds[shown].content = content
        beds[shown].models = models
        beds[shown].fits = output != nil && !isOutdated ? presetRevision : nil
        beds[shown].output = output
        leaves += 1
        beds[shown].left = leaves
        // Previews of large prints need too much memory to keep many. The ones a person has seen last stay.
        var moves = 0
        for i in beds.indices.sorted(by: { beds[$0].left > beds[$1].left }) {
            moves += beds[i].output?.preview.moves.count ?? 0
            if moves > 2_000_000 { beds[i].output = nil }
        }
    }

    /// Shows a plate as it was put away, and lets it follow what has happened to the printer since then.
    private func enter(_ i: Int) async throws {
        shown = i
        let bed = beds[i], target = bed.content
        (models, output, latest) = (bed.models, bed.output, target.snapshot)
        beds[i].output = nil
        selected = nil
        stopMeasuring()
        // It is about the other plate.
        if case .failed = slicing { slicing = .idle }
        do {
            try await bring(i)
            // A model that was loaded again since then had another ID.
            let back = Set(target.items.map(\.key))
            keys = keys.filter { !back.contains($0.value) }
            for item in target.items {
                keys[item.id] = item.key
                sources[item.key] = item.source
            }
            stripped = stripped.subtracting(back).union(target.stripped.intersection(back))
            // The engine has taken the filaments away that were missing at any time since then.
            let hasLost = removals != target.removals
            if hasLost || selection.filaments.count < target.filaments { stripped.formUnion(target.items.filter { !$0.source.content.isEmpty }.map(\.key)) }
            revision += 1
            try await reloadModels()
            if selection.filaments.count > target.filaments || hasLost && selection.filaments.count == target.filaments { try await completeStripped() }
            if bed.fits == presetRevision, target.middle == plateBox.center, !hasLost { output?.revision = revision }
        } catch {
            revision += 1
            try? await reloadModels()
            throw error
        }
    }

    /// Gives the models on plates that are not shown back what a printer with fewer filaments has taken away, as far as it is
    /// possible now.
    private func completeHidden() async throws {
        let last = shown, chosen = selected, count = try await engine.selection().filaments.count
        let lacking = beds.indices.filter { i in
            let content = beds[i].content
            return i != last && (content.removals != removals || content.filaments != count) && content.items.contains { !$0.source.content.isEmpty }
        }
        guard !lacking.isEmpty else { return }
        for i in lacking {
            leave()
            try await enter(i)
        }
        leave()
        try await enter(last)
        selected = chosen
    }

    /// Makes the engine's plate what we know about it.
    private func bring(_ i: Int) async throws {
        let target = beds[i].content, project = beds[i].project, shift = SIMD3(plateBox.center - target.middle, 0)
        guard let snapshot = target.snapshot else { return }
        try await engine.restore(snapshot, in: project)
        // A test was made for the plate of its printer.
        guard beds[i].calibration == nil else { return }
        for object in try await engine.objects(in: project) {
            guard var placement = target.items.first(where: { $0.id == object.id })?.placement else { continue }
            placement.position += shift
            if placement != object.placement { try await engine.placeObject(object.id, at: placement, in: project) }
        }
    }

    /// Writes the changed models of a plate that is not shown to a new file, as the engine has them now.
    private func keepOther(_ i: Int) async throws {
        let project = beds[i].project, folder = modelsFolder.appending(path: UUID().uuidString), file = folder.appending(path: "changed.3mf")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try await engine.exportProject(project, to: file)
        files.insert(file)
        let objects = try await engine.objects(in: project)
        beds[i].content.items = beds[i].content.items.map { item in
            guard !item.source.content.isEmpty, !stripped.contains(item.key), let index = objects.firstIndex(where: { $0.id == item.id }) else { return item }
            let source = Source(version: nextVersion, file: file, index: index, content: [.settings, .painting, .places])
            nextVersion += 1
            sources[item.key] = source
            return Item(key: item.key, source: source, placement: objects[index].placement, id: item.id)
        }
        beds[i].content.middle = plateBox.center
        beds[i].content.removals = removals
        beds[i].content.filaments = try await engine.selection().filaments.count
        beds[i].content.snapshot = try await engine.snapshot(of: project)
        beds[i].fits = nil
    }

    // MARK: Undo

    private var content: Content {
        let items = models.compactMap { model in sources[model.key].map { Item(key: model.key, source: $0, placement: model.object.placement, id: model.id) } }
        return Content(snapshot: latest, items: items, filaments: selection.filaments.count, removals: removals, stripped: stripped, middle: plateBox.center)
    }

    private var now: State {
        State(beds: beds.enumerated().map { i, bed in .init(id: bed.id, project: bed.project, name: bed.name, settings: bed.settings, calibration: bed.calibration, content: i == shown ? content : bed.content) }, shown: beds[shown].id)
    }

    /// A painting or the settings of a model are one step, and that is not finished.
    private var canStep: Bool { restorings == 0 && !isOpening && !hasTool && objectSettings == nil && !isSlicing }
    var canUndo: Bool { history.canUndo && canStep }
    var canRedo: Bool { history.canRedo && canStep }

    func undo() async { await restore(\.undoStates) { $0.undo(from: $1) } }
    func redo() async { await restore(\.redoStates) { $0.redo(from: $1) } }

    /// Call it after the change, with the state from before.
    private func record(_ before: State) {
        var before = before
        before.after = beds[shown].id
        history.record(before)
    }

    private func restore(_ states: KeyPath<PlateHistory<State>, [State]>, _ step: @escaping (inout PlateHistory<State>, State) -> State?) async {
        guard canStep else { return }
        restorings += 1
        defer { restorings -= 1 }
        await perform { [self] in
            guard let last = history[keyPath: states].last else { return }
            // The way back shows the plate that this changes, and not the one a person happens to look at.
            var current = now
            if let after = last.after, current.beds.contains(where: { $0.id == after }) { current.shown = after }
            current.after = last.shown
            guard let target = step(&history, current) else { return }
            try await go(to: target)
        }
    }

    private func go(to target: State) async throws {
        // A person goes on with the same model, when it is still there.
        let chosen = models.first { $0.id == selected }?.key
        leave()
        let known = Dictionary(uniqueKeysWithValues: beds.map { ($0.id, $0) })
        beds = target.beds.map { old in
            var bed = known[old.id] ?? Bed(id: old.id, project: old.project)
            bed.name = old.name
            bed.settings = old.settings
            bed.calibration = old.calibration
            // The engine gets it when the plate is shown.
            if bed.content != old.content || known[old.id]?.name != old.name || known[old.id]?.settings != old.settings { bed.fits = nil }
            bed.content = old.content
            for item in old.content.items { sources[item.key] = item.source }
            return bed
        }
        try await enter(beds.firstIndex { $0.id == target.shown } ?? 0)
        if let chosen { selected = models.first { $0.key == chosen }?.id }
    }

    /// Adds a file and keeps only the objects that are wanted, by their keys. All have to be from the same plate of the file.
    /// Returns the objects by key.
    @discardableResult
    private func load(_ file: URL, _ wanted: [Int: Source]) async throws -> [Int: ObjectID] {
        var loaded: [Int: ObjectID] = [:]
        let known = Set(try await engine.objects(in: project).map(\.id))
        try await engine.addFile(file, plate: wanted.first?.value.plate, to: project)
        for (index, object) in try await engine.objects(in: project).filter({ !known.contains($0.id) }).enumerated() {
            if let (key, source) = wanted.first(where: { $0.value.index == index }) {
                keys[object.id] = key
                loaded[key] = object.id
                if !source.content.isEmpty {
                    let warnings = try await engine.takeOver(source.content, for: object.id, in: project)
                    if warnings.isEmpty { stripped.remove(key) } else { stripped.insert(key) }
                }
            } else {
                try await engine.removeObject(object.id, from: project)
            }
        }
        return loaded
    }

    /// Deletes the files of models that no step needs any more.
    private func forgetUnused() {
        // A painting, or the settings of a model, can still go back to where they began.
        let items = (history.states + [beforePainting, objectSettings?.before, placingPart?.before, ending].compactMap(\.self)).flatMap(\.items), used = Set(models.map(\.key)).union(items.map(\.key)).union(beds.flatMap(\.content.items).map(\.key))
        sources = sources.filter { used.contains($0.key) }
        keys = keys.filter { used.contains($0.value) }
        let needed = Set(sources.values.map(\.file)).union(items.map(\.source.file)).union(beds.flatMap(\.content.items).map(\.source.file)).union(offeredPlates.map(\.file)).union(openFiles)
        // Each is alone in a folder of ours. Nothing else may ever be deleted here.
        for folder in files.subtracting(needed).map({ $0.deletingLastPathComponent() }) where folder.deletingLastPathComponent().standardizedFileURL.path == modelsFolder.standardizedFileURL.path {
            try? FileManager.default.removeItem(at: folder)
        }
        files = needed
        let plates = Set(beds.map(\.project)).union((history.states + [beforePainting, objectSettings?.before, placingPart?.before, ending].compactMap(\.self)).flatMap(\.beds).map(\.project))
        for project in projects.subtracting(plates) { Task { [engine] in await engine.destroyProject(project) } }
        projects = plates
    }

    /// Keeps models as they are now in a file of ours, after they were painted or changed in another way than placing them. The
    /// next launch, and a copy of them, come from there.
    private func keep(_ ids: ObjectID...) async throws { try await keep(ids) }

    private func keep(_ ids: [ObjectID]) async throws {
        let objects = try await engine.objects(in: project).map(\.id)
        let kept = ids.compactMap { id in keys[id].flatMap { key in objects.firstIndex(of: id).map { (key: key, index: $0) } } }
        guard !kept.isEmpty else { return }
        let folder = modelsFolder.appending(path: UUID().uuidString), file = folder.appending(path: "changed.3mf")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try await engine.exportProject(project, to: file)
        files.insert(file)
        for (key, index) in kept {
            sources[key] = Source(version: nextVersion, file: file, index: index, content: [.settings, .painting, .places])
            nextVersion += 1
            stripped.remove(key)
        }
        try await gather(in: file)
    }

    /// Lets all changed models come from the newest file, which has every one of them. Otherwise each would bring the whole plate
    /// along at the next launch.
    private func gather(in file: URL) async throws {
        for (index, object) in try await engine.objects(in: project).enumerated() {
            guard let key = keys[object.id], let source = sources[key], !source.content.isEmpty, !stripped.contains(key) else { continue }
            sources[key]?.file = file
            sources[key]?.index = index
            sources[key]?.plate = nil
            sources[key]?.content = [.settings, .painting, .places]
        }
    }

    /// Loads models again that have more filaments than the printer from before.
    private func completeStripped() async throws {
        let wanted = models.filter { stripped.contains($0.key) }, chosen = models.first { $0.id == selected }?.key
        guard !wanted.isEmpty else { return }
        for model in wanted {
            guard let source = sources[model.key] else { continue }
            do {
                // The old one goes last, so a file that cannot be read loses nothing.
                guard let id = try await load(source.file, [model.key: source])[model.key] else { continue }
                try await engine.placeObject(id, at: model.object.placement, in: project)
                try await engine.removeObject(model.id, from: project)
                keys[model.id] = nil
            } catch {
                for object in try await engine.objects(in: project) where object.id != model.id && (keys[object.id] == model.key || keys[object.id] == nil) {
                    try await engine.removeObject(object.id, from: project)
                    keys[object.id] = nil
                }
                report(error)
            }
        }
        revision += 1
        try await reloadModels()
        if let chosen { selected = models.first { $0.key == chosen }?.id }
        let lacking = models.filter { stripped.contains($0.key) }.map(\.object.name)
        if !lacking.isEmpty {
            tell(Notice(title: String(localized: "Not Enough Filaments"), text: String(localized: "These models have more filaments than this printer: \(lacking.formatted(.list(type: .and))). They get them back when you choose the other printer again.")))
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
        guard !others.isEmpty, !added.isEmpty else { return }
        // The objects of one file stay together when there is room for all of them.
        let boxes = added.compactMap(\.footprint)
        let group = boxes.dropFirst().reduce(boxes.first) { .init(min: simd_min($0!.min, $1.min), max: simd_max($0!.max, $1.max)) }
        guard added.count > 1, let group, let spot = PlateLayout.freeSpot(size: group.max - group.min, occupied: others.compactMap(\.footprint), plate: plateBox) else {
            // The engine knows the outlines and what the printer needs around them.
            let outside = try await engine.arrange(added.map(\.id), in: project)
            revision += 1
            try await reloadModels()
            tellOutside(outside)
            return
        }
        let shift = spot - group.center
        for model in added {
            var placement = model.object.placement
            placement.position += SIMD3(shift, 0)
            try await engine.placeObject(model.id, at: placement, in: project)
            revision += 1
        }
        try await reloadModels()
    }

    /// Turns models to the side on which they print best, or spreads them over the plate. nil stands for all.
    /// Does nothing while the plate is changing otherwise.
    func run(_ tool: PlateTool, on id: ObjectID? = nil) async {
        guard !isBusy, !models.isEmpty else { return }
        runningTool = tool
        defer { runningTool = nil }
        await perform { [self] in
            let before = now, ids = id.map { [$0] }
            var outside: [ObjectID] = []
            switch tool {
            case .orient: try await engine.orient(ids, in: project)
            case .arrange: outside = try await engine.arrange(ids, in: project)
            case .simplify, .split, .cut: break // have their own ways
            }
            try await reloadModels()
            if now != before {
                revision += 1
                record(before)
            }
            tellOutside(outside)
        }
    }

    private func tellOutside(_ ids: [ObjectID]) {
        let names = models.filter { ids.contains($0.id) }.map(\.object.name)
        guard !names.isEmpty else { return }
        tell(Notice(title: String(localized: "No Room on the Plate"),
                    text: String(localized: "Outside the plate and not printed: \(names.formatted(.list(type: .and))).")))
    }

    /// Another printer can have another plate. The models keep their places around its middle. Those of other plates, and of steps to
    /// undo, follow when they are shown, see `enter`.
    private func moveModels(by shift: SIMD2<Double>) async throws {
        guard shift != .zero, calibration == nil else { return }
        for object in try await engine.objects(in: project) {
            var placement = object.placement
            placement.position += SIMD3(shift, 0)
            try await engine.placeObject(object.id, at: placement, in: project)
        }
        revision += 1
        if let session = placingPart {
            session.start.position += SIMD3(shift, 0)
            session.placement.position += SIMD3(shift, 0)
        }
    }

    func center(_ model: Model) {
        guard let footprint = model.footprint else { return }
        var placement = model.object.placement
        placement.position += SIMD3(plateBox.center - footprint.center, 0)
        place(model.id, at: placement)
    }

    /// A short touch on the plate: selects a model, or answers what a tool asks for. Beside the models the tools do nothing, so
    /// that a person can try again.
    func touch(_ ray: Ray) {
        let hits = models.compactMap { model in model.geometry?.surface(ray, model.transform).map { (model: model, surface: $0) } }
        let hit = hits.min { $0.surface.distance < $1.surface.distance }
        if let measuring {
            // As near as a finger can touch.
            guard let hit else { return }
            measuring.touch(SurfaceHit(triangle: hit.surface.triangle, point: ray.origin + hit.surface.distance * ray.direction), on: hit.model.id, within: Double(hit.surface.distance) * 0.03)
        } else if picksSide {
            guard let hit, hit.model.id == selected else { return }
            picksSide = false
            place(hit.model.id, at: hit.model.object.placement.laid(on: SIMD3<Double>(hit.surface.normal)))
        } else {
            selected = hit?.model.id
        }
    }

    /// Moves, rotates or scales a model. Can be called for every step of a gesture: steps the engine has no time for are
    /// left out. Does nothing while the plate is changing otherwise.
    /// - Parameter continuing: part of the same gesture as the call before, which undo takes back as a whole.
    func place(_ id: ObjectID, at placement: ObjectPlacement, continuing: Bool = false) {
        guard !isBusy, let model = models.first(where: { $0.id == id }), continuing || model.object.placement != placement else { return }
        if !continuing { record(now) }
        wanted[id] = placement
        guard placing == nil else { return }
        placing = enqueue { [self] in
            while let (id, placement) = wanted.popFirst() {
                do {
                    try await engine.placeObject(id, at: placement, in: project)
                    revision += 1
                    for object in try await engine.objects(in: project) {
                        if let i = models.firstIndex(where: { $0.id == object.id }) { models[i].object = object }
                    }
                } catch {
                    report(error)
                }
            }
            placing = nil
            latest = try? await engine.snapshot(of: project)
            await updatePicture()
        }
    }

    func startMeasuring() async {
        guard !isBusy, measuring == nil, let device = Graphics.shared?.device else { return }
        do {
            let session = MeasureSession(try await engine.openMeasuring(in: project), engine: engine, device: device)
            session.failed = { [weak self] in self?.report($0) }
            picksSide = false
            measuring = session
        } catch {
            report(error)
        }
    }

    /// The engine remembers the surface of every model that was touched, which takes memory.
    func stopMeasuring() {
        guard let session = measuring else { return }
        measuring = nil
        Task {
            await session.finish()
            await engine.closeMeasuring(session.id)
        }
    }

    private func updatePicture() async {
        guard let draw = pictures else { return }
        picture = await Task.detached { draw(256, 256)?.cgImage }.value
    }

    /// Draws the models as they stand now, on any thread. nil where Metal is missing.
    private var pictures: (@Sendable (_ width: Int, _ height: Int) -> Picture?)? {
        guard let graphics = Graphics.shared else { return nil }
        let meshes = models.compactMap { model in model.geometry.map { PlacedMesh($0, transform: model.transform) } }
        let renderer = graphics.renderer, queue = graphics.queue
        return { renderer.picture(of: meshes, width: $0, height: $1, queue: queue) }
    }

    /// For G-code and 3MF files: printers and other apps show the plate from it.
    private var pictureSource: PlatePictureSource? {
        guard let graphics = Graphics.shared else { return nil }
        let meshes = Dictionary(uniqueKeysWithValues: models.compactMap { model in model.geometry.map { (model.id, (geometry: $0, matrix: model.meshMatrix)) } })
        let renderer = graphics.renderer, queue = graphics.queue
        return { renderer.picture($0, of: meshes, queue: queue)?.rgba }
    }

    /// The same for a file with all plates. Objects have IDs of their own on each.
    private var allPictures: ProjectPictureSource? {
        guard let graphics = Graphics.shared else { return nil }
        let meshes = Dictionary(uniqueKeysWithValues: beds.enumerated().map { i, bed in
            (bed.project, Dictionary((i == shown ? models : bed.models).compactMap { model in model.geometry.map { (model.id, (geometry: $0, matrix: model.meshMatrix)) } }, uniquingKeysWith: { a, _ in a }))
        })
        let renderer = graphics.renderer, queue = graphics.queue
        return { project, wanted in meshes[project].flatMap { renderer.picture(wanted, of: $0, queue: queue)?.rgba } }
    }

    /// The printer reads the plate only from a 3MF with the G-code in it: all of Bambu Lab, and others with this setting.
    private var needs3MF: Bool {
        let presets = presets[.printer] ?? [], own = presets.first { $0.name == selection.printer }
        let vendor = own?.vendor ?? presets.first { $0.name == own?.parent }?.vendor
        return vendor == "BBL" || hostsNeed3MF
    }

    private var hostsNeed3MF: Bool { settings.presets[.printer]?.values["use_3mf"]?.texts.first == "1" }

    /// Waits until the engine has all placements.
    func finishPlacing() async { await placing?.value }

    // MARK: Project

    /// Writes the plate with its presets as a 3MF project.
    func exportProject() async throws -> URL {
        await settings.finishChanges()
        var result: Result<URL, any Error>?
        await perform { [self] in
            do {
                // A new folder each time: an earlier file may still be on its way to another app.
                let folder = Self.projectFolder.appending(path: UUID().uuidString)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let file = folder.appending(path: projectName)
                // A test print cannot be in a file with other plates.
                let others = calibration == nil ? beds.indices.filter { beds[$0].calibration == nil } : []
                if others.count > 1 {
                    try await completeHidden()
                    for i in others where i != shown { try await bring(i) }
                    try await engine.exportProjects(others.map { beds[$0].project }, to: file, pictures: allPictures)
                } else {
                    try await engine.exportProject(project, to: file, pictures: pictureSource)
                }
                result = .success(file)
            } catch {
                result = .failure(error)
                throw error
            }
        }
        return try result!.get()
    }

    var projectName: String { Self.fileName(((models.first?.object.name ?? "Plate") as NSString).deletingPathExtension + ".3mf") }

    /// Object names can hold anything; a slash would mean a folder.
    nonisolated static func fileName(_ name: String) -> String {
        let clean = name.replacing("/", with: "-").replacing(":", with: "-").trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.hasPrefix(".") ? "Plate" + clean : clean
    }

    // MARK: Slicing

    var isSlicing: Bool { if case .running = slicing { true } else { false } }

    /// Slices every plate that has models and no slice that is up to date, one after the other. Ends with the first one that fails,
    /// which is shown then, and otherwise goes back to the plate from before.
    func sliceAll(finished: @escaping () -> Void = {}) {
        guard canChangeBeds, !slicesAll else { return }
        slicesAll = true
        all = Task {
            defer { slicesAll = false }
            let first = beds[shown].id
            for bed in beds.map(\.id) {
                guard slicesAll else { return }
                await show(bed)
                guard beds[shown].id == bed else { return }
                if models.isEmpty || output != nil && !isOutdated { continue }
                slice()
                await job?.value
                guard output != nil, !isOutdated else { return }
            }
            await show(first)
            finished()
        }
    }

    /// Starts slicing and returns at once. `finished` is called after a slice that worked.
    func slice(finished: @escaping () -> Void = {}) {
        guard !isSlicing else { return }
        slicing = .running(SliceProgress(percent: 0, stage: String(localized: "Starting")))
        // It no longer matches, and its memory is needed now.
        output = nil
        // Short enough for one line on the locked screen.
        let name = models.count == 1 ? models[0].object.name : String(localized: "\(models.count) models")
        let continued = ContinuedWork(title: String(localized: "Slicing"), subtitle: name) { [weak self] in self?.cancelSlicing() }
        self.continued = continued
        job = Task {
            defer { continued.finish(sliceResult) }
            do {
                await settings.finishChanges()
                await finishChanges()
                try Task.checkCancellation()
                // The engine copies the plate when the call reaches it. A change that gets in between makes the result
                // outdated, which is the safe side.
                let sliced = revision, needs3MF = needs3MF, hostsNeed3MF = hostsNeed3MF
                let bed = beds[shown].id
                let result = try await engine.slice(project, pictures: pictureSource) { step in Task { @MainActor in self.show(step) } }
                let folder = Self.exportFolder.appending(path: UUID().uuidString)
                let made = try await Self.prepare(result, revision: sliced, needs3MF: needs3MF, hostsNeed3MF: hostsNeed3MF, in: folder, device: Graphics.shared?.device)
                // The settings of an opened project can have shown another plate meanwhile.
                guard beds[shown].id == bed else {
                    try? FileManager.default.removeItem(at: folder)
                    throw CancellationError()
                }
                output = made
                keepExport(folder)
                slicing = .idle
                finished()
            } catch {
                if error is CancellationError || (error as? EngineError)?.kind == .canceled {
                    slicing = .idle
                } else {
                    slicing = .failed(error as? EngineError ?? EngineError(.internalError, error.localizedDescription))
                }
            }
        }
    }

    /// What to say about the slice that has just ended.
    private var sliceResult: ContinuedWork.Result {
        if case .failed(let error) = slicing { return .failed(error.message.translated) }
        guard let output else { return .stopped }
        // It has worked, but the engine says that this must not be printed.
        return output.blockingWarnings.first.map { .failed($0.text.translated) } ?? .done
    }

    /// Files can be large, so only this and the one before stay: that one may still be on its way to another app.
    private func keepExport(_ folder: URL) {
        exportFolders.append(folder)
        // And those of other plates.
        let used = Set(beds.compactMap { $0.output?.file.deletingLastPathComponent().lastPathComponent })
        for old in exportFolders.dropLast(2) where !used.contains(old.lastPathComponent) {
            try? FileManager.default.removeItem(at: old)
            exportFolders.removeAll { $0 == old }
        }
    }

    /// Steps can arrive late and out of order.
    private func show(_ step: SliceProgress) {
        if case .running(let shown) = slicing, step.percent >= shown.percent {
            slicing = .running(step)
            continued?.update(percent: step.percent, stage: step.stage.translated)
        }
    }

    func cancelSlicing() {
        slicesAll = false
        job?.cancel()
    }

    /// Waits for the running slice, for tests.
    func finishSlicing() async {
        await all?.value
        await job?.value
    }

    /// Writes the G-code and prepares the picture, away from the main thread.
    private nonisolated static func prepare(_ result: any SliceResult, revision: Int, needs3MF: Bool, hostsNeed3MF: Bool, in folder: URL, device: (any MTLDevice)?) async throws -> Output {
        try await Task.detached {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appending(path: fileName(result.summary.filename))
            try result.exportGCode(to: file)
            let preview = try result.preview()
            return Output(result: result, preview: preview, scene: device.flatMap { ToolpathScene(preview: preview, device: $0) }, file: file, revision: revision, needs3MF: needs3MF, hostsNeed3MF: hostsNeed3MF)
        }.value
    }

    /// For what went wrong outside of the workspace.
    func show(_ error: any Error) { report(error) }

    private func report(_ error: any Error) {
        let text = (error as? EngineError)?.message.translated ?? error.localizedDescription
        // Several files can fail before somebody has read about the first one.
        failure = failure.map { $0.contains(text) ? $0 : $0 + "\n\n" + text } ?? text
    }
}

/// Keeps the selected presets between launches.
/// A test print that was made, until a person has entered what it shows. The print takes longer than iOS keeps the app.
struct CalibrationPrint: Codable, Equatable, Identifiable {
    var id = UUID()
    var date = Date()
    let info: CalibrationInfo
}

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

    func loadPrinters() -> [Workspace.PrinterSetup] {
        defaults.data(forKey: "printerSetups").flatMap { try? JSONDecoder().decode([Workspace.PrinterSetup].self, from: $0) } ?? []
    }

    func loadCalibrations() -> [CalibrationPrint] { defaults.data(forKey: "calibrationPrints").flatMap { try? JSONDecoder().decode([CalibrationPrint].self, from: $0) } ?? [] }
    func saveCalibrations(_ prints: [CalibrationPrint]) { defaults.set(try? JSONEncoder().encode(prints), forKey: "calibrationPrints") }

    func savePrinters(_ printers: [Workspace.PrinterSetup]) {
        defaults.set(try? JSONEncoder().encode(printers), forKey: "printerSetups")
    }
}

private extension simd_double4x4 {
    /// For the renderer.
    nonisolated var asFloat: simd_float4x4 {
        simd_float4x4(columns: (SIMD4<Float>(self[0]), SIMD4<Float>(self[1]), SIMD4<Float>(self[2]), SIMD4<Float>(self[3])))
    }
}
