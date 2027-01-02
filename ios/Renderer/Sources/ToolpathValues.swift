import Foundation
import Metal
import SlicerEngine

/// One number for each move, for colourings that the moves themselves do not have. Takes 4 bytes for each move, so make it only
/// for the colouring somebody looks at.
public final class ToolpathValues: @unchecked Sendable { // nothing changes after init
    public let coloring: ToolpathColoring
    /// nil when nothing is printed.
    public let range: ClosedRange<Float>?
    let buffer: any MTLBuffer

    /// Can take a moment for large prints, so call it away from the main thread.
    /// - Returns: nil for a colouring that needs no numbers, and when there is no memory for them.
    public init?(_ coloring: ToolpathColoring, of result: any SliceResult, device: any MTLDevice) throws {
        let preview = try result.preview(), count = preview.moves.count
        guard coloring.needsValues, count > 0, let buffer = device.makeBuffer(length: count * 4, options: .storageModeShared) else { return nil }
        let values = UnsafeMutableBufferPointer(start: buffer.contents().bindMemory(to: Float.self, capacity: count), count: count)
        if let value = coloring.value {
            try result.writePreviewValues(value, to: values)
        } else {
            for i in values.indices { values[i] = preview.layers[Int(preview.moves[i].layer)].time }
        }
        var low = Float.infinity, high = -Float.infinity
        for (i, move) in preview.moves.enumerated() where i > 0 && ToolpathStatistics.counts(move) {
            low = min(low, values[i])
            high = max(high, values[i])
        }
        self.coloring = coloring
        self.buffer = buffer
        range = low <= high ? low...high : nil
    }
}
