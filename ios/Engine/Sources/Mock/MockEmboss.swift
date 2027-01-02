import CoreText
import Foundation
import simd

// Texts and drawings for MockEngine. Each letter is a box of its size, and so is each rectangle and circle of a drawing. Nothing follows a
// surface and no letter is turned, but the values are kept as in the core. A drawing that becomes an object by splitting is only a shape.

/// A font, read by CoreText.
struct MockFont {
    let names: [FontInfo.Name]
    let number: Int
    fileprivate let font: CTFont

    init(_ url: URL, number: Int) throws(EngineError) {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { throw EngineError(.fileError, "The font file cannot be opened.") }
        guard ["\0\u{1}\0\0", "true", "OTTO", "ttcf"].contains(where: { data.starts(with: $0.utf8) }) else {
            throw EngineError(.unsupported, "This is not a font this app can read. It needs a TrueType or OpenType font.")
        }
        let fonts = CTFontManagerCreateFontDescriptorsFromData(data as CFData) as? [CTFontDescriptor] ?? []
        guard !fonts.isEmpty else { throw EngineError(.fileError, "This font is damaged.") }
        guard fonts.indices.contains(number) else { throw EngineError(.invalidArgument, "The file has no font number \(number).") }
        names = fonts.map { font in
            func name(_ key: CFString) -> String { CTFontDescriptorCopyAttribute(font, key) as? String ?? "" }
            return .init(family: name(kCTFontFamilyNameAttribute), style: name(kCTFontStyleNameAttribute))
        }
        self.number = number
        font = CTFontCreateWithFontDescriptor(fonts[number], 10, nil)
    }

    private var weight: Int {
        let traits = CTFontCopyTraits(font) as? [CFString: Any], weight = traits?[kCTFontWeightTrait] as? Double ?? 0 // -1 to 1
        return Int((weight < 0 ? 400 + weight * 375 : 400 + weight * 750).rounded()).clamped(to: 100...900)
    }

    private var isItalic: Bool { CTFontGetSymbolicTraits(font).contains(.traitItalic) }

    private func glyph(of character: Unicode.Scalar) -> CGGlyph? {
        let units = Array(String(character).utf16)
        var glyphs = [CGGlyph](repeating: 0, count: units.count)
        return CTFontGetGlyphsForCharacters(font, units, &glyphs, units.count) && glyphs[0] != 0 ? glyphs[0] : nil
    }

    private func missing(in text: String) -> [String] {
        var seen: Set<Unicode.Scalar> = ["\n", "\t"]
        return text.unicodeScalars.filter { seen.insert($0).inserted && glyph(of: $0) == nil }.map { String($0) }
    }

    func describe(for text: String) throws(EngineError) -> [String: Any] {
        ["family": names[number].family, "style": names[number].style, "weight": weight, "italic": isItalic,
         "variable": CTFontCopyVariationAxes(font) != nil, "unitsPerEm": Int(CTFontGetUnitsPerEm(font)),
         "fonts": names.map { ["family": $0.family, "style": $0.style] }, "missing": missing(in: try Self.checked(text))]
    }

    /// What the project keeps of it.
    func described(as file: String) -> [String: Any] {
        ["family": names[number].family, "weight": weight, "italic": isItalic, "file": file, "number": number]
    }

    static func checked(_ text: String) throws(EngineError) -> String {
        let text = String(String.UnicodeScalarView(text.unicodeScalars.filter { $0 != "\r" }))
        guard !text.unicodeScalars.contains(where: { $0.properties.generalCategory == .control && $0 != "\n" && $0 != "\t" }) else {
            throw EngineError(.validationError, "The text has characters that cannot be used.")
        }
        guard text.unicodeScalars.count <= 1000 else { throw EngineError(.validationError, "The text is too long. It can have 1000 characters.") }
        return text
    }

