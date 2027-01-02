import Foundation
import simd

/// Adding, placing and changing parts and ranges of layers for MockEngine. A range or a part that is not printed does not change what
/// the mock slices.
extension MockObject {
    // MARK: Places of parts

    private func plateMatrix(of part: MockPart) -> simd_double4x4 { matrix * part.matrix }

    func describePlace(of part: MockPart) -> [String: Any] {
        let (lo, hi) = box(of: part), now = partPlacement(of: part), matrix = plateMatrix(of: part)
        func list(_ v: SIMD3<Double>) -> [Double] { [v.x, v.y, v.z] }
        return ["size": list(hi - lo), "position": list(now.position), "rotation": list(now.rotation), "scale": list(now.scale),
                "matrix": (0..<4).flatMap { column in (0..<4).map { matrix[column][$0] } }]
    }

    private func partPlacement(of part: MockPart) -> ObjectPlacement {
        let matrix = plateMatrix(of: part), axes = (0..<3).map { SIMD3(matrix[$0].x, matrix[$0].y, matrix[$0].z) }
        let scale = SIMD3(simd_length(axes[0]), simd_length(axes[1]), simd_length(axes[2]))
        let middle = matrix * SIMD4(part.middle, 1)
        return ObjectPlacement(position: [middle.x, middle.y, middle.z],
                               rotation: ObjectPlacement.angles(of: simd_double3x3(axes[0] / scale.x, axes[1] / scale.y, axes[2] / scale.z)), scale: scale)
    }

    mutating func placePart(_ id: PartID, at wanted: ObjectPlacement) throws(EngineError) {
        let index = try partIndex(id), now = partPlacement(of: parts[index])
        func same(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Bool { simd_reduce_max(simd_abs(a - b)) < 1e-9 }
        let keepsShape = same(wanted.rotation, now.rotation) && same(wanted.scale, now.scale)
        if keepsShape, same(wanted.position, now.position) { return }
        var new = plateMatrix(of: parts[index])
        if !keepsShape {
            let shape = wanted.rotationMatrix * simd_double3x3(diagonal: wanted.scale)
            for column in 0..<3 { new[column] = SIMD4(shape[column], 0) }
        }
        new[3] = [0, 0, 0, 1]
        let middle = new * SIMD4(parts[index].middle, 1)
        new[3] = SIMD4(wanted.position - SIMD3(middle.x, middle.y, middle.z), 1)
        var changed = parts
        changed[index].transform(matrix.inverse * new * changed[index].matrix.inverse)
        let (lo, hi) = box(of: changed[index])
        guard simd_reduce_max(simd_max(simd_abs(lo), simd_abs(hi))) <= 1e7 else {
            throw EngineError(.invalidArgument, "The part would be far too large, or too far away.")
        }
        changeParts(changed, keepsSource: true)
    }

    // MARK: Adding

    /// Upright beside the object, or for a slab around its origin.
    mutating func addShape(_ shape: PartShape, size: [Double], as type: ModelPart.PartType, id: PartID) {
        let whole = box.max - box.min, mesh = shape.mesh(size, slab: [1.5 * whole.x, 1.5 * whole.y, 0.5 * whole.z])
        var place = beside(mesh)
        if shape == .slab { (place.x, place.y) = (matrix[3].x, matrix[3].y) }
        add(mesh, as: type, id: id, name: "Generic-\("\(shape)".capitalized)", matrix: matrix.inverse * .moving(by: place), origin: nil)
    }

    /// `mesh` is around its own middle, which was `origin` in the file. Its place follows from that of the first part, when `fits`.
    mutating func addMesh(_ mesh: MockShape, origin: SIMD3<Double>, fits: Bool, as type: ModelPart.PartType, id: PartID, name: String) {
        if fits, let first = parts.first(where: { $0.origin != nil }) {
            add(mesh, as: type, id: id, name: name, matrix: first.matrix * .moving(by: origin - first.origin!), origin: origin)
        } else {
            add(mesh, as: type, id: id, name: name, matrix: matrix.inverse * .moving(by: beside(mesh)), origin: origin)
        }
    }

    /// The middle of a mesh that stands at the right end of the front side.
    private func beside(_ mesh: MockShape) -> SIMD3<Double> {
        let (lo, hi) = Self.box(mesh.positions)
        return SIMD3(box.max.x, box.min.y, box.min.z) + (hi - lo) / 2
    }

    private mutating func add(_ mesh: MockShape, as type: ModelPart.PartType, id: PartID, name: String, matrix: simd_double4x4, origin: SIMD3<Double>?) {
        var part = MockPart(id: id, name: name, type: type, shape: mesh)
        part.transform(matrix)
        part.origin = origin
        changeParts(parts + [part])
    }

    // MARK: Changing

    private func partIndex(_ id: PartID) throws(EngineError) -> Int {
        guard let index = parts.firstIndex(where: { $0.id == id }) else {
            throw EngineError(.invalidArgument, "\"\(name)\" has no part with the ID \(id).")
        }
        return index
    }

    private func isLastPrinted(_ index: Int) -> Bool { parts[index].type == .part && parts.count { $0.type == .part } == 1 }

    mutating func changeType(of id: PartID, to type: ModelPart.PartType) throws(EngineError) {
        let index = try partIndex(id)
        guard parts[index].type != type else { return }
        guard !isLastPrinted(index) else { throw EngineError(.invalidArgument, "The type of the last printed part of an object cannot be changed.") }
        guard parts[index].emboss == nil || (type != .supportBlocker && type != .supportEnforcer) else {
            throw EngineError(.unsupported, "A text or a drawing cannot place supports.")
        }
        var changed = parts
        changed[index].type = type
        changeParts(changed)
    }

    mutating func removePart(_ id: PartID) throws(EngineError) {
        let index = try partIndex(id)
        guard !isLastPrinted(index) else { throw EngineError(.invalidArgument, "The last printed part of an object cannot be removed.") }
        var others = parts
        others.remove(at: index)
        if others.count == 1 {
            own.changes.merge(others[0].own.changes) { $1 }
            own.filament = others[0].own.filament ?? own.filament
            others[0].own = MockOwnSettings()
        }
        changeParts(others)
    }

    mutating func rename(_ part: PartID?, to name: String) throws(EngineError) {
        var index: Int?
        if let part { index = try partIndex(part) }
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw EngineError(.validationError, "The name is empty.") }
        guard !name.unicodeScalars.contains(where: { "<>:/\\|?*\"".unicodeScalars.contains($0) || $0.value < 0x20 || $0.value == 0x7F }) else {
            throw EngineError(.validationError, "A name cannot have these characters: <>:/\\|?*\"")
        }
        if index == nil || parts.count == 1 { self.name = name }
        if index == nil, parts.count == 1 { index = 0 }
        if let index { parts[index].name = name }
    }

