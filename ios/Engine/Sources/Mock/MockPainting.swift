import simd

/// The value of each painted triangle of an object.
typealias MockPaint = [PaintKind: [Int: Int]]

extension MockPaint {
    /// By the names in the contract, as MockProjectFile keeps it.
    init(named: [String: [Int: Int]]) {
        self = named.reduce(into: [:]) { all, entry in PaintKind.names[entry.key].map { all[$0] = entry.value } }
    }

    var named: [String: [Int: Int]] { PaintKind.names.compactMapValues { self[$0] } }
}

/// Painting in MockEngine. It paints whole triangles, where the core cuts them at the edge of the brush.
struct MockPainting {
    let project: ProjectID
    let object: ObjectID
    /// Of the object when the painting was opened.
    let indices: [UInt32]
    let kind: PaintKind
    /// By triangle.
    var values: [Int: Int]

    /// Checks everything before it paints, so that a failure changes nothing.
    mutating func paint(_ hits: [SurfaceHit], with brush: PaintBrush, on object: MockObject) throws(EngineError) {
        let shapeIsUsable = switch brush.shape {
        case .sphere(let radius): (0.01...1000).contains(radius)
        case .circle(let radius, let camera): (0.01...1000).contains(radius) && (0..<3).allSatisfy { camera[$0].isFinite }
        case .triangle: true
        case .fill(let angle): (0...180).contains(angle)
        case .band(let height): (0.01...10000).contains(height)
        }
        guard shapeIsUsable, (0...90).contains(brush.overhangs) else { throw EngineError(.invalidArgument, "This brush cannot paint.") }
        let surface = MockSurface(object)
        for hit in hits where !surface.normals.indices.contains(hit.triangle) || !(0..<3).allSatisfy({ hit.point[$0].isFinite }) {
            throw EngineError(.invalidArgument, "This point is not on the object.")
        }
        for hit in hits {
            for triangle in surface.triangles(of: brush.shape, at: hit, values: kind == .filaments ? values : nil)
            where brush.overhangs == 0 || surface.normals[triangle].z < -cos(Double(brush.overhangs) * .pi / 180) {
                values[triangle] = brush.value == 0 ? nil : brush.value
            }
        }
    }

    /// The triangles with this value, on the plate.
    func mesh(_ value: Int, of object: MockObject) -> ObjectMesh {
        let corners = object.indices.indices.filter { values[$0 / 3, default: 0] == value }.map { object.onPlate(object.positions[Int(object.indices[$0])]) }
        return ObjectMesh(positions: corners.flatMap { [Float($0.x), Float($0.y), Float($0.z)] }, indices: corners.indices.map { UInt32($0) })
    }
}

/// The triangles of an object on the plate, and what is next to what.
struct MockSurface {
    let corners: [[SIMD3<Double>]]
    let normals: [SIMD3<Double>]
    private let neighbors: [[Int]]

    init(_ object: MockObject) {
        let points = object.positions.map(object.onPlate)
        let corners = stride(from: 0, to: object.indices.count, by: 3).map { start in (0..<3).map { points[Int(object.indices[start + $0])] } }
        self.corners = corners
        normals = corners.map { c in
            let normal = cross(c[1] - c[0], c[2] - c[0])
            return length(normal) > 0 ? normalize(normal) : normal
        }
        // STL files have their own corners for every triangle, so edges are found by place.
        var edges: [Set<SIMD3<Double>>: [Int]] = [:]
        for (triangle, c) in corners.enumerated() {
            for i in 0..<3 { edges[[c[i], c[(i + 1) % 3]], default: []].append(triangle) }
        }
        neighbors = corners.enumerated().map { triangle, c in
            (0..<3).flatMap { edges[[c[$0], c[($0 + 1) % 3]], default: []] }.filter { $0 != triangle }
        }
    }

    func triangles(of shape: PaintBrush.Shape, at hit: SurfaceHit, values: [Int: Int]?) -> [Int] {
        let point = SIMD3<Double>(hit.point)
        func near(_ radius: Float) -> [Int] {
            corners.indices.filter { $0 == hit.triangle || distance(corners[$0].reduce(.zero, +) / 3, point) <= Double(radius) }
        }
        switch shape {
        case .triangle: return [hit.triangle]
        case .sphere(let radius): return near(radius)
        case .circle(let radius, let camera):
            return near(radius).filter { $0 == hit.triangle || dot(normals[$0], SIMD3<Double>(camera) - corners[$0][0]) > 0 }
        case .band(let height):
            return corners.indices.filter { i in
                let z = corners[i].map(\.z)
                return z.max()! > point.z && z.min()! < point.z + Double(height)
            }
        case .fill(let angle):
            let limit = cos(Double(angle) * .pi / 180) - 1e-6
            var found: Set = [hit.triangle], open = [hit.triangle]
            while let triangle = open.popLast() {
                for next in neighbors[triangle] where !found.contains(next) && dot(normals[triangle], normals[next]) >= limit
                    && (values == nil || values![next, default: 0] == values![hit.triangle, default: 0]) {
                    found.insert(next)
                    open.append(next)
                }
            }
            return Array(found)
        }
    }
}
