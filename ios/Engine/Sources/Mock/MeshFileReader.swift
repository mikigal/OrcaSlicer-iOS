import Foundation

/// Reads STL (binary and ASCII) and OBJ files for MockEngine. The real core reads these and 3MF and STEP with
/// upstream's loaders.
enum MeshFileReader {
    struct Mesh {
        var positions: [SIMD3<Float>] = []
        var indices: [UInt32] = []
    }

    static func read(_ url: URL) throws(EngineError) -> Mesh {
        let ext = url.pathExtension.lowercased()
        guard ["stl", "obj"].contains(ext) else {
            if ["3mf", "step", "stp"].contains(ext) {
                throw EngineError(.unsupported, "MockEngine reads only STL and OBJ files. \(ext.uppercased()) needs the real engine.")
            }
            throw EngineError(.unsupported, "\(url.lastPathComponent) is not a model file this app can open.")
        }
        let data: Data
        do {
            data = try Data(contentsOf: url, options: .mappedIfSafe)
        } catch {
            throw EngineError(.fileError, "\(url.lastPathComponent) cannot be read.")
        }
        var builder = IndexedMeshBuilder()
        if ext == "stl" {
            try readSTL(data, into: &builder, name: url.lastPathComponent)
        } else {
            try readOBJ(data, into: &builder, name: url.lastPathComponent)
        }
        guard !builder.mesh.indices.isEmpty else {
            throw EngineError(.fileError, "\(url.lastPathComponent) contains no triangles.")
        }
        return builder.mesh
    }

    private static func readSTL(_ data: Data, into builder: inout IndexedMeshBuilder, name: String) throws(EngineError) {
        if data.count >= 84 {
            let count = data.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 80, as: UInt32.self))) }
            if data.count == 84 + 50 * count {
                data.withUnsafeBytes { bytes in
                    for t in 0..<count {
                        let base = 84 + 50 * t + 12 // skip the normal
                        var corners: [SIMD3<Float>] = []
                        for v in 0..<3 {
                            let o = base + 12 * v
                            corners.append(SIMD3(
                                Float(bitPattern: UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: o, as: UInt32.self))),
                                Float(bitPattern: UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: o + 4, as: UInt32.self))),
                                Float(bitPattern: UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: o + 8, as: UInt32.self)))))
                        }
                        builder.addTriangle(corners[0], corners[1], corners[2])
                    }
                }
                return
            }
        }
        // ASCII: every "vertex x y z" line, three per facet.
        guard let text = String(data: data, encoding: .utf8), text.hasPrefix("solid") || text.contains("facet") else {
            throw EngineError(.fileError, "\(name) is damaged or not an STL file.")
        }
        var corners: [SIMD3<Float>] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            guard parts.first == "vertex" else { continue }
            guard parts.count == 4, let x = Float(parts[1]), let y = Float(parts[2]), let z = Float(parts[3]) else {
                throw EngineError(.fileError, "\(name) is damaged: a vertex line cannot be read.")
            }
            corners.append(SIMD3(x, y, z))
            if corners.count == 3 {
                builder.addTriangle(corners[0], corners[1], corners[2])
                corners.removeAll(keepingCapacity: true)
            }
        }
    }

    private static func readOBJ(_ data: Data, into builder: inout IndexedMeshBuilder, name: String) throws(EngineError) {
        guard let text = String(data: data, encoding: .utf8) else {
            throw EngineError(.fileError, "\(name) is damaged or not an OBJ file.")
        }
        var vertices: [SIMD3<Float>] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            switch parts.first {
            case "v":
                guard parts.count >= 4, let x = Float(parts[1]), let y = Float(parts[2]), let z = Float(parts[3]) else {
                    throw EngineError(.fileError, "\(name) is damaged: a vertex cannot be read.")
                }
                vertices.append(SIMD3(x, y, z))
            case "f":
                // "f 1 2 3", "f 1/1/1 2/2/2 3/3/3" or negative, relative indices; polygons become fans.
                var corners: [SIMD3<Float>] = []
                for token in parts.dropFirst() {
                    guard let index = Int(token.split(separator: "/", omittingEmptySubsequences: false)[0]) else {
                        throw EngineError(.fileError, "\(name) is damaged: a face cannot be read.")
                    }
                    let resolved = index < 0 ? vertices.count + index : index - 1
                    guard vertices.indices.contains(resolved) else {
                        throw EngineError(.fileError, "\(name) is damaged: a face uses a missing vertex.")
                    }
                    corners.append(vertices[resolved])
                }
                guard corners.count >= 3 else { continue }
                for i in 1 ..< corners.count - 1 {
                    builder.addTriangle(corners[0], corners[i], corners[i + 1])
                }
            default:
                continue
            }
        }
    }
}

/// Joins identical corners so the mesh is indexed.
private struct IndexedMeshBuilder {
    var mesh = MeshFileReader.Mesh()
    private var lookup: [SIMD3<Float>: UInt32] = [:]

    mutating func addTriangle(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>) {
        mesh.indices.append(index(of: a))
        mesh.indices.append(index(of: b))
        mesh.indices.append(index(of: c))
    }

    private mutating func index(of p: SIMD3<Float>) -> UInt32 {
        if let i = lookup[p] { return i }
        let i = UInt32(mesh.positions.count)
        mesh.positions.append(p)
        lookup[p] = i
        return i
    }
}
