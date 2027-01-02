import Foundation

/// JSON documents for MockEngine's presets, as the core returned them to ios/scripts/core/record_fixture.py.
struct MockRecording: Decodable {
    struct PrinterPlate: Decodable {
        let printer: String
        let plate: BuildPlate
    }

    /// The keys of `ObjectSettings`.
    struct ObjectKeys: Decodable {
        let object: Set<String>
        let part: Set<String>
    }

    let definitions: [SettingDefinition]
    let objectKeys: ObjectKeys
    let plates: [PrinterPlate]
    let printer: [PresetSettings]
    let filament: [PresetSettings]
    let process: [PresetSettings]

    private static let bundled = Result {
        guard let url = MockFixtures.url("mock-settings.json") else { throw CocoaError(.fileNoSuchFile) }
        return try JSONDecoder().decode(MockRecording.self, from: Data(contentsOf: url))
    }

    static func load() throws(EngineError) -> MockRecording {
        do {
            return try bundled.get()
        } catch {
            throw EngineError(.presetError, "The mock settings are missing or damaged: \(error)")
        }
    }
}

/// The settings of MockEngine's presets and the changes made to them. Follows the rules of sc_setting_set().
struct MockSettings {
    private struct PresetID: Hashable {
        let kind: PresetKind
        let name: String
    }

    let definitions: [SettingDefinition]
    let objectKeys: MockRecording.ObjectKeys
    private var stored: [PresetID: PresetSettings]
    private var changes: [PresetID: [String: SettingValue]] = [:]

    init(_ recording: MockRecording) {
        definitions = recording.definitions
        objectKeys = recording.objectKeys
        let all = [(PresetKind.printer, recording.printer), (.filament, recording.filament), (.process, recording.process)]
        stored = Dictionary(uniqueKeysWithValues: all.flatMap { kind, presets in
            presets.map { (PresetID(kind: kind, name: $0.preset), $0) }
        })
    }

    func settings(_ kind: PresetKind, _ name: String) throws(EngineError) -> PresetSettings {
        let id = PresetID(kind: kind, name: name)
        guard let preset = stored[id] else {
            throw EngineError(.presetError, "The mock has no settings for \(name).")
        }
        let changes = changes[id] ?? [:]
        return PresetSettings(preset: name, values: preset.values.merging(changes) { $1 },
                              changed: preset.values.filter { changes[$0.key] != nil }, variants: preset.variants)
    }

    mutating func set(_ key: String, to value: SettingValue, _ kind: PresetKind, _ name: String) throws(EngineError) {
        _ = try definition(key, kind)
        guard let old = try settings(kind, name).values[key] else {
            throw EngineError(.invalidArgument, "\(name) has no setting \(key).", settingKey: key)
        }
        let new = try read(key, value, kind, count: old.texts.count)
        let id = PresetID(kind: kind, name: name)
        changes[id, default: [:]][key] = new == stored[id]?.values[key] ? nil : new
    }

    /// The value in the form the core writes. `count` is the length of lists that keep theirs.
    func read(_ key: String, _ value: SettingValue, _ kind: PresetKind, count: Int, allowsNil: Bool = false) throws(EngineError) -> SettingValue {
        let definition = try definition(key, kind)
        switch value {
        case .text(let text) where !definition.isList:
            return .text(try Self.read(text, definition))
        case .list(let items) where definition.isList:
            var texts: [String] = []
            for item in items { texts.append(allowsNil && item == "nil" ? item : try Self.read(item, definition)) }
            guard definition.scope == nil || texts.count == count else {
                throw EngineError(.invalidArgument, "The setting \(key) needs \(count) values.", settingKey: key)
            }
            return .list(texts)
        default:
            throw EngineError(.invalidArgument, "The setting \(key) needs \(definition.isList ? "a list" : "a text").", settingKey: key)
        }
    }

    /// Resets all settings when `key` is nil.
    mutating func reset(_ key: String?, _ kind: PresetKind, _ name: String) throws(EngineError) {
        let id = PresetID(kind: kind, name: name)
        if let key {
            _ = try definition(key, kind)
            changes[id]?[key] = nil
        } else {
            changes[id] = nil
        }
    }

    /// Puts the changes of a preset into another one, which can be new, or into the preset itself.
    mutating func save(_ kind: PresetKind, _ name: String, as newName: String) throws(EngineError) {
        let current = try settings(kind, name)
        for name in [name, newName] { changes[PresetID(kind: kind, name: name)] = nil }
        stored[PresetID(kind: kind, name: newName)] = PresetSettings(preset: newName, values: current.values, changed: [:],
                                                                     variants: current.variants)
    }