    // MARK: Ranges of layers

    func rangeIndex(_ id: PartID) throws(EngineError) -> Int {
        guard let index = layerRanges.firstIndex(where: { $0.id == id }) else {
            throw EngineError(.invalidArgument, "\"\(name)\" has no range of layers with the ID \(id).")
        }
        return index
    }

    /// `least` is the height of the thinnest layer.
    private func checkLimits(_ limits: SIMD2<Double>, least: Double) throws(EngineError) {
        guard limits.x.isFinite, limits.y.isFinite, limits.y <= 1e7 else {
            throw EngineError(.invalidArgument, "The limits of a range must be heights in millimetres.")
        }
        guard limits.x >= 0 else { throw EngineError(.invalidArgument, "A range cannot begin below the plate.") }
        guard limits.y > limits.x, limits.y - limits.x >= least - 1e-4 else {
            throw EngineError(.invalidArgument, "A range must end at least \(least) mm above its beginning.")
        }
        guard !layerRanges.contains(where: { $0.limits == limits }) else { throw EngineError(.invalidArgument, "There is such a range already.") }
    }

    /// Those with layers that the printer cannot print.
    func describeRanges(outside heights: ClosedRange<Double>) -> [String] {
        layerRanges.compactMap { range in
            guard let text = range.own.changes[MockLayerRange.height]?.texts.first, let height = Double(text),
                  height < heights.lowerBound - 1e-4 || height > heights.upperBound + 1e-4 else { return nil }
            return "\"\(name)\" has layers of \(text) mm between \(range.from) and \(range.to) mm. This printer cannot print them."
        }
    }

    mutating func addRange(_ limits: SIMD2<Double>, id: PartID, height: SettingValue, least: Double) throws(EngineError) {
        try checkLimits(limits, least: least)
        layerRanges.append(MockLayerRange(id: id, from: limits.x, to: limits.y, own: MockOwnSettings(changes: [MockLayerRange.height: height])))
        sortRanges()
    }

    /// Returns false when there is no room.
    mutating func addRange(after range: PartID, id: PartID, height: SettingValue, least: Double) throws(EngineError) -> Bool {
        let index = try rangeIndex(range), end = layerRanges[index].to
        var changed = self
        if index + 1 == layerRanges.count {
            try changed.addRange([end, end + 2], id: id, height: height, least: least)
        } else {
            let next = layerRanges[index + 1].limits, gap = next.x - end, middle = (next.x + next.y) / 2
            if gap > 1e-4 {
                guard gap >= least - 1e-4 else { return false }
                try changed.addRange([end, next.x], id: id, height: height, least: least)
            } else {
                let halves = [SIMD2(end, middle), SIMD2(middle, next.y)]
                guard gap > -1e-4, next.y - next.x >= 2 * least - 1e-4, !layerRanges.contains(where: { halves.contains($0.limits) }) else { return false }
                changed.layerRanges[index + 1].from = middle
                try changed.addRange(halves[0], id: id, height: height, least: least)
            }
        }
        self = changed
        return true
    }

