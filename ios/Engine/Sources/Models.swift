import Foundation
import simd

// Swift forms of the JSON documents in slicer_core.h. Decoding ignores keys it does not know, as the contract asks.

public enum PresetKind: Int32, Sendable, CaseIterable {
    case printer = 0   // SC_PRESET_PRINTER
    case filament = 1  // SC_PRESET_FILAMENT
    case process = 2   // SC_PRESET_PROCESS
}

/// `sc_vendors_json`
public struct Vendor: Decodable, Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
    public let installed: Bool
    /// Set when the installed presets cannot be read. Installing the vendor again repairs them.
    public let error: String?
}

/// `sc_presets_json`
public struct Preset: Decodable, Sendable, Equatable, Identifiable {
    /// The presets that were made for one printer alone.
    public struct Attached: Decodable, Sendable, Equatable {
        public let filaments: [String]
        public let processes: [String]
    }

    public let name: String
    /// Nil for a person's own preset.
    public let vendor: String?
    /// False for a person's own preset, which can be changed and deleted.
    public let system: Bool
    /// Whether a filament or process fits the selected printer. Always true for printers.
    public let compatible: Bool
    public let selected: Bool
    /// Printers only, for example "Bambu Lab X1 Carbon".
    public let model: String?
    /// Printers only, for example "0.4".
    public let nozzle: String?
    /// What a person's own preset is based on. Nil for presets of the system, and for one that stands alone.
    public let parent: String?
    /// What `deletePreset` deletes together with this printer. Nil when that is nothing.
    public let attached: Attached?

    public var id: String { name }

    enum CodingKeys: String, CodingKey { case name, vendor, system, compatible, selected, model, nozzle, parent, attached }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        vendor = try c.decodeIfPresent(String.self, forKey: .vendor)
        system = try c.decodeIfPresent(Bool.self, forKey: .system) ?? false
        compatible = try c.decodeIfPresent(Bool.self, forKey: .compatible) ?? true
        selected = try c.decodeIfPresent(Bool.self, forKey: .selected) ?? false
        model = try c.decodeIfPresent(String.self, forKey: .model)
        nozzle = try c.decodeIfPresent(String.self, forKey: .nozzle)
        parent = try c.decodeIfPresent(String.self, forKey: .parent)
        attached = try c.decodeIfPresent(Attached.self, forKey: .attached)
    }
}

/// `sc_preset_name_json`
public struct PresetNameCheck: Decodable, Sendable, Equatable {
    /// Why a preset cannot be saved under the name, in English. Nil when it can.
    public let problem: String?
    /// Another preset of the user has the name. Saving replaces it, so ask first.
    public let exists: Bool
}

/// Names of presets by kind, for files with a person's own presets.
public struct PresetNames: Codable, Sendable, Equatable {
    public var printers: [String]?
    public var filaments: [String]?
    public var processes: [String]?

    public init(printers: [String]? = nil, filaments: [String]? = nil, processes: [String]? = nil) {
        self.printers = printers
        self.filaments = filaments
        self.processes = processes
    }

    public subscript(kind: PresetKind) -> [String]? {
        get {
            switch kind {
            case .printer: printers
            case .filament: filaments
            case .process: processes
            }
        }
        set {
            switch kind {
            case .printer: printers = newValue
            case .filament: filaments = newValue
            case .process: processes = newValue
            }
        }
    }
}

/// `sc_presets_file_json` and `sc_presets_import`: a preset in a file, and what becomes of it here.
public struct FilePreset: Decodable, Sendable, Equatable {
    public struct Warning: Decodable, Sendable, Equatable {
        public let text: String
        public let setting: String?
    }

