import Foundation
import simd

/// A plane that cuts an object, in millimetres on the plate.
public struct CutPlane: Sendable, Hashable {
    /// Any point of the plane. Grooves have it in their middle.
    public var point: SIMD3<Double>
    /// Points to the upper half. Of any length but 0.
    public var normal: SIMD3<Double>

    public init(point: SIMD3<Double>, normal: SIMD3<Double> = [0, 0, 1]) {
        self.point = point
        self.normal = normal
    }

    /// Whether it goes through an object, with the same answer as `SlicerEngine.cut`. It looks at every corner, so call it while
    /// the user moves the plane, but not for each frame: a million triangles take about a millisecond in a release build.
    public func cuts(_ mesh: ObjectMesh) -> Bool { cuts(mesh.positions) }

    /// The same for x, y, z of each corner. `matrix` brings them to the plate.
    public func cuts(_ positions: some Collection<Float>, matrix: simd_double4x4 = matrix_identity_double4x4) -> Bool {
        let normal = simd_normalize(normal), linear = simd_double3x3(columns: (matrix[0].xyz, matrix[1].xyz, matrix[2].xyz))
        let along = SIMD3<Float>(linear.transpose * normal), offset = Float(simd_dot(normal, matrix[3].xyz - point))
        return positions.withContiguousStorageIfAvailable { values in
            var lowest: Float = 0, highest: Float = 0
            for i in stride(from: 0, to: values.count - 2, by: 3) {
                let distance = values[i] * along.x + values[i + 1] * along.y + values[i + 2] * along.z + offset
                lowest = min(lowest, distance)
                highest = max(highest, distance)
            }
            return lowest < -Self.leastHalf && highest > Self.leastHalf
        } ?? cuts(Array(positions), matrix: matrix)
    }

    /// The plane must go this far into an object, in millimetres.
    private static let leastHalf: Float = 0.01
}

private extension SIMD4<Double> {
    var xyz: SIMD3<Double> { [x, y, z] }
}

/// Holds two halves together. The values are those the desktop app begins with, in millimetres.
public struct CutConnector: Sendable, Hashable {
    public enum Kind: Int, Sendable, CaseIterable {
        /// A pin on the lower half and a hole in the upper one.
        case plug
        /// Holes in both halves, and a pin that is an object of its own.
        case dowel
        /// A round springy pin on the lower half that snaps into the upper one.
        case snap
    }

    public enum Shape: Int, Sendable, CaseIterable { case circle, triangle, square, hexagon }

    /// On the plate. Only its place along the plane counts, not how far it is from it.
    public var position: SIMD3<Double>
    public var kind: Kind
    /// A snap is always a circle.
    public var shape: Shape
    /// Half as wide at the end. Only for a plug.
    public var isTapered: Bool
    /// Of the circle through the corners.
    public var diameter: Double
    /// How far it reaches into a half. At least the diameter for a snap.
    public var depth: Double
    /// How much wider the holes are.
    public var diameterTolerance: Double
    /// How much deeper the holes are.
    public var depthTolerance: Double
    /// Degrees around the normal of the plane.
    public var angle: Double

    public init(position: SIMD3<Double>, kind: Kind = .plug, shape: Shape = .circle, isTapered: Bool = false, diameter: Double = 2.5,
                depth: Double = 3, diameterTolerance: Double = 0, depthTolerance: Double = 0.1, angle: Double = 0) {
        self.position = position
        self.kind = kind
        self.shape = shape
        self.isTapered = isTapered
        self.diameter = diameter
        self.depth = depth
        self.diameterTolerance = diameterTolerance
        self.depthTolerance = depthTolerance
        self.angle = angle
    }
}

/// A dovetail instead of a flat cut: tongues on the upper half slide into grooves of the lower one. They run along the y axis of
/// the plate when the normal points up, and the plane is in the middle of their depth. Lengths are in millimetres, angles in
/// degrees.
public struct CutGroove: Sendable, Hashable {
    public var depth: Double
    /// Of a tongue where it begins.
    public var width: Double
    /// Between the sides and the plane, 30 to 120. Below 90 a tongue gets wider towards its end.
    public var flapAngle: Double
    /// Up to 15. Each side leans inwards by so much along the groove, which then has only one way in.
    public var taperAngle: Double
    /// Around the normal.
    public var direction: Double
    /// How much shorter the tongues are.
    public var depthTolerance: Double
    /// How much narrower they are.
    public var widthTolerance: Double
    public var count: Int
    /// Between grooves where they are widest.
    public var gap: Double

    public init(depth: Double = 5, width: Double = 20, flapAngle: Double = 60, taperAngle: Double = 0, direction: Double = 0,
                depthTolerance: Double = 0.1, widthTolerance: Double = 0.1, count: Int = 1, gap: Double = 10) {
        self.depth = depth
        self.width = width
        self.flapAngle = flapAngle
        self.taperAngle = taperAngle
        self.direction = direction
        self.depthTolerance = depthTolerance
        self.widthTolerance = widthTolerance
        self.count = count
        self.gap = gap
    }
}

/// `sc_cut`
public struct ObjectCut: Sendable, Hashable {
    /// What becomes of a half.
    public enum Half: Int, Sendable, CaseIterable {
        case discard
        /// As it was, down on the plate.
        case keep
        /// Turned so that it lies on the cut.
        case onCut
        /// Upside down.
        case flip
    }

    public var plane: CutPlane
    /// The side the normal points to.
    public var upper: Half
    public var lower: Half
    /// The halves stay one object and become parts of it. Ignores `upper` and `lower`.
    public var asParts: Bool
    /// Only when both halves are kept as objects.
    public var connectors: [CutConnector]
    /// Nil for a flat cut. Not together with connectors or `asParts`.
    public var groove: CutGroove?

    public init(_ plane: CutPlane, upper: Half = .keep, lower: Half = .keep, asParts: Bool = false, connectors: [CutConnector] = [],
                groove: CutGroove? = nil) {
        self.plane = plane
        self.upper = upper
        self.lower = lower
        self.asParts = asParts
        self.connectors = connectors
        self.groove = groove
    }
}

/// `sc_project_cut`
public struct CutResult: Decodable, Sendable, Equatable {
    /// Nil when it is not kept.
    public let upper: ObjectID?
    public let lower: ObjectID?
    public let dowels: [ObjectID]
    /// Those of the new objects that have holes in their surface, because the model had some. They can print badly.
    public let open: [ObjectID]
}

/// `sc_project_cut_check_json`
public struct CutCheck: Decodable, Sendable, Equatable {
    public struct Connector: Decodable, Sendable, Equatable {
        public enum Problem: String, Decodable, Sendable {
            /// Not on the section, or only in part.
            case outside
            /// Would come out of the object.
            case tooDeep = "too_deep"
            /// With another connector.
            case overlap
        }

        /// Nil when it can be there.
        public let problem: Problem?
        /// Its edge on the plane.
        public let outline: [SIMD3<Double>]
    }

    /// False when the plane misses the object or only touches it.
    public let hits: Bool
    /// Closed lines where the plane meets the surface, holes too.
    public let section: [[SIMD3<Double>]]
    /// In the order of the cut.
    public let connectors: [Connector]
    /// False when an edge of a groove misses the object.
    public let grooveFits: Bool

    enum CodingKeys: String, CodingKey {
        case hits, section, connectors
        case grooveFits = "groove_fits"
    }
}
