import simd

/// Simplifying for MockEngine: corners that are close to each other become one. The real core chooses them by how much the
/// surface changes, so it keeps the looks much better.
enum MockSimplify {
    typealias Mesh = (positions: [SIMD3<Double>], indices: [UInt32])

    /// Nil when there is nothing to simplify.
    static func simplify(_ mesh: Mesh, to limit: SimplifyLimit) -> Mesh? {
        let all = mesh.indices.count / 3, wanted = max(4, Int((limit.keep * Double(all)).rounded()))
        let low = mesh.positions.reduce(SIMD3(repeating: .infinity)) { pointwiseMin($0, $1) }
        let high = mesh.positions.reduce(SIMD3(repeating: -.infinity)) { pointwiseMax($0, $1) }
        let size = (high - low).max()
        func merged(_ distance: Double) -> Mesh { merge(mesh, within: distance, from: low) }

        let largest = limit.maxError > 0 ? min(limit.maxError.squareRoot(), size) : size
        var best = merged(largest)
        if limit.keep > 0, best.indices.count / 3 < wanted {
            // The smallest distance that leaves no more than wanted.
            var (few, many) = (largest, size / 100_000)
            for _ in 0..<20 {
                let middle = (few * many).squareRoot(), candidate = merged(middle)
                if candidate.indices.count / 3 > wanted { many = middle } else { (few, best) = (middle, candidate) }
            }
        }
        return (4..<all).contains(best.indices.count / 3) ? best : nil
    }

    private static func merge(_ mesh: Mesh, within distance: Double, from origin: SIMD3<Double>) -> Mesh {
        var corners: [SIMD3<Int>: UInt32] = [:], result: Mesh = ([], [])
        let new = mesh.positions.map { position in
            let cell = SIMD3<Int>(((position - origin) / distance).rounded(.down))
            if let corner = corners[cell] { return corner }
            corners[cell] = UInt32(result.positions.count)
            result.positions.append(position)
            return UInt32(result.positions.count - 1)
        }
        for start in stride(from: 0, to: mesh.indices.count, by: 3) {
            let (a, b, c) = (new[Int(mesh.indices[start])], new[Int(mesh.indices[start + 1])], new[Int(mesh.indices[start + 2])])
            if a != b, b != c, c != a { result.indices += [a, b, c] }
        }
        return result
    }
}
