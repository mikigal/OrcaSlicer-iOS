import CSlicerCore
import Foundation
import simd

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
    ///
    /// Objects and parts that are printed with this filament get the first one, and what is painted with it loses its paint.
    /// Settings that name it, like "support_filament", name none afterwards. So read `objects(in:)` and the settings again.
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
    /// Those of any preset in `presets`, selected or not, to compare it with another one. They are as stored in the preset, so
    /// `changed` is always empty.
    func presetSettings(_ kind: PresetKind, name: String) throws(EngineError) -> PresetSettings
    /// Changes a setting for the next slices and leaves the preset as it is. Filament slots with the same preset share
    /// the change, and it is lost when the preset is no longer selected and when the app ends, unless `savePreset` saves it.
    /// A value the engine cannot use fails with `.validationError` and a message for the user; the old value stays.
    func changeSetting(_ key: String, to value: SettingValue, in kind: PresetKind, slot: Int) throws(EngineError)
    /// Goes back to the value stored in the preset, for all settings when `key` is nil.
    func resetSetting(_ key: String?, in kind: PresetKind, slot: Int) throws(EngineError)
    /// Which settings of a selected preset matter for its current values, by the rules of the desktop app. `slot` as in
    /// `selectPreset`. Settings that are not in the list have no rule now. Changes nothing, and is fast enough to call after every
    /// change. The rules for one preset also depend on the others, so read them again after another one was selected or changed.
    func settingRules(_ kind: PresetKind, slot: Int) throws(EngineError) -> [SettingRule]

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

    // Files with presets of the user
    /// Writes presets of the user to a file, as they are saved. The desktop app imports it too. The end of its name decides on the
    /// kind: "orca_printer" for a printer with its filaments and processes, "orca_filament" for filaments, "orca_bundle" or "zip"
    /// for any presets, and "json" for one. With nil for the filaments or processes of an "orca_printer", all that fit the
    /// printer go into it. Returns the names of everything in the file: what the presets are based on is added.
    ///
    /// Addresses and passwords of printers, scripts and paths are left out. Fails with `.presetError` for a preset that is not one
    /// of the user, with `.invalidArgument` when the kind of file cannot hold the presets, and with `.unsupported` for a "json"
    /// with a preset that is based on another one of the user. An existing file is only replaced when the new one is complete.
    @discardableResult
    func exportPresets(_ presets: PresetNames, to url: URL) throws(EngineError) -> PresetNames
    /// The presets in such a file, and what `importPresets` would do with them. Changes nothing. Fails with `.fileError` when the
    /// file is damaged or far too large, and with `.unsupported` when it has no presets or is of another kind.
    func presetsInFile(_ url: URL) throws(EngineError) -> [FilePreset]
    /// Imports the presets without a `problem`, and installs the vendors they need. Of those that exist already, it replaces only
    /// the ones in `replacing`. Read `presets`, `selection()`, the settings and `plate()` again.
    ///
    /// The selection and unsaved changes stay. A selected preset that is replaced keeps the values it had, which now count as
    /// changed: `resetSetting` goes to the imported ones. Fails like `presetsInFile`, or with `.fileError` when the presets cannot
    /// be written; all presets are then as before.
    @discardableResult
    func importPresets(_ url: URL, replacing: PresetNames) throws(EngineError) -> [FilePreset]

    // Settings of a 3MF project
    /// The presets a 3MF project was saved with. Nil when it has none to take over: another type of file, a model without
    /// settings, or a project of PrusaSlicer. Changes nothing, and is fast for large models too.
    func fileSettings(_ url: URL) throws(EngineError) -> FileSettings?
    /// Selects the printer, process and filaments of a 3MF project with their changed settings, the plate type and the
    /// colours. They replace the selection and all changes, so read `selection()`, the settings and `plate()` again. The
    /// printer's vendor is installed when it is missing. `addFile` adds the objects, before or after this.
    ///
    /// Fails with `.unsupported` when `fileSettings` is nil, and with `.presetError` when this app does not know the printer.
    /// The selection and its changes then stay as they were.
    @discardableResult
    func applyFileSettings(_ url: URL) throws(EngineError) -> AppliedFileSettings

    // Projects. Each is one plate: for several plates, use a project for each.
    func createProject() throws(EngineError) -> ProjectID
    /// Unknown IDs are ignored.
    func destroyProject(_ project: ProjectID)
    /// The plates of a 3MF project, or none for other files. Changes nothing, and is fast for large models too.
    func filePlates(_ url: URL) throws(EngineError) -> [FilePlate]
    /// Adds the objects of an STL, OBJ, 3MF or STEP file, together in the middle of the plate. `plate` is the number of one
    /// `FilePlate`, or nil for everything in the file.
    ///
    /// Uses only geometry. What else a 3MF project says about its objects waits for `takeOver`.
    func addFile(_ url: URL, plate: Int?, to project: ProjectID) throws(EngineError)
    /// Gives an object what its file says about it, in place of what it has now. What the file does not have stays as it is: see
    /// `ModelObject.fileContent`. Can be called again, for example to undo changes. Read `objects(in:)` again.
    ///
    /// The file's filaments are numbers that belong to its settings. So add the file, ask whether to take over its settings, call
    /// `applyFileSettings`, and then this for each added object. They stand in their places then, so do not arrange them.
    /// Without `applyFileSettings`, objects do without the filaments that are missing here.
    ///
    /// Returns what could not be taken over.
    @discardableResult
    func takeOver(_ content: FileContent, for object: ObjectID, in project: ProjectID) throws(EngineError) -> [AppliedFileSettings.Warning]
    func objects(in project: ProjectID) throws(EngineError) -> [ModelObject]
    /// Moves, rotates and scales an object. Change `ModelObject.placement` and keep the rest of it.
    ///
    /// An object does not float: a height above 0 becomes 0. Only an object that floats in its file, and has the place from
    /// there, can have any height. The plate's edges are not checked before slicing. A number that is not finite and a scale
    /// that is not above 0 fail with `.invalidArgument`, and the object stays as it is.
    func placeObject(_ object: ObjectID, at placement: ObjectPlacement, in project: ProjectID) throws(EngineError)
    func removeObject(_ object: ObjectID, from project: ProjectID) throws(EngineError)
    /// The objects at this moment, for undo: their shapes, parts and settings, how they stand, and their IDs. Also the name and the
    /// settings of the plate. To undo that an object was moved to another plate, restore both projects. Presets and their settings are
    /// not in it. Take one before each change, and give it to `restore`. It costs little, because it shares the
    /// triangles with the project. As long as it exists, it keeps those of removed objects.
    func snapshot(of project: ProjectID) throws(EngineError) -> any ProjectSnapshot
    /// The project gets the objects of the snapshot, with the IDs and the order they had, and loses all others. Works any
    /// number of times. Open paintings again afterwards: one from before can still have what is undone now.
    func restore(_ snapshot: any ProjectSnapshot, in project: ProjectID) throws(EngineError)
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
    /// The printed parts, or only one part, which can have any type.
    func mesh(of object: ObjectID, part: PartID?, in project: ProjectID) throws(EngineError) -> ObjectMesh
    /// Makes an object of each part of an object, or when it has a single part, of each of its pieces that do not hang together.
    /// They have new IDs, the old object is gone, and they look as before on the plate. Undo needs a snapshot from before. Takes
    /// seconds for a million triangles.
    ///
    /// As in the desktop app, a cavity inside an object is a piece too and becomes solid, modifiers and ranges of layers are lost,
    /// and loose triangles that enclose nothing are left out. What was painted goes along only with parts that stay whole.
    @discardableResult
    func splitIntoObjects(_ object: ObjectID, in project: ProjectID) throws(EngineError) -> SplitResult
    /// Makes a part of each piece of an object that does not hang together with the rest. The object keeps its ID, its place and
    /// its looks. Undo needs a snapshot from before.
    ///
    /// Returns how many parts the object has now, or nil when there was nothing to split. Then nothing has changed.
    @discardableResult
    func splitIntoParts(_ object: ObjectID, in project: ProjectID) throws(EngineError) -> Int?
    /// What a cut would do: the section, which connectors cannot be there, and whether a groove fits. Changes nothing. Takes up
    /// to a tenth of a second for a million triangles. To see only whether the plane hits, `CutPlane.cuts` is faster.
    func checkCut(_ object: ObjectID, with cut: ObjectCut, in project: ProjectID) throws(EngineError) -> CutCheck
    /// Cuts an object in two. The halves have new IDs and the old object is gone, but for `asParts`. All of them stand on the
    /// plate where they were before, so they overlap, like in the desktop app: `arrange` gives them free places. Undo needs a
    /// snapshot from before. Takes about a second for a million triangles, and ten in the worst case, when the plane goes
    /// through a flat side that is made of them.
    ///
    /// Settings, filaments and ranges of layers stay. What was painted is gone, also on parts that the plane misses. A modifier stays
    /// whole, in each half it reaches. All parts are new ones. A groove makes one part of all solid ones, without their own settings.
    ///
    /// Returns nil when the plane does not hit the object. Then nothing has changed. A connector with a problem and a groove that
    /// does not fit fail with `.invalidArgument`.
    @discardableResult
    func cut(_ object: ObjectID, with cut: ObjectCut, in project: ProjectID) throws(EngineError) -> CutResult?
    func mesh(of object: ObjectID, in project: ProjectID) throws(EngineError) -> ObjectMesh

    /// Makes do with fewer triangles for an object, like "Simplify model" in the desktop app. It looks nearly the same then, and
    /// drawing, slicing and saving take less time and memory. It stays where it is. Takes a few seconds for a million triangles.
    ///
    /// What was painted on the object is gone afterwards, unless nothing was simplified. Read `objects(in:)` and the mesh again.
    /// Returns how many triangles it has now.
    @discardableResult
    func simplify(_ object: ObjectID, in project: ProjectID, to limit: SimplifyLimit) throws(EngineError) -> Int

    // Parts of an object, like "Add part", "Add modifier" and so on in the desktop app. The object keeps its ID, and so do all other
    // parts with their settings and painting. Read `objects(in:)` again after each change, and the mesh when a printed part was part
    // of it. Undo needs a snapshot from before.
    //
    // What is not printed never moves the object: its `matrix`, `placement` and `size` stay the same. When a printed part is added,
    // changed or removed, the `matrix` stays too, but `placement` and `size` are about all printed parts and can be others. An object
    // that would float then goes down on the plate as a whole, with all its parts. What reaches below the plate stays there and is not
    // printed: place the object at the height 0 to lift it. After adding or removing a part or changing its type, `takeOver` has nothing
    // more to take from the file of the object. All of these fail with `.invalidArgument` for the type `.seam`.

    /// The size a shape has in the desktop app, which depends on the size of the plate: a number for each of `PartShape.dimensions`.
    func defaultSize(of shape: PartShape, in project: ProjectID) throws(EngineError) -> [Double]
    /// Adds a shape to an object and returns its ID. Nil for the size is the one above. As in the desktop app it stands upright beside
    /// the object, at the right end of its front side and at the height of its bottom, and has the filament of the object. Its name is
    /// "Generic-Cube" and so on. Fails with `.invalidArgument` for numbers outside 0.001 to 10000.
    func addShape(_ shape: PartShape, size: [Double]?, as type: ModelPart.PartType, to object: ObjectID, in project: ProjectID)
        throws(EngineError) -> PartID
    /// Adds what is printed in a file as one part, without its settings and painting. The files and the errors are as in `addFile`, and
    /// the name is that of the file.
    ///
    /// As in the desktop app, files that were drawn together fit together: the part stands to the first part of the object as its
    /// coordinates stand to those of that part's file. So it can also be far away. When that says nothing, it stands beside the object
    /// like a shape: for a 3MF project with several parts, and for an object that came out of splitting or cutting.
    func addPart(_ url: URL, as type: ModelPart.PartType, to object: ObjectID, in project: ProjectID) throws(EngineError) -> PartID
    /// Moves, turns and scales a part on the plate. Change `ModelPart.placement` and keep the rest of it. Its `position` is the middle of
    /// the part in all three directions, so its height can be anything. Its `scale` has the scale of the object in it.
    ///
    /// When the object has different scales and the part is turned in it, the part is skewed. Then the numbers only come close. Fails
    /// with `.invalidArgument` like `placeObject`, and when the part would be kilometres away.
    func placePart(_ part: PartID, of object: ObjectID, at placement: ObjectPlacement, in project: ProjectID) throws(EngineError)
    /// Its settings, filament and painting stay, and count again when it gets a type that has them. Fails with `.invalidArgument` for the
    /// last printed part, and with `.unsupported` when a text or a drawing should place supports. The part stays where it is; `emboss` also
    /// moves a text or a drawing into or out of the surface.
    func changeType(of part: PartID, to type: ModelPart.PartType, of object: ObjectID, in project: ProjectID) throws(EngineError)
    /// Fails with `.invalidArgument` for the last printed part. Remove the object instead. When only one part is left, its settings and
    /// filament become those of the object, as in the desktop app.
    func removePart(_ part: PartID, of object: ObjectID, in project: ProjectID) throws(EngineError)
    /// Renames a part, or the object when `part` is nil. An object and its only part are renamed together. Spaces around the name are left
    /// out. Fails with `.validationError` when it is empty or has one of these characters: <>:/\|?*"
    func rename(_ object: ObjectID, part: PartID?, to name: String, in project: ProjectID) throws(EngineError)

    // The layers of an object between two heights, with a layer height, settings and a filament of their own, like "Height range modifier"
    // in the desktop app. Heights are measured from the plate, also for an object that is sunk into it, and without a raft. They stay when
    // the object is scaled or turned. The ID of a range goes where the functions for settings and filaments take a `part`, and stays when
    // the limits change.
    //
    // Ranges can overlap, and then the one that begins lower counts. Where they end above the object, the rest does nothing. The first
    // layer keeps the height from the process. Slicing fails with `.validationError` when other layer heights do not go with the rest: a
    // prime tower needs the same ones in all objects, and tree supports in the organic style, which is their default, need a single one in
    // the object.
    // After choosing another printer or nozzle, ranges can have layers that it cannot print. They stay, and the slice has a warning.

    /// Adds a range that has the layer height its object has now, and follows it in everything else. The desktop app begins with 0 to 2.
    /// Fails with `.invalidArgument` when a limit is not finite or below 0, when the range is thinner than the printer's
    /// "min_layer_height", or when there is a range with the same limits.
    func addLayerRange(from: Double, to: Double, of object: ObjectID, in project: ProjectID) throws(EngineError) -> LayerRange.ID
    /// Adds a range that begins where another one ends, like the button "+" of the desktop app. It fills the gap to the next one, or takes
    /// the lower half of a next one without a gap, or is 2 mm high after the last one. Returns nil when there is no room, because the gap
    /// or the next one is too thin, or overlaps. Then nothing has changed.
    func addLayerRange(after range: LayerRange.ID, of object: ObjectID, in project: ProjectID) throws(EngineError) -> LayerRange.ID?
    /// Changes the limits and keeps the settings. Fails like `addLayerRange`.
    func moveLayerRange(_ range: LayerRange.ID, from: Double, to: Double, of object: ObjectID, in project: ProjectID) throws(EngineError)
    func removeLayerRange(_ range: LayerRange.ID, of object: ObjectID, in project: ProjectID) throws(EngineError)

    // Plates
    /// Takes an object to another plate, with its parts, settings, filaments, painting, and what its file says about it. It stands in the
    /// same place there, which can be taken: `arrange` finds a free one. For the old project this is as if it was removed.
    ///
    /// Returns its ID. The object and its parts keep theirs, unless the object is in `target` already, which happens when a snapshot
    /// brought it back to the project it was moved from.
    @discardableResult
    func moveObject(_ object: ObjectID, from project: ProjectID, to target: ProjectID) throws(EngineError) -> ObjectID
    /// The same for a copy, which gets new IDs. `target` can be the same project.
    @discardableResult
    func copyObject(_ object: ObjectID, from project: ProjectID, to target: ProjectID) throws(EngineError) -> ObjectID
    /// Empty at first. Files have it, and a preset can use it as {plate_name} in G-code and file names.
    func plateName(of project: ProjectID) throws(EngineError) -> String
    /// Fails with `.validationError` for more than 250 characters, and for line breaks.
    func setPlateName(_ name: String, of project: ProjectID) throws(EngineError)
    /// Settings of the plate, which replace those of the process and the selected plate type. Slicing, arranging and files follow
    /// them. They are the ones in `PlateSetting`, and `settingDefinitions()` has only those that a process has too.
    ///
    /// The objects do not change with the plate. A vase prints well only without supports, for example: the desktop app offers to change
    /// such settings when a person chooses `spiralMode`.
    func plateSettings(of project: ProjectID) throws(EngineError) -> ObjectSettings
    /// As `changeSetting(_:to:of:part:in:)`. Fails with `.validationError` for a plate type that the selected printer does not have. When
    /// a printer without it is selected later, the plate has the selected type. The orders of filaments follow the filament slots.
    func changePlateSetting(_ key: String, to value: SettingValue, of project: ProjectID) throws(EngineError)
    /// Goes back to the process, the selected plate type, and the order the engine chooses. For all settings when `key` is nil.
    func resetPlateSetting(_ key: String?, of project: ProjectID) throws(EngineError)
    /// As `settingRules(_:slot:)`, for the values of the plate.
    func plateSettingRules(of project: ProjectID) throws(EngineError) -> [SettingRule]
    /// What happens at single layers, from the lowest to the highest: pauses, G-code and changes of the filament, which a person added in
    /// the desktop app. They come with `takeOverPlate`, and projects are saved with them. Empty for most plates.
    ///
    /// The list does not change with the objects and the settings. What is impossible with them, slicing leaves out, and
    /// `SliceSummary.warnings` name it: everything when the plate is printed object by object, what is above the print, and changes of the
    /// filament when the objects have several filaments, or for a spiral vase. When a filament slot is removed, changes to it are removed.
    func layerActions(of project: ProjectID) throws(EngineError) -> [LayerAction]
    /// `index` is the place in that list. Fails with `.invalidArgument` when there is none.
    func removeLayerAction(at index: Int, of project: ProjectID) throws(EngineError)
    /// Gives the plate the name and the settings it has in a 3MF project, the place of its prime tower there, and its `layerActions`. They
    /// replace what the project has. `number` is that of a `FilePlate`, also of one without objects.
    ///
    /// To open all plates of a file, call `applyFileSettings` once, and then for each plate `createProject`, `addFile` if it has
    /// objects, `takeOver` for each of them, and this.
    ///
    /// Returns what could not be taken over. There is also a warning when the file has G-code for some layers: it goes to the printer as
    /// it is, and the file can come from a stranger.
    @discardableResult
    func takeOverPlate(_ number: Int, of url: URL, in project: ProjectID) throws(EngineError) -> [AppliedFileSettings.Warning]
    /// As `exportProject`, with each project as a plate of the file, in this order. They can be empty.
    ///
    /// The desktop app puts the plates next to each other and goes by where an object stands. So one far outside its plate can be on
    /// another plate there. Fails with `.validationError` for more than 36 plates, which is all the desktop app can show.
    func exportProjects(_ projects: [ProjectID], to url: URL, pictures: ProjectPictureSource?) throws(EngineError)

    // Calibrations
    /// The test prints there are, as in the menu "Calibration" of the desktop app, for the selected printer and the filament in the first
    /// slot, which is the one they print with. Read them again when another printer or filament is selected.
    func calibrations() throws(EngineError) -> [Calibration]
    /// Checks what a person chose, and makes nothing. A field without a value gets its usual one.
    func checkCalibration(_ kind: Calibration.Kind, values: CalibrationValues) throws(EngineError) -> CalibrationCheck
    /// Makes a project for the test, with its name and everything on the plate. Fails with `.validationError` and the text of
    /// `CalibrationCheck.problem`.
    ///
    /// The selected presets stay as they are: what the test changes counts for this project alone, for its slices and its files.
    /// Changes of the presets and another process count too, unless the test needs its own value. With another printer or another
    /// filament in the first slot, slicing and saving fail with `.presetError`.
    ///
    /// Nothing can be added to this project, its objects stay there, and it cannot be in a file with other plates: `.unsupported`. A
    /// pattern cannot be arranged either. Saved as a project and opened again, a test that changes something with the height is an
    /// ordinary model, so keep the kind and the values to make it again. The file of `SliceResult.export3MF` has everything.
    func createCalibration(_ kind: Calibration.Kind, values: CalibrationValues) throws(EngineError) -> ProjectID
    /// Nil for a project that is no calibration. Keep it for `calibrationResult`, because the print takes longer than the project lives.
    func calibration(of project: ProjectID) throws(EngineError) -> CalibrationInfo?
    /// The settings to save for what a person found on the print: `reading` has a value for each of `CalibrationInfo.reading.fields`.
    /// Changes nothing, and the presets do not have to be selected. Fails with `.validationError` and a text for the user when a value is
    /// missing or cannot be, and with `.presetError` when a preset is gone.
    func calibrationResult(_ calibration: CalibrationInfo, reading: CalibrationValues) throws(EngineError) -> [CalibrationResult]

    // Text and drawings on objects, like "Text" and "SVG" in the desktop app. Each is a part of an object, raised, cut in or a modifier, or an
    // object of its own. `ModelPart.emboss` tells them. They remember what they were made of, so they can be changed later, also after
    // saving, and here as well as in the desktop app. Everything else treats them like any other part.
    //
    // Files of fonts and drawings can come from anyone. Damaged ones fail with `.fileError`, and with `.unsupported` those that the engine
    // cannot use, or that are far too large or too complicated.

    /// Opens a TrueType or OpenType font (.ttf, .otf), or one of a collection (.ttc, .otc), in which `number` says which, from 0. The file can
    /// be gone afterwards. Fails with `.unsupported` for bitmaps, emojis, and symbol fonts such as Wingdings.
    ///
    /// For a font of the system, CoreText gives the file (`kCTFontURLAttribute`). Open it with 0, and look in `FontInfo.fonts` for the number of
    /// the family and the style. Do not count CoreText's own list: it has each weight of a variable font as well.
    func openFont(_ url: URL, number: Int) throws(EngineError) -> FontID
    /// `text` is what `FontInfo.missing` is about.
    func info(of font: FontID, for text: String) throws(EngineError) -> FontInfo
    /// Unknown IDs are ignored.
    func closeFont(_ font: FontID)
    /// Opens an SVG file, which can be gone afterwards. A very complicated one can take seconds.
    func openDrawing(_ url: URL) throws(EngineError) -> DrawingID
    /// Opens the drawing a part was made of, which the project keeps.
    func openDrawing(of part: PartID, of object: ObjectID, in project: ProjectID) throws(EngineError) -> DrawingID
    func info(of drawing: DrawingID) throws(EngineError) -> DrawingInfo
    /// Unknown IDs are ignored.
    func closeDrawing(_ drawing: DrawingID)
    /// What `emboss` would make, as it would stand on the plate. Changes nothing, and fails in the same cases. Ends with `.canceled` when its
    /// task is cancelled.
    ///
    /// A short text takes a few milliseconds, so this can be called while the user types or drags. What follows a surface takes more, on a
    /// Mac 0.02 to 0.5 seconds, depending on the size of the object and of the shape.
    func previewEmboss(_ emboss: Emboss?, on target: EmbossTarget, in project: ProjectID) throws(EngineError) -> ObjectMesh
    /// Adds or changes a text or a drawing. A part that is changed keeps its ID, its settings and its filament, and a name that a person gave
    /// it. New ones are named after the words or the file. What was painted on it is lost when its shape changes.
    ///
    /// Without `emboss` a part only moves, or changes its type. A text that has letters to turn or a surface to follow needs its font for that,
    /// and fails with `.unsupported` without. Fails with `.validationError` and a message for the user when there would be nothing to see: no
    /// letters, or no surface below. Ends with `.canceled` like the preview, and then nothing has changed.
    @discardableResult
    func emboss(_ emboss: Emboss?, on target: EmbossTarget, in project: ProjectID) throws(EngineError) -> (object: ObjectID, part: PartID)
    /// What a part was made of. Nil for a part that is neither a text nor a drawing. The surface is only looked for within 3 mm of the part, or
    /// twice its height. Farther away the distance is 0, and the point in the air.
    func embossed(_ part: PartID, of object: ObjectID, in project: ProjectID) throws(EngineError) -> EmbossedPart?

    // Painting
    /// Starts painting on an object, with what is painted already. Nothing reaches the project before `applyPainting`. Several can
    /// be open. Removing the object, or changing the shape or the number of its printed parts, ends the painting, and for `.filaments`
    /// also removing a filament: the functions then fail with `.invalidArgument`. Placing the object or its parts is fine.
    func openPainting(_ kind: PaintKind, of object: ObjectID, in project: ProjectID) throws(EngineError) -> PaintingID
    /// Unknown IDs are ignored.
    func closePainting(_ painting: PaintingID)
    /// Paints along the points in this order, and between points that follow each other. So give the points of a finger close to
    /// each other, and start the next call with the last point of the one before while the finger stays on the object. On failure
    /// nothing is painted.
    func paint(_ hits: [SurfaceHit], with brush: PaintBrush, in painting: PaintingID) throws(EngineError)
    /// Takes everything of this kind away.
    func clearPainting(_ painting: PaintingID) throws(EngineError)
    /// The surface with this value, on the plate like `mesh(of:in:)`. It lies exactly on the object's own surface, and has triangles
    /// of its own, because the engine cuts them at the edge of a brush.
    func paintedMesh(_ value: Int, in painting: PaintingID) throws(EngineError) -> ObjectMesh
    /// Puts the painting into the project, for slicing and saving, and returns whether that changed anything. Painting can go on.
    @discardableResult
    func applyPainting(_ painting: PaintingID) throws(EngineError) -> Bool

    // Measuring
    /// Starts measuring distances and angles between points, edges, circles and flat surfaces of objects, like "Measure" in the desktop
    /// app. Close it when the user is done, because it remembers the surface of each object: up to 500 MB for a million triangles.
    func openMeasuring(in project: ProjectID) throws(EngineError) -> MeasuringID
    /// Unknown IDs are ignored.
    func closeMeasuring(_ measuring: MeasuringID)
    /// What can be measured where a person touches an object: the edge or circle that is nearest to the point, if it is nearer than
    /// `distance`, or the end of that edge, or else the flat surface. The desktop app has a `distance` of 0.5; 0 finds only the flat
    /// surface. A finger needs more when the object is small on the screen.
    ///
    /// It stays where it was found. Find it again when an object has moved.
    func findFeature(at hit: SurfaceHit, within distance: Double, on object: ObjectID, in measuring: MeasuringID) throws(EngineError) -> MeasuredFeature
    /// Any other point, for example one in the middle of an edge or a surface.
    func addPoint(_ point: SIMD3<Double>, in measuring: MeasuringID) throws(EngineError) -> MeasuredFeature
    /// The triangles of a flat surface, to show which one was found. Empty for other features.
    func surface(of feature: MeasuredFeature.ID, in measuring: MeasuringID) throws(EngineError) -> ObjectMesh
    func measure(from first: MeasuredFeature.ID, to second: MeasuredFeature.ID, in measuring: MeasuringID) throws(EngineError) -> MeasuringResult

    /// Writes the plate as a 3MF project: the objects as they stand, the selected presets with their changed settings,
    /// and the plate type. Desktop OrcaSlicer opens it with the same settings. The name should end in ".3mf". An
    /// existing file is only replaced when the new one is complete. `addFile`, `applyFileSettings` and `takeOver` open it again.
    ///
    /// `pictures` is asked for the view from the front with 512 x 512 pixels, before this returns.
    func exportProject(_ project: ProjectID, to url: URL, pictures: PlatePictureSource?) throws(EngineError)

    // Settings of objects, parts and ranges of layers. They replace those of the process, like in the mode "Objects" of the desktop app.
    // `part` is a part, a modifier or a range of layers, or nil for the object itself. The other types of parts have none and fail with
    // `.invalidArgument`. Where several have the same setting, a range replaces that of the part, and a modifier that of both.

    /// "layer_height" of a range is always one of `changed`.
    func settings(of object: ObjectID, part: PartID?, in project: ProjectID) throws(EngineError) -> ObjectSettings
    /// As `changeSetting(_:to:in:slot:)`. The setting then no longer follows the process, even when both have the same value. An item
    /// of a list with a value for each variant can be "nil", which follows the process. Fails with `.validationError` also for a
    /// "layer_height" of a range outside the printer's "min_layer_height" and "max_layer_height".
    func changeSetting(_ key: String, to value: SettingValue, of object: ObjectID, part: PartID?, in project: ProjectID) throws(EngineError)
    /// Goes back to the value of the process, or for a part or range to that of its object, for all settings when `key` is nil. The
    /// filament, and for an object the settings of its parts and ranges, stay. The "layer_height" of a range gets the value of its object
    /// as it is now, and does not follow it afterwards.
    func resetSetting(_ key: String?, of object: ObjectID, part: PartID?, in project: ProjectID) throws(EngineError)
    /// As `settingRules(_:slot:)`, for the values of an object, part or range.
    func settingRules(of object: ObjectID, part: PartID?, in project: ProjectID) throws(EngineError) -> [SettingRule]
    /// Chooses the filament an object, part or range is printed with. `slot` is nil for a part or range that should have the one of its
    /// object.
    ///
    /// As in the desktop app, the filament of an object also replaces those of its parts, but not those of its modifiers and ranges. The
    /// only part of an object has none of its own, so its object gets it. Read `objects(in:)` again.
    func selectFilament(_ slot: Int?, for object: ObjectID, part: PartID?, in project: ProjectID) throws(EngineError)

    /// Slices the plate with the selected presets. The project and the selection are copied at the start, so both
    /// can change while it runs. Only one slice runs at a time; another call fails with `.busy`.
    ///
    /// `progress` is called on an arbitrary thread; hop to the main actor before touching UI state.
    /// Cancelling the calling task cancels the slice, which then throws `.canceled`.
    ///
    /// `pictures` is asked before slicing starts: for the view from the front in each size in the printer's setting
    /// "thumbnails", for the G-code, and then for every view with 512 x 512 pixels, for `SliceResult.export3MF`. Printers of
    /// Bambu Lab want none in the G-code, as in the desktop app.
    func slice(_ project: ProjectID, pictures: PlatePictureSource?, progress: @escaping @Sendable (SliceProgress) -> Void)
        async throws(EngineError) -> any SliceResult
}

