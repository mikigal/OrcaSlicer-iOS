import Foundation
import simd

/// Splitting and cutting for MockEngine.
final class MockSnapshot: ProjectSnapshot {
    let objects: [MockObject]
    /// How many the engine had removed by then.
    let removedFilaments: Int
    let plate: MockPlate
    init(objects: [MockObject], removedFilaments: Int, plate: MockPlate) {
        (self.objects, self.removedFilaments, self.plate) = (objects, removedFilaments, plate)
    }
}

/// Triangles.
struct MockShape {
    var positions: [SIMD3<Double>] = []
    var indices: [UInt32] = []

    mutating func add(_ other: MockShape) {
        let offset = UInt32(positions.count)
        positions += other.positions
        indices += other.indices.map { $0 + offset }
    }

    /// Without the corners that no triangle has. They would count for the box.
    var compact: MockShape {
        var numbers: [UInt32: UInt32] = [:], result = MockShape()
        for corner in indices {
            if numbers[corner] == nil {
                numbers[corner] = UInt32(result.positions.count)
                result.positions.append(positions[Int(corner)])
            }
            result.indices.append(numbers[corner]!)
        }
        return result
    }
}

extension MockPart {
    init(id: PartID, name: String, type: ModelPart.PartType = .part, shape: MockShape, own: MockOwnSettings = MockOwnSettings()) {
        self.init(id: id, name: name, type: type, positions: shape.positions, indices: shape.indices, own: own)
    }

    /// The pieces that do not hang together.
    var pieces: [MockPart] {
        // Each corner points to one it hangs together with, and the last one of such a chain stands for the piece.
        var next = Array(0..<positions.count)
        func last(_ corner: Int) -> Int {
            var corner = corner
            while next[corner] != corner {
                next[corner] = next[next[corner]]
                corner = next[corner]
            }
            return corner
        }
        let corners = indices.map(Int.init)
        for i in stride(from: 0, to: corners.count, by: 3) {
            next[last(corners[i + 1])] = last(corners[i])
            next[last(corners[i + 2])] = last(corners[i])
        }
        var pieces: [MockPart] = [], numbers: [Int: Int] = [:], images = [UInt32?](repeating: nil, count: positions.count)
        for corner in corners {
            let number = numbers[last(corner), default: pieces.count]
            if number == pieces.count {
                numbers[last(corner)] = number
                pieces.append(MockPart(id: id, name: name, type: type, positions: [], indices: [], matrix: matrix, own: own))
            }
            if images[corner] == nil {
                images[corner] = UInt32(pieces[number].positions.count)
                pieces[number].positions.append(positions[corner])
            }
            pieces[number].indices.append(images[corner]!)
        }
        return pieces.filter { $0.indices.count > 9 } // fewer triangles enclose nothing
    }
}

extension MockObject {
    /// Above the plate.
    func height(of part: MockPart) -> Double { part.positions.lazy.map { onPlate($0).z }.min() ?? 0 }

    /// A piece of an object as an object of its own, in the same place, with the same rotation and scale. Its settings replace those
    /// of the old object.
    init(id: ObjectID, name: String, piece: MockPart, part: PartID, of object: MockObject) {
        let (lo, hi) = Self.box(piece.positions), heights = piece.positions.lazy.map { object.onPlate($0).z }
        let center = (lo + hi) / 2
        var placement = object.placement
        placement.position = object.onPlate(center)
        placement.position.z = heights.max() ?? 0 > 0 ? heights.min() ?? 0 : 0 // a piece below the plate comes up
        self.init(id: id, name: name,
                  parts: [MockPart(id: part, name: name, type: .part, positions: piece.positions.map { $0 - center }, indices: piece.indices)],
                  own: MockOwnSettings(filament: piece.own.filament ?? object.own.filament, changes: object.own.changes.merging(piece.own.changes) { $1 }),
                  placement: placement)
    }
}

/// Cuts an object for MockEngine. Good for closed surfaces. It makes pins but no holes, and a snap is a plain pin.
struct MockCut {
    private let object: MockObject
    private let plane: CutPlane
    /// Turns z to the normal.
    private let turn: simd_quatd
    /// Of each printed part. A shape is empty when the part is on the other side.
    private var halves: [(part: MockPart, upper: MockShape, lower: MockShape)] = []
    /// Where the plane meets the surface. Seen from the upper side, the object is on the left.
    private var lines: [(from: SIMD3<Double>, to: SIMD3<Double>)] = []
    let hits: Bool

