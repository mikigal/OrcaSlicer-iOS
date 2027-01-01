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
    public let bounds: (min: SIMD3<Float>, max: SIMD3<Float>)

    public init?(mesh: ObjectMesh, device: any MTLDevice) {
        guard !mesh.indices.isEmpty,
              let positions = device.makeBuffer(bytes: mesh.positions, length: mesh.positions.count * 4, options: .storageModeShared),
              let indices = device.makeBuffer(bytes: mesh.indices, length: mesh.indices.count * 4, options: .storageModeShared)
        else { return nil }
        self.positions = positions
        self.indices = indices
        indexCount = mesh.indices.count
        var lo = SIMD3(repeating: Float.infinity), hi = -lo
        for i in stride(from: 0, to: mesh.positions.count - 2, by: 3) {
            let p = SIMD3(mesh.positions[i], mesh.positions[i + 1], mesh.positions[i + 2])
            lo = simd_min(lo, p)
            hi = simd_max(hi, p)
        }
        bounds = (lo, hi)
    }
}
