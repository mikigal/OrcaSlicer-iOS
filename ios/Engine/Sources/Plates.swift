import Foundation

/// The keys of the settings a plate can have for itself, see `SlicerEngine.plateSettings`.
public enum PlateSetting: String, CaseIterable, Sendable {
    /// `PlateType.ID`: the type of plate instead of the selected one.
    case plateType = "curr_bed_type"
    /// All objects layer by layer, or one object after the other.
    case printSequence = "print_sequence"
    case spiralMode = "spiral_mode"
    case skirtStartAngle = "skirt_start_angle"
    /// The numbers of all filaments, which are the slots + 1, in the order the first layer is printed. Empty to let the engine choose.
    case firstLayerOrder = "first_layer_print_sequence"
    /// The same for ranges of the other layers, see `FilamentOrder`.
    case otherLayersOrder = "other_layers_print_sequence"
}

/// The order of the filaments in a range of layers: an item of `PlateSetting.otherLayersOrder`.
public struct FilamentOrder: Sendable, Equatable {
    /// The last layer of a range that goes up to the top.
    public static let top = Int(Int32.max) - 1

    /// The first layer of the print is 1 and has an order of its own, so a range starts at 2 or higher. Where ranges overlap, the
    /// later one counts.
    public var layers: ClosedRange<Int>
    /// All filament slots.
    public var slots: [Int]

    public init(layers: ClosedRange<Int>, slots: [Int]) {
        self.layers = layers
        self.slots = slots
    }
}

/// What happens at one layer of a plate: an item of `SlicerEngine.layerActions(of:)`.
public struct LayerAction: Sendable, Equatable, Codable {
    public enum ActionType: String, Sendable, Codable {
        /// The printer waits for a person. `text` is a note, or nil.
        case pause
        /// The print goes on with the slot `filament`. For plates that are printed with one filament otherwise.
        case filament
        /// `text` is G-code, which the printer gets as it is. Show it when the file comes from someone else.
        case gcode
        /// The "template_custom_gcode" of the printer.
        case template
        /// From a newer core.
        case other

        public init(from decoder: any Decoder) throws {
            self = try Self(rawValue: decoder.singleValueContainer().decode(String.self)) ?? .other
        }
    }

    /// The top of the layer in mm. It happens before that layer is printed.
    public let height: Double
    public let type: ActionType
    public let filament: Int?
    public let text: String?

    public init(height: Double, type: ActionType, filament: Int? = nil, text: String? = nil) {
        self.height = height
        self.type = type
        self.filament = filament
        self.text = text
    }
}

extension SettingValue {
    /// The value of `PlateSetting.otherLayersOrder`.
    public init(_ orders: [FilamentOrder]) {
        var numbers: [Int] = []
        for order in orders {
            numbers += [order.layers.lowerBound, order.layers.upperBound]
            numbers += order.slots.map { $0 + 1 }
        }
        self = .list(numbers.map { String($0) })
    }

    /// The ranges in this value. `filaments` is the number of slots. Nil when the value is not one of `PlateSetting.otherLayersOrder`.
    public func filamentOrders(filaments: Int) -> [FilamentOrder]? {
        let numbers = texts.compactMap { Int($0) }, length = filaments + 2
        guard filaments > 0, numbers.count == texts.count, numbers.count.isMultiple(of: length) else { return nil }
        var orders: [FilamentOrder] = []
        for start in stride(from: 0, to: numbers.count, by: length) {
            guard numbers[start] <= numbers[start + 1] else { return nil }
            orders.append(FilamentOrder(layers: numbers[start]...numbers[start + 1], slots: numbers[(start + 2)..<(start + length)].map { $0 - 1 }))
        }
        return orders
    }
}

/// `PlatePictureSource` for files with several plates. Also gets the project to draw. All of `PlatePicture.objects` are in it.
public typealias ProjectPictureSource = @Sendable (ProjectID, PlatePicture) -> [UInt8]?