    /// On the plate, the halves get rotation and scale into their shape. Else they stay in the object's own coordinates.
    init(_ object: MockObject, _ plane: CutPlane, onPlate: Bool) {
        self.object = object
        let normal = simd_normalize(plane.normal)
        self.plane = CutPlane(point: plane.point, normal: normal)
        turn = normal.z < -1 + 1e-9 ? simd_quatd(angle: .pi, axis: [1, 0, 0]) : simd_quatd(from: [0, 0, 1], to: normal)
        let heights = object.positions.map { simd_dot(object.onPlate($0) - plane.point, normal) }
        hits = heights.contains { $0 > 0.01 } && heights.contains { $0 < -0.01 }
        guard hits else { return }
        for part in object.parts where part.type == .part {
            let points = part.positions.map(object.onPlate)
            let cut = Self.cut(MockShape(positions: onPlate ? points : part.positions, indices: part.indices),
                               points.map { simd_dot($0 - plane.point, normal) })
            halves.append((part, cut.upper, cut.lower))
            lines += cut.lines
        }
    }

    /// Both sides of a plane, closed by the cut, and where it goes through the surface. `heights` are those of the corners above it.
    private static func cut(_ piece: MockShape, _ heights: [Double])
        -> (upper: MockShape, lower: MockShape, lines: [(from: SIMD3<Double>, to: SIMD3<Double>)]) {
        var positions = piece.positions, upper: [UInt32] = [], lower: [UInt32] = [], lines: [(from: SIMD3<Double>, to: SIMD3<Double>)] = []
        var crossings: [SIMD2<UInt32>: UInt32] = [:] // by edge
        func crossing(_ a: UInt32, _ b: UInt32) -> UInt32 {
            let edge = SIMD2(min(a, b), max(a, b))
            if let known = crossings[edge] { return known }
            let share = heights[Int(edge.x)] / (heights[Int(edge.x)] - heights[Int(edge.y)])
            positions.append(simd_mix(positions[Int(edge.x)], positions[Int(edge.y)], SIMD3(repeating: share)))
            crossings[edge] = UInt32(positions.count - 1)
            return UInt32(positions.count - 1)
        }
        var middle: UInt32? // All faces of the cut meet in one corner. That closes any shape, even if they overlap.
        for i in stride(from: 0, to: piece.indices.count, by: 3) {
            let corners = Array(piece.indices[i..<i + 3]), isUpper = corners.map { heights[Int($0)] > 0 }
            guard let alone = (0..<3).first(where: { corner in isUpper.count { $0 == isUpper[corner] } == 1 }) else {
                if isUpper[0] { upper += corners } else { lower += corners }
                continue
            }
            let (a, b, c) = (corners[alone], corners[(alone + 1) % 3], corners[(alone + 2) % 3])
            let (ab, ca) = (crossing(a, b), crossing(c, a)), tip = [a, ab, ca], rest = [ab, b, c, ab, c, ca]
            let (from, to) = isUpper[alone] ? (ab, ca) : (ca, ab) // around the cut face of the lower half
            let end = middle ?? from
            middle = end
            upper += isUpper[alone] ? tip : rest
            upper += [to, from, end]
            lower += isUpper[alone] ? rest : tip
            lower += [from, to, end]
            lines.append((positions[Int(from)], positions[Int(to)]))
        }
        return (MockShape(positions: positions, indices: upper), MockShape(positions: positions, indices: lower), lines)
    }

    /// Needs coordinates on the plate.
    var section: [[SIMD3<Double>]] {
        var next = Dictionary(lines.map { ($0.from, $0.to) }, uniquingKeysWith: { first, _ in first }), closed: [[SIMD3<Double>]] = []
        while let start = next.keys.first {
            var line = [start]
            while let point = next.removeValue(forKey: line.last!), point != start { line.append(point) }
            closed.append(line)
        }
        return closed
    }

    /// The object with the halves of its parts as parts. All of them are new.
    func parts(newID: () -> UInt64) -> MockObject {
        var parts: [MockPart] = []
        for (part, upper, lower) in halves {
            for (shape, side) in [(upper, "_A"), (lower, "_B")] where !shape.indices.isEmpty {
                parts.append(MockPart(id: newID(), name: part.name + side, shape: shape.compact, own: part.own))
            }
        }
        for part in object.parts where part.type != .part {
            parts.append(MockPart(id: newID(), name: part.name, type: part.type, positions: part.positions, indices: part.indices, matrix: part.matrix,
                                  own: part.own, emboss: part.emboss))
        }
        var whole = object
        whole.replaceParts(parts)
        return whole
    }

