import CSlicerCore
import Foundation

/// `SlicerEngine` on the real core, through slicer_core.h. Only in builds that link SlicerCore.xcframework.
///
/// The core allows one engine at a time, so the app keeps one for as long as it runs.
public actor LiveEngine: SlicerEngine {
    public nonisolated let contractVersion = sc_contract_version()
    public nonisolated let engineVersion = String(cString: sc_engine_version())

    private let thread = CoreThread(name: "Slicer core")
    public nonisolated var unownedExecutor: UnownedSerialExecutor { thread.asUnownedSerialExecutor() }

    private let resources: URL
    private let data: URL
    private let temporary: URL
    private var opened: EngineHandle?
    private var projects: [ProjectID: ProjectHandle] = [:]
    private var nextProjectID: UInt64 = 1
    private var embossFiles = EmbossFiles()
    private var paintings: [PaintingID: PaintingHandle] = [:]
    private var nextPaintingID: UInt64 = 1
    private var measurings: [MeasuringID: MeasuringHandle] = [:]
    private var nextMeasuringID: UInt64 = 1

    /// - Parameters:
    ///   - resources: upstream's resources folder, read-only.
    ///   - data: installed and user presets; created when missing.
    ///   - temporary: sliced files; created when missing.
    public init(resources: URL, data: URL, temporary: URL) {
        self.resources = resources
        self.data = data
        self.temporary = temporary
    }

    /// The engine with the app's own folders and the resources bundled with this framework.
    public init() throws(EngineError) {
        guard let resources = Bundle(for: EngineHandle.self).url(forResource: "EngineResources", withExtension: nil) else {
            throw EngineError(.fileError, "The engine's resources are missing from the app bundle.")
        }
        self.init(resources: resources,
                  data: .applicationSupportDirectory.appending(path: "Engine"),
                  temporary: .temporaryDirectory.appending(path: "Engine"))
    }

    /// Opened on first use, so that reading the presets happens on the core's thread.
    private func engine() throws(EngineError) -> OpaquePointer {
        if let opened { return opened.pointer }
        guard contractVersion == SC_CONTRACT_VERSION else {
            throw EngineError(.internalError, "The core has contract version \(contractVersion), the app needs \(SC_CONTRACT_VERSION).")
        }
        let handle = try EngineHandle(resources: resources, data: data, temporary: temporary)
        opened = handle
        return handle.pointer
    }

    // MARK: Presets

    public func vendors() throws(EngineError) -> [Vendor] {
        let engine = try engine()
        return try decode([Vendor].self, "sc_vendors_json") { sc_vendors_json(engine, $0, $1) }
    }

    public func installVendor(id: String) throws(EngineError) {
        let engine = try engine()
        try check { sc_vendor_install(engine, id, $0) }
    }

    public func presets(_ kind: PresetKind) throws(EngineError) -> [Preset] {
        let engine = try engine()
        return try decode([Preset].self, "sc_presets_json") { sc_presets_json(engine, kind.cValue, $0, $1) }
    }

    public func selectPreset(_ kind: PresetKind, slot: Int, name: String) throws(EngineError) {
        let engine = try engine(), slot = try cSlot(slot)
        try check { sc_preset_select(engine, kind.cValue, slot, name, $0) }
    }

    public func removeFilament(slot: Int) throws(EngineError) {
        let engine = try engine(), slot = try cSlot(slot)
        try check { sc_filament_remove(engine, slot, $0) }
    }

    public func selection() throws(EngineError) -> PresetSelection {
        let engine = try engine()
        return try decode(PresetSelection.self, "sc_selection_json") { sc_selection_json(engine, $0, $1) }
    }

    public func plate() throws(EngineError) -> BuildPlate {
        let engine = try engine()
        return try decode(BuildPlate.self, "sc_plate_json") { sc_plate_json(engine, $0, $1) }
    }

    public func selectPlateType(_ id: PlateType.ID) throws(EngineError) {
        let engine = try engine()
        try check { sc_plate_type_select(engine, id, $0) }
    }

    private func cSlot(_ slot: Int) throws(EngineError) -> Int32 {
        guard let slot = Int32(exactly: slot) else {
            throw EngineError(.invalidArgument, "Slot \(slot) does not exist.")
        }
        return slot
    }

    // MARK: Settings

    public func settingDefinitions() throws(EngineError) -> [SettingDefinition] {
        let engine = try engine()
        return try decode([SettingDefinition].self, "sc_setting_definitions_json") { sc_setting_definitions_json(engine, $0, $1) }
    }

    public func settings(_ kind: PresetKind, slot: Int) throws(EngineError) -> PresetSettings {
        let engine = try engine(), slot = try cSlot(slot)
        return try decode(PresetSettings.self, "sc_settings_json") { sc_settings_json(engine, kind.cValue, slot, $0, $1) }
    }

    public func presetSettings(_ kind: PresetKind, name: String) throws(EngineError) -> PresetSettings {
        let engine = try engine()
        return try decode(PresetSettings.self, "sc_preset_settings_json") { sc_preset_settings_json(engine, kind.cValue, name, $0, $1) }
    }

    public func settingRules(_ kind: PresetKind, slot: Int) throws(EngineError) -> [SettingRule] {
        let engine = try engine(), slot = try cSlot(slot)
        return try decode([SettingRule].self, "sc_setting_rules_json") { sc_setting_rules_json(engine, kind.cValue, slot, $0, $1) }
    }

    public func changeSetting(_ key: String, to value: SettingValue, in kind: PresetKind, slot: Int) throws(EngineError) {
        let engine = try engine(), slot = try cSlot(slot)
        let json = ContractJSON.encode(value)
        try check { sc_setting_set(engine, kind.cValue, slot, key, json, $0) }
    }

    public func resetSetting(_ key: String?, in kind: PresetKind, slot: Int) throws(EngineError) {
        let engine = try engine(), slot = try cSlot(slot)
        try check { sc_setting_reset(engine, kind.cValue, slot, key, $0) }
    }

    // MARK: Presets of the user

    public func checkPresetName(_ name: String, for kind: PresetKind, slot: Int) throws(EngineError) -> PresetNameCheck {
        let engine = try engine(), slot = try cSlot(slot)
        return try decode(PresetNameCheck.self, "sc_preset_name_json") { sc_preset_name_json(engine, kind.cValue, slot, name, $0, $1) }
    }

    public func savePreset(_ kind: PresetKind, slot: Int, as name: String, replacing: Bool) throws(EngineError) {
        let engine = try engine(), slot = try cSlot(slot)
        try check { sc_preset_save(engine, kind.cValue, slot, name, replacing, $0) }
    }

    public func deletePreset(_ kind: PresetKind, name: String) throws(EngineError) {
        let engine = try engine()
        try check { sc_preset_delete(engine, kind.cValue, name, $0) }
    }

    // MARK: Files with presets of the user

    public func exportPresets(_ presets: PresetNames, to url: URL) throws(EngineError) -> PresetNames {
        let engine = try engine(), names = ContractJSON.encode(presets)
        return try decode(PresetNames.self, "sc_presets_export") {
            sc_presets_export(engine, names, url.path(percentEncoded: false), $0, $1)
        }
    }

    public func presetsInFile(_ url: URL) throws(EngineError) -> [FilePreset] {
        let engine = try engine()
        return try decode(FilePresets.self, "sc_presets_file_json") {
            sc_presets_file_json(engine, url.path(percentEncoded: false), $0, $1)
        }.presets
    }

    public func importPresets(_ url: URL, replacing: PresetNames) throws(EngineError) -> [FilePreset] {
        let engine = try engine(), names = ContractJSON.encode(replacing)
        return try decode(FilePresets.self, "sc_presets_import") {
            sc_presets_import(engine, url.path(percentEncoded: false), names, $0, $1)
        }.presets
    }

    // MARK: Settings of a 3MF project

    public func fileSettings(_ url: URL) throws(EngineError) -> FileSettings? {
        let engine = try engine()
        return try decode(FileSettings?.self, "sc_file_settings_json") {
            sc_file_settings_json(engine, url.path(percentEncoded: false), $0, $1)
        }
    }

    public func applyFileSettings(_ url: URL) throws(EngineError) -> AppliedFileSettings {
        let engine = try engine()
        return try decode(AppliedFileSettings.self, "sc_file_settings_apply") {
            sc_file_settings_apply(engine, url.path(percentEncoded: false), $0, $1)
        }
    }

    // MARK: Projects

    public func createProject() throws(EngineError) -> ProjectID {
        let engine = try engine()
        var pointer: OpaquePointer?
        try check { sc_project_create(engine, &pointer, $0) }
        return keep(pointer!)
    }

    private func keep(_ project: OpaquePointer) -> ProjectID {
        let id = ProjectID(rawValue: nextProjectID)
        nextProjectID += 1
        projects[id] = ProjectHandle(project, engine: opened!)
        return id
    }

    public func destroyProject(_ project: ProjectID) {
        projects[project] = nil
    }

    public func filePlates(_ url: URL) throws(EngineError) -> [FilePlate] {
        try decode([FilePlate].self, "sc_file_plates_json") { sc_file_plates_json(url.path(percentEncoded: false), $0, $1) }
    }

    public func addFile(_ url: URL, plate: Int?, to project: ProjectID) throws(EngineError) {
        let project = try handle(project)
        // The core takes 0 for everything in the file.
        guard plate != 0, let number = Int32(exactly: plate ?? 0) else {
            throw EngineError(.invalidArgument, "The file has no plate \(plate ?? 0).")
        }
        try check { sc_project_add_file(project.pointer, url.path(percentEncoded: false), number, $0) }
    }

    public func takeOver(_ content: FileContent, for object: ObjectID, in project: ProjectID) throws(EngineError) -> [AppliedFileSettings.Warning] {
        let project = try handle(project)
        return try decode(TakenOver.self, "sc_project_object_take_over") {
            sc_project_object_take_over(project.pointer, object, content.rawValue, $0, $1)
        }.warnings
    }

    public func objects(in project: ProjectID) throws(EngineError) -> [ModelObject] {
        let project = try handle(project)
        return try decode([ModelObject].self, "sc_project_objects_json") {
            sc_project_objects_json(project.pointer, $0, $1)
        }
    }

    public func placeObject(_ object: ObjectID, at placement: ObjectPlacement, in project: ProjectID) throws(EngineError) {
        let project = try handle(project)
        var placement = sc_placement(placement)
        try check { sc_project_object_place(project.pointer, object, &placement, $0) }
    }

    public func removeObject(_ object: ObjectID, from project: ProjectID) throws(EngineError) {
        let project = try handle(project)
        try check { sc_project_remove_object(project.pointer, object, $0) }
    }

    public func snapshot(of project: ProjectID) throws(EngineError) -> any ProjectSnapshot {
        let project = try handle(project)
        var pointer: OpaquePointer?
        try check { sc_project_snapshot_take(project.pointer, &pointer, $0) }
        return SnapshotHandle(pointer!)
    }

    public func restore(_ snapshot: any ProjectSnapshot, in project: ProjectID) throws(EngineError) {
        let project = try handle(project)
        guard let snapshot = snapshot as? SnapshotHandle else {
            throw EngineError(.invalidArgument, "The snapshot is from another engine.")
        }
        try check { sc_project_snapshot_restore(project.pointer, snapshot.pointer, $0) }
    }

    public func orient(_ objects: [ObjectID]?, in project: ProjectID) throws(EngineError) {
        let project = try handle(project)
        if let objects, objects.isEmpty { return } // the core takes no IDs for all objects
        try check { sc_project_orient(project.pointer, objects, objects?.count ?? 0, $0) }
    }

    public func arrange(_ objects: [ObjectID]?, in project: ProjectID, options: ArrangeOptions) throws(EngineError) -> [ObjectID] {
        let project = try handle(project)
        if let objects, objects.isEmpty { return [] }
        var options = sc_arrange_options(spacing: options.spacing, allow_rotate: options.allowRotation)
        return try decode(ArrangeResult.self, "sc_project_arrange") {
            sc_project_arrange(project.pointer, objects, objects?.count ?? 0, &options, $0, $1)
        }.outside
    }

    public func splitIntoObjects(_ object: ObjectID, in project: ProjectID) throws(EngineError) -> SplitResult {
        let project = try handle(project)
        return try decode(SplitResult.self, "sc_project_split_to_objects") {
            sc_project_split_to_objects(project.pointer, object, $0, $1)
        }
    }

    public func splitIntoParts(_ object: ObjectID, in project: ProjectID) throws(EngineError) -> Int? {
        let project = try handle(project)
        var count = 0
        try check { sc_project_split_to_parts(project.pointer, object, &count, $0) }
        return count == 0 ? nil : count
    }

    public func checkCut(_ object: ObjectID, with cut: ObjectCut, in project: ProjectID) throws(EngineError) -> CutCheck {
        let project = try handle(project)
        return try decode(CutCheck.self, "sc_project_cut_check_json") { json, error in
            cut.withCore { sc_project_cut_check_json(project.pointer, object, $0, json, error) }
        }
    }

    public func cut(_ object: ObjectID, with cut: ObjectCut, in project: ProjectID) throws(EngineError) -> CutResult? {
        let project = try handle(project)
        return try decode(CutResult?.self, "sc_project_cut") { json, error in
            cut.withCore { sc_project_cut(project.pointer, object, $0, json, error) }
        }
    }

    public func simplify(_ object: ObjectID, in project: ProjectID, to limit: SimplifyLimit) throws(EngineError) -> Int {
        let project = try handle(project)
        var triangles = 0
        try check { sc_project_simplify(project.pointer, object, limit.maxError, limit.keep, &triangles, $0) }
        return triangles
    }

    public func mesh(of object: ObjectID, part: PartID?, in project: ProjectID) throws(EngineError) -> ObjectMesh {
        let project = try handle(project)
        return try copyMesh { mesh, error in
            if let part { return sc_project_part_mesh(project.pointer, object, part, mesh, error) }
            return sc_project_object_mesh(project.pointer, object, mesh, error)
        }
    }

    private func copyMesh(_ call: (UnsafeMutablePointer<sc_mesh>, UnsafeMutablePointer<sc_error>) -> sc_status) throws(EngineError) -> ObjectMesh {
        var mesh = sc_mesh()
        try check { call(&mesh, $0) }
        defer { sc_mesh_clear(&mesh) }
        return ObjectMesh(mesh)
    }

    // MARK: Parts of an object

    public func defaultSize(of shape: PartShape, in project: ProjectID) throws(EngineError) -> [Double] {
        let project = try handle(project)
        var size = [Double](repeating: 0, count: 3)
        try check { sc_project_shape_size(project.pointer, shape.cValue, &size, $0) }
        return Array(size.prefix(shape.dimensions.count))
    }

    public func addShape(_ shape: PartShape, size: [Double]?, as type: ModelPart.PartType, to object: ObjectID, in project: ProjectID)
        throws(EngineError) -> PartID {
        let project = try handle(project), type = try type.known()
        // The core reads as many numbers as the shape has.
        if let size { try shape.checkCount(of: size) }
        var part: PartID = 0
        try check { sc_project_part_add_shape(project.pointer, object, type, shape.cValue, size, &part, $0) }
        return part
    }

    public func addPart(_ url: URL, as type: ModelPart.PartType, to object: ObjectID, in project: ProjectID) throws(EngineError) -> PartID {
        let project = try handle(project), type = try type.known()
        var part: PartID = 0
        try check { sc_project_part_add_file(project.pointer, object, type, url.path(percentEncoded: false), &part, $0) }
        return part
    }

    public func placePart(_ part: PartID, of object: ObjectID, at placement: ObjectPlacement, in project: ProjectID) throws(EngineError) {
        let project = try handle(project)
        var placement = sc_placement(placement)
        try check { sc_project_part_place(project.pointer, object, part, &placement, $0) }
    }

    public func changeType(of part: PartID, to type: ModelPart.PartType, of object: ObjectID, in project: ProjectID) throws(EngineError) {
        let project = try handle(project), type = try type.known()
        try check { sc_project_part_set_type(project.pointer, object, part, type, $0) }
    }

    public func removePart(_ part: PartID, of object: ObjectID, in project: ProjectID) throws(EngineError) {
        let project = try handle(project)
        try check { sc_project_part_remove(project.pointer, object, part, $0) }
    }

    public func rename(_ object: ObjectID, part: PartID?, to name: String, in project: ProjectID) throws(EngineError) {
        let project = try handle(project)
        try check { sc_project_rename(project.pointer, object, part ?? 0, name, $0) }
    }

    // MARK: Ranges of layers

    public func addLayerRange(from: Double, to: Double, of object: ObjectID, in project: ProjectID) throws(EngineError) -> LayerRange.ID {
        let project = try handle(project)
        var range: LayerRange.ID = 0
        try check { sc_project_layer_range_add(project.pointer, object, from, to, &range, $0) }
        return range
    }

    public func addLayerRange(after range: LayerRange.ID, of object: ObjectID, in project: ProjectID) throws(EngineError) -> LayerRange.ID? {
        let project = try handle(project)
        var added: LayerRange.ID = 0
        try check { sc_project_layer_range_add_after(project.pointer, object, range, &added, $0) }
        return added == 0 ? nil : added
    }

    public func moveLayerRange(_ range: LayerRange.ID, from: Double, to: Double, of object: ObjectID, in project: ProjectID) throws(EngineError) {
        let project = try handle(project)
        try check { sc_project_layer_range_move(project.pointer, object, range, from, to, $0) }
    }

    public func removeLayerRange(_ range: LayerRange.ID, of object: ObjectID, in project: ProjectID) throws(EngineError) {
        let project = try handle(project)
        try check { sc_project_layer_range_remove(project.pointer, object, range, $0) }
    }

    // MARK: Text and drawings

    public func openFont(_ url: URL, number: Int) throws(EngineError) -> FontID {
        var pointer: OpaquePointer?
        try check { sc_font_open(url.path(percentEncoded: false), Int32(exactly: number) ?? -1, &pointer, $0) }
        return embossFiles.add(FontHandle(pointer!))
    }

    public func info(of font: FontID, for text: String) throws(EngineError) -> FontInfo {
        let font = try embossFiles.handle(font), words = try EmbossText(text).checkedWords()
        return try decode(FontInfo.self, "sc_font_json") { sc_font_json(font.pointer, words, $0, $1) }
    }

    public func closeFont(_ font: FontID) { embossFiles.close(font) }

    public func openDrawing(_ url: URL) throws(EngineError) -> DrawingID {
        var pointer: OpaquePointer?
        try check { sc_drawing_open(url.path(percentEncoded: false), &pointer, $0) }
        return embossFiles.add(DrawingHandle(pointer!))
    }

    public func openDrawing(of part: PartID, of object: ObjectID, in project: ProjectID) throws(EngineError) -> DrawingID {
        let project = try handle(project)
        var pointer: OpaquePointer?
        try check { sc_project_part_drawing(project.pointer, object, part, &pointer, $0) }
        return embossFiles.add(DrawingHandle(pointer!))
    }

    public func info(of drawing: DrawingID) throws(EngineError) -> DrawingInfo {
        let drawing = try embossFiles.handle(drawing)
        return try decode(DrawingInfo.self, "sc_drawing_json") { sc_drawing_json(drawing.pointer, $0, $1) }
    }

    public func closeDrawing(_ drawing: DrawingID) { embossFiles.close(drawing) }

    public func previewEmboss(_ emboss: Emboss?, on target: EmbossTarget, in project: ProjectID) throws(EngineError) -> ObjectMesh {
        let project = try handle(project)
        var mesh = sc_mesh()
        defer { sc_mesh_clear(&mesh) }
        try embossFiles.lend(emboss, on: target) { sc_project_emboss_preview(project.pointer, $0, $1, $2, &mesh, $3) }
        return ObjectMesh(mesh)
    }

    public func emboss(_ emboss: Emboss?, on target: EmbossTarget, in project: ProjectID) throws(EngineError) -> (object: ObjectID, part: PartID) {
        let project = try handle(project)
        var object: ObjectID = 0, part: PartID = 0
        try embossFiles.lend(emboss, on: target) { sc_project_emboss(project.pointer, $0, $1, $2, &object, &part, $3) }
        return (object, part)
    }

    public func embossed(_ part: PartID, of object: ObjectID, in project: ProjectID) throws(EngineError) -> EmbossedPart? {
        let project = try handle(project)
        return try decode(EmbossedPart?.self, "sc_project_part_emboss_json") { sc_project_part_emboss_json(project.pointer, object, part, $0, $1) }
    }

    // MARK: Painting

    public func openPainting(_ kind: PaintKind, of object: ObjectID, in project: ProjectID) throws(EngineError) -> PaintingID {
        let project = try handle(project)
        var pointer: OpaquePointer?
        try check { sc_painting_open(project.pointer, object, kind.cValue, &pointer, $0) }
        let id = PaintingID(rawValue: nextPaintingID)
        nextPaintingID += 1
        paintings[id] = PaintingHandle(pointer!, project: project)
        return id
    }

    public func closePainting(_ painting: PaintingID) {
        paintings[painting] = nil
    }

    public func paint(_ hits: [SurfaceHit], with brush: PaintBrush, in painting: PaintingID) throws(EngineError) {
        let painting = try handle(painting)
        // A number that does not fit is not one the core can know.
        var brush = sc_brush(brush, value: Int32(exactly: brush.value) ?? -1)
        let hits = hits.map { sc_surface_hit($0) }
        try check { sc_painting_stroke(painting.pointer, &brush, hits, hits.count, $0) }
    }

    public func clearPainting(_ painting: PaintingID) throws(EngineError) {
        let painting = try handle(painting)
        try check { sc_painting_clear(painting.pointer, $0) }
    }

    public func paintedMesh(_ value: Int, in painting: PaintingID) throws(EngineError) -> ObjectMesh {
        let painting = try handle(painting), value = Int32(exactly: value) ?? -1
        return try copyMesh { sc_painting_mesh(painting.pointer, value, $0, $1) }
    }

    public func applyPainting(_ painting: PaintingID) throws(EngineError) -> Bool {
        let painting = try handle(painting)
        var changed = false
        try check { sc_painting_apply(painting.pointer, &changed, $0) }
        return changed
    }

    private func handle(_ painting: PaintingID) throws(EngineError) -> PaintingHandle {
        guard let handle = paintings[painting] else {
            throw EngineError(.invalidArgument, "This painting is not open.")
        }
        return handle
    }

    // MARK: Measuring

    public func openMeasuring(in project: ProjectID) throws(EngineError) -> MeasuringID {
        let project = try handle(project)
        var pointer: OpaquePointer?
        try check { sc_measuring_open(project.pointer, &pointer, $0) }
        let id = MeasuringID(rawValue: nextMeasuringID)
        nextMeasuringID += 1
        measurings[id] = MeasuringHandle(pointer!, project: project)
        return id
    }

    public func closeMeasuring(_ measuring: MeasuringID) {
        measurings[measuring] = nil
    }

    public func findFeature(at hit: SurfaceHit, within distance: Double, on object: ObjectID, in measuring: MeasuringID) throws(EngineError) -> MeasuredFeature {
        let measuring = try handle(measuring)
        var hit = sc_surface_hit(hit)
        return try decode(MeasuredFeature.self, "sc_measuring_find_json") { sc_measuring_find_json(measuring.pointer, object, &hit, distance, $0, $1) }
    }

    public func addPoint(_ point: SIMD3<Double>, in measuring: MeasuringID) throws(EngineError) -> MeasuredFeature {
        let measuring = try handle(measuring)
        return try decode(MeasuredFeature.self, "sc_measuring_point_json") { sc_measuring_point_json(measuring.pointer, [point.x, point.y, point.z], $0, $1) }
    }

    public func surface(of feature: MeasuredFeature.ID, in measuring: MeasuringID) throws(EngineError) -> ObjectMesh {
        let measuring = try handle(measuring)
        return try copyMesh { sc_measuring_surface(measuring.pointer, feature, $0, $1) }
    }

    public func measure(from first: MeasuredFeature.ID, to second: MeasuredFeature.ID, in measuring: MeasuringID) throws(EngineError) -> MeasuringResult {
        let measuring = try handle(measuring)
        return try decode(MeasuringResult.self, "sc_measuring_result_json") { sc_measuring_result_json(measuring.pointer, first, second, $0, $1) }
    }

    private func handle(_ measuring: MeasuringID) throws(EngineError) -> MeasuringHandle {
        guard let handle = measurings[measuring] else {
            throw EngineError(.invalidArgument, "This measuring is not open.")
        }
        return handle
    }

    public func exportProject(_ project: ProjectID, to url: URL, pictures: PlatePictureSource?) throws(EngineError) {
        let project = try handle(project)
        try check { error in
            withPictures(pictures) { sc_project_export_3mf(project.pointer, url.path(percentEncoded: false), $0, error) }
        }
    }

    // MARK: Plates

    public func moveObject(_ object: ObjectID, from project: ProjectID, to target: ProjectID) throws(EngineError) -> ObjectID {
        let project = try handle(project), target = try handle(target)
        var id: ObjectID = 0
        try check { sc_project_object_move(project.pointer, object, target.pointer, &id, $0) }
        return id
    }

    public func copyObject(_ object: ObjectID, from project: ProjectID, to target: ProjectID) throws(EngineError) -> ObjectID {
        let project = try handle(project), target = try handle(target)
        var id: ObjectID = 0
        try check { sc_project_object_copy(project.pointer, object, target.pointer, &id, $0) }
        return id
    }

    public func plateName(of project: ProjectID) throws(EngineError) -> String {
        let project = try handle(project)
        var name: UnsafeMutablePointer<CChar>?
        defer { sc_string_free(name) }
        try check { sc_project_name(project.pointer, &name, $0) }
        return String(cString: name!)
    }

    public func setPlateName(_ name: String, of project: ProjectID) throws(EngineError) {
        let project = try handle(project)
        // The core would end the name there.
        guard !name.utf8.contains(0) else { throw EngineError(.validationError, "The name of a plate cannot have control characters.") }
        try check { sc_project_name_set(project.pointer, name, $0) }
    }

    // The core takes 0 as the ID of the plate. No object has it.

    public func plateSettings(of project: ProjectID) throws(EngineError) -> ObjectSettings {
        try settings(of: 0, part: nil, in: project)
    }

    public func changePlateSetting(_ key: String, to value: SettingValue, of project: ProjectID) throws(EngineError) {
        try changeSetting(key, to: value, of: 0, part: nil, in: project)
    }

    public func resetPlateSetting(_ key: String?, of project: ProjectID) throws(EngineError) {
        try resetSetting(key, of: 0, part: nil, in: project)
    }

    public func plateSettingRules(of project: ProjectID) throws(EngineError) -> [SettingRule] {
        try settingRules(of: 0, part: nil, in: project)
    }

    public func layerActions(of project: ProjectID) throws(EngineError) -> [LayerAction] {
        let project = try handle(project)
        return try decode([LayerAction].self, "sc_project_layer_actions_json") { sc_project_layer_actions_json(project.pointer, $0, $1) }
    }

    public func removeLayerAction(at index: Int, of project: ProjectID) throws(EngineError) {
        let project = try handle(project), index = Int32(exactly: index) ?? -1 // no list is that long
        try check { sc_project_layer_action_remove(project.pointer, index, $0) }
    }

    public func takeOverPlate(_ number: Int, of url: URL, in project: ProjectID) throws(EngineError) -> [AppliedFileSettings.Warning] {
        let project = try handle(project), number = Int32(exactly: number) ?? 0 // no plate has this number
        return try decode(TakenOver.self, "sc_project_plate_take_over") {
            sc_project_plate_take_over(project.pointer, url.path(percentEncoded: false), number, $0, $1)
        }.warnings
    }

    public func exportProjects(_ projects: [ProjectID], to url: URL, pictures: ProjectPictureSource?) throws(EngineError) {
        var handles: [ProjectHandle] = []
        for project in projects { handles.append(try handle(project)) }
        let pointers = handles.map { Optional($0.pointer) }
        let sources: [PlatePictureSource]? = pictures.map { source in projects.map { project in { picture in source(project, picture) } } }
        try check { error in
            withExtendedLifetime(handles) {
                withPictures(sources) { sc_projects_export_3mf(pointers, pointers.count, url.path(percentEncoded: false), $0, error) }
            }
        }
    }

    // MARK: Calibrations

    public func calibrations() throws(EngineError) -> [Calibration] {
        let engine = try engine()
        return try decode([Calibration].self, "sc_calibrations_json") { sc_calibrations_json(engine, $0, $1) }
    }

    public func checkCalibration(_ kind: Calibration.Kind, values: CalibrationValues) throws(EngineError) -> CalibrationCheck {
        let engine = try engine(), values = ContractJSON.encode(values)
        return try decode(CalibrationCheck.self, "sc_calibration_check_json") { sc_calibration_check_json(engine, kind.rawValue, values, $0, $1) }
    }

    public func createCalibration(_ kind: Calibration.Kind, values: CalibrationValues) throws(EngineError) -> ProjectID {
        let engine = try engine(), values = ContractJSON.encode(values)
        var pointer: OpaquePointer?
        try check { sc_calibration_create(engine, kind.rawValue, values, &pointer, $0) }
        return keep(pointer!)
    }

    public func calibration(of project: ProjectID) throws(EngineError) -> CalibrationInfo? {
        let project = try handle(project)
        return try decode(CalibrationInfo?.self, "sc_project_calibration_json") { sc_project_calibration_json(project.pointer, $0, $1) }
    }

    public func calibrationResult(_ calibration: CalibrationInfo, reading: CalibrationValues) throws(EngineError) -> [CalibrationResult] {
        let engine = try engine(), calibration = try ContractJSON.encode(calibration), reading = ContractJSON.encode(reading)
        return try decode([CalibrationResult].self, "sc_calibration_result_json") { sc_calibration_result_json(engine, calibration, reading, $0, $1) }
    }

    // MARK: Settings of objects, parts and ranges of layers

    // The core takes 0 for the object itself. No part or range has this ID.

    public func settings(of object: ObjectID, part: PartID?, in project: ProjectID) throws(EngineError) -> ObjectSettings {
        let project = try handle(project)
        return try decode(ObjectSettings.self, "sc_project_settings_json") {
            sc_project_settings_json(project.pointer, object, part ?? 0, $0, $1)
        }
    }

    public func changeSetting(_ key: String, to value: SettingValue, of object: ObjectID, part: PartID?, in project: ProjectID) throws(EngineError) {
        let project = try handle(project), json = ContractJSON.encode(value)
        try check { sc_project_setting_set(project.pointer, object, part ?? 0, key, json, $0) }
    }

    public func resetSetting(_ key: String?, of object: ObjectID, part: PartID?, in project: ProjectID) throws(EngineError) {
        let project = try handle(project)
        try check { sc_project_setting_reset(project.pointer, object, part ?? 0, key, $0) }
    }

    public func settingRules(of object: ObjectID, part: PartID?, in project: ProjectID) throws(EngineError) -> [SettingRule] {
        let project = try handle(project)
        return try decode([SettingRule].self, "sc_project_setting_rules_json") {
            sc_project_setting_rules_json(project.pointer, object, part ?? 0, $0, $1)
        }
    }

    public func selectFilament(_ slot: Int?, for object: ObjectID, part: PartID?, in project: ProjectID) throws(EngineError) {
        let project = try handle(project)
        // The core takes -1 for the filament of the object.
        guard slot != -1, let number = Int32(exactly: slot ?? -1) else {
            throw EngineError(.invalidArgument, "Slot \(slot ?? -1) does not exist.")
        }
        try check { sc_project_filament_set(project.pointer, object, part ?? 0, number, $0) }
    }

    private func handle(_ project: ProjectID) throws(EngineError) -> ProjectHandle {
        guard let handle = projects[project] else {
            throw EngineError(.invalidArgument, "The project does not exist.")
        }
        return handle
    }

    // MARK: Slicing

    public func slice(_ project: ProjectID, pictures: PlatePictureSource?, progress: @escaping @Sendable (SliceProgress) -> Void)
        async throws(EngineError) -> any SliceResult {
        let project = try handle(project)
        let observer = SliceObserver(progress)
        // The core holds the observer until it calls `finished`.
        let context = Unmanaged.passRetained(observer)
        var callbacks = sc_job_callbacks(
            context: context.toOpaque(),
            progress: { context, percent, stage in
                let observer = Unmanaged<SliceObserver>.fromOpaque(context!).takeUnretainedValue()
                observer.progress(SliceProgress(percent: Int(percent), stage: stage.map { String(cString: $0) } ?? ""))
            },
            finished: { context, _, _ in
                Unmanaged<SliceObserver>.fromOpaque(context!).takeRetainedValue().finish()
            })
        var pointer: OpaquePointer?
        do {
            try check { error in
                withPictures(pictures) { sc_slice_start(project.pointer, &callbacks, $0, &pointer, error) }
            }
        } catch {
            context.release() // `finished` is not called when the start fails
            throw error
        }

        let job = JobHandle(pointer!)
        defer { job.destroy() }
        await withTaskCancellationHandler {
            await observer.waitUntilFinished()
        } onCancel: {
            job.cancel()
        }

        var result: OpaquePointer?
        try check { sc_job_take_result(pointer, &result, $0) }
        return try LiveSliceResult(result!, engine: project.engine)
    }
}

/// Hears from a running job on the core's threads and lets the engine wait for its end.
private final class SliceObserver: @unchecked Sendable {
    let progress: @Sendable (SliceProgress) -> Void
    private let lock = NSLock()
    private var isFinished = false
    private var waiter: CheckedContinuation<Void, Never>?

    init(_ progress: @escaping @Sendable (SliceProgress) -> Void) {
        self.progress = progress
    }

    func finish() {
        let waiter = lock.withLock {
            isFinished = true
            return self.waiter
        }
        waiter?.resume()
    }

    func waitUntilFinished() async {
        await withCheckedContinuation { continuation in
            let isFinished = lock.withLock {
                if !self.isFinished { waiter = continuation }
                return self.isFinished
            }
            if isFinished { continuation.resume() }
        }
    }
}
