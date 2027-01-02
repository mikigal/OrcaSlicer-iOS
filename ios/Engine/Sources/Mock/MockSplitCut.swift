import Foundation
import simd

/// Splitting for MockEngine.
final class MockSnapshot: ProjectSnapshot {
    let objects: [MockObject]
    /// How many the engine had removed by then.
    let removedFilaments: Int
    init(objects: [MockObject], removedFilaments: Int) { (self.objects, self.removedFilaments) = (objects, removedFilaments) }
}

extension MockPart {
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
                pieces.append(MockPart(id: id, name: name, type: type, positions: [], indices: [], own: own))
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
