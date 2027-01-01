import CSlicerCore
import Foundation

extension PreviewData {
    /// A large synthetic print with exactly `moveCount` moves, for measuring the renderer: a wavy vase, 10 000 moves for
    /// each 0.2 mm layer, about 1 mm each. Written straight into one page-aligned buffer, as the core does.
    public static func stress(moveCount: Int) -> PreviewData {
        let movesPerLayer = 10_000, ringsPerLayer = 16
        let layerCount = (moveCount + movesPerLayer - 1) / movesPerLayer
        let perRing = movesPerLayer / ringsPerLayer
        let moves = AlignedBuffer<sc_preview_move>(count: moveCount) { out in
            // Layers do not depend on each other.
            nonisolated(unsafe) let out = out
            DispatchQueue.concurrentPerform(iterations: layerCount) { layer in
                let first = layer * movesPerLayer, end = min(first + movesPerLayer, moveCount)
                let z = Float(layer + 1) * 0.2
                let base = 75 + 20 * sin(Float(layer) * 0.008)
                let solid = layer < 4 || layer >= layerCount - 4
                for i in first..<end {
                    let ring = min((i - first) / perRing, ringsPerLayer - 1), step = (i - first) - ring * perRing
                    let angle = Float(step) / Float(perRing - 1) * 2 * .pi
                    let spacing: Float = ring < 3 ? 0.42 : (solid ? 0.42 : 2.5)
                    let inset = Float(min(ring, 3)) * 0.42 + Float(max(0, ring - 3)) * spacing
                    let radius = base - inset + 4 * sin(angle * 8 + Float(layer) * 0.01)
                    // The first move of each ring travels to it.
                    let travel = step == 0
                    let role: PreviewRole = ring == 0 ? .outerWall : ring < 3 ? .innerWall
                        : layer == 0 ? .bottomSurface : layer == layerCount - 1 ? .topSurface : solid ? .solidInfill : .sparseInfill
                    (out + i).initialize(to: sc_preview_move(
                        x: 128 + radius * cos(angle), y: 128 + radius * sin(angle), z: z,
                        width: travel ? 0 : 0.42, height: travel ? 0 : 0.2, feedrate: travel ? 500 : 200, layer: UInt32(layer),
                        move: (travel ? PreviewMoveType.travel : .extrude).rawValue, role: (travel ? .none : role).rawValue,
                        filament: 0, reserved: 0))
                }
            }
        }
        let layers = AlignedBuffer((0..<layerCount).map { layer in
            let first = layer * movesPerLayer
            return sc_preview_layer(z: Float(layer + 1) * 0.2, time: 50, first_move: UInt32(first),
                                    move_count: UInt32(min(first + movesPerLayer, moveCount) - first))
        })
        return PreviewData(moves: moves.buffer, layers: layers.buffer, owner: [moves, layers] as NSArray)
    }
}
