import Foundation
import simd

/// Orienting and arranging for MockEngine: simple methods that keep the promises of the contract. The real core finds
/// better places, because it looks at outlines and not at boxes, and it puts long objects along y on printers that move the
/// plate.
enum MockPlateTools {
    /// Lays the object on the side with the largest flat area. Keeps it when another side is not better.
    static func orient(_ object: inout MockObject) {
        let shape = object.placement.rotationMatrix * simd_double3x3(diagonal: object.placement.scale)
        let points = object.positions.map { shape * $0 }
        var areas: [SIMD3<Int>: (normal: SIMD3<Double>, area: Double)] = [:]
        for i in stride(from: 0, to: object.indices.count, by: 3) {
            let (a, b, c) = (points[Int(object.indices[i])], points[Int(object.indices[i + 1])], points[Int(object.indices[i + 2])])
            let cross = simd_cross(b - a, c - a), length = simd_length(cross)
            guard length > 0 else { continue }
            let normal = cross / length
            areas[SIMD3<Int>((normal * 1000).rounded(.toNearestOrEven)), default: (normal, 0)].area += length / 2
        }
        /// How much of the side touches the plate when the object lies on it.
        func contact(_ normal: SIMD3<Double>, _ area: Double) -> Double {
            let furthest = points.lazy.map { simd_dot($0, normal) }.max() ?? 0
            let touching = points.lazy.filter { simd_dot($0, normal) > furthest - 1e-3 }.count
            return touching < 3 ? 0 : area
        }
        let down = SIMD3<Double>(0, 0, -1)
        let sides = areas.values.sorted { $0.area > $1.area }.prefix(20).map { (normal: $0.normal, contact: contact($0.normal, $0.area)) }
        let now = sides.filter { simd_dot($0.normal, down) > 1 - 1e-6 }.map(\.contact).max() ?? 0
        var placement = object.placement
        placement.position.z = 0
        if let best = sides.max(by: { $0.contact < $1.contact }), best.contact > now * (1 + 1e-6) {
            // A half turn has no single axis, so name one.
            let turn = simd_dot(best.normal, down) < -1 + 1e-9 ? simd_quatd(angle: .pi, axis: [1, 0, 0]) : simd_quatd(from: best.normal, to: down)
            placement.rotation = ObjectPlacement.angles(of: simd_double3x3(turn) * placement.rotationMatrix)
        }
        object.place(placement)
    }

    /// Returns the IDs of the objects for which there is no room.
    static func arrange(_ objects: inout [MockObject], moving: Set<ObjectID>, on plate: BuildPlate, options: ArrangeOptions) -> [ObjectID] {
        let (lo, hi) = plate.bounds
        let bed = Box(min: [lo.x, lo.y], max: [hi.x, hi.y]), stride = 1.2 * (hi.x - lo.x)
        let gap = options.spacing > 0 ? options.spacing : 2
        let corners = plate.exclude.map { SIMD2($0.x, $0.y) }
        let excluded = corners.isEmpty ? [] : [Box(around: corners)]

        let indices = objects.indices.filter { moving.contains(objects[$0].id) }
        let tooHigh = indices.filter { objects[$0].box.max.z - objects[$0].box.min.z > plate.height }
        var waiting = indices.filter { !tooHigh.contains($0) }.sorted { Box(objects[$0]).area > Box(objects[$1]).area }
        var outside: [ObjectID] = [], number = 0 // of the plate; those after the first lie beside it
        while !waiting.isEmpty {
            let fixed = number > 0 ? [] : objects.filter { !moving.contains($0.id) }.map { Box($0) }
            /// Places what fits, as near to `target` as possible, and returns the rest.
            func fill(toward target: SIMD2<Double>) -> (placed: [(index: Int, place: ObjectPlacement)], left: [Int]) {
                var taken = fixed, placed: [(index: Int, place: ObjectPlacement)] = [], left: [Int] = []
                for index in waiting {
                    guard let placement = place(objects[index], on: bed, toward: target, beside: taken, apartFrom: excluded, gap: gap,
                                                turning: options.allowRotation) else {
                        left.append(index)
                        continue
                    }
                    var object = objects[index]
                    object.place(placement)
                    taken.append(Box(object))
                    placed.append((index, placement))
                }
                return (placed, left)
            }
            var filled = fill(toward: (bed.min + bed.max) / 2)
            if !filled.left.isEmpty { // starting in a corner leaves more room for large objects
                let other = fill(toward: bed.max)
                if other.left.count < filled.left.count { filled = other }
            }
            let left = filled.left
            for (index, placement) in filled.placed {
                objects[index].place(placement)
                move(&objects[index], by: stride * Double(number))
                if number > 0 { outside.append(objects[index].id) }
            }
            if left.count == waiting.count && number > 0 { // larger than the plate, so they stay
                outside += left.map { objects[$0].id }
                break
            }
            waiting = left
            number += 1
        }
        for index in tooHigh { move(&objects[index], by: stride * Double(max(number, 1))) }
        outside += tooHigh.map { objects[$0].id }
        return outside.sorted()
    }