    /// A box for each letter, with the front at the height 1 and the back at 0.
    func letters(of text: EmbossText) throws(EngineError) -> MockShape {
        let font = CTFontCreateCopyWithAttributes(font, text.size, nil, nil), unit = text.size / Double(CTFontGetUnitsPerEm(font))
        let above = CTFontGetAscent(font), lines = text.text.split(separator: "\n", omittingEmptySubsequences: false)
        let height = above + CTFontGetDescent(font) + CTFontGetLeading(font) + Double(text.lineGap) * unit, bold = text.boldness / Double(CTFontGetUnitsPerEm(font))
        let first = switch text.anchor { // as in the engine
        case .top: -above
        case .middle: height * Double(lines.count - 1) / 2 - above / 3
        case .bottom: height * Double(lines.count - 1)
        }
        var shape = MockShape()
        for (number, line) in lines.enumerated() {
            let baseline = first - Double(number) * height
            var boxes: [CGRect] = [], x = 0.0
            for character in line.unicodeScalars {
                guard var glyph = glyph(of: character == "\t" ? " " : character) else { continue }
                var box = CGRect.null, advance = CGSize.zero
                CTFontGetBoundingRectsForGlyphs(font, .horizontal, &glyph, &box, 1)
                CTFontGetAdvancesForGlyphs(font, .horizontal, &glyph, &advance, 1)
                if !box.isEmpty { boxes.append(box.offsetBy(dx: x, dy: baseline).insetBy(dx: -bold, dy: -bold)) }
                x += (advance.width + Double(text.letterGap) * unit) * (character == "\t" ? 4 : 1)
            }
            let shift = -Double(text.alignment.rawValue) / 2 * x
            for box in boxes where !box.isNull && !box.isEmpty {
                var letter = MockShape.box(box.offsetBy(dx: shift, dy: 0))
                letter.positions = letter.positions.map { [$0.x + text.slant * $0.y, $0.y, $0.z] }
                shape.add(letter)
            }
        }
        guard !shape.indices.isEmpty else {
            throw EngineError(.validationError, missing(in: text.text).isEmpty ? "There are no letters in this text." :
                                                                                "This font does not have the letters of this text.")
        }
        return shape
    }
}

/// The rectangles and circles of an SVG file. Everything else is left out, or stands for the whole picture when there is nothing else.
struct MockDrawing: Codable, Sendable, Equatable {
    struct Warning: Codable, Sendable, Equatable {
        let kind: String
        var count = 1
        let text: String
    }

    let name: String
    /// In millimetres, around their middle. y goes up.
    private(set) var boxes: [CGRect] = []
    private(set) var size = CGSize.zero
    private(set) var warnings: [Warning] = []

    init(_ url: URL) throws(EngineError) {
        guard let data = try? Data(contentsOf: url) else { throw EngineError(.fileError, "The drawing cannot be opened.") }
        let reader = Reader(), parser = XMLParser(data: data)
        parser.delegate = reader
        guard parser.parse(), reader.isDrawing else { throw EngineError(.fileError, "This file is not an SVG drawing.") }
        name = url.deletingPathExtension().lastPathComponent
        let all = reader.boxes.reduce(CGRect.null) { $0.union($1) }
        guard !all.isEmpty else { throw EngineError(.unsupported, "There is nothing in this drawing that can be used.") }
        boxes = reader.boxes.map { CGRect(x: $0.minX - all.midX, y: all.midY - $0.maxY, width: $0.width, height: $0.height) }
        size = all.size
        warnings = reader.warnings
    }

    var description: [String: Any] {
        ["name": name, "width": size.width, "height": size.height, "warnings": warnings.map { ["kind": $0.kind, "count": $0.count, "text": $0.text] as [String: Any] }]
    }

    /// The front is at the height 1 and the back at 0.
    func shape(width: Double, height: Double) -> MockShape {
        boxes.reduce(into: MockShape()) { all, box in
            all.add(.box(box.applying(CGAffineTransform(scaleX: width / size.width, y: height / size.height))))
        }
    }

    private final class Reader: NSObject, XMLParserDelegate {
        var isDrawing = false, boxes: [CGRect] = [], warnings: [Warning] = []
        private var scale = 25.4 / 96, page = CGRect.null, hasPaths = false

        func parser(_ parser: XMLParser, didStartElement tag: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
            func number(_ key: String) -> Double { Double(attributes[key]?.trimmingCharacters(in: .letters.union(.whitespaces)) ?? "") ?? 0 }
            func add(_ x: Double, _ y: Double, _ width: Double, _ height: Double) {
                boxes.append(CGRect(x: x, y: y, width: width, height: height).applying(CGAffineTransform(scaleX: scale, y: scale)))
            }
            switch tag {
            case "svg" where !isDrawing:
                isDrawing = true
                let view = attributes["viewBox"]?.split(whereSeparator: { " ,".contains($0) }).compactMap { Double($0) } ?? []
                let unit = attributes["width"]?.hasSuffix("mm") == true ? 1 : 25.4 / 96
                if view.count == 4, view[2] > 0 { scale = number("width") > 0 ? number("width") * unit / view[2] : scale }
                page = view.count == 4 ? CGRect(x: view[0], y: view[1], width: view[2], height: view[3]) : CGRect(x: 0, y: 0, width: number("width"), height: number("height"))
            case "rect": add(number("x"), number("y"), number("width"), number("height"))
            case "circle": add(number("cx") - number("r"), number("cy") - number("r"), 2 * number("r"), 2 * number("r"))
            case "ellipse": add(number("cx") - number("rx"), number("cy") - number("ry"), 2 * number("rx"), 2 * number("ry"))
            case "path", "polygon", "polyline", "line": hasPaths = true
            case "text": warn(tag, "Text is left out. Convert it to paths in the program that made the drawing.")
            case "image": warn(tag, "Pictures are left out.")
            default: break
            }
        }