/// Draws the plate for files that show a picture of it, because the core has no GPU. Returns red, green, blue and alpha of each
/// pixel, row by row from the top left: sRGB, not multiplied by alpha. Draw only the objects, on a transparent background.
///
/// Called on the engine's thread, which waits for it. Take the models along: do not call the engine from it. Return nil when
/// there is no picture, also for a view the app does not draw; the file is then written without it.
public typealias PlatePictureSource = @Sendable (PlatePicture) -> [UInt8]?

/// The same for an app that only draws the view from the front. Gets a width and a height.
public typealias PictureSource = @Sendable (_ width: Int, _ height: Int) -> [UInt8]?

/// `sc_picture`: a picture to draw.
public struct PlatePicture: Sendable {
    public enum View: Int32, Sendable, CaseIterable {
        /// With light, from the front, one side and above, so that the objects fill the picture.
        case front = 0     // SC_PICTURE_FRONT
        /// The same view, flat: each pixel of an object has exactly the four numbers of its `color`, also the alpha. No light,
        /// no smooth edges, no blending. Programs read the filament from it.
        case frontFlat = 1 // SC_PICTURE_FRONT_FLAT
        /// With light, the plate from straight above, without perspective. Shows `area`.
        case top = 2       // SC_PICTURE_TOP
        /// The same view, flat. Printers find with it the object a person wants to skip.
        case topFlat = 3   // SC_PICTURE_TOP_FLAT
    }

