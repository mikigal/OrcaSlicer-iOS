import CSlicerCore

/// Toolpath preview of a slice: the `sc_preview` buffers, without a copy.
///
/// `moves` and `layers` stay valid as long as this object lives. It keeps the result they belong to alive, so
/// the renderer can upload them straight to the GPU. Their layout is `sc_preview_move` (32 bytes) and
/// `sc_preview_layer`.
public final class PreviewData: @unchecked Sendable {
    public let moves: UnsafeBufferPointer<sc_preview_move>
    public let layers: UnsafeBufferPointer<sc_preview_layer>
    private let owner: AnyObject

    /// `owner` must keep both buffers alive and unchanged.
    init(moves: UnsafeBufferPointer<sc_preview_move>, layers: UnsafeBufferPointer<sc_preview_layer>, owner: AnyObject) {
        self.moves = moves
        self.layers = layers
        self.owner = owner
    }

    /// Moves of one layer.
    public func moves(inLayer index: Int) -> UnsafeBufferPointer<sc_preview_move> {
        let layer = layers[index]
        return UnsafeBufferPointer(rebasing: moves[Int(layer.first_move) ..< Int(layer.first_move + layer.move_count)])
    }
}

/// `sc_move`
public enum PreviewMoveType: UInt8, Sendable, CaseIterable {
    case travel, extrude, wipe, retract, unretract, seam, other

    public init?(_ raw: UInt8) { self.init(rawValue: raw) }

    public var cValue: sc_move {
        switch self {
        case .travel: SC_MOVE_TRAVEL
        case .extrude: SC_MOVE_EXTRUDE
        case .wipe: SC_MOVE_WIPE
        case .retract: SC_MOVE_RETRACT
        case .unretract: SC_MOVE_UNRETRACT
        case .seam: SC_MOVE_SEAM
        case .other: SC_MOVE_OTHER
        }
    }

    /// Retractions, seams and the like happen at a point and draw no line.
    public var drawsLine: Bool {
        switch self {
        case .travel, .extrude, .wipe: true
        case .retract, .unretract, .seam, .other: false
        }
    }
}

/// `sc_role`
public enum PreviewRole: UInt8, Sendable, CaseIterable {
    case none, innerWall, outerWall, overhangWall, sparseInfill, solidInfill, topSurface, bottomSurface, ironing,
         bridge, internalBridge, gapInfill, skirt, brim, support, supportInterface, supportTransition, primeTower,
         custom

    public init?(_ raw: UInt8) { self.init(rawValue: raw) }

    public var cValue: sc_role {
        switch self {
        case .none: SC_ROLE_NONE
        case .innerWall: SC_ROLE_INNER_WALL
        case .outerWall: SC_ROLE_OUTER_WALL
        case .overhangWall: SC_ROLE_OVERHANG_WALL
        case .sparseInfill: SC_ROLE_SPARSE_INFILL
        case .solidInfill: SC_ROLE_SOLID_INFILL
        case .topSurface: SC_ROLE_TOP_SURFACE
        case .bottomSurface: SC_ROLE_BOTTOM_SURFACE
        case .ironing: SC_ROLE_IRONING
        case .bridge: SC_ROLE_BRIDGE
        case .internalBridge: SC_ROLE_INTERNAL_BRIDGE
        case .gapInfill: SC_ROLE_GAP_INFILL
        case .skirt: SC_ROLE_SKIRT
        case .brim: SC_ROLE_BRIM
        case .support: SC_ROLE_SUPPORT
        case .supportInterface: SC_ROLE_SUPPORT_INTERFACE
        case .supportTransition: SC_ROLE_SUPPORT_TRANSITION
        case .primeTower: SC_ROLE_PRIME_TOWER
        case .custom: SC_ROLE_CUSTOM
        }
    }
}

/// `sc_preview_value`: what is known about each move besides the numbers in `PreviewData.moves`.
public enum PreviewValue: UInt32, Sendable, CaseIterable {
    /// mm/s at the end of the move, as far as the printer can speed up by then.
    case actualSpeed
    /// mm³/s at the speed the G-code asks for; 0 when nothing is extruded.
    case flow
    /// mm³/s at the actual speed.
    case actualFlow
    /// Percent, of the fan that cools the part.
    case fanSpeed
    /// Of the nozzle, in degrees Celsius.
    case temperature
    /// 0 when the G-code does not set it.
    case pressureAdvance
    /// mm/s²
    case acceleration
    /// mm/s
    case jerk

    public var cValue: sc_preview_value {
        switch self {
        case .actualSpeed: SC_VALUE_ACTUAL_SPEED
        case .flow: SC_VALUE_FLOW
        case .actualFlow: SC_VALUE_ACTUAL_FLOW
        case .fanSpeed: SC_VALUE_FAN_SPEED
        case .temperature: SC_VALUE_TEMPERATURE
        case .pressureAdvance: SC_VALUE_PRESSURE_ADVANCE
        case .acceleration: SC_VALUE_ACCELERATION
        case .jerk: SC_VALUE_JERK
        }
    }
}