    /// Nil for a file that is damaged or no preset at all.
    public let kind: PresetKind?
    public let name: String
    /// What it is based on. Nil when it stands alone.
    public let parent: String?
    /// The user has a preset with this name, which can be replaced.
    public let exists: Bool
    /// Why it cannot be imported, in English. Nil when it can.
    public let problem: String?
    /// Has the preset it is based on and is not installed yet. Importing installs it.
    public let vendor: String?
    /// Keys of settings with G-code that differs from the parent's. It moves the printer, so tell the user when the file comes
    /// from someone else.
    public let gcode: [String]
    /// What is not as in the file.
    public let warnings: [Warning]
    /// Always false before the import.
    public let imported: Bool

    enum CodingKeys: String, CodingKey { case kind, name, parent, exists, problem, vendor, gcode, warnings, imported }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decodeIfPresent(String.self, forKey: .kind).map { name in
            guard let kind = PresetKind(contractName: name) else {
                throw DecodingError.dataCorruptedError(forKey: .kind, in: c, debugDescription: "Unknown kind \(name)")
            }
            return kind
        }
        name = try c.decode(String.self, forKey: .name)
        parent = try c.decodeIfPresent(String.self, forKey: .parent)
        exists = try c.decode(Bool.self, forKey: .exists)
        problem = try c.decodeIfPresent(String.self, forKey: .problem)
        vendor = try c.decodeIfPresent(String.self, forKey: .vendor)
        gcode = try c.decode([String].self, forKey: .gcode)
        warnings = try c.decode([Warning].self, forKey: .warnings)
        imported = try c.decodeIfPresent(Bool.self, forKey: .imported) ?? false
    }
}

/// The document around them.
struct FilePresets: Decodable {
    let presets: [FilePreset]
}

/// `sc_selection_json`
public struct PresetSelection: Decodable, Sendable, Equatable {
    public let printer: String
    public let process: String
    public let filaments: [String]
}

/// `sc_file_settings_json`: what a 3MF project was saved with, by the names in the file.
public struct FileSettings: Decodable, Sendable, Equatable {
    public let printer: String
    public let process: String
    public let filaments: [String]
    /// Has the presets of this printer. Nil when this app does not know the printer.
    public let vendor: String?
    /// Whether the presets of the vendor are installed. Applying the settings installs them.
    public let installed: Bool
}

/// `sc_file_settings_apply`: what became of the settings of a 3MF project.
public struct AppliedFileSettings: Decodable, Sendable, Equatable {
    public struct Match: Decodable, Sendable, Equatable {
        /// In the file.
        public let name: String
        /// The selected one. Differs when a person made the preset in the file: then it is the one that preset is based on, or
        /// a similar one, and the differences are changed settings.
        public let preset: String
    }

    public struct Warning: Decodable, Sendable, Equatable {
        public let text: String
        public let setting: String?
    }

    public let printer: Match
    public let process: Match
    public let filaments: [Match]
    /// Keys of changed settings with G-code. It moves the printer, so tell the user when the file comes from someone else.
    public let gcode: [String]
    /// What could not be taken over.
    public let warnings: [Warning]
}

/// `sc_project_object_take_over`
struct TakenOver: Decodable {
    let warnings: [AppliedFileSettings.Warning]
}

public struct PlatePoint: Sendable, Equatable {
    public let x: Double
    public let y: Double
}

/// A kind of plate a person can put on the bed. It decides the bed temperature.
public struct PlateType: Decodable, Sendable, Equatable, Identifiable {
    /// For `selectPlateType`, for example "Cool Plate".
    public let id: String
    /// For people, in English: "Smooth Cool Plate".
    public let label: String

    enum CodingKeys: String, CodingKey { case id = "type", label }
}

/// `sc_plate_json`, in plate coordinates.
public struct BuildPlate: Decodable, Sendable, Equatable {
    public internal(set) var shape: [PlatePoint]
    public let exclude: [PlatePoint]
    public let height: Double
    /// The ID of the plate type on the bed.
    public internal(set) var type: String
    /// What a person can choose from. Empty when the printer has no choice: show nothing then.
    public let types: [PlateType]

