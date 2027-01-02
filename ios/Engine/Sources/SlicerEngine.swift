import CSlicerCore
import Foundation

/// The app's view of the slicing core. Each method maps to one or a few functions of slicer_core.h.
///
/// Implementations are actors, which serialises calls the way the contract requires. `LiveEngine` (after task
/// C0.3) calls the C contract; `MockEngine` implements the same behaviour in Swift so the app lane never waits for
/// the core.
public protocol SlicerEngine: Actor {
    /// The contract version the engine implements. Must equal `SC_CONTRACT_VERSION`.
    nonisolated var contractVersion: Int32 { get }
    /// For example "2.5.5".
    nonisolated var engineVersion: String { get }

    // Presets
    func vendors() throws(EngineError) -> [Vendor]
    func installVendor(id: String) throws(EngineError)
    func presets(_ kind: PresetKind) throws(EngineError) -> [Preset]
    /// `slot` is the filament slot, starting at 0; use 0 for printers and processes. Choosing a printer can replace
    /// the filament or process, so read `selection()` again afterwards.
    func selectPreset(_ kind: PresetKind, slot: Int, name: String) throws(EngineError)
    /// The later slots move up. A printer needs at least one slot, or one for each of its tools.
    func removeFilament(slot: Int) throws(EngineError)
    func selection() throws(EngineError) -> PresetSelection
    func plate() throws(EngineError) -> BuildPlate
    /// Chooses one of `plate().types` for the next slices. Until the app ends, each printer keeps its choice.
    ///
    /// Not every filament fits every type. Slicing tells: it throws `.validationError` on a printer of Bambu Lab, and
    /// the summary has a warning on others.
    func selectPlateType(_ id: PlateType.ID) throws(EngineError)

    // Settings
    /// Every setting a person can edit. Does not change while the app runs.
    func settingDefinitions() throws(EngineError) -> [SettingDefinition]
    /// The settings of a selected preset. `slot` as in `selectPreset`.
    func settings(_ kind: PresetKind, slot: Int) throws(EngineError) -> PresetSettings
    /// Changes a setting for the next slices and leaves the preset as it is. Filament slots with the same preset share
    /// the change, and it is lost when the preset is no longer selected and when the app ends, unless `savePreset` saves it.
    /// A value the engine cannot use fails with `.validationError` and a message for the user; the old value stays.
    func changeSetting(_ key: String, to value: SettingValue, in kind: PresetKind, slot: Int) throws(EngineError)
    /// Goes back to the value stored in the preset, for all settings when `key` is nil.
    func resetSetting(_ key: String?, in kind: PresetKind, slot: Int) throws(EngineError)

    // Presets of the user
    /// Whether `savePreset` takes this name for a selected preset. Changes nothing, and is fast enough to ask while the user
    /// types. `slot` as in `selectPreset`.
    func checkPresetName(_ name: String, for kind: PresetKind, slot: Int) throws(EngineError) -> PresetNameCheck
    /// Saves a selected preset with its changed settings. With its own name they go into the preset itself, which must be one of
    /// the user. With another name they go into a new one, which is selected in every slot that had the old one. The old one has
    /// its stored values again. Read `presets`, `selection()` and the settings again.
    ///
    /// Fails with `.validationError` when `checkPresetName` has a problem with the name, with `.presetError` when another preset
    /// has it and `replacing` is false, and with `.fileError` when it cannot be written. Nothing has changed then.
    func savePreset(_ kind: PresetKind, slot: Int, as name: String, replacing: Bool) throws(EngineError)
    /// Deletes a preset of the user for good, with those in `Preset.attached`, so ask first. Where it was selected, its parent is
    /// selected instead. Read `presets`, `selection()` and the settings again. Fails with `.presetError` for presets of the system
    /// and for one that is the `parent` of others.
    func deletePreset(_ kind: PresetKind, name: String) throws(EngineError)

    // Settings of a 3MF project
    /// The presets a 3MF project was saved with. Nil when it has none to take over: another type of file, a model without
    /// settings, or a project of PrusaSlicer. Changes nothing, and is fast for large models too.
    func fileSettings(_ url: URL) throws(EngineError) -> FileSettings?
    /// Selects the printer, process and filaments of a 3MF project with their changed settings, the plate type and the
    /// colours. They replace the selection and all changes, so read `selection()`, the settings and `plate()` again. The
    /// printer's vendor is installed when it is missing. `addFile` adds the objects.
    ///
    /// Fails with `.unsupported` when `fileSettings` is nil, and with `.presetError` when this app does not know the printer.
    /// The selection and its changes then stay as they were.
    @discardableResult
    func applyFileSettings(_ url: URL) throws(EngineError) -> AppliedFileSettings

