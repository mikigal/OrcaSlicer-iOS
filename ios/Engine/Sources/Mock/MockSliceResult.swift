import CSlicerCore
import Foundation

final class MockSliceResult: SliceResult {
    let summary: SliceSummary
    private let moves: AlignedBuffer<sc_preview_move>
    private let layers: AlignedBuffer<sc_preview_layer>
    private let header: [String]

    init(summary: SliceSummary, moves: [sc_preview_move], layers: [sc_preview_layer], header: [String]) {
        self.summary = summary
        self.moves = AlignedBuffer(moves)
        self.layers = AlignedBuffer(layers)
        self.header = header
    }

    func preview() throws(EngineError) -> PreviewData {
        PreviewData(moves: moves.buffer, layers: layers.buffer, owner: self)
    }

    func exportGCode(to url: URL) throws(EngineError) {
        let text = MockGCodeWriter.gcode(moves: moves.buffer, layers: layers.buffer, header: header)
        do {
            // .atomic writes a temporary file and moves it into place, so a failed write keeps the old file.
            try Data(text.utf8).write(to: url, options: .atomic)
        } catch {
            throw EngineError(.fileError, "The G-code cannot be saved to \(url.lastPathComponent).")
        }
    }
}

/// Turns preview moves back into simple G-code (absolute XYZ, relative E).
enum MockGCodeWriter {
    static func gcode(moves: UnsafeBufferPointer<sc_preview_move>, layers: UnsafeBufferPointer<sc_preview_layer>,
                      header: [String], filamentDiameter: Double = 1.75) -> String {
        let area = Double.pi * filamentDiameter * filamentDiameter / 4
        var out = header.map { "; \($0)\n" }.joined()
        out.reserveCapacity(out.utf8.count + moves.count * 36)
        out += "G90\nM83\n"
        var x = 0.0, y = 0.0
        for (index, layer) in layers.enumerated() {
            out += ";LAYER_CHANGE\n;Z:\(format(Double(layer.z)))\n; layer \(index + 1) of \(layers.count)\n"
            let end = Int(layer.first_move + layer.move_count)
            for i in Int(layer.first_move)..<end {
                let m = moves[i]
                let nx = Double(m.x), ny = Double(m.y)
                switch PreviewMoveType(m.move) {
                case .travel:
                    out += "G0 X\(format(nx)) Y\(format(ny)) Z\(format(Double(m.z))) F\(Int(m.feedrate * 60))\n"
                case .extrude, .wipe:
                    let length = ((nx - x) * (nx - x) + (ny - y) * (ny - y)).squareRoot()
                    let e = length * Double(m.width) * Double(m.height) / area
                    out += "G1 X\(format(nx)) Y\(format(ny)) E\(format(e, digits: 5)) F\(Int(m.feedrate * 60))\n"
                case .retract: out += "G1 E-0.8 F1800\n"
                case .unretract: out += "G1 E0.8 F1800\n"
                case .seam: out += "; seam\n"
                case .other, .none: break
                }
                x = nx; y = ny
            }
        }
        out += "; end of print\n"
        return out
    }

    private static func format(_ value: Double, digits: Int = 3) -> String {
        String(format: "%.\(digits)f", value)
    }
}
