import Foundation
import simd
import SlicerEngine

/// Keeps the plate between launches, because iOS ends apps in the background: the model files, how the models stand, and the
/// changed settings. The selected presets are in `SelectionStore`.
struct PlateStore {
    struct Plate: Codable, Equatable {
        var models: [Model] = []
        var settings: [Settings] = []
        /// The names of the plates. nil for a single one without a name.
        var beds: [String]?
        /// Their own settings, when one has some.
        var bedSettings: [[String: SettingValue]]?
        /// What makes their test prints, when one has some. Their models are not in `models`.
        var calibrations: [TestPrint?]?
        /// Which of them was on the screen.
        var shown: Int?
    }

    struct Model: Codable, Equatable {
        /// Relative to `modelsFolder`, because the app's container can move.
        var file: String
        /// Among the objects of the file.
        var index: Int
        var position: SIMD3<Double>
        var rotation: SIMD3<Double>
        var scale: SIMD3<Double>
        /// A raw value of FileContent: what else comes from the file. Missing in the first versions.
        var content: UInt32?
        /// Of a project with several plates.
        var plate: Int?
        /// On which of our plates it stands, the first when nil.
        var bed: Int?

        init(file: String, index: Int, placement: ObjectPlacement, content: FileContent = [], plate: Int? = nil, bed: Int = 0) {
            self.plate = plate
            self.bed = bed == 0 ? nil : bed
            self.content = content.rawValue
            self.file = file
            self.index = index
            (position, rotation, scale) = (placement.position, placement.rotation, placement.scale)
        }

        var placement: ObjectPlacement { .init(position: position, rotation: rotation, scale: scale) }
    }

    struct TestPrint: Codable, Equatable {
        var kind: Calibration.Kind
        var values: CalibrationValues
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
    /// Exists while a plate is opened again, and counts how often that did not come to an end.
    private var marker: URL { folder.appending(path: "opening") }

    static let standard = PlateStore(folder: .applicationSupportDirectory.appending(path: "Plate"))

    /// nil when there is none, or when it is better not to try again.
    func load() -> Plate? {
        guard !isGivenUp, let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(Plate.self, from: data)
    }

    func save(_ plate: Plate) throws {
        try FileManager.default.createDirectory(at: modelsFolder, withIntermediateDirectories: true)
        var folder = folder, values = URLResourceValues()
        values.isExcludedFromBackup = true // the models are somewhere else too
        try? folder.setResourceValues(values)
        try JSONEncoder().encode(plate).write(to: file, options: .atomic)
    }

    private var interruptions: Int { (try? String(contentsOf: marker, encoding: .utf8)).flatMap { Int($0) } ?? 0 }
    /// Opening this plate has ended the app twice. Once can be an impatient person, or iOS while the app was in the background.
    var isGivenUp: Bool { interruptions >= 2 }
    func beginOpening() { try? String(interruptions + 1).write(to: marker, atomically: true, encoding: .utf8) }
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