        func parserDidEndDocument(_ parser: XMLParser) {
            if boxes.isEmpty, hasPaths { boxes = [page.applying(CGAffineTransform(scaleX: scale, y: scale))] }
        }

        private func warn(_ kind: String, _ text: String) {
            if let index = warnings.firstIndex(where: { $0.kind == kind }) { warnings[index].count += 1 } else { warnings.append(Warning(kind: kind, text: text)) }
        }
    }
}

/// What a part of MockEngine was made of.
struct MockEmboss: Codable, Sendable, Equatable {
    /// JSON of `EmbossedPart.Font`.
    var text: EmbossText?, font: String?
    var drawing: MockDrawing?
    var width = 0.0, height = 0.0
    var depth: Double
    var followsSurface: Bool
    /// From the surface.
    var distance = 0.0

    /// A name a person may give.
    var name: String {
        let name = (text?.text ?? drawing?.name ?? "").map { $0.isNewline || $0 == "\t" ? " " : $0 }.filter { !"<>:/\\|?*\"".contains($0) }
        let trimmed = String(name).trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? (text == nil ? "SVG" : "Text") : trimmed
    }

    /// Needs the font, or another printed part.
    var dependsOnSurface: Bool { followsSurface || text?.perLetter == true }
}

/// The fonts and drawings that are open in MockEngine.
struct MockEmbossFiles {
    private var fonts: [FontID: (font: MockFont, file: String)] = [:]
    private var drawings: [DrawingID: MockDrawing] = [:]
    private var nextID: UInt64 = 1

    mutating func openFont(_ url: URL, number: Int) throws(EngineError) -> FontID {
        let id = FontID(rawValue: nextID)
        fonts[id] = (try MockFont(url, number: number), url.lastPathComponent)
        nextID += 1
        return id
    }

    mutating func add(_ drawing: MockDrawing) -> DrawingID {
        let id = DrawingID(rawValue: nextID)
        drawings[id] = drawing
        nextID += 1
        return id
    }

    mutating func close(_ font: FontID) { fonts[font] = nil }
    mutating func close(_ drawing: DrawingID) { drawings[drawing] = nil }

    private func opened(_ id: FontID) throws(EngineError) -> (font: MockFont, file: String) {
        guard let font = fonts[id] else { throw EngineError(.invalidArgument, "This font is not open.") }
        return font
    }

    private func opened(_ id: DrawingID) throws(EngineError) -> MockDrawing {
        guard let drawing = drawings[id] else { throw EngineError(.invalidArgument, "This drawing is not open.") }
        return drawing
    }

    func info(of font: FontID, for text: String) throws(EngineError) -> FontInfo {
        try ContractJSON.decode(FontInfo.self, from: ContractJSON.encode(opened(font).font.describe(for: text)), function: "sc_font_json")
    }

    func info(of drawing: DrawingID) throws(EngineError) -> DrawingInfo {
        try ContractJSON.decode(DrawingInfo.self, from: ContractJSON.encode(opened(drawing).description), function: "sc_drawing_json")
    }

    /// What to make, with its front at the height 1 and its back at 0.
    func make(_ wanted: Emboss) throws(EngineError) -> (emboss: MockEmboss, shape: MockShape) {
        func check(_ number: Double, _ range: ClosedRange<Double>, _ name: String) throws(EngineError) {
            guard range.contains(number) else { throw EngineError(.invalidArgument, "The \(name) is out of range.") }
        }
        try check(wanted.depth, 0.01...10000, "depth")
        var emboss = MockEmboss(depth: wanted.depth, followsSurface: wanted.followsSurface)
        switch wanted.shape {
        case .text(var text, let id):
            let (font, file) = try opened(id)
            try check(text.size, 0.1...1000, "size")
            try check(text.boldness, -500_000...500_000, "boldness")
            try check(text.slant, -100...100, "slant")
            try check(Double(text.letterGap), -20000...20000, "letter gap")
            try check(Double(text.lineGap), -20000...20000, "line gap")
            text.text = try MockFont.checked(text.text)
            (emboss.text, emboss.font) = (text, ContractJSON.encode(font.described(as: file)))
            return (emboss, try font.letters(of: text))
        case .drawing(let id, let width, let height):
            let drawing = try opened(id)
            try check(width, 0.01...10000, "width")
            try check(height, 0.01...10000, "height")
            (emboss.drawing, emboss.width, emboss.height) = (drawing, width, height)
            return (emboss, drawing.shape(width: width, height: height))
        }
    }
}

