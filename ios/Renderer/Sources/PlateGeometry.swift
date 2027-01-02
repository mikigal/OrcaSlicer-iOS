import Foundation
import Metal
import simd
import SlicerEngine

/// The build plate with a grid, and the areas the nozzle cannot use.
public final class PlateGeometry: @unchecked Sendable { // nothing changes after init
    let surface: any MTLBuffer
    let surfaceCount: Int
    let excluded: (any MTLBuffer)?
    let excludedCount: Int
    let grid: any MTLBuffer
    let gridCount: Int
    public let bounds: (min: SIMD3<Float>, max: SIMD3<Float>)

    public init?(plate: BuildPlate, device: any MTLDevice) {
        let shape = plate.shape.map { SIMD2(Float($0.x), Float($0.y)) }
        // Just below the models, which stand on zero.
        let surface = Self.fan(shape, z: -0.06), grid = Self.gridLines(shape, spacing: 10, z: -0.03)
        let excluded = Self.fan(plate.exclude.map { SIMD2(Float($0.x), Float($0.y)) }, z: -0.045)
        func buffer(_ points: [Float]) -> (any MTLBuffer)? {
            points.isEmpty ? nil : device.makeBuffer(bytes: points, length: points.count * 4, options: .storageModeShared)
        }
        guard let surfaceBuffer = buffer(surface), let gridBuffer = buffer(grid) else { return nil }
        self.surface = surfaceBuffer
        surfaceCount = surface.count / 3
        self.grid = gridBuffer
        gridCount = grid.count / 3
        self.excluded = buffer(excluded)
        excludedCount = excluded.count / 3
        let (lo, hi) = plate.bounds
        bounds = (SIMD3(Float(lo.x), Float(lo.y), 0), SIMD3(Float(hi.x), Float(hi.y), 0))
    }

    /// Triangles around the centre. Right for the convex plates of all printers so far.
    static func fan(_ shape: [SIMD2<Float>], z: Float) -> [Float] {
        guard shape.count >= 3 else { return [] }
        let center = shape.reduce(.zero, +) / Float(shape.count)
        return shape.indices.flatMap { i -> [Float] in
            let a = shape[i], b = shape[(i + 1) % shape.count]
            return [center.x, center.y, z, a.x, a.y, z, b.x, b.y, z]
        }
    }

    /// Lines every `spacing` millimetres, cut at the outline, and the outline itself.
    static func gridLines(_ shape: [SIMD2<Float>], spacing: Float, z: Float) -> [Float] {
        guard shape.count >= 3 else { return [] }
        var out: [Float] = []
        for axis in 0...1 {
            let values = shape.map { $0[axis] }
            var position = (values.min()! / spacing).rounded(.down) * spacing + spacing
            while position < values.max()! {
                // Where this line crosses the outline, in pairs: in and out.
                let crossings = shape.indices.compactMap { i -> Float? in
                    let a = shape[i], b = shape[(i + 1) % shape.count]
                    guard (a[axis] <= position) != (b[axis] <= position) else { return nil }
                    let t = (position - a[axis]) / (b[axis] - a[axis])
                    return a[1 - axis] + t * (b[1 - axis] - a[1 - axis])
                }.sorted()
                for pair in stride(from: 0, to: crossings.count - 1, by: 2) {
                    for end in [crossings[pair], crossings[pair + 1]] {
                        out += axis == 0 ? [position, end, z] : [end, position, z]
                    }
                }
                position += spacing
            }
        }
        for i in shape.indices {
            let a = shape[i], b = shape[(i + 1) % shape.count]
            out += [a.x, a.y, z, b.x, b.y, z]
        }
        return out
    }
}

/// A model on the plate.
public final class MeshGeometry: @unchecked Sendable { // nothing changes after init
    let positions: any MTLBuffer
    let indices: any MTLBuffer
    let indexCount: Int
    private let vertexCount: Int
    /// Without a transform.
    private let box: (min: SIMD3<Float>, max: SIMD3<Float>)

    public init?(mesh: ObjectMesh, device: any MTLDevice) {
        guard !mesh.indices.isEmpty,
              let positions = device.makeBuffer(bytes: mesh.positions, length: mesh.positions.count * 4, options: .storageModeShared),
              let indices = device.makeBuffer(bytes: mesh.indices, length: mesh.indices.count * 4, options: .storageModeShared)
        else { return nil }
        self.positions = positions
        self.indices = indices
        indexCount = mesh.indices.count
        vertexCount = mesh.vertexCount
        box = mesh.positions.withUnsafeBufferPointer { Self.bounds($0, mesh.vertexCount, matrix_identity_float4x4) }
    }