    mutating func moveRange(_ id: PartID, to limits: SIMD2<Double>, least: Double) throws(EngineError) {
        let index = try rangeIndex(id)
        guard layerRanges[index].limits != limits else { return }
        try checkLimits(limits, least: least)
        (layerRanges[index].from, layerRanges[index].to) = (limits.x, limits.y)
        sortRanges()
    }

    private mutating func sortRanges() { layerRanges.sort { ($0.from, $0.to) < ($1.from, $1.to) } }
}

extension MockPart {
    /// The middle of its box, in its own coordinates.
    var middle: SIMD3<Double> {
        let back = matrix.inverse, (lo, hi) = MockObject.box(positions.lazy.map { back.applied(to: $0) })
        return (lo + hi) / 2
    }

    /// Moves it in the object.
    mutating func transform(_ change: simd_double4x4) {
        positions = positions.map(change.applied)
        matrix = change * matrix
    }
}

extension simd_double4x4 {
    static func moving(by offset: SIMD3<Double>) -> simd_double4x4 {
        var matrix = matrix_identity_double4x4
        matrix[3] = SIMD4(offset, 1)
        return matrix
    }

    func applied(to p: SIMD3<Double>) -> SIMD3<Double> {
        let p = self * SIMD4(p, 1)
        return [p.x, p.y, p.z]
    }
}

extension PartShape {
    /// Around its middle. Circles have 64 corners. `slab` is the size of a slab.
    func mesh(_ size: [Double], slab: SIMD3<Double>) -> MockShape {
        /// Turns a line around z, from the bottom to the top. A closed line makes a ring.
        func turned(_ line: [SIMD2<Double>], closed: Bool = false) -> MockShape {
            let count = 64, rings = UInt32(line.count)
            var shape = MockShape()
            for point in line {
                shape.positions += (0..<count).map { corner in
                    let angle = 2 * Double.pi * Double(corner) / Double(count)
                    return [point.x * cos(angle), point.x * sin(angle), point.y]
                }
            }
            for ring in 0..<(closed ? rings : rings - 1) {
                for corner in 0..<UInt32(count) {
                    let (low, high) = (ring * UInt32(count), (ring + 1) % rings * UInt32(count)), next = (corner + 1) % UInt32(count)
                    if line[Int(ring)].x > 0 || closed { shape.indices += [low + corner, low + next, high + next] }
                    if line[Int((ring + 1) % rings)].x > 0 || closed { shape.indices += [low + corner, high + next, high + corner] }
                }
            }
            return shape
        }
        func box(_ size: SIMD3<Double>) -> MockShape {
            let corners = (0..<8).map { size * SIMD3($0 & 1 == 0 ? -0.5 : 0.5, $0 & 2 == 0 ? -0.5 : 0.5, $0 & 4 == 0 ? -0.5 : 0.5) }
            return MockShape(positions: corners, indices: [0, 2, 3, 0, 3, 1, 4, 5, 7, 4, 7, 6, 0, 1, 5, 0, 5, 4, 2, 6, 7, 2, 7, 3, 0, 4, 6, 0, 6, 2,
                                                           1, 3, 7, 1, 7, 5])
        }
        func circle(_ radius: Double, around x: Double, from start: Double, to end: Double, steps: Int) -> [SIMD2<Double>] {
            (0...steps).map { step in
                let angle = start + (end - start) * Double(step) / Double(steps)
                return [step == 0 || step == steps ? x : x + radius * cos(angle), radius * sin(angle)]
            }
        }
        switch self {
        case .cube: return box([size[0], size[1], size[2]])
        case .slab: return box(slab)
        case .cylinder, .disc:
            let (r, h) = (size[0] / 2, size[1] / 2)
            return turned([[0, -h], [r, -h], [r, h], [0, h]])
        case .cone: return turned([[0, -size[1] / 2], [size[0] / 2, -size[1] / 2], [0, size[1] / 2]])
        case .sphere: return turned(circle(size[0] / 2, around: 0, from: -.pi / 2, to: .pi / 2, steps: 32))
        case .torus:
            let r = size[1] / 2
            return turned((0..<32).map { step in
                let angle = 2 * Double.pi * Double(step) / 32
                return [size[0] / 2 + r + r * cos(angle), r * sin(angle)]
            }, closed: true)
        }
    }
}
