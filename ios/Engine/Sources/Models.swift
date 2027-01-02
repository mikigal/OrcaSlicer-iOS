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

    enum CodingKeys: String, CodingKey { case id, name, instances, triangles, size, position, rotation, scale, matrix }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(ObjectID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        instances = try c.decode(Int.self, forKey: .instances)
        triangles = try c.decode(Int.self, forKey: .triangles)
        size = try c.decode([Double].self, forKey: .size)
        placement = ObjectPlacement(position: try c.decode(SIMD3<Double>.self, forKey: .position),
                                    rotation: try c.decode(SIMD3<Double>.self, forKey: .rotation),
                                    scale: try c.decode(SIMD3<Double>.self, forKey: .scale))
        let m = try c.decode([Double].self, forKey: .matrix)
        guard m.count == 16 else {
            throw DecodingError.dataCorruptedError(forKey: .matrix, in: c, debugDescription: "A matrix needs 16 numbers")
        }
        matrix = simd_double4x4(columns: (SIMD4(m[0...3]), SIMD4(m[4...7]), SIMD4(m[8...11]), SIMD4(m[12...15])))
    }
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
