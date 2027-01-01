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
    func selection() throws(EngineError) -> PresetSelection
    func plate() throws(EngineError) -> BuildPlate

    // Projects
    func createProject() throws(EngineError) -> ProjectID
    /// Unknown IDs are ignored.
    func destroyProject(_ project: ProjectID)
    /// Adds the objects of an STL, OBJ, 3MF or STEP file, together in the middle of the plate.
    func addFile(_ url: URL, to project: ProjectID) throws(EngineError)
    func objects(in project: ProjectID) throws(EngineError) -> [ModelObject]
    func removeObject(_ object: ObjectID, from project: ProjectID) throws(EngineError)
    func mesh(of object: ObjectID, in project: ProjectID) throws(EngineError) -> ObjectMesh

    /// Slices the plate with the selected presets. The project and the selection are copied at the start, so both
    /// can change while it runs. Only one slice runs at a time; another call fails with `.busy`.
    ///
    /// `progress` is called on an arbitrary thread; hop to the main actor before touching UI state.
    /// Cancelling the calling task cancels the slice, which then throws `.canceled`.
    func slice(_ project: ProjectID, progress: @escaping @Sendable (SliceProgress) -> Void) async throws(EngineError)
        -> any SliceResult
}

/// Sliced G-code. It stays valid when the project is gone. Safe to use from any thread, like `sc_result`.
public protocol SliceResult: AnyObject, Sendable {
    var summary: SliceSummary { get }
    func preview() throws(EngineError) -> PreviewData
    /// Writes the G-code, replacing an existing file only when the new one is complete.
    func exportGCode(to url: URL) throws(EngineError)
}