extension MockObject {
    /// An object of its own.
    init(id: ObjectID, embossed made: (emboss: MockEmboss, shape: MockShape), part: PartID, center: SIMD2<Double>) throws(EngineError) {
        guard !made.emboss.dependsOnSurface else { throw Self.noSurface }
        var part = MockPart(id: part, name: made.emboss.name, type: .part, positions: made.shape.positions, indices: made.shape.indices, emboss: made.emboss)
        part.positions = part.positions.map { [$0.x, $0.y, $0.z * made.emboss.depth] }
        self.init(id: id, name: part.name, parts: [part], center: center)
    }

    private static var noSurface: EngineError { EngineError(.validationError, "There is no other printed part whose surface this could follow.") }

    /// Adds or changes a text or a drawing, as sc_project_emboss(). Without `made` it only moves one.
    mutating func emboss(_ made: (emboss: MockEmboss, shape: MockShape)?, as id: PartID, type: ModelPart.PartType, at place: SurfacePlace?) throws(EngineError) {
        guard type != .supportBlocker, type != .supportEnforcer else { throw EngineError(.unsupported, "A text or a drawing cannot place supports.") }
        let index = parts.firstIndex { $0.id == id }, old = index.map { parts[$0] }
        if let old {
            guard let before = old.emboss, made == nil || (made!.emboss.text == nil) == (before.text == nil) else {
                throw EngineError(.invalidArgument, "A part can only be changed into what it is: a text or a drawing.")
            }
            guard type == .part || old.type != .part || parts.contains(where: { $0.type == .part && $0.id != id }) else {
                throw EngineError(.invalidArgument, "The type of the last printed part of an object cannot be changed.")
            }
            if made == nil, before.text != nil, before.dependsOnSurface, place != nil || (old.type == .part) != (type == .part) {
                throw EngineError(.unsupported, "This text has to be made again to fit the surface there. Choose its font first.")
            }
        } else if made == nil || place == nil {
            throw EngineError(.invalidArgument, "Something new needs a shape and a place.")
        }
        var emboss = made?.emboss ?? old!.emboss!
        if emboss.dependsOnSurface, !parts.contains(where: { $0.type == .part && $0.id != id }) {
            throw Self.noSurface
        }

        // All sizes are those on the plate, so a new shape has no scale. One that is kept has that of the object.
        var onPlate = old.map { matrix * $0.matrix } ?? matrix_identity_double4x4
        let scale = (0..<3).map { simd_length(onPlate[$0]) }, height = made == nil ? scale[2] : 1
        if let place {
            emboss.distance = emboss.followsSurface ? 0 : place.distance / height
            onPlate = try place.matrix(distance: emboss.distance * height)
            if made == nil { for column in 0..<3 { onPlate[column] *= scale[column] } }
        } else if made != nil {
            emboss.distance = emboss.followsSurface ? 0 : old!.emboss!.distance * scale[2]
            for column in 0..<3 { onPlate[column] /= scale[column] }
        }
        var shape = made?.shape ?? MockShape(positions: old!.positions, indices: old!.indices)
        let (front, back) = type == .part ? (emboss.depth - 0.015, -0.015) : (0.015, 0.015 - emboss.depth) // as in the desktop app
        if made == nil {
            let own = old!.matrix.inverse, (lo, hi) = MockObject.box(shape.positions.lazy.map { own.applied(to: $0) })
            shape.positions = shape.positions.map {
                var p = own.applied(to: $0)
                p.z = (p.z - lo.z) / (hi.z - lo.z)
                return p
            }
        }
        shape.positions = shape.positions.map { [$0.x, $0.y, back + $0.z * (front - back)] }

        var part = old ?? MockPart(id: id, name: emboss.name, type: type, shape: MockShape())
        part.type = type
        if let old, made != nil {
            if old.name == old.emboss!.name { part.name = emboss.name }
            if parts.count == 1, name == old.emboss!.name { name = emboss.name }
            part.hiddenPaint = [:]
            clearPainting(of: id)
        }
        (part.positions, part.indices, part.matrix, part.emboss) = (shape.positions, shape.indices, matrix_identity_double4x4, emboss)
        part.transform(matrix.inverse * onPlate)
        changeParts(parts.filter { $0.id != id } + [part])
    }