    private static func bounds(_ values: UnsafeBufferPointer<Float>, _ count: Int, _ transform: simd_float4x4) -> (min: SIMD3<Float>, max: SIMD3<Float>) {
        var lo = SIMD3(repeating: Float.infinity), hi = -lo
        for i in 0..<count {
            let p = transform * SIMD4(values[3 * i], values[3 * i + 1], values[3 * i + 2], 1)
            lo = simd_min(lo, SIMD3(p.x, p.y, p.z))
            hi = simd_max(hi, SIMD3(p.x, p.y, p.z))
        }
        return (lo, hi)
    }

    private var values: UnsafeBufferPointer<Float> {
        UnsafeBufferPointer(start: positions.contents().assumingMemoryBound(to: Float.self), count: vertexCount * 3)
    }

    /// The exact box around the transformed model.
    public func bounds(_ transform: simd_float4x4) -> (min: SIMD3<Float>, max: SIMD3<Float>) {
        Self.bounds(values, vertexCount, transform)
    }

    /// Where a line of sight meets the transformed model first, as the distance along the ray.
    public func hit(_ ray: Ray, _ transform: simd_float4x4) -> Float? { surface(ray, transform)?.distance }

    /// A place on a model.
    public struct Surface: Sendable {
        /// Along the line of sight.
        public let distance: Float
        /// Where the surface faces, of length 1 and towards the viewer.
        public let normal: SIMD3<Float>
        /// The nearest corner of the triangle that was met.
        public let corner: SIMD3<Float>
        /// Its number in the mesh.
        public let triangle: Int
    }

    public func surface(_ ray: Ray, _ transform: simd_float4x4) -> Surface? {
        // In the model's own coordinates. The direction keeps its length there, so distances stay comparable.
        let inverse = transform.inverse
        let o = inverse * SIMD4(ray.origin, 1), d = inverse * SIMD4(ray.direction, 0)
        let origin = SIMD3(o.x, o.y, o.z), direction = SIMD3(d.x, d.y, d.z)
        let t1 = (box.min - origin) / direction, t2 = (box.max - origin) / direction
        guard simd_reduce_min(simd_max(t1, t2)) >= max(0, simd_reduce_max(simd_min(t1, t2))) else { return nil }

        let values = values
        let index = indices.contents().assumingMemoryBound(to: UInt32.self)
        func corner(_ i: Int) -> SIMD3<Float> {
            let v = Int(index[i]) * 3
            return SIMD3(values[v], values[v + 1], values[v + 2])
        }
        var nearest: Float?, triangle = 0
        for i in stride(from: 0, to: indexCount, by: 3) {
            let a = corner(i), e1 = corner(i + 1) - a, e2 = corner(i + 2) - a
            let p = simd_cross(direction, e2), determinant = simd_dot(e1, p)
            guard abs(determinant) > 1e-12 else { continue }
            let s = (origin - a) / determinant, u = simd_dot(s, p)
            guard u >= 0, u <= 1 else { continue }
            let q = simd_cross(s, e1), v = simd_dot(direction, q)
            guard v >= 0, u + v <= 1 else { continue }
            let t = simd_dot(e2, q)
            if t > 0, t < nearest ?? .infinity { (nearest, triangle) = (t, i) }
        }
        guard let nearest else { return nil }
        // A scaled model has other angles, so the corners are moved first.
        func placed(_ i: Int) -> SIMD3<Float> {
            let p = transform * SIMD4(corner(i), 1)
            return SIMD3(p.x, p.y, p.z)
        }
        let corners = (0..<3).map { placed(triangle + $0) }, point = ray.origin + nearest * ray.direction
        let normal = simd_normalize(simd_cross(corners[1] - corners[0], corners[2] - corners[0]))
        // Not every file has its corners in the right order. What is seen is the outside.
        return Surface(distance: nearest, normal: simd_dot(normal, ray.direction) > 0 ? -normal : normal,
                       corner: corners.min { simd_distance($0, point) < simd_distance($1, point) }!, triangle: triangle / 3)
    }
}

/// A line of sight.
public struct Ray: Sendable {
    public let origin: SIMD3<Float>
    public let direction: SIMD3<Float>

    public init(origin: SIMD3<Float>, direction: SIMD3<Float>) {
        self.origin = origin
        self.direction = direction
    }

    /// Where it meets the horizontal plane at this height, if it does.
    public func point(atHeight z: Float) -> SIMD3<Float>? {
        guard abs(direction.z) > 1e-5 else { return nil }
        let t = (z - origin.z) / direction.z
        return t > 0 ? origin + t * direction : nil
    }
}
