import Foundation
import simd
import SlicerEngine

/// Keeps the plate between launches, because iOS ends apps in the background: the model files, how the models stand, and the
/// changed settings. The selected presets are in `SelectionStore`.
struct PlateStore {
    struct Plate: Codable, Equatable {
        var models: [Model] = []
        var settings: [Settings] = []
    }

    struct Model: Codable, Equatable {
        /// Relative to `modelsFolder`, because the app's container can move.
        var file: String
        /// Among the objects of the file.
        var index: Int
        var position: SIMD3<Double>
        var rotation: SIMD3<Double>
        var scale: SIMD3<Double>

        init(file: String, index: Int, placement: ObjectPlacement) {
            self.file = file
            self.index = index
            (position, rotation, scale) = (placement.position, placement.rotation, placement.scale)
        }

        var placement: ObjectPlacement { .init(position: position, rotation: rotation, scale: scale) }
    }

    /// The changes to the preset in one place.
    struct Settings: Codable, Equatable {
        /// A raw value of PresetKind.
        var kind: Int
        var slot: Int
        var preset: String
        var changes: [String: SettingValue]
    }

    let folder: URL
    var modelsFolder: URL { folder.appending(path: "Models") }
    private var file: URL { folder.appending(path: "plate.json") }
    /// Exists while a plate is opened again. When it is there at the next launch, that plate has ended the app.
    private var marker: URL { folder.appending(path: "opening") }

    static let standard = PlateStore(folder: .applicationSupportDirectory.appending(path: "Plate"))

    /// nil when there is none, or when opening it has ended the app before.
    func load() -> Plate? {
        guard !wasInterrupted, let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(Plate.self, from: data)
    }

    func save(_ plate: Plate) throws {
        try FileManager.default.createDirectory(at: modelsFolder, withIntermediateDirectories: true)
        var folder = folder, values = URLResourceValues()
        values.isExcludedFromBackup = true // the models are somewhere else too
        try? folder.setResourceValues(values)
        try JSONEncoder().encode(plate).write(to: file, options: .atomic)
    }

    var wasInterrupted: Bool { FileManager.default.fileExists(atPath: marker.path(percentEncoded: false)) }
    func beginOpening() { try? Data().write(to: marker) }
    func endOpening() { try? FileManager.default.removeItem(at: marker) }

    func url(of model: Model) -> URL { modelsFolder.appending(path: model.file) }

    /// Deletes files that only undo needed, and all of them when the plate cannot be opened.
    func removeUnused() {
        let used = Set((load()?.models ?? []).compactMap { $0.file.split(separator: "/").first.map(String.init) })
        for name in (try? FileManager.default.contentsOfDirectory(atPath: modelsFolder.path(percentEncoded: false))) ?? [] where !used.contains(name) {
            try? FileManager.default.removeItem(at: modelsFolder.appending(path: name))
        }
    }

    func clear() { try? FileManager.default.removeItem(at: folder) }
}
