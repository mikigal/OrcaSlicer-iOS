import CSlicerCore
import Foundation

final class LiveSliceResult: SliceResult, @unchecked Sendable {
    let summary: SliceSummary
    private let pointer: OpaquePointer
    private let engine: EngineHandle // the engine must outlive its results

    /// Takes over the result, also when this fails.
    init(_ pointer: OpaquePointer, engine: EngineHandle) throws(EngineError) {
        do {
            summary = try decode(SliceSummary.self, "sc_result_summary_json") { sc_result_summary_json(pointer, $0, $1) }
        } catch {
            sc_result_destroy(pointer)
            throw error
        }
        self.pointer = pointer
        self.engine = engine
    }

    deinit {
        sc_result_destroy(pointer)
    }

    func preview() throws(EngineError) -> PreviewData {
        var preview = sc_preview()
        try check { sc_result_preview(pointer, &preview, $0) }
        return PreviewData(moves: UnsafeBufferPointer(start: preview.moves, count: preview.move_count),
                           layers: UnsafeBufferPointer(start: preview.layers, count: preview.layer_count),
                           owner: self)
    }

    func writePreviewValues(_ value: PreviewValue, to values: UnsafeMutableBufferPointer<Float>) throws(EngineError) {
        try check { sc_result_preview_values(pointer, value.cValue, values.baseAddress, values.count, $0) }
    }

    func exportGCode(to url: URL) throws(EngineError) {
        try check { sc_result_export_gcode(pointer, url.path(percentEncoded: false), $0) }
    }

    func export3MF(to url: URL) throws(EngineError) {
        try check { sc_result_export_3mf(pointer, url.path(percentEncoded: false), $0) }
    }
}