    /// Puts a preset from a file, which is based on `parent`, in the place of one with the same name. Changes are kept as they look.
    mutating func store(_ values: [String: SettingValue], from parent: String, _ kind: PresetKind, _ name: String) {
        let id = PresetID(kind: kind, name: name), old = stored[id]?.values.merging(changes[id] ?? [:]) { $1 }
        stored[id] = PresetSettings(preset: name, values: values, changed: [:],
                                    variants: stored[PresetID(kind: kind, name: parent)]?.variants ?? [])
        if let old { changes[id] = old.filter { $0.value != values[$0.key] } }
    }

    mutating func delete(_ kind: PresetKind, _ name: String) {
        stored[PresetID(kind: kind, name: name)] = nil
        changes[PresetID(kind: kind, name: name)] = nil
    }

    /// The settings without the changes.
    func stored(_ kind: PresetKind, _ name: String) throws(EngineError) -> PresetSettings {
        var stored = self
        try stored.reset(nil, kind, name)
        return try stored.settings(kind, name)
    }

    /// What a preset with its changes has different from `base` as it is stored. That can be the preset itself.
    /// With the settings of a calibration in place of the preset's.
    func differences(_ kind: PresetKind, _ name: String, from base: String, with test: [String: SettingValue] = [:]) throws(EngineError) -> [String: SettingValue] {
        let base = stored[PresetID(kind: kind, name: base)]?.values ?? [:]
        return try settings(kind, name).values.merging(test) { $1 }.filter { $0.value != base[$0.key] }
    }

    /// The same without its changes.
    func storedDifferences(_ kind: PresetKind, _ name: String, from base: String) throws(EngineError) -> [String: SettingValue] {
        var stored = self
        try stored.reset(nil, kind, name)
        return try stored.differences(kind, name, from: base)
    }

    /// Changes a preset so that it has these differences from `base`.
    mutating func apply(_ differences: [String: SettingValue], from base: String, _ kind: PresetKind, _ name: String) {
        let id = PresetID(kind: kind, name: name), own = stored[id]?.values ?? [:]
        let wanted = (stored[PresetID(kind: kind, name: base)]?.values ?? own).merging(differences) { $1 }
        changes[id] = wanted.filter { $0.value != own[$0.key] }
    }

    /// Presets lose their changes when they are no longer selected.
    mutating func keepChanges(of selection: [PresetKind: [String]]) {
        changes = changes.filter { selection[$0.key.kind]?.contains($0.key.name) == true }
    }

    private func definition(_ key: String, _ kind: PresetKind) throws(EngineError) -> SettingDefinition {
        guard let definition = definitions.first(where: { $0.key == key && $0.presets.contains(kind) }) else {
            throw EngineError(.invalidArgument, "There is no \(kind.contractName) setting \(key).", settingKey: key)
        }
        return definition
    }

    /// The text in the form the core writes, so "0.20" becomes "0.2".
    private static func read(_ text: String, _ definition: SettingDefinition) throws(EngineError) -> String {
        func refuse(_ reason: String) -> EngineError {
            EngineError(.validationError, "\(definition.fullLabel ?? definition.label ?? definition.key): \(reason)",
                        settingKey: definition.key)
        }
        if definition.isNullable, text == "nil" { return text }

        switch definition.type {
        case .int, .float, .percent, .floatOrPercent:
            let isPercent = text.hasSuffix("%") && (definition.type == .percent || definition.type == .floatOrPercent)
            let digits = isPercent ? String(text.dropLast()) : text
            let isNumber = definition.type == .int ? digits.wholeMatch(of: /[+-]?[0-9]+/) != nil
                : digits.wholeMatch(of: /[+-]?([0-9]+\.?[0-9]*|\.[0-9]+)/) != nil
            guard isNumber, let number = Double(digits) else { throw refuse("\"\(text)\" is not a number.") }
            guard number >= definition.min ?? -.infinity, number <= definition.max ?? .infinity,
                  definition.type != .int || Int32(exactly: number) != nil else {
                throw refuse("\(text) is out of range.")
            }
            let written = Int(exactly: number).map(String.init) ?? String(number)
            return isPercent || definition.type == .percent ? written + "%" : written
        case .bool:
            guard text == "0" || text == "1" else { throw refuse("\"\(text)\" is neither 0 nor 1.") }
        case .enum:
            guard definition.values.contains(text) else { throw refuse("there is no choice \"\(text)\".") }
        case .point, .points:
            let separator: Character = definition.isList ? "x" : ","
            let points = definition.type == .points ? text.split(separator: ",", omittingEmptySubsequences: false) : [text[...]]
            guard points.allSatisfy({ point in
                let numbers = point.split(separator: separator, omittingEmptySubsequences: false)
                return numbers.count == 2 && numbers.allSatisfy { $0.wholeMatch(of: /[+-]?[0-9]+(\.[0-9]*)?/) != nil }
            }) else { throw refuse("\"\(text)\" is not a point.") }
        case .string: break
        }
        return text
    }
}
