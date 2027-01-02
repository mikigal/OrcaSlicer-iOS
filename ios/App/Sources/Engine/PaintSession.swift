import Metal
import Observation
import simd
import SlicerEngine
import SlicerRenderer

/// Painting on the surface of one model: what the finger does, and what it looks like. Nothing reaches the plate before
/// `Workspace.finishPainting`.
@Observable
final class PaintSession {
    enum Tool: CaseIterable {
        case sphere, circle, fill
    }

    /// The colours for filaments that name none, and for a person who sees all of them at once.
    static let spare: [SIMD4<UInt8>] = [[38, 166, 154, 255], [240, 120, 40, 255], [90, 110, 220, 255], [220, 70, 110, 255], [250, 210, 70, 255], [140, 200, 90, 255]]

    let kind: PaintKind
    let model: Workspace.Model
    let id: PaintingID
    /// What to paint, see `PaintKind`. 0 takes painting away.
    var value = 1
    var tool = Tool.sphere
    /// Millimetres.
    var radius: Float = 2
    /// Fills up to edges sharper than this, in degrees.
    var angle: Float = 30
    /// For supports: only what needs them.
    var onlyOverhangs = false
    /// The painted surfaces, on the plate.
    private(set) var surfaces: [PlacedMesh] = []
    /// Called for what the engine does not take.
    var failed: (any Error) -> Void = { _ in }

    private let engine: any SlicerEngine
    private let device: any MTLDevice
    private let colors: [SIMD4<UInt8>]
    private enum Order {
        /// Points that belong together, with the brush a person had at that moment.
        case stroke([SurfaceHit], PaintBrush)
        case clear
    }

    private var waiting: [Order] = []
    private var last: SurfaceHit?
    private var work: Task<Void, Never>?

    init(_ kind: PaintKind, on model: Workspace.Model, engine: any SlicerEngine, id: PaintingID, device: any MTLDevice, filaments: [SIMD4<UInt8>]) {
        self.kind = kind
        self.model = model
        self.engine = engine
        self.id = id
        self.device = device
        colors = switch kind {
        case .supports, .seam: [[60, 130, 250, 255], [230, 70, 60, 255]]
        case .fuzzySkin: [[170, 90, 220, 255]]
        case .filaments: filaments
        }
        // The first filament is mostly the one the model has anyway.
        if kind == .filaments, filaments.count > 1 { value = 2 }
    }

    /// The values that can be painted, without 0.
    var values: [Int] { Array(1...max(1, colors.count)) }
    func color(of value: Int) -> SIMD4<UInt8> { colors[min(max(value, 1), colors.count) - 1] }

    private var brush: PaintBrush {
        let overhangs: Float = kind == .supports && value == 1 && onlyOverhangs ? 45 : 0
        switch tool {
        case .sphere: return PaintBrush(.sphere(radius: radius), value: value, overhangs: overhangs)
        case .circle: return PaintBrush(.circle(radius: radius, camera: camera), value: value, overhangs: overhangs)
        case .fill: return PaintBrush(.fill(angle: angle), value: value, overhangs: overhangs)
        }
    }

    private var camera = SIMD3<Float>()

    /// - Parameter isNew: a finger comes down. Otherwise it goes on, and the way from the point before is painted too.
    /// - Returns: false beside the model.
    @discardableResult
    func touch(_ ray: Ray, isNew: Bool) -> Bool {
        guard let surface = model.geometry?.surface(ray, model.transform) else {
            last = nil // it left the model
            return false
        }
        let hit = SurfaceHit(triangle: surface.triangle, point: ray.origin + surface.distance * ray.direction)
        camera = ray.origin
        // Filling again and again along the way would only take time.
        if tool == .fill, !isNew { return true }
        let brush = brush
        // More points of the same stroke go to the engine together.
        if !isNew, let last, case .stroke(let hits, let old)? = waiting.last, old.value == brush.value, hits.last == last {
            waiting[waiting.count - 1] = .stroke(hits + [hit], brush)
        } else {
            waiting.append(.stroke((isNew ? nil : last).map { [$0, hit] } ?? [hit], brush))
        }
        last = hit
        start()
        return true
    }

    func clear() {
        waiting.append(.clear)
        start()
    }

    /// One order after the other, as they came.
    private func start() {
        guard work == nil else { return }
        work = Task {
            while !waiting.isEmpty {
                do {
                    switch waiting.removeFirst() {
                    case .stroke(let hits, let brush): try await engine.paint(hits, with: brush, in: id)
                    case .clear: try await engine.clearPainting(id)
                    }
                } catch {
                    failed(error)
                }
                await show()
            }
            work = nil
        }
    }

    /// Waits until the engine has everything.
    func finish() async { while let work { await work.value } }

    func show() async {
        var made: [PlacedMesh] = []
        for value in values {
            guard let mesh = try? await engine.paintedMesh(value, in: id), let geometry = MeshGeometry(mesh: mesh, device: device) else { continue }
            var placed = PlacedMesh(geometry)
            placed.color = color(of: value)
            placed.isOnSurface = true
            made.append(placed)
        }
        surfaces = made
    }
}

extension SIMD4<UInt8> {
    /// "#26A69A", with or without two digits for alpha.
    init?(hex: String) {
        let digits = hex.drop { $0 == "#" }
        guard digits.count == 6 || digits.count == 8, let number = UInt32(digits.prefix(6), radix: 16) else { return nil }
        self.init(UInt8(number >> 16 & 255), UInt8(number >> 8 & 255), UInt8(number & 255), 255)
    }
}
