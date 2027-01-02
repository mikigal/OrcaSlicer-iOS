import CSlicerCore
import simd

/// `sc_text`: words to put on an object. Begins with the values of the desktop app. Units of the font are `FontInfo.unitsPerEm` to the `size`.
///
/// Each character has its own letter. They are not joined or put together, as Arabic needs it, and lines go from left to right. Give composed
/// characters, as `precomposedStringWithCanonicalMapping` makes them, because an accent of its own does not find its letter.
public struct EmbossText: Codable, Sendable, Equatable {
    public enum Alignment: Int, Sendable, CaseIterable, Codable { case left, center, right }
    /// What is at the height of the point where a text is placed: the top of the first line, the middle, or what the letters of the last line
    /// stand on. The tail of a "y" is below.
    public enum Anchor: Int, Sendable, CaseIterable, Codable { case top, middle, bottom }

    /// In lines, at most 1000 characters.
    public var text: String
    /// 0.1 to 1000. The height of a line in millimetres, which is more than that of a letter.
    public var size = 10.0
    /// -500000 to 500000. Moves the edges of letters out by 1 / `FontInfo.unitsPerEm` mm each.
    public var boldness = 0.0
    /// -100 to 100. 0.2 looks like italics.
    public var slant = 0.0
    /// More room between letters, -20000 to 20000 units of the font.
    public var letterGap = 0
    /// More room between lines, -20000 to 20000 units of the font.
    public var lineGap = 0
    /// Of the lines, and which side of the text is at the point where it is placed.
    public var alignment = Alignment.center
    public var anchor = Anchor.middle
    /// Turns each letter to the surface below it, so that a text goes around a bend.
    public var perLetter = false

    private enum CodingKeys: String, CodingKey { case text, size, boldness, slant, letterGap, lineGap, alignment = "align", anchor, perLetter }

    public init(_ text: String) { self.text = text }
}

/// `sc_emboss`: what to make, a text or a drawing.
public struct Emboss: Sendable, Equatable {
    public enum Shape: Sendable, Equatable {
        case text(EmbossText, FontID)
        /// The size in millimetres, each 0.01 to 10000. Multiply both of `DrawingInfo` by the same number to keep the drawing in shape.
        case drawing(DrawingID, width: Double, height: Double)
    }

    public var shape: Shape
    /// 0.01 to 10000. The desktop app begins with 1 for a text and 10 for a drawing.
    public var depth: Double
    /// Bends the front like the surface, and takes `depth` from there.
    public var followsSurface: Bool

    public init(_ shape: Shape, depth: Double, followsSurface: Bool = false) {
        self.shape = shape
        self.depth = depth
        self.followsSurface = followsSurface
    }
}

/// `sc_surface_place`: a place on the surface of an object, as a ray from the eye hits it.
public struct SurfacePlace: Decodable, Sendable, Equatable {
    /// On the plate.
    public var point: SIMD3<Double>
    /// Points out of the object, with any length but 0.
    public var normal: SIMD3<Double>
    /// In degrees, counterclockwise for someone who looks at the surface. Without it text stands upright, or has its top at the back on a surface
    /// that is nearly level.
    public var angle: Double
    /// In millimetres from the surface, outwards. Not used when the shape follows the surface.
    public var distance: Double

    public init(point: SIMD3<Double>, normal: SIMD3<Double>, angle: Double = 0, distance: Double = 0) {
        self.point = point
        self.normal = normal
        self.angle = angle
        self.distance = distance
    }
}

/// `sc_emboss_target`: where a text or a drawing goes.
public enum EmbossTarget: Sendable, Equatable {
    /// An object of its own, in the middle of the plate.
    case newObject
    /// `type` is `.part`, which is raised, `.negative`, which is cut in, or `.modifier`.
    case newPart(of: ObjectID, as: ModelPart.PartType, at: SurfacePlace)
    /// A text or a drawing that is there. Another type also moves it into or out of the surface. It stays where it is when `at` is nil.
    case part(PartID, of: ObjectID, as: ModelPart.PartType, at: SurfacePlace?)
}

