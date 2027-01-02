import simd

/// What `SlicerEngine` has found to measure. Everything is in millimetres on the plate, as the objects stood when it was found.
public struct MeasuredFeature: Sendable, Equatable, Identifiable {
    public enum Shape: Sendable, Equatable {
        case point(SIMD3<Double>)
        /// `center` is the middle of the regular polygon the edge belongs to, such as a hexagon.
        case edge(from: SIMD3<Double>, to: SIMD3<Double>, center: SIMD3<Double>?)
        case circle(center: SIMD3<Double>, normal: SIMD3<Double>, radius: Double)
        /// A flat surface. `SlicerEngine.surface(of:in:)` has its triangles.
        case plane(point: SIMD3<Double>, normal: SIMD3<Double>)
    }

    /// Only within its measuring.
    public let id: UInt64
    public let shape: Shape
}

/// The result of `SlicerEngine.measure`: what the desktop app shows for two features.
public struct MeasuringResult: Decodable, Sendable, Equatable {
    public struct Distance: Decodable, Sendable, Equatable {
        public let value: Double
        public let from: SIMD3<Double>
        public let to: SIMD3<Double>
    }

    /// Goes from `from` to `to` around `center`.
    public struct Angle: Decodable, Sendable, Equatable {
        public let degrees: Double
        public let center: SIMD3<Double>
        public let from: SIMD3<Double>
        public let to: SIMD3<Double>
    }

    /// At a right angle where there is one; an edge or surface then goes on beyond its ends. Circles count from their centre, but
    /// from their line when the other one is a surface.
    public let distance: Distance?
    /// The way to the nearest point that really is there, when that is longer than `distance`.
    public let direct: Distance?
    /// nil when both are parallel or one has no direction.
    public let angle: Angle?
}

/// Names an open measuring.
public struct MeasuringID: RawRepresentable, Hashable, Sendable {
    public let rawValue: UInt64
    public init(rawValue: UInt64) { self.rawValue = rawValue }
}

extension MeasuredFeature: Decodable {
    private enum CodingKeys: String, CodingKey { case id, type, point, from, to, center, normal, radius }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func vector(_ key: CodingKeys) throws -> SIMD3<Double> { try c.decode(SIMD3<Double>.self, forKey: key) }
        id = try c.decode(UInt64.self, forKey: .id)
        shape = switch try c.decode(String.self, forKey: .type) {
        case "point": .point(try vector(.point))
        case "edge": .edge(from: try vector(.from), to: try vector(.to), center: try c.decodeIfPresent(SIMD3<Double>.self, forKey: .center))
        case "circle": .circle(center: try vector(.center), normal: try vector(.normal), radius: try c.decode(Double.self, forKey: .radius))
        case "plane": .plane(point: try vector(.point), normal: try vector(.normal))
        case let other: throw DecodingError.dataCorruptedError(forKey: .type, in: c, debugDescription: "Unknown feature \(other)")
        }
    }
}
