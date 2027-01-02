import Observation
import simd
import SlicerEngine
import SlicerRenderer

/// Choosing where to cut a model, and what holds the halves together. Nothing changes before `Workspace.finishCut`.
@Observable
final class CutSession {
    enum Axis: Int, CaseIterable {
        case x, y, z
        var normal: SIMD3<Double> { var n = SIMD3<Double>.zero; n[rawValue] = 1; return n }
    }

    /// `parts`: the halves stay one model.
    enum Joint: Hashable { case none, connectors(CutConnector.Kind), groove, parts }
    enum Kept: CaseIterable { case both, upper, lower }

    let model: Workspace.Model
    /// Across which the plane stands.
    var axis = Axis.z { didSet { position = middle; connectors = []; look() } }
    /// Of the plane along the axis, in millimetres on the plate.
    var position: Double { didSet { look() } }
    var kept = Kept.both { didSet { if kept != .both { joint = .none }; look() } }
    var joint = Joint.none { didSet { if joint != oldValue { connectors = [] }; look() } }
    /// Of the connectors.
    var diameter = 5.0 { didSet { look() } }
    private(set) var connectors: [SIMD3<Double>] = []
    /// What the engine says about this cut; nil before the first answer.
    private(set) var check: CutCheck?
    var failed: (any Error) -> Void = { _ in }

    private let engine: any SlicerEngine
    private let project: ProjectID
    private let box: (min: SIMD3<Double>, max: SIMD3<Double>)
    private var looking: Task<Void, Never>?
    private var hasChanged = false

    init(_ model: Workspace.Model, engine: any SlicerEngine, project: ProjectID) {
        self.model = model
        self.engine = engine
        self.project = project
        let bounds = model.geometry?.bounds(model.transform) ?? (.zero, .one)
        box = (SIMD3<Double>(bounds.min), SIMD3<Double>(bounds.max))
        position = (box.min.z + box.max.z) / 2
    }

    private var middle: Double { (box.min[axis.rawValue] + box.max[axis.rawValue]) / 2 }
    /// Where the plane can be.
    var range: ClosedRange<Double> { box.min[axis.rawValue]...max(box.max[axis.rawValue], box.min[axis.rawValue] + 0.1) }

    private var plane: CutPlane {
        var point = (box.min + box.max) / 2
        point[axis.rawValue] = position
        return CutPlane(point: point, normal: axis.normal)
    }

    var cut: ObjectCut {
        var cut = ObjectCut(plane, upper: kept == .lower ? .discard : .keep, lower: kept == .upper ? .discard : .keep)
        // A half that stood across lies better on its cut, and the upper one of an upright cut would float otherwise.
        if axis == .z, kept != .lower { cut.upper = .onCut }
        switch joint {
        case .none: break
        case .parts: cut.asParts = true
        case .connectors(let kind):
            cut.connectors = connectors.map { CutConnector(position: $0, kind: kind, diameter: diameter, depth: kind == .snap ? max(diameter, 5) : 5) }
        case .groove:
            let side = axis == .x ? 1 : 0, width = box.max[side] - box.min[side]
            // In an upright cut it stands, so that the halves slide together from above.
            cut.groove = CutGroove(depth: min(5, (range.upperBound - range.lowerBound) / 4), width: width / 3, direction: axis == .x ? 90 : 0)
        }
        return cut
    }

    /// Whether the cut can be made as it is.
    var isPossible: Bool {
        guard let check, check.hits else { return false }
        if joint == .groove { return check.grooveFits }
        if case .connectors = joint, connectors.isEmpty { return false }
        return check.connectors.allSatisfy { $0.problem == nil }
    }

    /// Why not.
    var problem: String? {
        guard let check else { return nil }
        if !check.hits { return String(localized: "The plane does not meet the model.") }
        if joint == .groove, !check.grooveFits { return String(localized: "The groove does not fit here. Move the plane.") }
        switch check.connectors.compactMap(\.problem).first {
        case .outside: return String(localized: "A connector is not inside the model.")
        case .tooDeep: return String(localized: "A connector would come out of the model.")
        case .overlap: return String(localized: "Connectors are too close to each other.")
        case nil: return nil
        }
    }

    /// Puts a connector where the finger points at the plane.
    func touch(_ ray: Ray) {
        guard case .connectors = joint else { return }
        let along = Double(ray.direction[axis.rawValue])
        guard abs(along) > 1e-5 else { return }
        let way = (position - Double(ray.origin[axis.rawValue])) / along
        guard way > 0 else { return }
        connectors.append(SIMD3<Double>(ray.origin) + way * SIMD3<Double>(ray.direction))
        look()
    }

    func removeConnectors() {
        connectors = []
        look()
    }

    /// Asks the engine about the latest wish, and leaves out those in between.
    func look() {
        hasChanged = true
        guard looking == nil else { return }
        looking = Task {
            while hasChanged {
                hasChanged = false
                do { check = try await engine.checkCut(model.id, with: cut, in: project) } catch { failed(error) }
            }
            looking = nil
        }
    }

    /// Waits for the answer to the latest wish.
    func finish() async { while let looking { await looking.value } }

    // MARK: Drawing

    /// The edge of the plane, the section and the connectors.
    var outlines: [[SIMD3<Float>]] {
        let a = (axis.rawValue + 1) % 3, b = (axis.rawValue + 2) % 3, edge = 4.0
        func corner(_ x: Double, _ y: Double) -> SIMD3<Float> {
            var p = SIMD3<Double>.zero
            (p[axis.rawValue], p[a], p[b]) = (position, x, y)
            return SIMD3<Float>(p)
        }
        let (lo, hi) = (box.min - edge, box.max + edge)
        let plane = [corner(lo[a], lo[b]), corner(hi[a], lo[b]), corner(hi[a], hi[b]), corner(lo[a], hi[b]), corner(lo[a], lo[b])]
        func closed(_ line: [SIMD3<Double>]) -> [SIMD3<Float>] { (line + line.prefix(1)).map { SIMD3<Float>($0) } }
        return [plane] + (check?.section.map(closed) ?? []) + (check?.connectors.map { closed($0.outline) } ?? [])
    }
}
