import simd

/// Finds room for models on the plate, seen from above.
enum PlateLayout {
    struct Box: Equatable {
        var min: SIMD2<Double>
        var max: SIMD2<Double>

        init(min: SIMD2<Double>, max: SIMD2<Double>) {
            self.min = min
            self.max = max
        }

        init(center: SIMD2<Double>, size: SIMD2<Double>) { self.init(min: center - size / 2, max: center + size / 2) }

        var center: SIMD2<Double> { (min + max) / 2 }

        func contains(_ other: Box) -> Bool { all(other.min .>= min) && all(other.max .<= max) }
        func overlaps(_ other: Box, gap: Double = 0) -> Bool { all(min .< other.max + gap) && all(other.min .< max + gap) }
    }

    /// The centre of a free spot as near to the middle of the plate as possible; nil when there is none.
    static func freeSpot(size: SIMD2<Double>, occupied: [Box], plate: Box, gap: Double = 5) -> SIMD2<Double>? {
        let step = 5.0, middle = plate.center, reach = plate.max - middle
        let columns = Int(reach.x / step), rows = Int(reach.y / step)
        // Not one chain of calls: the compiler of Xcode 26 gives up on it.
        var steps: [SIMD2<Double>] = []
        for x in -columns...columns {
            for y in -rows...rows { steps.append(SIMD2(Double(x), Double(y)) * step) }
        }
        steps.sort { simd_length_squared($0) < simd_length_squared($1) }
        for offset in steps {
            let box = Box(center: middle + offset, size: size)
            if plate.contains(box), !occupied.contains(where: { $0.overlaps(box, gap: gap) }) { return middle + offset }
        }
        return nil
    }
}
