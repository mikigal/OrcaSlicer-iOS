import CSlicerCore
import simd

/// Plausible toolpaths for MockEngine: every object is sliced as its bounding box, with a skirt, two walls, solid
/// bottom and top layers and sparse rectilinear infill. Enough to drive the preview and the summary; not G-code
/// anyone should print.
struct MockToolpaths {
    struct Box {
        var minX: Float
        var minY: Float
        var sizeX: Float
        var sizeY: Float
        var height: Float
        var filament = 0
    }

    struct Settings {
        var layerHeight: Float = 0.2
        var lineWidth: Float = 0.42
        var wallLoops = 2
        var solidLayers = 3
        var sparseDensity: Float = 0.15
        var filamentDiameter: Float = 1.75
    }

    private(set) var moves: [sc_preview_move] = []
    private(set) var layers: [sc_preview_layer] = []
    /// Cubic millimetres, by filament slot.
    private(set) var extrudedVolumes: [Int: Double] = [:]
    private(set) var totalTime: Double = 0

    private let settings: Settings
    private var position = SIMD3<Float>(0, 0, 0)
    private var layerIndex = 0
    private var layerStart = 0
    private var layerTime: Float = 0
    private var filament = 0

    private static let travelSpeed: Float = 500
    private static let firstLayerSpeed: Float = 50
    private static let retractTime: Float = 0.03

    static func layerCount(of boxes: [Box], height: Float) -> Int {
        max(1, Int(((boxes.map(\.height).max() ?? 0) / height).rounded()))
    }

    /// `actions` are by layer, see `MockLayerActions`.
    static func generate(boxes: [Box], settings: Settings, actions: [Int: [LayerAction]] = [:]) -> MockToolpaths {
        var paths = MockToolpaths(settings: settings), changed: Int?
        let layerCount = layerCount(of: boxes, height: settings.layerHeight)
        paths.moves.reserveCapacity(layerCount * boxes.count * 64)
        for i in 0..<layerCount {
            paths.beginLayer(i)
            for action in actions[i] ?? [] {
                if action.type == .filament { changed = action.filament } else { paths.append(.other, role: .none, feed: 0) }
            }
            paths.filament = changed ?? boxes.first?.filament ?? 0
            if i == 0 { paths.skirt(around: boxes) }
            for box in boxes {
                paths.filament = changed ?? box.filament
                let boxLayers = max(1, Int((box.height / settings.layerHeight).rounded()))
                if i < boxLayers { paths.object(box, layer: i, of: boxLayers) }
            }
            paths.endLayer()
        }
        return paths
    }

    /// What the summary says about each filament: millimetres and grams.
    var usedFilaments: [[String: Any]] {
        let radius = Double(settings.filamentDiameter) / 2
        return extrudedVolumes.sorted { $0.key < $1.key }.map { slot, volume in
            ["slot": slot, "length": volume / (Double.pi * radius * radius), "weight": volume * 1.24 / 1000]
        }
    }

    private init(settings: Settings) {
        self.settings = settings
    }

    // MARK: Layers

    private var z: Float { Float(layerIndex + 1) * settings.layerHeight }

    private mutating func beginLayer(_ index: Int) {
        layerIndex = index
        layerStart = moves.count
        layerTime = 0
        // Layer change: straight up.
        position.z = z
        append(.travel, role: .none, feed: Self.travelSpeed)
    }

    private mutating func endLayer() {
        layers.append(sc_preview_layer(z: z, time: layerTime, first_move: UInt32(layerStart),
                                       move_count: UInt32(moves.count - layerStart)))
        totalTime += Double(layerTime)
    }

    // MARK: Features

    private mutating func skirt(around boxes: [Box]) {
        guard let first = boxes.first else { return }
        var minX = first.minX, minY = first.minY, maxX = first.minX + first.sizeX, maxY = first.minY + first.sizeY
        for b in boxes.dropFirst() {
            minX = min(minX, b.minX); minY = min(minY, b.minY)
            maxX = max(maxX, b.minX + b.sizeX); maxY = max(maxY, b.minY + b.sizeY)
        }
        loop(minX - 3, minY - 3, maxX + 3, maxY + 3, role: .skirt, feed: Self.firstLayerSpeed)
    }

