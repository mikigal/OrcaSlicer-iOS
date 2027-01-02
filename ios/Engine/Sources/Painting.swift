import CSlicerCore
import simd

/// `sc_paint_kind`: what is painted on the surface of an object. Each kind is on its own, so one place can have several.
/// The value 0 always stands for a place that is not painted.
public enum PaintKind: Int32, Sendable, CaseIterable {
    /// 1: supports are wanted here, 2: none here. Needs the process setting "enable_support"; with a manual "support_type" there
    /// are supports only where the value is 1.
    case supports = 0   // SC_PAINT_SUPPORTS
    /// 1: the seam should be here, 2: not here.
    case seam = 1       // SC_PAINT_SEAM
    /// The filament slot + 1.
    case filaments = 2  // SC_PAINT_FILAMENTS
    /// 1: a rough surface.
    case fuzzySkin = 3  // SC_PAINT_FUZZY_SKIN

    /// As in `sc_project_objects_json`.
    static let names: [String: PaintKind] = ["supports": .supports, "seam": .seam, "filaments": .filaments, "fuzzySkin": .fuzzySkin]
}

/// `sc_brush`: how `SlicerEngine.paint` paints. Lengths are on the plate, also for an object that is scaled.
public struct PaintBrush: Sendable, Equatable {
    public enum Shape: Sendable, Equatable {
        /// Everything within `radius`, also around an edge.
        case sphere(radius: Float)
        /// What a person sees within `radius`, looking from `camera`, a point in the coordinates of the plate.
        case circle(radius: Float, camera: SIMD3<Float>)
        /// One triangle.
        case triangle
        /// The surface around the point, up to edges sharper than `angle` in degrees; 180 ignores all edges. With
        /// `PaintKind.filaments` also only as far as it has the same colour.
        case fill(angle: Float)
        /// All around the object, from the height of the point to `height` above it.
        case band(height: Float)
    }

    public var shape: Shape
    /// What to paint, see `PaintKind`. 0 takes painting away.
    public var value: Int
    /// Paints only what hangs over more than a wall with this angle to the plate, in degrees. 0 paints everywhere.
    public var overhangs: Float

    public init(_ shape: Shape, value: Int, overhangs: Float = 0) {
        self.shape = shape
        self.value = value
        self.overhangs = overhangs
    }
}

/// `sc_surface_hit`: a point a person touched on an object.
public struct SurfaceHit: Sendable, Equatable {
    /// In `SlicerEngine.mesh(of:in:)`.
    public var triangle: Int
    /// On the plate, for the object as it stands now.
    public var point: SIMD3<Float>

    public init(triangle: Int, point: SIMD3<Float>) {
        self.triangle = triangle
        self.point = point
    }
}

/// An object that is being painted, see `SlicerEngine.openPainting`.
public struct PaintingID: Hashable, Sendable {
    public let rawValue: UInt64
    public init(rawValue: UInt64) { self.rawValue = rawValue }
}