    enum CodingKeys: String, CodingKey { case shape, exclude, height, type, types }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        shape = try Self.points(c.decode([[Double]].self, forKey: .shape), in: c, key: .shape)
        exclude = try Self.points(c.decodeIfPresent([[Double]].self, forKey: .exclude) ?? [], in: c, key: .exclude)
        height = try c.decode(Double.self, forKey: .height)
        type = try c.decode(String.self, forKey: .type)
        types = try c.decode([PlateType].self, forKey: .types)
    }

    private static func points(_ pairs: [[Double]], in c: KeyedDecodingContainer<CodingKeys>, key: CodingKeys) throws -> [PlatePoint] {
        try pairs.map { pair in
            guard pair.count == 2 else {
                throw DecodingError.dataCorruptedError(forKey: key, in: c, debugDescription: "A point needs two numbers")
            }
            return PlatePoint(x: pair[0], y: pair[1])
        }
    }

    /// Bounding box of the shape.
    public var bounds: (min: PlatePoint, max: PlatePoint) {
        let xs = shape.map(\.x), ys = shape.map(\.y)
        return (PlatePoint(x: xs.min() ?? 0, y: ys.min() ?? 0), PlatePoint(x: xs.max() ?? 0, y: ys.max() ?? 0))
    }
}

public struct ProjectID: Hashable, Sendable {
    public let rawValue: UInt64
    public init(rawValue: UInt64) { self.rawValue = rawValue }
}

public typealias ObjectID = UInt64
public typealias PartID = UInt64

/// Something an object is made of, or that changes how it is printed.
public struct ModelPart: Decodable, Sendable, Equatable, Identifiable {
    public enum PartType: String, Codable, Sendable {
        /// The only type that is printed.
        case part
        /// Cut out of the object.
        case negative
        /// Gives its filament and settings to what it overlaps.
        case modifier
        case supportBlocker, supportEnforcer
        /// Where the seam should be.
        case seam
    }

    /// What a part was made of, see `SlicerEngine.embossed`.
    public enum EmbossKind: String, Codable, Sendable { case text, drawing }

    public let id: PartID
    public let name: String
    public let type: PartType
    /// Nil for a part that is neither a text nor a drawing.
    public let emboss: EmbossKind?
    public let triangles: Int
    /// A slot, or nil for the filament of the object.
    public let filament: Int?
    /// The keys of the part's own settings.
    public let changed: [String]
    /// Width, depth and height in millimetres of the box around the part as it stands on the plate.
    public let size: [Double]
    /// For `SlicerEngine.placePart`. Unlike that of an object, `position` is the middle of the part also in z, so do not use
    /// `ObjectPlacement.laid(on:)` with it.
    public let placement: ObjectPlacement
    /// From the part's own coordinates to the plate. It works with the mesh of the part as that of the object does with its mesh,
    /// and changes when the object is placed.
    public let matrix: simd_double4x4

    /// The other types have neither settings nor a filament.
    public var hasSettings: Bool { type == .part || type == .modifier }

    private enum CodingKeys: String, CodingKey { case id, name, type, emboss, triangles, filament, changed, size, matrix }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(PartID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        type = try c.decode(PartType.self, forKey: .type)
        emboss = try c.decodeIfPresent(EmbossKind.self, forKey: .emboss)
        triangles = try c.decode(Int.self, forKey: .triangles)
        filament = try c.decode(Int?.self, forKey: .filament)
        changed = try c.decode([String].self, forKey: .changed)
        size = try c.decode([Double].self, forKey: .size)
        placement = try ObjectPlacement(from: decoder)
        matrix = try c.decodeMatrix(forKey: .matrix)
    }
}

/// Layers of an object between two heights, with a layer height, settings and a filament of their own. See
/// `SlicerEngine.addLayerRange`.
public struct LayerRange: Decodable, Sendable, Equatable, Identifiable {
    /// Goes where the functions for settings and filaments take a `part`. No part has the same one.
    public let id: PartID
    /// Millimetres above the plate.
    public let from: Double
    public let to: Double
    /// A slot, or nil for the filament of the object.
    public let filament: Int?
    /// The keys of its own settings. "layer_height" is always one of them.
    public let changed: [String]
}