    private static func move(_ object: inout MockObject, by distance: Double) {
        guard distance > 0 else { return }
        var placement = object.placement
        placement.position.x += distance
        object.place(placement)
    }

    /// The free place nearest to `target`: there, or next to something.
    private static func place(_ object: MockObject, on bed: Box, toward target: SIMD2<Double>, beside taken: [Box],
                              apartFrom excluded: [Box], gap: Double, turning: Bool) -> ObjectPlacement? {
        for angle in turning ? [0.0, 90, 45, 135] : [0] {
            var turned = object
            if angle != 0 { turned.place(object.placement.rotated(by: angle, around: [0, 0, 1])) }
            let size = Box(turned).size, obstacles = taken + excluded
            func candidates(_ axis: Int) -> [Double] {
                let away: Double = gap + size[axis] / 2
                var centers: [Double] = [target[axis], bed.min[axis] + size[axis] / 2, bed.max[axis] - size[axis] / 2]
                for box in obstacles {
                    let least: Double = box.min[axis], most: Double = box.max[axis]
                    centers += [least - away, most + away, (least + most) / 2]
                }
                return centers
            }
            var best: (center: SIMD2<Double>, distance: Double)?
            for x in candidates(0) {
                for y in candidates(1) {
                    let center = SIMD2(x, y), distance = simd_distance(center, target)
                    guard distance < best?.distance ?? .infinity else { continue }
                    let box = Box(min: center - size / 2, max: center + size / 2)
                    if bed.contains(box), !obstacles.contains(where: { $0.isCloser(than: gap, to: box) }) { best = (center, distance) }
                }
            }
            if let best {
                let shift = best.center - (Box(turned).min + Box(turned).max) / 2
                var placement = turned.placement
                placement.position += SIMD3(shift, 0)
                return placement
            }
        }
        return nil
    }

    private struct Box {
        var min: SIMD2<Double>
        var max: SIMD2<Double>

        init(min: SIMD2<Double>, max: SIMD2<Double>) {
            self.min = min
            self.max = max
        }

        init(around points: [SIMD2<Double>]) {
            min = points.reduce(SIMD2(repeating: .infinity)) { pointwiseMin($0, $1) }
            max = points.reduce(SIMD2(repeating: -.infinity)) { pointwiseMax($0, $1) }
        }

        init(_ object: MockObject) {
            self.init(around: [SIMD2(object.box.min.x, object.box.min.y), SIMD2(object.box.max.x, object.box.max.y)])
        }

        var size: SIMD2<Double> { max - min }
        var area: Double { size.x * size.y }

        func contains(_ other: Box) -> Bool {
            other.min.x >= min.x - 1e-6 && other.min.y >= min.y - 1e-6 && other.max.x <= max.x + 1e-6 && other.max.y <= max.y + 1e-6
        }

        func isCloser(than gap: Double, to other: Box) -> Bool {
            let apart = pointwiseMax(other.min - max, min - other.max)
            return Swift.max(apart.x, apart.y) < gap - 1e-6
        }
    }
}