    /// An object with several instances comes once for each.
    public struct Object: Sendable, Equatable {
        public let id: ObjectID
        /// From the object's own coordinates to the plate, as in `ModelObject`.
        public let matrix: simd_double4x4
        /// Red, green, blue and alpha. The filament's colour, or numbers for programs in the flat views.
        public let color: SIMD4<UInt8>
    }

    public let view: View
    public let width: Int
    public let height: Int
    /// The part of the plate the views from above show, from edge to edge.
    public let area: (min: PlatePoint, max: PlatePoint)
    /// All there is to draw.
    public let objects: [Object]
}

extension SlicerEngine {
    /// As the desktop app does it.
    @discardableResult
    public func arrange(_ objects: [ObjectID]? = nil, in project: ProjectID) throws(EngineError) -> [ObjectID] {
        try arrange(objects, in: project, options: ArrangeOptions())
    }
}

extension SlicerEngine {
    /// In the size of the desktop app.
    public func addShape(_ shape: PartShape, as type: ModelPart.PartType, to object: ObjectID, in project: ProjectID) throws(EngineError) -> PartID {
        try addShape(shape, size: nil, as: type, to: object, in: project)
    }
}

extension SlicerEngine {
    /// Everything in the file.
    public func addFile(_ url: URL, to project: ProjectID) throws(EngineError) {
        try addFile(url, plate: nil, to: project)
    }

