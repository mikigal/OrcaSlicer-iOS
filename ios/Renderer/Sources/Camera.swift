import simd

/// Same layout as `Uniforms` in Shaders.metal.txt.
struct Uniforms {
    var viewProjection: simd_float4x4
    var cameraPosition: SIMD4<Float>
    var lightDirection: SIMD4<Float>
    var pixelSize: Float
    /// A raw value of ToolpathColoring, the range of its values, and a bit for each hidden role.
    var coloring: UInt32 = 0
    var low: Float = 0
    var high: Float = 1
    var hidden: UInt32 = 0
}

/// Looks at a point of the plate from a distance. Millimetres and radians.
public struct Camera: Sendable, Equatable {
    public var target: SIMD3<Float>
    public var distance: Float
    /// Around the vertical axis.
    public var yaw: Float
    /// Above the plate.
    public var pitch: Float
    /// The part of the view's width, 0 to 1, that something covers on the right. The target is in the middle of the rest.
    public var covered: Float = 0

    static let fieldOfView: Float = 45 * .pi / 180

    public init(target: SIMD3<Float>, distance: Float, yaw: Float = -.pi / 2 - 0.35, pitch: Float = 0.6) {
        self.target = target
        self.distance = distance
        self.yaw = yaw
        self.pitch = pitch
    }

    /// Shows a box completely. By default from the front, a little from the left and above.
    public static func fitting(min lo: SIMD3<Float>, max hi: SIMD3<Float>, aspect: Float, yaw: Float = -.pi / 2 - 0.35, pitch: Float = 0.6) -> Camera {
        let radius = max(simd_length(hi - lo) / 2, 1)
        let half = min(fieldOfView / 2, atan(tan(fieldOfView / 2) * aspect))
        return Camera(target: (lo + hi) / 2, distance: radius / sin(half), yaw: yaw, pitch: pitch)
    }

    // MARK: Gestures. Sizes are in points of a view `height` points high.

    public mutating func orbit(by translation: SIMD2<Float>) {
        yaw -= translation.x * 0.008
        pitch = min(max(pitch + translation.y * 0.008, -0.3), 1.55)
    }

    /// Moves the picture with the fingers.
    public mutating func pan(by translation: SIMD2<Float>, height: Float) {
        let (right, up, _) = axes
        let scale = 2 * distance * tan(Self.fieldOfView / 2) / height
        target += (up * translation.y - right * translation.x) * scale
    }

    public mutating func zoom(by factor: Float) {
        distance = min(max(distance / factor, 5), 4000)
    }

    // MARK: Touches

    /// The line of sight through a point of the view. Sizes are in points.
    public func ray(at point: SIMD2<Float>, width: Float, height: Float) -> Ray {
        let (right, up, back) = axes
        let scale = tan(Self.fieldOfView / 2) / (height / 2)
        let direction = -back + right * ((point.x - width * (1 - covered) / 2) * scale) + up * ((height / 2 - point.y) * scale)
        return Ray(origin: position, direction: simd_normalize(direction))
    }

    // MARK: Matrices

    public var position: SIMD3<Float> {
        target + distance * SIMD3(cos(pitch) * cos(yaw), cos(pitch) * sin(yaw), sin(pitch))
    }

    private var axes: (right: SIMD3<Float>, up: SIMD3<Float>, back: SIMD3<Float>) {
        let back = simd_normalize(position - target)
        let right = simd_normalize(simd_cross(SIMD3(0, 0, 1), back))
        return (right, simd_cross(back, right), back)
    }

    func viewProjection(aspect: Float) -> simd_float4x4 {
        let eye = position, (right, up, back) = axes
        let view = simd_float4x4(SIMD4(right.x, up.x, back.x, 0), SIMD4(right.y, up.y, back.y, 0), SIMD4(right.z, up.z, back.z, 0),
                                 SIMD4(-simd_dot(right, eye), -simd_dot(up, eye), -simd_dot(back, eye), 1))
        // Reversed depth with a far plane at infinity keeps thin layers apart at any distance.
        let near = max(0.1, distance * 0.01), f = 1 / tan(Self.fieldOfView / 2)
        let projection = simd_float4x4(SIMD4(f / aspect, 0, 0, 0), SIMD4(0, f, 0, 0), SIMD4(covered, 0, 0, -1), SIMD4(0, 0, near, 0))
        return projection * view
    }

    func uniforms(width: Int, height: Int) -> Uniforms {
        let light = simd_normalize(simd_normalize(position - target) + SIMD3(0, 0, 0.8))
        return Uniforms(viewProjection: viewProjection(aspect: Float(width) / Float(max(1, height))),
                        cameraPosition: SIMD4(position, 1), lightDirection: SIMD4(light, 0),
                        pixelSize: 2 * tan(Self.fieldOfView / 2) / Float(max(1, height)))
    }
}
