import Foundation
import simd
import SlicerEngine

/// Simple models a person can put on the plate without a file, as in the desktop app: for a first try, or to measure a printer.
enum BasicShape: CaseIterable {
    case cube, cylinder, sphere, cone

    var title: String {
        switch self {
        case .cube: String(localized: "Cube")
        case .cylinder: String(localized: "Cylinder")
        case .sphere: String(localized: "Sphere")
        case .cone: String(localized: "Cone")
        }
    }

    var symbol: String {
        switch self {
        case .cube: "cube"
        case .cylinder: "cylinder"
        case .sphere: "circle"
        case .cone: "cone"
        }
    }

    /// Millimetres: all shapes are 20 wide and high, standing on zero.
    nonisolated static let size: Float = 20

    /// Three corners for each triangle, seen from outside against the clock.
    nonisolated var triangles: [[SIMD3<Float>]] {
        switch self {
        case .cube:
            // The corners by their bits: x, y, z.
            func corner(_ i: Int) -> SIMD3<Float> {
                let bits = SIMD3<Float>(Float(i & 1), Float((i >> 1) & 1), Float((i >> 2) & 1))
                return bits * Self.size
            }
            let sides = [[0, 2, 3, 1], [4, 5, 7, 6], [0, 1, 5, 4], [2, 6, 7, 3], [0, 4, 6, 2], [1, 3, 7, 5]]
            var triangles: [[SIMD3<Float>]] = []
            for side in sides {
                let (a, b, c, d) = (corner(side[0]), corner(side[1]), corner(side[2]), corner(side[3]))
                triangles += [[a, b, c], [a, c, d]]
            }
            return triangles
        case .cylinder: return Self.turned([[0, 0], [Self.size / 2, 0], [Self.size / 2, Self.size], [0, Self.size]])
        case .cone: return Self.turned([[0, 0], [Self.size / 2, 0], [0, Self.size]])
        case .sphere:
            let radius = Self.size / 2, steps = 48
            return Self.turned((0...steps).map { i in
                let angle = Float(i) / Float(steps) * .pi
                // Exactly on the axis at both ends, or a tiny hole stays.
                return [i == 0 || i == steps ? 0 : radius * sin(angle), radius - radius * cos(angle)]
            })
        }
    }

    /// Turns an outline around the vertical axis. It goes from the axis below to the axis above: distance and height.
    private nonisolated static func turned(_ outline: [SIMD2<Float>]) -> [[SIMD3<Float>]] {
        let sides = 96
        func point(_ p: SIMD2<Float>, _ side: Int) -> SIMD3<Float> {
            let angle = Float(side % sides) / Float(sides) * 2 * .pi
            return SIMD3(p.x * cos(angle), p.x * sin(angle), p.y)
        }
        return (0..<sides).flatMap { side in
            zip(outline, outline.dropFirst()).flatMap { lower, upper -> [[SIMD3<Float>]] in
                let a = point(lower, side), b = point(lower, side + 1), c = point(upper, side + 1), d = point(upper, side)
                return [lower.x > 0 ? [a, b, c] : nil, upper.x > 0 ? [a, c, d] : nil].compactMap(\.self)
            }
        }
    }

    /// Writes the shape as an STL file in a folder of its own.
    nonisolated func write(named name: String) throws -> URL {
        let folder = URL.temporaryDirectory.appending(path: "Shapes/\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let triangles = triangles
        var data = Data(count: 80)
        func add(_ value: some FixedWidthInteger) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        add(UInt32(triangles.count))
        for corners in triangles {
            for p in [simd_normalize(simd_cross(corners[1] - corners[0], corners[2] - corners[0]))] + corners {
                for value in [p.x, p.y, p.z] { add(value.bitPattern) }
            }
            add(UInt16(0))
        }
        let file = folder.appending(path: name + ".stl")
        try data.write(to: file)
        return file
    }
}
