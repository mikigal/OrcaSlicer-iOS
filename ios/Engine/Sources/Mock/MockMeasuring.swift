import simd

/// Measuring in MockEngine. It knows corners, straight edges and flat surfaces, but no circles and no polygons. Between an edge and
/// something that is not parallel to it, it gives only the angle.
struct MockMeasuring {
    typealias Vector = SIMD3<Double>

    let project: ProjectID
    private var found: [(feature: MeasuredFeature, surface: ObjectMesh)] = []

    init(project: ProjectID) { self.project = project }

    mutating func find(at hit: SurfaceHit, within distance: Double, on object: MockObject) throws(EngineError) -> MeasuredFeature {
        let surface = MockSurface(object), point = Vector(hit.point)
        guard surface.corners.indices.contains(hit.triangle), (0..<3).allSatisfy({ point[$0].isFinite }), distance.isFinite, distance >= 0 else {
            throw EngineError(.invalidArgument, "This point or distance cannot be used for measuring.")
        }
        let flat = Set(surface.triangles(of: .fill(angle: 0.1), at: hit, values: nil))
        // An edge of the surface is an edge of only one of its triangles.
        var edges: [Set<Vector>: (from: Vector, to: Vector, count: Int)] = [:]
        for corners in flat.map({ surface.corners[$0] }) {
            for i in 0..<3 { edges[[corners[i], corners[(i + 1) % 3]], default: (corners[i], corners[(i + 1) % 3], 0)].count += 1 }
        }
        let nearest = edges.values.filter { $0.count == 1 }.map { ($0.from, $0.to, simd_distance(point, Self.nearest(to: point, from: $0.from, to: $0.to))) }
            .min { $0.2 < $1.2 }
        if let (from, to, away) = nearest, away < distance {
            let limit = min(max(0.1 * simd_distance(from, to), 0.05 * distance), distance)
            for end in [from, to] where simd_distance(point, end) < limit { return add(.point(end)) }
            return add(.edge(from: from, to: to, center: nil))
        }
        let corners = flat.sorted().flatMap { surface.corners[$0] }
        let mesh = ObjectMesh(positions: corners.flatMap { [Float($0.x), Float($0.y), Float($0.z)] }, indices: corners.indices.map { UInt32($0) })
        return add(.plane(point: corners.reduce(.zero, +) / Double(corners.count), normal: surface.normals[hit.triangle]), surface: mesh)
    }

    mutating func add(_ shape: MeasuredFeature.Shape, surface: ObjectMesh = ObjectMesh(positions: [], indices: [])) -> MeasuredFeature {
        let feature = MeasuredFeature(id: UInt64(found.count + 1), shape: shape)
        found.append((feature, surface))
        return feature
    }

    func known(_ id: UInt64) throws(EngineError) -> (feature: MeasuredFeature, surface: ObjectMesh) {
        guard id > 0, id <= found.count else { throw EngineError(.invalidArgument, "There is nothing to measure with the ID \(id).") }
        return found[Int(id) - 1]
    }

    static func measure(_ a: MeasuredFeature.Shape, _ b: MeasuredFeature.Shape) -> MeasuringResult {
        switch (a, b) {
        case (.point(let p), .point(let q)):
            return MeasuringResult(distance: .init(p, q), direct: nil, angle: nil)
        case (.point(let p), .edge(let from, let to, _)):
            let straight = simd_distance(p, line(p, from, to)), end = nearest(to: p, from: from, to: to)
            return MeasuringResult(distance: .init(p, line(p, from, to)), direct: simd_distance(p, end) > straight + 1e-4 ? .init(p, end) : nil, angle: nil)
        case (.point(let p), .plane(let q, let normal)):
            return MeasuringResult(distance: .init(p, p - normal * dot(p - q, normal)), direct: nil, angle: nil)
        case (.edge(let from, let to, _), .edge(let otherFrom, let otherTo, _)):
            let (d, e) = (normalize(to - from), normalize(otherTo - otherFrom))
            if length(cross(d, e)) < 0.01 { return MeasuringResult(distance: .init(from, line(from, otherFrom, otherTo)), direct: nil, angle: nil) }
            // The point of the first line that is nearest to the second one.
            let n = cross(e, cross(d, e)), center = from + d * (dot(otherFrom - from, n) / dot(d, n))
            return MeasuringResult(distance: nil, direct: nil, angle: .init(around: center, d, e))
        case (.edge(let from, let to, _), .plane(let q, let normal)):
            let d = normalize(to - from), height = dot(d, normal), flat = d - normal * height
            if abs(height) < 0.01 { return MeasuringResult(distance: .init(from, from - normal * dot(from - q, normal)), direct: nil, angle: nil) }
            let across = length(flat) < 1e-6 ? normalize(cross(normal, abs(normal.x) < 0.9 ? [1, 0, 0] : [0, 1, 0])) : normalize(flat)
            return MeasuringResult(distance: nil, direct: nil, angle: .init(around: from + d * (dot(q - from, normal) / height), d, across))
        case (.plane(let p, let normal), .plane(let q, let other)):
            let edge = cross(normal, other)
            if length(edge) < 0.01 { return MeasuringResult(distance: .init(p, p - other * dot(p - q, other)), direct: nil, angle: nil) }
            // Down the first surface to where they meet, and from there towards the middle of both.
            let down = normalize(cross(normal, edge)), center = p + down * (dot(q - p, other) / dot(down, other)), up = normalize(cross(other, edge))
            return MeasuringResult(distance: nil, direct: nil, angle: .init(around: center, dot(p - center, down) < 0 ? -down : down, dot(q - center, up) < 0 ? -up : up))
        case (.circle(let center, _, _), _):
            return measure(.point(center), b)
        case (_, .circle(let center, _, _)):
            return measure(a, .point(center))
        case (.edge, .point), (.plane, .point), (.plane, .edge):
            return measure(b, a).turned
        }
    }

    private static func line(_ p: Vector, _ from: Vector, _ to: Vector) -> Vector {
        let d = normalize(to - from)
        return from + d * dot(p - from, d)
    }

    private static func nearest(to p: Vector, from: Vector, to: Vector) -> Vector {
        let d = to - from
        return from + d * min(max(dot(p - from, d) / dot(d, d), 0), 1)
    }
}

private extension MeasuringResult {
    var turned: MeasuringResult {
        MeasuringResult(distance: distance.map { .init($0.to, $0.from) }, direct: direct.map { .init($0.to, $0.from) },
                    angle: angle.map { Angle(degrees: $0.degrees, center: $0.center, from: $0.to, to: $0.from) })
    }
}

private extension MeasuringResult.Distance {
    init(_ from: SIMD3<Double>, _ to: SIMD3<Double>) { self.init(value: simd_distance(from, to), from: from, to: to) }
}

private extension MeasuringResult.Angle {
    init(around center: SIMD3<Double>, _ a: SIMD3<Double>, _ b: SIMD3<Double>) {
        self.init(degrees: acos(min(max(dot(a, b), -1), 1)) * 180 / .pi, center: center, from: center + a * 10, to: center + b * 10)
    }
}