private extension ObjectPlacement {
    enum CodingKeys: String, CodingKey { case position, rotation, scale }

    /// Its numbers stand beside the others of an object or part.
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(position: try c.decode(SIMD3<Double>.self, forKey: .position), rotation: try c.decode(SIMD3<Double>.self, forKey: .rotation),
                  scale: try c.decode(SIMD3<Double>.self, forKey: .scale))
    }
}

private extension KeyedDecodingContainer {
    /// From 16 numbers, column by column.
    func decodeMatrix(forKey key: Key) throws -> simd_double4x4 {
        let m = try decode([Double].self, forKey: key)
        guard m.count == 16 else {
            throw DecodingError.dataCorruptedError(forKey: key, in: self, debugDescription: "A matrix needs 16 numbers")
        }
        return simd_double4x4(columns: (SIMD4(m[0...3]), SIMD4(m[4...7]), SIMD4(m[8...11]), SIMD4(m[12...15])))
    }
}

/// `sc_file_content`: what a 3MF project can say about an object besides its shape.
public struct FileContent: OptionSet, Decodable, Sendable, Hashable {
    /// Settings and filaments of the object, its parts and ranges of its layers.
    public static let settings = FileContent(rawValue: 1) // SC_FILE_SETTINGS
    /// Supports, seams, filaments and fuzzy skin painted on it.
    public static let painting = FileContent(rawValue: 2) // SC_FILE_PAINTING
    /// Where it stands on the plate, turned and scaled as in the file.
    public static let places = FileContent(rawValue: 4)   // SC_FILE_PLACES

    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }

    public init(from decoder: any Decoder) throws {
        let names = try decoder.singleValueContainer().decode([String].self)
        self = names.reduce(into: []) { $0.formUnion(["settings": .settings, "painting": .painting, "places": .places][$1] ?? []) }
    }
}

/// `sc_file_plates_json`: a plate of a 3MF project.
public struct FilePlate: Decodable, Sendable, Equatable, Identifiable {
    /// For `addFile`. Starts at 1.
    public let number: Int
    /// Can be empty.
    public let name: String
    /// A name for each copy on the plate.
    public let objects: [String]
    /// The keys of the plate's own settings, for `takeOverPlate`.
    public let settings: [String]

    public var id: Int { number }
}

/// `sc_project_split_to_objects`
public struct SplitResult: Decodable, Sendable, Equatable {
    /// The new objects. Empty when the object is in one piece; nothing has changed then.
    public let objects: [ObjectID]
    /// Those of them that would float. They are down on the plate now, and can overlap others: `arrange` finds free places.
    public let dropped: [ObjectID]
}

/// `sc_project_objects_json`
public struct ModelObject: Decodable, Sendable, Equatable, Identifiable {
    public let id: ObjectID
    public let name: String
    public let instances: Int
    public let triangles: Int
    /// Width, depth and height in millimetres of the box around the object as it stands on the plate.
    public let size: [Double]
    public let placement: ObjectPlacement
    /// From the object's own coordinates to the plate. A mesh read while this was `a` can be drawn with
    /// `b * a.inverse` when it is `b`, without reading the mesh again.
    public let matrix: simd_double4x4
    /// The slot. Parts can have another one.
    public let filament: Int
    /// The keys of the object's own settings. Parts have theirs.
    public let changed: [String]
    public let parts: [ModelPart]
    public let layerRanges: [LayerRange]
    /// What is painted on its surface, see `SlicerEngine.openPainting`.
    public let painted: Set<PaintKind>
    /// What `takeOver` can take from the object's file. Empty when there is nothing to ask about.
    public let fileContent: FileContent

