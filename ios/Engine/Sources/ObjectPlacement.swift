import Foundation
import simd

/// `sc_arrange_options`
public struct ArrangeOptions: Sendable, Equatable {
    /// Millimetres between objects. 0 leaves it to the engine, which makes room for brim and supports.
    public var spacing: Double
    /// Whether objects can be turned around z to fit better.
    public var allowRotation: Bool

    public init(spacing: Double = 0, allowRotation: Bool = false) {
        self.spacing = spacing
        self.allowRotation = allowRotation
    }
}

/// `sc_project_arrange`
struct ArrangeResult: Decodable {
    let outside: [ObjectID]
}

/// `sc_placement`: how an object stands on the plate. It is scaled first, then rotated around its own centre, then moved.
public struct ObjectPlacement: Sendable, Equatable {
    /// x and y of the centre it rotates around, and the height of its lowest point above the plate. The height is 0, or
    /// less for an object that is sunk into the plate. What is below the plate is not printed.
    public var position: SIMD3<Double>
    /// Degrees around the plate's x axis, then y, then z. Adding to z turns the object on the plate. For a turn around
    /// another axis use `rotated(by:around:)`, because the angles of a rotated object cannot just be added up.
    public var rotation: SIMD3<Double>
    /// Along the object's own axes; 1 is the size in the file.
    public var scale: SIMD3<Double>

    public init(position: SIMD3<Double>, rotation: SIMD3<Double> = .zero, scale: SIMD3<Double> = .one) {
        self.position = position
        self.rotation = rotation
        self.scale = scale
    }

    /// The rotation as a matrix.
    public var rotationMatrix: simd_double3x3 {
        let angles = rotation * .pi / 180
        func turn(_ angle: Double, _ axis: SIMD3<Double>) -> simd_double3x3 { simd_double3x3(simd_quatd(angle: angle, axis: axis)) }
        return turn(angles.z, [0, 0, 1]) * turn(angles.y, [0, 1, 0]) * turn(angles.x, [1, 0, 0])
    }

    /// The same placement after a turn around an axis of the plate, for example `[1, 0, 0]`, through the object's centre.
    public func rotated(by degrees: Double, around axis: SIMD3<Double>) -> ObjectPlacement {
        var turned = self
        let turn = simd_double3x3(simd_quatd(angle: degrees * .pi / 180, axis: simd_normalize(axis)))
        turned.rotation = Self.angles(of: turn * rotationMatrix)
        return turned
    }

    /// The same placement turned so that a side lies on the plate. `side` is the direction it faces now.
    public func laid(on side: SIMD3<Double>) -> ObjectPlacement {
        let side = simd_normalize(side), down = SIMD3<Double>(0, 0, -1)
        var laid = self
        laid.position.z = 0
        // A half turn has no single axis, so name one.
        let turn = simd_dot(side, down) < -1 + 1e-9 ? simd_quatd(angle: .pi, axis: [1, 0, 0]) : simd_quatd(from: side, to: down)
        laid.rotation = Self.angles(of: simd_double3x3(turn) * rotationMatrix)
        return laid
    }

    /// The angles the core reports for a rotation: y is between -90 and 90 degrees.
    static func angles(of m: simd_double3x3) -> SIMD3<Double> {
        let y = atan2(-m[0][2], hypot(m[0][0], m[0][1]))
        // At 90 degrees x and z turn around the same axis, so one of them is enough.
        let isUpright = abs(abs(y) - .pi / 2) < 1e-7
        let x = isUpright ? 0 : atan2(m[1][2], m[2][2])
        let z = isUpright ? atan2(-m[1][0], m[1][1]) : atan2(m[0][1], m[0][0])
        return SIMD3(x, y, z) * 180 / .pi
    }
}