    func objects(_ cut: ObjectCut, newID: () -> UInt64) -> (upper: MockObject?, lower: MockObject?, dowels: [MockObject]) {
        typealias Part = (name: String, shape: MockShape, own: MockOwnSettings)
        func half(_ parts: [Part], _ how: ObjectCut.Half, _ suffix: String, onCut: simd_quatd) -> MockObject? {
            guard how != .discard else { return nil }
            let over = simd_quatd(angle: .pi, axis: [1, 0, 0]), name = object.name + (cut.groove == nil ? "" : suffix)
            return MockObject(id: newID(), name: name, standing: parts.map { MockPart(id: newID(), name: $0.name, shape: $0.shape.compact, own: $0.own) },
                              of: object, turned: how == .onCut ? onCut : how == .flip ? over : nil, newID: newID)
        }
        var upper: [Part] = halves.filter { !$0.upper.indices.isEmpty }.map { ($0.part.name, $0.upper, $0.part.own) }
        var lower: [Part] = halves.filter { !$0.lower.indices.isEmpty }.map { ($0.part.name, $0.lower, $0.part.own) }
        if let groove = cut.groove {
            let (tongues, grooves) = halves(groove), own = halves.count == 1 ? halves[0].part.own : MockOwnSettings()
            (upper, lower) = ([(object.name + "_A", tongues, own)], [(object.name + "_B", grooves, own)])
        }
        var dowels: [MockShape] = []
        for (number, connector) in zip(1..., cut.connectors) {
            let bottom = outline(of: connector, corners: 24), way = connector.depth * plane.normal
            if connector.kind == .dowel {
                let standing = bottom.map { turn.inverse.act($0 - center(of: connector)) + center(of: connector) }
                dowels.append(pin(standing, [0, 0, 2 * connector.depth], taper: 1))
            } else {
                let taper = connector.kind == .plug && connector.isTapered ? 0.5 : 1
                lower.append(("Connector-\(number)", pin(bottom, way, taper: taper), MockOwnSettings()))
            }
        }
        let over = simd_quatd(angle: .pi, axis: [1, 0, 0])
        let new = (half(upper, cut.upper, "_A", onCut: turn.inverse), half(lower, cut.lower, "_B", onCut: over * turn.inverse))
        return (new.0, new.1, zip(1..., dowels).map { number, shape in
            let name = "\(object.name)-Dowel-\(number)"
            return MockObject(id: newID(), name: name, standing: [MockPart(id: newID(), name: name, shape: shape)], of: object, withModifiers: false,
                              turned: nil, newID: newID)
        })
    }

    // MARK: Connectors

    /// On the plane.
    private func center(of connector: CutConnector) -> SIMD3<Double> {
        connector.position - plane.normal * simd_dot(connector.position - plane.point, plane.normal)
    }

    func outline(of connector: CutConnector, corners: Int) -> [SIMD3<Double>] {
        let count = connector.kind == .snap ? corners : [.triangle: 3, .square: 4, .hexagon: 6][connector.shape] ?? corners
        return (0..<count).map { corner in
            let angle = 2 * .pi * Double(corner) / Double(count) + connector.angle * .pi / 180
            return center(of: connector) + turn.act(connector.diameter / 2 * SIMD3(-sin(angle), cos(angle), 0))
        }
    }

    private func pin(_ bottom: [SIMD3<Double>], _ way: SIMD3<Double>, taper: Double) -> MockShape {
        let count = UInt32(bottom.count), middle = bottom.reduce(.zero, +) / Double(count)
        var piece = MockShape(positions: bottom + bottom.map { middle + taper * ($0 - middle) + way } + [middle, middle + way])
        for i in 0..<count {
            let next = (i + 1) % count
            piece.indices += [i, next, count + next, i, count + next, count + i, 2 * count, next, i, 2 * count + 1, count + i, count + next]
        }
        return piece
    }

