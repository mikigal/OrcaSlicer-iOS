import CSlicerCore
import simd

/// `sc_shape`: a simple shape to add to an object as a part.
public enum PartShape: Int, Sendable, CaseIterable {
    case cube, cylinder, sphere, cone
    /// A thin cylinder, which keeps the corners of an object on the plate.
    case disc
    case torus
    /// Covers the lower half of the object and reaches beyond its sides.
    case slab

    /// What a number of its size means, in millimetres.
    public enum Dimension: Sendable, Hashable, CaseIterable {
        case width, depth, height, diameter
        /// Of the hole in a torus.
        case holeDiameter
        /// Of the ring itself.
        case ringDiameter
    }

    /// The numbers of its size in this order. A slab has none.
    public var dimensions: [Dimension] {
        switch self {
        case .cube: [.width, .depth, .height]
        case .cylinder, .cone, .disc: [.diameter, .height]
        case .sphere: [.diameter]
        case .torus: [.holeDiameter, .ringDiameter]
        case .slab: []
        }
    }
}

extension PartShape {
    var cValue: sc_shape { sc_shape(rawValue: UInt32(rawValue)) }

    func checkCount(of size: [Double]) throws(EngineError) {
        guard size.count == dimensions.count else { throw EngineError(.invalidArgument, "This shape needs \(dimensions.count) numbers for its size.") }
    }
}

extension ModelPart.PartType {
    /// Nil for a seam, which the core cannot add: paint it instead.
    var cValue: sc_part_type? {
        switch self {
        case .part: SC_PART_PRINTED
        case .negative: SC_PART_NEGATIVE
        case .modifier: SC_PART_MODIFIER
        case .supportBlocker: SC_PART_SUPPORT_BLOCKER
        case .supportEnforcer: SC_PART_SUPPORT_ENFORCER
        case .seam: nil
        }
    }

    func known() throws(EngineError) -> sc_part_type {
        guard let cValue else { throw EngineError(.invalidArgument, "Such a part cannot be added.") }
        return cValue
    }
}
