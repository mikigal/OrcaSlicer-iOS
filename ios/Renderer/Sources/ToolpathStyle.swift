import CSlicerCore
import Foundation
import simd
import SlicerEngine

/// What the colour of a toolpath means.
public enum ToolpathColoring: UInt32, CaseIterable, Sendable {
    case lineType, speed, lineWidth, layerHeight
    /// These need `ToolpathValues`.
    case actualSpeed, flow, actualFlow, layerTime, fanSpeed, temperature, pressureAdvance, acceleration, jerk

    public var needsValues: Bool { rawValue > Self.layerHeight.rawValue }

    /// What the engine calls it. nil for what the moves and layers have themselves.
    var value: PreviewValue? {
        switch self {
        case .lineType, .speed, .lineWidth, .layerHeight, .layerTime: nil
        case .actualSpeed: .actualSpeed
        case .flow: .flow
        case .actualFlow: .actualFlow
        case .fanSpeed: .fanSpeed
        case .temperature: .temperature
        case .pressureAdvance: .pressureAdvance
        case .acceleration: .acceleration
        case .jerk: .jerk
        }
    }
}

/// How toolpaths look.
public struct ToolpathStyle: Equatable, Sendable {
    public var coloring = ToolpathColoring.lineType
    public var hidden: Set<PreviewRole> = []

    public init() {}

    var hiddenMask: UInt32 { hidden.reduce(0) { $0 | 1 << UInt32($1.rawValue) } }
}

/// What a print consists of, for its legend.
public struct ToolpathStatistics: Sendable {
    /// The kinds of line in the print, in the order of `PreviewRole`, with their share of the extruded volume from 0 to 1.
    public let roles: [(role: PreviewRole, share: Double)]
    private let ranges: [ToolpathColoring: ClosedRange<Float>]

    /// Smallest and largest value of a colouring; nil for line types. Custom G-code is left out, because its purge lines
    /// can be far wider than the print.
    public func range(of coloring: ToolpathColoring) -> ClosedRange<Float>? { ranges[coloring] }

    /// Whether a move counts for the smallest and largest value.
    static func counts(_ move: sc_preview_move) -> Bool { move.move == PreviewMoveType.extrude.rawValue && move.role != PreviewRole.custom.rawValue }

    init(_ preview: PreviewData) {
        var volume = [Double](repeating: 0, count: 256)
        let none = (SIMD3<Float>(repeating: .infinity), SIMD3<Float>(repeating: -.infinity))
        var (low, high) = none
        let extrude = PreviewMoveType.extrude.rawValue
        var last = SIMD3<Float>(), isFirst = true
        for move in preview.moves {
            let end = SIMD3(move.x, move.y, move.z)
            if move.move == extrude && !isFirst {
                volume[Int(move.role)] += Double(simd_distance(last, end) * move.width * move.height)
                if Self.counts(move) {
                    let values = SIMD3(move.feedrate, move.width, move.height)
                    low = simd_min(low, values)
                    high = simd_max(high, values)
                }
            }
            last = end
            isFirst = false
        }
        let total = volume.reduce(0, +)
        roles = PreviewRole.allCases.compactMap { role in
            let part = volume[Int(role.rawValue)]
            return part > 0 ? (role, part / total) : nil
        }
        ranges = low.x <= high.x ? [.speed: low.x...high.x, .lineWidth: low.y...high.y, .layerHeight: low.z...high.z] : [:]
    }
}

/// The colours of the legend and the shader.
public enum ToolpathColors {
    /// From the smallest to the largest value, linear. Gets lighter along the way, so that it also works without hue.
    static let ramp: [SIMD3<Float>] = [[0.045, 0.035, 0.30], [0.03, 0.18, 0.55], [0.02, 0.42, 0.40], [0.35, 0.65, 0.12], [1.0, 0.82, 0.10]]

    /// Linear colours by `PreviewRole`, filled up to 32, and the ramp behind them.
    static let table: [SIMD4<Float16>] = {
        var colors = [SIMD3<Float>](repeating: [0.5, 0.5, 0.5], count: 32)
        let named: [(PreviewRole, SIMD3<Float>)] = [
            (.innerWall, [0.95, 0.80, 0.20]), (.outerWall, [0.95, 0.42, 0.13]), (.overhangWall, [0.16, 0.30, 0.90]),
            (.sparseInfill, [0.62, 0.14, 0.16]), (.solidInfill, [0.55, 0.30, 0.75]), (.topSurface, [0.90, 0.20, 0.22]),
            (.bottomSurface, [0.35, 0.33, 0.80]), (.ironing, [0.95, 0.52, 0.45]), (.bridge, [0.28, 0.50, 0.72]),
            (.internalBridge, [0.25, 0.60, 0.68]), (.gapInfill, [0.95, 0.95, 0.95]), (.skirt, [0.08, 0.45, 0.35]),
            (.brim, [0.10, 0.42, 0.38]), (.support, [0.12, 0.70, 0.20]), (.supportInterface, [0.05, 0.42, 0.10]),
            (.supportTransition, [0.08, 0.35, 0.08]), (.primeTower, [0.65, 0.85, 0.68]), (.custom, [0.35, 0.80, 0.55]),
        ]
        for (role, color) in named { colors[Int(role.rawValue)] = color }
        return (colors + ramp).map { SIMD4(Float16($0.x), Float16($0.y), Float16($0.z), 1) }
    }()

    /// For legends: sRGB from 0 to 1.
    public static func color(of role: PreviewRole) -> SIMD3<Double> { encode(table[Int(role.rawValue)]) }
    public static let rampColors: [SIMD3<Double>] = table[32...].map(encode)

    private static func encode(_ c: SIMD4<Float16>) -> SIMD3<Double> {
        func encode(_ v: Float16) -> Double { v <= 0.0031308 ? Double(v) * 12.92 : 1.055 * pow(Double(v), 1 / 2.4) - 0.055 }
        return SIMD3(encode(c.x), encode(c.y), encode(c.z))
    }
}