    // Projects
    func createProject() throws(EngineError) -> ProjectID
    /// Unknown IDs are ignored.
    func destroyProject(_ project: ProjectID)
    /// Adds the objects of an STL, OBJ, 3MF or STEP file, together in the middle of the plate. Reads only geometry; see
    /// `applyFileSettings` for the settings of a 3MF project. Settings of single objects, painting, and the filament each
    /// object is printed with are not read yet.
    func addFile(_ url: URL, to project: ProjectID) throws(EngineError)
    func objects(in project: ProjectID) throws(EngineError) -> [ModelObject]
    /// Moves, rotates and scales an object. Change `ModelObject.placement` and keep the rest of it.
    ///
    /// An object does not float: a height above 0 becomes 0. The plate's edges are not checked before slicing. A number
    /// that is not finite and a scale that is not above 0 fail with `.invalidArgument`, and the object stays as it is.
    func placeObject(_ object: ObjectID, at placement: ObjectPlacement, in project: ProjectID) throws(EngineError)
    func removeObject(_ object: ObjectID, from project: ProjectID) throws(EngineError)
    /// Turns each object to the side on which it prints best: with little support and a good hold on the plate. It stays
    /// around the same point, so objects can overlap afterwards. Takes a few seconds for a million triangles.
    ///
    /// `objects` are those to turn, or nil for all. Read `objects(in:)` again. To undo, place them as they stood before.
    func orient(_ objects: [ObjectID]?, in project: ProjectID) throws(EngineError)
    /// Spreads the objects over the plate, clear of the areas the printer cannot use and of the prime tower. When printing
    /// object by object, it leaves room for the extruder.
    ///
    /// `objects` are those to move, or nil for all. The others stay, and the named ones find room between them: name only a
    /// new object to give it a free place. Read `objects(in:)` again. To undo, place them as they stood before.
    ///
    /// Returns the objects for which there is no room, so tell the user. They stand to the right of the plate, and a slice
    /// leaves them out with a warning. An object that is larger than the plate stays where it was.
    ///
    /// A printer that moves the plate back and forth, like an A1 mini, gets long objects along y even when `options` do not
    /// allow turning. The desktop app does the same.
    @discardableResult
    func arrange(_ objects: [ObjectID]?, in project: ProjectID, options: ArrangeOptions) throws(EngineError) -> [ObjectID]
    func mesh(of object: ObjectID, in project: ProjectID) throws(EngineError) -> ObjectMesh
    /// Writes the plate as a 3MF project: the objects as they stand, the selected presets with their changed settings,
    /// and the plate type. Desktop OrcaSlicer opens it with the same settings. The name should end in ".3mf". An
    /// existing file is only replaced when the new one is complete. `applyFileSettings` and `addFile` open it again.
    ///
    /// `pictures` is asked for 512 x 512 pixels, before this returns.
    func exportProject(_ project: ProjectID, to url: URL, pictures: PictureSource?) throws(EngineError)

    /// Slices the plate with the selected presets. The project and the selection are copied at the start, so both
    /// can change while it runs. Only one slice runs at a time; another call fails with `.busy`.
    ///
    /// `progress` is called on an arbitrary thread; hop to the main actor before touching UI state.
    /// Cancelling the calling task cancels the slice, which then throws `.canceled`.
    ///
    /// `pictures` is asked before slicing starts, once for each size in the printer's setting "thumbnails". Printers of
    /// Bambu Lab want none in the G-code, as in the desktop app.
    func slice(_ project: ProjectID, pictures: PictureSource?, progress: @escaping @Sendable (SliceProgress) -> Void)
        async throws(EngineError) -> any SliceResult
}

/// Draws the plate for files that show a picture of it, because the core has no GPU. Gets a width and a height, and returns
/// red, green, blue and alpha of each pixel, row by row from the top left: sRGB, not multiplied by alpha. Draw only the
/// objects, on a transparent background.
///
/// Called on the engine's thread, which waits for it. Take the models along: do not call the engine from it. Return nil when
/// there is no picture; the file is then written without it.
public typealias PictureSource = @Sendable (_ width: Int, _ height: Int) -> [UInt8]?

extension SlicerEngine {
    /// As the desktop app does it.
    @discardableResult
    public func arrange(_ objects: [ObjectID]? = nil, in project: ProjectID) throws(EngineError) -> [ObjectID] {
        try arrange(objects, in: project, options: ArrangeOptions())
    }
}

/// Files without pictures.
extension SlicerEngine {
    public func exportProject(_ project: ProjectID, to url: URL) throws(EngineError) {
        try exportProject(project, to: url, pictures: nil)
    }

    public func slice(_ project: ProjectID, progress: @escaping @Sendable (SliceProgress) -> Void) async throws(EngineError)
        -> any SliceResult {
        try await slice(project, pictures: nil, progress: progress)
    }
}

/// Sliced G-code. It stays valid when the project is gone. Safe to use from any thread, like `sc_result`.
public protocol SliceResult: AnyObject, Sendable {
    var summary: SliceSummary { get }
    func preview() throws(EngineError) -> PreviewData
    /// Writes the G-code, replacing an existing file only when the new one is complete.
    func exportGCode(to url: URL) throws(EngineError)
}
