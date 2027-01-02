import Foundation
import Metal
import Observation
import simd
import SlicerEngine
import SlicerRenderer

/// Measuring on the plate: one thing that was touched, or two and what is between them. The engine finds edges, circles and flat
/// surfaces.
@Observable
final class MeasureSession {
    let id: MeasuringID
    /// At most two.
    private(set) var features: [MeasuredFeature] = []
    /// Of two features.
    private(set) var result: MeasuringResult?
    /// The flat surfaces among them.
    private(set) var surfaces: [PlacedMesh] = []
    var failed: (any Error) -> Void = { _ in }

    private let engine: any SlicerEngine
    private let device: any MTLDevice
    private var work: Task<Void, Never>?
    private static let color: SIMD4<UInt8> = [250, 190, 50, 255]

    init(_ id: MeasuringID, engine: any SlicerEngine, device: any MTLDevice) {
        self.id = id
        self.engine = engine
        self.device = device
    }

    /// A third touch starts again.
    func touch(_ hit: SurfaceHit, on object: ObjectID, within distance: Double) {
        let before = work
        work = Task {
            await before?.value
            do {
                let found = try await engine.findFeature(at: hit, within: distance, on: object, in: id)
                if features.count == 2 { clear() }
                // Twice the same is no distance.
                guard features.last?.shape != found.shape else { return }
                features.append(found)
                try await show(found)
                if features.count == 2 { result = try await engine.measure(from: features[0].id, to: features[1].id, in: id) }
            } catch {
                failed(error)
            }
        }
    }

    private func show(_ feature: MeasuredFeature) async throws {
        guard case .plane = feature.shape, let geometry = MeshGeometry(mesh: try await engine.surface(of: feature.id, in: id), device: device) else { return }
        var mesh = PlacedMesh(geometry)
        mesh.color = Self.color
        mesh.isOnSurface = true
        surfaces.append(mesh)
    }

    /// What was found does not move with the models.
    func clear() {
        features = []
        surfaces = []
        result = nil
    }

    func finish() async { await work?.value }

    // MARK: Drawing

    /// Edges and circles.
    var outlines: [[SIMD3<Float>]] {
        features.compactMap { feature in
            switch feature.shape {
            case .edge(let from, let to, _): return [SIMD3<Float>(from), SIMD3<Float>(to)]
            case .circle(let center, let normal, let radius):
                let side = simd_normalize(simd_cross(normal, abs(normal.z) > 0.9 ? [1, 0, 0] : [0, 0, 1])), other = simd_cross(normal, side)
                return (0...64).map { i in
                    let angle = Double(i) / 64 * 2 * .pi
                    return SIMD3<Float>(center + radius * (cos(angle) * side + sin(angle) * other))
                }
            case .point, .plane: return nil
            }
        } + [(result?.direct).map { [SIMD3<Float>($0.from), SIMD3<Float>($0.to)] }, (result?.angle).map { [SIMD3<Float>($0.from), SIMD3<Float>($0.center), SIMD3<Float>($0.to)] }].compactMap(\.self)
    }

    /// Both ends of the distance, or the points that were touched.
    var marks: [SIMD3<Float>] {
        if let distance = result?.distance { return [SIMD3<Float>(distance.from), SIMD3<Float>(distance.to)] }
        return features.compactMap { if case .point(let point) = $0.shape { SIMD3<Float>(point) } else { nil } }.prefix(1).map(\.self)
    }

    // MARK: Text

    /// The most important number first.
    var lines: [String] {
        func number(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(0...2))) }
        if features.count == 2, let result {
            var lines: [String] = []
            if let distance = result.distance {
                lines.append("\(number(distance.value)) mm")
                let way = simd_abs(distance.to - distance.from)
                lines.append("X \(number(way.x)) · Y \(number(way.y)) · Z \(number(way.z))")
            }
            if let direct = result.direct { lines.append(String(localized: "Direct: \(number(direct.value)) mm")) }
            if let angle = result.angle { lines.append(String(localized: "Angle: \(number(angle.degrees))°")) }
            return lines
        }
        switch features.first?.shape {
        case .edge(let from, let to, _): return [String(localized: "Edge: \(number(simd_distance(from, to))) mm")]
        case .circle(_, _, let radius): return [String(localized: "Diameter: \(number(radius * 2)) mm")]
        case .plane: return [String(localized: "Flat surface")]
        case .point: return [String(localized: "Point")]
        case nil: return []
        }
    }
}
