import Foundation

/// The name and the settings of a plate for MockEngine, and what happens at its layers. Follows the rules of sc_project_setting_set() for a plate.
struct MockPlate: Codable, Sendable, Equatable {
    var name = ""
    var changes: [String: SettingValue] = [:]
    /// How many slots the orders have.
    var filaments = 0
    /// What is tested with it.
    var calibration: CalibrationInfo?
    /// Sorted by height.
    var layerActions: [LayerAction] = []

    private static let orders = [PlateSetting.firstLayerOrder.rawValue, PlateSetting.otherLayersOrder.rawValue]

    static func check(key: String) throws(EngineError) {
        guard PlateSetting(rawValue: key) != nil else {
            throw EngineError(.invalidArgument, "A plate has no setting \"\(key)\".", settingKey: key)
        }
    }

    static func check(name: String) throws(EngineError) {
        guard !name.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }) else {
            throw EngineError(.validationError, "The name of a plate cannot have line breaks or other control characters.")
        }
        guard name.unicodeScalars.count <= 250 else {
            throw EngineError(.validationError, "The name of a plate can have at most 250 characters.")
        }
    }

    /// Without a type that the printer does not have.
    func used(on plate: BuildPlate) -> [String: SettingValue] {
        changes.filter { key, value in key != PlateSetting.plateType.rawValue || plate.types.contains { value == .text($0.id) } }
    }

    mutating func set(_ key: String, to value: SettingValue, settings: MockSettings, plate: BuildPlate, filaments: Int) throws(EngineError) {
        try Self.check(key: key)
        func refuse(_ reason: String) -> EngineError { EngineError(.validationError, reason, settingKey: key) }
        if Self.orders.contains(key) {
            guard case .list(let texts) = value else {
                throw EngineError(.invalidArgument, "The setting \"\(key)\" needs an array of texts.", settingKey: key)
            }
            let isFirst = key == PlateSetting.firstLayerOrder.rawValue
            let orders = isFirst ? [FilamentOrder(layers: 2...2, slots: texts.map { (Int($0) ?? 0) - 1 })] : value.filamentOrders(filaments: filaments)
            guard texts.isEmpty || orders?.allSatisfy({ order in
                order.layers.lowerBound >= 2 && order.layers.upperBound <= FilamentOrder.top && order.slots.sorted() == Array(0..<filaments)
            }) == true else { throw refuse("\(isFirst ? "First layer" : "Other layers") filament sequence: name each of the \(filaments) filaments once.") }
            changes[key] = texts.isEmpty ? nil : .list(texts.compactMap { Int($0) }.map(String.init))
            self.filaments = filaments
        } else if key == PlateSetting.plateType.rawValue {
            guard case .text(let type) = value else {
                throw EngineError(.invalidArgument, "The setting \"\(key)\" needs a text.", settingKey: key)
            }
            guard plate.types.contains(where: { $0.id == type }) else { throw refuse("This printer has no plate type \"\(type)\" to choose.") }
            changes[key] = value
        } else {
            changes[key] = try settings.read(key, value, .process, count: 0)
        }
    }

    /// After a slot was removed.
    mutating func forgetFilament(_ slot: Int) {
        changeOrders { slots in slots.filter { $0 != slot }.map { $0 > slot ? $0 - 1 : $0 } }
        if slot < filaments { filaments -= 1 }
        layerActions = layerActions.compactMap { action in
            guard let old = action.filament, old >= slot else { return action }
            return old == slot ? nil : LayerAction(height: action.height, type: action.type, filament: old - 1, text: action.text)
        }
    }

    /// After slots were added, or replaced by those of a file.
    mutating func fit(_ count: Int) {
        changeOrders { slots in
            let left = slots.filter { $0 < count }
            return left + (0..<count).filter { !left.contains($0) }
        }
        filaments = count
        layerActions.removeAll { $0.filament ?? 0 >= max(count, 1) }
    }

    private mutating func changeOrders(_ change: ([Int]) -> [Int]) {
        for key in Self.orders {
            guard let value = changes[key] else { continue }
            if key == PlateSetting.firstLayerOrder.rawValue {
                changes[key] = .list(change(value.texts.map { (Int($0) ?? 1) - 1 }).map { String($0 + 1) })
            } else if let orders = value.filamentOrders(filaments: filaments) {
                changes[key] = SettingValue(orders.map { FilamentOrder(layers: $0.layers, slots: change($0.slots)) })
            }
        }
    }
}

extension MockObject {
    /// Nothing in the copy has an ID of the old one.
    func copy(newID: () -> UInt64) -> MockObject {
        var copy = self
        copy.id = newID()
        for index in copy.parts.indices { copy.parts[index].id = newID() }
        for index in copy.layerRanges.indices { copy.layerRanges[index].id = newID() }
        return copy
    }

    var allIDs: Set<UInt64> { Set([id] + parts.map(\.id)) }
}