    private mutating func object(_ box: Box, layer i: Int, of count: Int) {
        let w = settings.lineWidth
        let firstLayer = i == 0
        // Inner walls first, the outer wall last, as upstream does by default.
        for wall in (0..<settings.wallLoops).reversed() {
            let inset = w * (Float(wall) + 0.5)
            let outer = wall == 0
            let feed: Float = firstLayer ? Self.firstLayerSpeed : (outer ? 200 : 300)
            loop(box.minX + inset, box.minY + inset, box.minX + box.sizeX - inset, box.minY + box.sizeY - inset,
                 role: outer ? .outerWall : .innerWall, feed: feed, seam: outer)
        }

        let inset = w * Float(settings.wallLoops)
        let solid = i < settings.solidLayers || i >= count - settings.solidLayers
        let role: PreviewRole = i == 0 ? .bottomSurface : (i == count - 1 ? .topSurface : (solid ? .solidInfill : .sparseInfill))
        let feed: Float = firstLayer ? Self.firstLayerSpeed : (role == .sparseInfill ? 270 : (role == .topSurface ? 200 : 250))
        zigzag(box.minX + inset, box.minY + inset, box.minX + box.sizeX - inset, box.minY + box.sizeY - inset,
               spacing: solid ? w : w / settings.sparseDensity, alongX: i % 2 == 0, role: role, feed: feed)
    }

    private mutating func loop(_ x0: Float, _ y0: Float, _ x1: Float, _ y1: Float, role: PreviewRole, feed: Float,
                               seam: Bool = false) {
        guard x1 > x0, y1 > y0 else { return }
        travel(to: SIMD2(x0, y0))
        if seam { append(.seam, role: role, feed: 0) }
        for corner in [SIMD2(x1, y0), SIMD2(x1, y1), SIMD2(x0, y1), SIMD2(x0, y0)] {
            extrude(to: corner, role: role, feed: feed)
        }
    }

    private mutating func zigzag(_ x0: Float, _ y0: Float, _ x1: Float, _ y1: Float, spacing: Float, alongX: Bool,
                                 role: PreviewRole, feed: Float) {
        guard x1 > x0, y1 > y0 else { return }
        let (lo, hi) = alongX ? (y0, y1) : (x0, x1)
        var offset = lo + spacing / 2
        var line = 0
        while offset <= hi {
            let forward = line % 2 == 0
            let a = alongX ? SIMD2(forward ? x0 : x1, offset) : SIMD2(offset, forward ? y0 : y1)
            let b = alongX ? SIMD2(forward ? x1 : x0, offset) : SIMD2(offset, forward ? y1 : y0)
            if line == 0 { travel(to: a) } else { extrude(to: a, role: role, feed: feed) }
            extrude(to: b, role: role, feed: feed)
            offset += spacing
            line += 1
        }
    }

    // MARK: Moves

    private mutating func travel(to p: SIMD2<Float>) {
        let distance = simd_distance(SIMD2(position.x, position.y), p)
        guard distance > 0.001 else { return }
        let retract = distance > 2
        if retract { append(.retract, role: .none, feed: 0); layerTime += Self.retractTime }
        let speed = layerIndex == 0 ? 300 : Self.travelSpeed
        position = SIMD3(p.x, p.y, z)
        append(.travel, role: .none, feed: speed)
        layerTime += distance / speed
        if retract { append(.unretract, role: .none, feed: 0); layerTime += Self.retractTime }
    }

    private mutating func extrude(to p: SIMD2<Float>, role: PreviewRole, feed: Float) {
        let distance = simd_distance(SIMD2(position.x, position.y), p)
        guard distance > 0.001 else { return }
        position = SIMD3(p.x, p.y, z)
        append(.extrude, role: role, feed: feed, extruding: true)
        layerTime += distance / feed
        extrudedVolumes[filament, default: 0] += Double(distance * settings.lineWidth * settings.layerHeight)
    }

    private mutating func append(_ type: PreviewMoveType, role: PreviewRole, feed: Float, extruding: Bool = false) {
        moves.append(sc_preview_move(
            x: position.x, y: position.y, z: position.z,
            width: extruding ? settings.lineWidth : 0, height: extruding ? settings.layerHeight : 0,
            feedrate: feed, layer: UInt32(layerIndex),
            move: type.rawValue, role: role.rawValue, filament: .init(filament), reserved: 0))
    }
}