    /// The printed parts.
    public func mesh(of object: ObjectID, in project: ProjectID) throws(EngineError) -> ObjectMesh {
        try mesh(of: object, part: nil, in: project)
    }
}

/// Files without pictures, or with the view from the front only.
extension SlicerEngine {
    public func exportProject(_ project: ProjectID, to url: URL) throws(EngineError) {
        try exportProject(project, to: url, pictures: PlatePictureSource?.none)
    }

    public func exportProject(_ project: ProjectID, to url: URL, pictures: PictureSource?) throws(EngineError) {
        try exportProject(project, to: url, pictures: Self.onlyFront(pictures))
    }

    public func slice(_ project: ProjectID, progress: @escaping @Sendable (SliceProgress) -> Void) async throws(EngineError)
        -> any SliceResult {
        try await slice(project, pictures: PlatePictureSource?.none, progress: progress)
    }

    public func slice(_ project: ProjectID, pictures: PictureSource?, progress: @escaping @Sendable (SliceProgress) -> Void)
        async throws(EngineError) -> any SliceResult {
        try await slice(project, pictures: Self.onlyFront(pictures), progress: progress)
    }

    private static func onlyFront(_ source: PictureSource?) -> PlatePictureSource? {
        guard let source else { return nil }
        return { picture in picture.view == .front ? source(picture.width, picture.height) : nil }
    }
}

