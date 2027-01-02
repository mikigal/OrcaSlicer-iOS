import CSlicerCore
import Foundation
import Metal
import SlicerEngine

/// The GPU side of one sliced plate. Uses the engine's moves without a copy and adds 4 bytes for each drawn line.
public final class ToolpathScene: @unchecked Sendable { // nothing changes after init
    /// Lines to draw, as indices of moves in printing order.
    struct Lines {
        let indices: any MTLBuffer
        /// Where each layer starts, and the end.
        let layerStarts: [Int]
        var count: Int { layerStarts.last ?? 0 }

        func range(of layers: Range<Int>) -> Range<Int> {
            let limit = layerStarts.count - 1
            return layerStarts[min(layers.lowerBound, limit)]..<layerStarts[min(layers.upperBound, limit)]
        }

        /// How many of these lines are printed when this move is the last one. The moves are in printing order.
        func count(in range: Range<Int>, upTo lastMove: Int) -> Int {
            let moves = indices.contents().assumingMemoryBound(to: UInt32.self)
            var low = range.lowerBound, high = range.upperBound
            while low < high {
                let middle = (low + high) / 2
                if Int(moves[middle]) <= lastMove { low = middle + 1 } else { high = middle }
            }
            return low - range.lowerBound
        }
    }

    public let preview: PreviewData
    public let statistics: ToolpathStatistics
    public let isZeroCopy: Bool
    let moves: any MTLBuffer
    let all: Lines
    /// What can be seen from outside. Only for large prints, which are too slow to draw completely while they turn.
    let outside: Lines?
    /// Lines of the top visible layers that the faster way still draws completely.
    private let detailedLines: Int

    public var lineCount: Int { all.count }
    public var layerCount: Int { preview.layers.count }
    /// Whether there is a faster way to draw this print.
    public var canReduce: Bool { outside != nil }

    /// - Parameter reduceAbove: number of lines from which on the faster way is prepared. 1.5 million take about 12 ms
    ///   on an iPhone 15 Pro, which still gives 60 frames a second.
    public init?(preview: PreviewData, device: any MTLDevice, reduceAbove: Int = 1_500_000) {
        guard let base = preview.moves.baseAddress else { return nil }
        let page = Int(getpagesize()), size = preview.moves.count * MemoryLayout<sc_preview_move>.stride
        // The simulator always gets a copy: it crashes on memory that does not come straight from mmap.
        #if targetEnvironment(simulator)
        let shared: (any MTLBuffer)? = nil
        #else
        // The contract promises whole pages.
        let shared = Int(bitPattern: base) % page == 0
            ? device.makeBuffer(bytesNoCopy: UnsafeMutableRawPointer(mutating: base), length: (size + page - 1) / page * page, options: .storageModeShared,
                                // The GPU may still draw when everybody else has let go of the result.
                                deallocator: { _, _ in withExtendedLifetime(preview) {} })
            : nil
        #endif
        guard let moves = shared ?? device.makeBuffer(bytes: base, length: size, options: .storageModeShared),
              let all = Self.lines(preview, device) else { return nil }
        self.moves = moves
        isZeroCopy = shared != nil
        self.all = all
        outside = all.count > reduceAbove
            ? Self.lines(preview, device, roles: [.outerWall, .overhangWall, .topSurface, .bottomSurface, .ironing, .skirt, .brim, .support, .primeTower])
            : nil
        detailedLines = reduceAbove / 3
        statistics = ToolpathStatistics(preview)
        self.preview = preview
    }

    /// The first layer the faster way draws completely. Where the slider cuts a print one sees deep into sparse infill,
    /// so a single layer is not enough.
    func firstDetailedLayer(of layers: Range<Int>) -> Int {
        let wanted = all.layerStarts[layers.upperBound] - detailedLines
        // The starts are sorted.
        var low = layers.lowerBound, high = layers.upperBound - 1
        while low < high {
            let middle = (low + high) / 2
            if all.layerStarts[middle] >= wanted { high = middle } else { low = middle + 1 }
        }
        return low
    }

    private static func lines(_ preview: PreviewData, _ device: any MTLDevice, roles: [PreviewRole]? = nil) -> Lines? {
        var wanted = [Bool](repeating: roles == nil, count: 256)
        for role in roles ?? [] { wanted[Int(role.rawValue)] = true }
        let extrude = PreviewMoveType.extrude.rawValue
        let count = preview.moves.reduce(0) { $0 + ($1.move == extrude && wanted[Int($1.role)] ? 1 : 0) }
        guard let buffer = device.makeBuffer(length: max(4, count * 4), options: .storageModeShared) else { return nil }
        let out = buffer.contents().bindMemory(to: UInt32.self, capacity: max(1, count))
        var n = 0
        var starts: [Int] = []
        starts.reserveCapacity(preview.layers.count + 1)
        for layer in preview.layers {
            starts.append(n)
            // A move starts where the one before it ends, so the very first one draws nothing.
            for i in Int(layer.first_move)..<Int(layer.first_move + layer.move_count) where i > 0 {
                let move = preview.moves[i]
                if move.move == extrude && wanted[Int(move.role)] {
                    out[n] = UInt32(i)
                    n += 1
                }
            }
        }
        starts.append(n)
        return Lines(indices: buffer, layerStarts: starts)
    }
}