/// What a font is, and what it lacks for a text.
public struct FontInfo: Decodable, Sendable, Equatable {
    public struct Name: Decodable, Sendable, Equatable {
        public let family: String
        /// For example "Bold Italic".
        public let style: String
    }

    public let family: String
    public let style: String
    /// 100 to 900, with 400 as normal.
    public let weight: Int
    public let italic: Bool
    /// Can have any weight, but only the one its file begins with is used.
    public let variable: Bool
    public let unitsPerEm: Int
    /// All fonts in the file, by their number.
    public let fonts: [Name]
    /// The characters the font does not have. They are left out of a text, so tell the user.
    public let missing: [String]
}

/// What an SVG file has that can be used.
public struct DrawingInfo: Decodable, Sendable, Equatable {
    /// What looks different from the picture.
    public struct Warning: Decodable, Sendable, Equatable {
        /// Left out: "text", "image", "reference" (copies of other shapes), "hidden", "thin" (lines of less than 0.001 mm). Printed in full:
        /// "gradient", "opacity", "clip". And "style" (a style sheet, which is not read), "open" (an open shape with a filling), "crossing" (lines
        /// that cannot be cleaned up).
        public let kind: String
        /// How often it is there.
        public let count: Int
        /// A sentence for the user.
        public let text: String
    }

    public let name: String
    /// In millimetres, with 96 pixels in an inch.
    public let width: Double
    public let height: Double
    public let warnings: [Warning]
}

/// What a part was made of, for editing it. All sizes are those on the plate, also when the object is scaled.
public struct EmbossedPart: Sendable, Equatable {
    /// The project only knows the name of a font. Find it on the device, or ask the user for another one, which changes the shape.
    public struct Font: Decodable, Sendable, Equatable {
        public let family: String
        public let weight: Int
        public let italic: Bool
        /// The name of its file and its number there. Nil when the text comes from the desktop app.
        public let file: String?
        public let number: Int?
    }

    public enum Shape: Sendable, Equatable {
        case text(EmbossText, Font)
        /// `SlicerEngine.openDrawing(of:of:in:)` opens it again.
        case drawing(name: String, width: Double, height: Double)
    }

    public let shape: Shape
    public let depth: Double
    public let followsSurface: Bool
    public let place: SurfacePlace
}

/// Names an open font.
public struct FontID: Hashable, Sendable {
    public let rawValue: UInt64
    public init(rawValue: UInt64) { self.rawValue = rawValue }
}

/// Names an open drawing.
public struct DrawingID: Hashable, Sendable {
    public let rawValue: UInt64
    public init(rawValue: UInt64) { self.rawValue = rawValue }
}

// MARK: From and to the contract

extension EmbossedPart: Decodable {
    private enum CodingKeys: CodingKey { case text, font, drawing, depth, followSurface, place }

    private struct Drawing: Decodable {
        let name: String
        let width: Double
        let height: Double
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let text = try c.decode(EmbossText?.self, forKey: .text) {
            shape = .text(text, try c.decode(Font.self, forKey: .font))
        } else {
            let drawing = try c.decode(Drawing.self, forKey: .drawing)
            shape = .drawing(name: drawing.name, width: drawing.width, height: drawing.height)
        }
        depth = try c.decode(Double.self, forKey: .depth)
        followsSurface = try c.decode(Bool.self, forKey: .followSurface)
        place = try c.decode(SurfacePlace.self, forKey: .place)
    }
}

extension EmbossText {
    /// Without the character 0, which would cut the text off on its way to the core.
    func checkedWords() throws(EngineError) -> String {
        guard !text.utf8.contains(0) else { throw EngineError(.validationError, "The text has characters that cannot be used.") }
        return text
    }
}

extension EmbossTarget {
    /// The object and part are 0 when they are new.
    var ids: (object: ObjectID, part: PartID, type: ModelPart.PartType, place: SurfacePlace?) {
        switch self {
        case .newObject: (0, 0, .part, nil)
        case .newPart(let object, let type, let place): (object, 0, type, place)
        case .part(let part, let object, let type, let place): (object, part, type, place)
        }
    }
}