/// The objects of a project at one moment, see `SlicerEngine.snapshot`. It does not need the project any more, and can be
/// released on any thread.
public protocol ProjectSnapshot: AnyObject, Sendable {}

/// Sliced G-code. It stays valid when the project is gone. Safe to use from any thread, like `sc_result`.
public protocol SliceResult: AnyObject, Sendable {
    var summary: SliceSummary { get }
    func preview() throws(EngineError) -> PreviewData
    /// Writes one number for each move of the preview, in the same order. `values` must have room for exactly that many. It can be
    /// the memory of a Metal buffer. The time of a layer is in `PreviewData.layers`.
    func writePreviewValues(_ value: PreviewValue, to values: UnsafeMutableBufferPointer<Float>) throws(EngineError)
    /// Writes the G-code, replacing an existing file only when the new one is complete.
    func exportGCode(to url: URL) throws(EngineError)
    /// Writes the sliced plate as a 3MF, like "Export plate sliced file" in the desktop app: the same G-code with the settings,
    /// the filaments it needs and the pictures, but no models. Printers of Bambu Lab take only this file, and others do when
    /// their setting "use_3mf" is on. The name should be `summary.filename` with ".3mf" at the end. An existing file is only
    /// replaced when the new one is complete.
    ///
    /// Fails with `.validationError` and a message for the user when the printer cannot print the G-code: it leaves the area the
    /// printer can reach, or a filament of the first layer does not hold on this type of plate. As in the desktop app, it does
    /// not fail when toolpaths run into each other, although that warning is blocking: ask before you write or send such a file.
    func export3MF(to url: URL) throws(EngineError)
}

extension SliceResult {
    /// One number for each move of the preview, in the same order.
    public func previewValues(_ value: PreviewValue) throws(EngineError) -> [Float] {
        var values = [Float](repeating: 0, count: try preview().moves.count)
        var failure: EngineError?
        values.withUnsafeMutableBufferPointer { buffer in
            do throws(EngineError) { try writePreviewValues(value, to: buffer) } catch { failure = error }
        }
        if let failure { throw failure }
        return values
    }
}