    private mutating func clearPainting(of id: PartID) {
        var first = 0
        for part in parts where part.type == .part {
            let triangles = first..<(first + part.indices.count / 3)
            if part.id == id { painted = painted.mapValues { $0.filter { !triangles.contains($0.key) } } }
            first = triangles.upperBound
        }
    }

    /// The document of sc_project_part_emboss_json().
    func describeEmboss(of id: PartID) throws(EngineError) -> [String: Any]? {
        guard let part = parts.first(where: { $0.id == id }) else { throw EngineError(.invalidArgument, "\"\(name)\" has no part with the ID \(id).") }
        guard let emboss = part.emboss else { return nil }
        let onPlate = matrix * part.matrix, axes = (0..<3).map { SIMD3(onPlate[$0].x, onPlate[$0].y, onPlate[$0].z) }, scale = axes.map(simd_length)
        let place = SurfacePlace(origin: SIMD3(onPlate[3].x, onPlate[3].y, onPlate[3].z), up: axes[1] / scale[1], normal: axes[2] / scale[2], distance: emboss.distance * scale[2])
        func list(_ v: SIMD3<Double>) -> [Double] { [v.x, v.y, v.z] }
        return [
            "text": emboss.text.map { text in
                ["text": text.text, "size": text.size * scale[1], "boldness": text.boldness, "slant": text.slant, "letterGap": text.letterGap, "lineGap": text.lineGap,
                 "align": text.alignment.rawValue, "anchor": text.anchor.rawValue, "perLetter": text.perLetter] as [String: Any]
            } ?? NSNull(),
            "font": try! emboss.font.map { try JSONSerialization.jsonObject(with: Data($0.utf8)) } ?? NSNull(), // written by `make`
            "drawing": emboss.drawing.map { ["name": $0.name, "width": emboss.width * scale[0], "height": emboss.height * scale[1]] as [String: Any] } ?? NSNull(),
            "depth": emboss.depth * scale[2], "followSurface": emboss.followsSurface,
            "place": ["point": list(place.point), "normal": list(place.normal), "angle": place.angle, "distance": place.distance] as [String: Any],
        ]
    }
}

private extension SurfacePlace {
    /// Where text is upright.
    static func axes(_ normal: SIMD3<Double>) -> (right: SIMD3<Double>, up: SIMD3<Double>) {
        let right = normalize(cross(abs(normal.z) > 0.9 ? [0, 1, 0] : [0, 0, 1], normal))
        return (right, cross(normal, right))
    }

    init(origin: SIMD3<Double>, up: SIMD3<Double>, normal: SIMD3<Double>, distance: Double) {
        let axes = Self.axes(normal)
        self.init(point: origin - normal * distance, normal: normal, angle: atan2(-dot(up, axes.right), dot(up, axes.up)) * 180 / .pi, distance: distance)
    }

    func matrix(distance: Double) throws(EngineError) -> simd_double4x4 {
        let numbers = (0..<3).flatMap { [point[$0], normal[$0]] } + [angle, self.distance]
        guard numbers.allSatisfy({ $0.isFinite }), length(normal) > 1e-9 else { throw EngineError(.invalidArgument, "This is not a place on a surface.") }
        // Another name than the property's: Xcode 26 takes the one in the closure above for this one.
        let out = normalize(normal), (right, up) = Self.axes(out), turn = angle * .pi / 180, origin = point + out * distance
        return simd_double4x4(SIMD4(right * cos(turn) + up * sin(turn), 0), SIMD4(up * cos(turn) - right * sin(turn), 0), SIMD4(out, 0), SIMD4(origin, 1))
    }
}

private extension MockShape {
    /// Between the heights 0 and 1.
    static func box(_ area: CGRect) -> MockShape {
        var box = PartShape.cube.mesh([area.width, area.height, 1], slab: .zero)
        box.positions = box.positions.map { $0 + [area.midX, area.midY, 0.5] }
        return box
    }
}

extension simd_double4x4 {
    /// Column by column.
    var numbers: [Double] { (0..<4).flatMap { column in (0..<4).map { self[column][$0] } } }

    init(numbers: [Double]) {
        self.init((0..<4).map { column in SIMD4(numbers[(4 * column)..<(4 * column + 4)]) })
    }
}

private extension Int {
    func clamped(to range: ClosedRange<Int>) -> Int { Swift.min(Swift.max(self, range.lowerBound), range.upperBound) }
}