    enum CodingKeys: String, CodingKey {
        case id, name, instances, triangles, size, matrix, filament, changed, parts, layerRanges, painted
        case fileContent = "file"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(ObjectID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        instances = try c.decode(Int.self, forKey: .instances)
        triangles = try c.decode(Int.self, forKey: .triangles)
        size = try c.decode([Double].self, forKey: .size)
        placement = try ObjectPlacement(from: decoder)
        matrix = try c.decodeMatrix(forKey: .matrix)
        filament = try c.decode(Int.self, forKey: .filament)
        changed = try c.decode([String].self, forKey: .changed)
        parts = try c.decode([ModelPart].self, forKey: .parts)
        layerRanges = try c.decode([LayerRange].self, forKey: .layerRanges)
        painted = Set(try c.decode([String].self, forKey: .painted).compactMap { PaintKind.names[$0] })
        fileContent = try c.decode(FileContent.self, forKey: .fileContent)
    }
}

/// When `SlicerEngine.simplify` stops: at whichever comes first. At least one of them has to be set.
public struct SimplifyLimit: Sendable, Equatable {
    /// How far the surface may move, squared, in the object's own coordinates without its scale. 0 sets no limit.
    public var maxError: Double
    /// The share of the triangles that is kept in each part, 0 to 1. 0 sets no limit.
    public var keep: Double

    public init(maxError: Double = 0, keep: Double = 0) {
        self.maxError = maxError
        self.keep = keep
    }

    /// The levels of detail in the desktop app, from "Extra high" to "Extra low". Its slider starts in the middle.
    public static let levels = [0.001, 0.01, 0.1, 0.5, 1].map { SimplifyLimit(maxError: $0) }
}

/// `sc_mesh`: the object as it stands on the plate, ready for a vertex buffer.
public struct ObjectMesh: Sendable, Equatable {
    /// x, y, z for each vertex.
    public let positions: [Float]
    /// Three for each triangle.
    public let indices: [UInt32]

    public init(positions: [Float], indices: [UInt32]) {
        self.positions = positions
        self.indices = indices
    }

    public var vertexCount: Int { positions.count / 3 }
    public var triangleCount: Int { indices.count / 3 }
}

/// One call of the job's progress callback.
public struct SliceProgress: Sendable, Equatable {
    /// 0 to 100. Never goes down during one job.
    public let percent: Int
    /// What the engine is doing, in English.
    public let stage: String

    public init(percent: Int, stage: String) {
        self.percent = percent
        self.stage = stage
    }
}

/// `sc_result_summary_json`
public struct SliceSummary: Decodable, Sendable, Equatable {
    public struct FilamentUse: Decodable, Sendable, Equatable {
        public let slot: Int
        /// Millimetres.
        public let length: Double
        /// Grams.
        public let weight: Double
    }

    public struct Warning: Decodable, Sendable, Equatable {
        public let text: String
        public let setting: String?
        /// The G-code must not be printed, for example because it leaves the plate.
        public let blocking: Bool

        enum CodingKeys: String, CodingKey { case text, setting, blocking }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            text = try c.decode(String.self, forKey: .text)
            setting = try c.decodeIfPresent(String.self, forKey: .setting)
            blocking = try c.decodeIfPresent(Bool.self, forKey: .blocking) ?? false
        }
    }

    /// Seconds.
    public let time: Double
    public let layers: Int
    public let filaments: [FilamentUse]
    public let warnings: [Warning]
    /// Suggested file name for the G-code.
    public let filename: String

    enum CodingKeys: String, CodingKey { case time, layers, filaments, warnings, filename }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        time = try c.decode(Double.self, forKey: .time)
        layers = try c.decode(Int.self, forKey: .layers)
        filaments = try c.decodeIfPresent([FilamentUse].self, forKey: .filaments) ?? []
        warnings = try c.decodeIfPresent([Warning].self, forKey: .warnings) ?? []
        filename = try c.decode(String.self, forKey: .filename)
    }
}