    func problems(_ connectors: [CutConnector]) -> [CutCheck.Connector.Problem?] {
        func isInside(_ point: SIMD3<Double>) -> Bool { // an odd number of lines to its right
            let p = turn.inverse.act(point)
            return lines.count { line in
                let (a, b) = (turn.inverse.act(line.from), turn.inverse.act(line.to))
                return (a.y > p.y) != (b.y > p.y) && p.x < a.x + (p.y - a.y) / (b.y - a.y) * (b.x - a.x)
            } % 2 == 1
        }
        func isInBox(_ point: SIMD3<Double>) -> Bool {
            let box = object.box
            return (0..<3).allSatisfy { (axis: Int) -> Bool in
                let low: Double = box.min[axis] - 1e-6, high: Double = box.max[axis] + 1e-6
                return point[axis] >= low && point[axis] <= high
            }
        }
        return connectors.enumerated().map { number, connector in
            let outline = outline(of: connector, corners: 60), up = connector.depth * plane.normal, down = connector.kind == .dowel ? -up : .zero
            guard isInside(center(of: connector)), outline.allSatisfy(isInside) else { return .outside }
            guard outline.allSatisfy({ isInBox($0 + up) && isInBox($0 + down) }) else { return .tooDeep }
            return connectors.enumerated().contains { other, neighbor in
                other != number && simd_distance(center(of: neighbor), center(of: connector)) < (neighbor.diameter + connector.diameter) / 2
            } ? .overlap : nil
        }
    }

    // MARK: Grooves

    /// Turns the axes of the plate so that z is the normal and a groove runs along y.
    private func axes(_ groove: CutGroove) -> simd_quatd { turn * simd_quatd(angle: groove.direction * .pi / 180, axis: [0, 0, 1]) }

    /// Across the grooves, from the point of the plane.
    private func middles(_ groove: CutGroove) -> [Double] {
        let reach = 1.125 * simd_distance(object.box.min, object.box.max) / 2 * tan(groove.taperAngle * .pi / 180)
        let spacing = groove.gap + groove.width + 2 * reach + max(0, 2 * groove.depth / tan(groove.flapAngle * .pi / 180))
        return (0..<groove.count).map { (Double($0) - Double(groove.count - 1) / 2) * spacing }
    }

    /// Whether each edge goes through the object. Does not look at the taper.
    func fits(_ groove: CutGroove) -> Bool {
        let axes = axes(groove), flare = groove.depth / tan(groove.flapAngle * .pi / 180)
        return [(0.5, groove.width / 2), (-0.5, groove.width / 2 + flare)].allSatisfy { level, half in
            let plane = CutPlane(point: plane.point + level * groove.depth * plane.normal, normal: plane.normal)
            let lines = MockCut(object, plane, onPlate: true).lines.map { (axes.inverse.act($0.from - plane.point).x, axes.inverse.act($0.to - plane.point).x) }
            return middles(groove).flatMap { [$0 - half, $0 + half] }.allSatisfy { edge in
                lines.contains { ($0 > edge) != ($1 > edge) }
            }
        }
    }

    /// Made with one plane after another, like the engine does it.
    private func halves(_ groove: CutGroove) -> (upper: MockShape, lower: MockShape) {
        let axes = axes(groove), flap = groove.flapAngle * .pi / 180, taper = groove.taperAngle * .pi / 180
        func sides(_ piece: MockShape, of point: SIMD3<Double>, _ normal: SIMD3<Double> = [0, 0, 1]) -> (MockShape, MockShape) {
            let heights = piece.positions.map { simd_dot(axes.inverse.act($0 - plane.point) - point, normal) }, halves = Self.cut(piece, heights)
            return (halves.upper, halves.lower)
        }
        /// Points away from a tongue.
        func normal(_ side: Double) -> SIMD3<Double> {
            simd_quatd(angle: side * taper, axis: [0, 0, 1]).act(simd_quatd(angle: side * flap, axis: [0, 1, 0]).act([0, 0, 1]))
        }
        var (upper, rest) = sides(MockShape(positions: object.positions.map(object.onPlate), indices: object.indices), of: [0, 0, groove.depth / 2])
        var lower: MockShape
        (rest, lower) = sides(rest, of: [0, 0, -groove.depth / 2])
        let half = (groove.width + groove.depth / tan(flap)) / 2, narrow = half - groove.widthTolerance / 2
        for middle in middles(groove) {
            var tongue: MockShape, left: MockShape
            (left, tongue) = sides(rest, of: [middle - half, 0, 0], normal(-1))
            lower.add(left)
            (rest, tongue) = sides(tongue, of: [middle + half, 0, 0], normal(1))
            (tongue, _) = sides(tongue, of: [0, 0, groove.depthTolerance - groove.depth / 2])
            (_, tongue) = sides(tongue, of: [middle - narrow, 0, 0], normal(-1))
            (_, tongue) = sides(tongue, of: [middle + narrow, 0, 0], normal(1))
            upper.add(tongue)
        }
        lower.add(rest)
        return (upper, lower)
    }

