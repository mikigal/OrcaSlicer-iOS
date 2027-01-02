import CSlicerCore

// What LiveEngine lends to the core for texts and drawings.

final class FontHandle {
    let pointer: OpaquePointer
    init(_ pointer: OpaquePointer) { self.pointer = pointer }
    deinit { sc_font_destroy(pointer) }
}

final class DrawingHandle {
    let pointer: OpaquePointer
    init(_ pointer: OpaquePointer) { self.pointer = pointer }
    deinit { sc_drawing_destroy(pointer) }
}

/// The open fonts and drawings of an engine.
struct EmbossFiles {
    private var fonts: [FontID: FontHandle] = [:]
    private var drawings: [DrawingID: DrawingHandle] = [:]
    private var nextID: UInt64 = 1

    mutating func add(_ font: FontHandle) -> FontID {
        let id = FontID(rawValue: nextID)
        nextID += 1
        fonts[id] = font
        return id
    }

    mutating func add(_ drawing: DrawingHandle) -> DrawingID {
        let id = DrawingID(rawValue: nextID)
        nextID += 1
        drawings[id] = drawing
        return id
    }

    mutating func close(_ font: FontID) { fonts[font] = nil }
    mutating func close(_ drawing: DrawingID) { drawings[drawing] = nil }

    func handle(_ font: FontID) throws(EngineError) -> FontHandle {
        guard let handle = fonts[font] else { throw EngineError(.invalidArgument, "This font is not open.") }
        return handle
    }

    func handle(_ drawing: DrawingID) throws(EngineError) -> DrawingHandle {
        guard let handle = drawings[drawing] else { throw EngineError(.invalidArgument, "This drawing is not open.") }
        return handle
    }

    typealias Call = (_ emboss: UnsafePointer<sc_emboss>?, _ target: UnsafePointer<sc_emboss_target>, _ cancel: UnsafePointer<sc_cancel>,
                      _ error: UnsafeMutablePointer<sc_error>) -> sc_status

    /// Lends what to make, and where, to the core for one call.
    func lend(_ emboss: Emboss?, on target: EmbossTarget, to call: Call) throws(EngineError) {
        func numbers(_ v: SIMD3<Double>) -> (Double, Double, Double) { (v.x, v.y, v.z) }
        let (object, part, type, place) = target.ids
        var words = "".utf8CString, text = sc_text(), shape = sc_emboss(), owner: AnyObject?
        switch emboss?.shape {
        case nil: break
        case .drawing(let id, let width, let height):
            let drawing = try handle(id)
            owner = drawing
            (shape.drawing, shape.width, shape.height) = (drawing.pointer, width, height)
        case .text(let wanted, let id):
            let font = try handle(id)
            owner = font
            shape.font = font.pointer
            words = try wanted.checkedWords().utf8CString
            (text.size, text.boldness, text.slant, text.per_letter) = (wanted.size, wanted.boldness, wanted.slant, wanted.perLetter)
            // A number that does not fit is not one the core can use.
            (text.letter_gap, text.line_gap) = (Int32(exactly: wanted.letterGap) ?? .max, Int32(exactly: wanted.lineGap) ?? .max)
            (text.align, text.anchor) = (sc_text_align(UInt32(wanted.alignment.rawValue)), sc_text_anchor(UInt32(wanted.anchor.rawValue)))
        }
        if let emboss { (shape.depth, shape.follow_surface) = (emboss.depth, emboss.followsSurface) }
        var surface = sc_surface_place(), goal = sc_emboss_target(object_id: object, part_id: part, type: try type.known(), place: nil)
        if let place { surface = .init(point: numbers(place.point), normal: numbers(place.normal), angle: place.angle, distance: place.distance) }
        // Asked on the thread of this call, so it is about the task that made it.
        let cancel = sc_cancel(context: nil) { _ in Task.isCancelled }

        try withExtendedLifetime(owner) { () throws(EngineError) in
            try check { error in
                words.withUnsafeBufferPointer { words in
                    text.text = words.baseAddress
                    return withUnsafePointer(to: text) { text in
                        if shape.font != nil { shape.text = text }
                        return withUnsafePointer(to: surface) { surface in
                            if place != nil { goal.place = surface }
                            return withUnsafePointer(to: cancel) { cancel in
                                withUnsafePointer(to: shape) { call(emboss == nil ? nil : $0, &goal, cancel, error) }
                            }
                        }
                    }
                }
            }
        }
    }
}