    // MARK: Arguments

    static func checkValues(_ cut: ObjectCut) throws(EngineError) {
        func isFinite(_ vector: SIMD3<Double>) -> Bool { (0..<3).allSatisfy { vector[$0].isFinite } }
        guard isFinite(cut.plane.point), isFinite(cut.plane.normal), simd_length(cut.plane.normal) > 1e-9 else {
            throw EngineError(.invalidArgument, "The plane needs a point and a direction.")
        }
        if let groove = cut.groove { try checkValues(groove) }
        for connector in cut.connectors {
            let sizes = [connector.diameter, connector.depth], tolerances = [connector.diameterTolerance, connector.depthTolerance]
            guard isFinite(connector.position), connector.angle.isFinite, (sizes + tolerances).allSatisfy(\.isFinite),
                  sizes.allSatisfy({ $0 >= 0.01 }), tolerances.allSatisfy({ $0 >= 0 }) else {
                throw EngineError(.invalidArgument, "The sizes of a connector must be numbers above 0, and its tolerances not below 0.")
            }
            guard connector.kind != .snap || connector.depth >= connector.diameter else {
                throw EngineError(.invalidArgument, "A snap connector must be at least as deep as it is wide.")
            }
        }
    }

    private static func checkValues(_ groove: CutGroove) throws(EngineError) {
        let sizes = [groove.depth, groove.width], tolerances = [groove.depthTolerance, groove.widthTolerance]
        let narrowest = groove.width + min(0, 2 * groove.depth / tan(groove.flapAngle * .pi / 180))
        guard (sizes + tolerances + [groove.direction]).allSatisfy(\.isFinite), sizes.allSatisfy({ $0 >= 0.1 }), groove.gap >= 0, groove.gap.isFinite,
              (1...100).contains(groove.count), (30...120).contains(groove.flapAngle), (0...15).contains(groove.taperAngle),
              tolerances.allSatisfy({ $0 >= 0 }), groove.depthTolerance < groove.depth, groove.widthTolerance < narrowest else {
            throw EngineError(.invalidArgument, "The values of the groove are not possible.")
        }
    }

    static func checkHalves(_ cut: ObjectCut) throws(EngineError) {
        guard cut.asParts || cut.upper != .discard || cut.lower != .discard else {
            throw EngineError(.invalidArgument, "At least one half must be kept.")
        }
        guard cut.connectors.isEmpty || (!cut.asParts && cut.upper != .discard && cut.lower != .discard) else {
            throw EngineError(.invalidArgument, "Connectors need both halves, as objects of their own.")
        }
        guard cut.groove == nil || (!cut.asParts && cut.connectors.isEmpty) else {
            throw EngineError(.invalidArgument, "A groove needs halves that are objects of their own, and no connectors.")
        }
    }
}

private extension MockObject {
    /// From parts with triangles on the plate, standing in the same place, or turned around its centre. It has the settings of the old
    /// object, and those of its modifiers that it touches.
    init(id: ObjectID, name: String, standing parts: [MockPart], of old: MockObject, withModifiers: Bool = true, turned: simd_quatd?, newID: () -> UInt64) {
        let (lo, hi) = Self.box(parts.lazy.flatMap(\.positions)), center = (lo + hi) / 2
        var parts = parts
        for part in old.parts where withModifiers && part.type != .part {
            let box = old.box(of: part)
            guard (0..<3).allSatisfy({ box.min[$0] <= hi[$0] && box.max[$0] >= lo[$0] }) else { continue }
            var copy = MockPart(id: newID(), name: part.name, type: part.type, positions: part.positions, indices: part.indices, matrix: part.matrix, own: part.own,
                                emboss: part.emboss)
            copy.transform(old.matrix)
            parts.append(copy)
        }
        for index in parts.indices { parts[index].transform(.moving(by: -center)) }
        self.init(id: id, name: name, parts: parts, own: old.own,
                  placement: ObjectPlacement(position: [center.x, center.y, hi.z > 0 && turned == nil ? lo.z : 0],
                                             rotation: turned.map { ObjectPlacement.angles(of: simd_double3x3($0)) } ?? .zero))
        layerRanges = old.layerRanges.map { $0.with(id: newID()) }
    }
}
