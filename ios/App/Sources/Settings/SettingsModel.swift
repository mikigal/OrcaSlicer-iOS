import Observation
import SlicerEngine

/// The settings of the selected presets, and the changes a person makes to them. The engine owns the values: it checks
/// each change, and the next slice uses it.
@Observable
final class SettingsModel {
    /// One editable value: a setting, or one item of a list.
    struct Field: Hashable {
        let kind: PresetKind
        let key: String
        let index: Int
    }

    struct Refusal: Equatable {
        /// What was typed. The engine keeps the old value.
        let text: String
        let message: String
    }

    private(set) var definitions: [String: SettingDefinition] = [:]
    private(set) var presets: [PresetKind: PresetSettings] = [:]
    private(set) var refusals: [Field: Refusal] = [:]
    /// Shown until the engine has answered, so that switches do not jump back.
    private var pending: [Field: String] = [:]
    /// Called after the engine has taken a change.
    var changed: () -> Void = {}
    private let engine: any SlicerEngine
    private var queue: Task<Void, Never>?

    init(engine: any SlicerEngine) {
        self.engine = engine
    }

    /// Reads everything again. Call it after another preset is selected.
    func load() async throws {
        if definitions.isEmpty {
            definitions = Dictionary(uniqueKeysWithValues: try await engine.settingDefinitions().map { ($0.key, $0) })
        }
        for kind in PresetKind.allCases { presets[kind] = try await engine.settings(kind, slot: 0) }
        refusals = [:]
    }

    // MARK: Values

    /// The items of a list, or the one value. Empty when the preset stores none.
    func items(_ definition: SettingDefinition, in kind: PresetKind) -> [String] {
        let stored = presets[kind]?.values[definition.key]?.texts ?? []
        return stored.enumerated().map { pending[Field(kind: kind, key: definition.key, index: $0)] ?? $1 }
    }

    func isChanged(_ definition: SettingDefinition, in kind: PresetKind) -> Bool {
        presets[kind]?.changed[definition.key] != nil
    }

    /// The value stored in the preset, which a reset brings back.
    func original(_ definition: SettingDefinition, in kind: PresetKind) -> [String] {
        (presets[kind]?.changed[definition.key] ?? presets[kind]?.values[definition.key])?.texts ?? []
    }

    /// What a filament uses where it overrides nothing: the same setting of the printer or the process.
    func inherited(_ field: Field) -> String? {
        guard field.key.hasPrefix("filament_") else { return nil }
        let key = String(field.key.dropFirst("filament_".count))
        for kind in [PresetKind.printer, .process] {
            if let items = presets[kind]?.values[key]?.texts, !items.isEmpty {
                return items.indices.contains(field.index) ? items[field.index] : items[0]
            }
        }
        return nil
    }

    /// Names the items of a list, for example the nozzles an extruder can have.
    func itemName(_ definition: SettingDefinition, in kind: PresetKind, index: Int) -> String {
        let variants = presets[kind]?.variants ?? []
        func variantName(_ i: Int) -> String {
            guard variants.indices.contains(i) else { return "Value \(i + 1)" }
            let extruders = Set(variants.compactMap(\.extruder)).count
            let name = Self.distinctNames(variants.map(\.name))[i]
            return extruders > 1 ? "Extruder \((variants[i].extruder ?? 0) + 1), \(name)" : name
        }
        switch definition.scope {
        case .variant: return variantName(index)
        case .variantMode: return "\(variants.count > 1 ? variantName(index / 2) + ", " : "")\(index % 2 == 0 ? "Normal" : "Silent")"
        case .extruder: return "Extruder \(index + 1)"
        case .filament, .other, nil: return "Value \(index + 1)"
        }
    }

    /// Leaves out the first words when all names share them: "Direct Drive Standard" and "Direct Drive High Flow" become
    /// "Standard" and "High Flow".
    static func distinctNames(_ names: [String]) -> [String] {
        let words = names.map { $0.split(separator: " ") }
        guard names.count > 1, let shortest = words.map(\.count).min() else { return names }
        let shared = (0..<max(0, shortest - 1)).prefix { i in Set(words.map { $0[i] }).count == 1 }.count
        return words.map { $0.dropFirst(shared).joined(separator: " ") }
    }

    // MARK: Changes

    func change(_ field: Field, to text: String) async {
        guard let definition = definitions[field.key] else { return }
        let text = definition.normalized(text)
        refusals[field] = nil
        pending[field] = text
        await enqueue { [self] in
            defer { if pending[field] == text { pending[field] = nil } }
            // Read now, not when the change was made: an earlier change may have altered the same list.
            guard var items = presets[field.kind]?.values[field.key]?.texts, items.indices.contains(field.index),
                  items[field.index] != text else { return }
            items[field.index] = text
            await send(definition, items, field)
        }
    }

    /// Replaces a list whose length can change.
    func replace(_ definition: SettingDefinition, in kind: PresetKind, with items: [String]) async {
        let field = Field(kind: kind, key: definition.key, index: 0)
        refusals[field] = nil
        await enqueue { [self] in await send(definition, items, field) }
    }

    /// Goes back to the preset's value, for all settings of the preset when `definition` is nil.
    func reset(_ definition: SettingDefinition?, in kind: PresetKind) async {
        refusals = refusals.filter { $0.key.kind != kind || (definition != nil && $0.key.key != definition?.key) }
        await enqueue { [self] in
            try? await engine.resetSetting(definition?.key, in: kind, slot: 0)
            await reload(kind)
            changed()
        }
    }

    private func send(_ definition: SettingDefinition, _ items: [String], _ field: Field) async {
        do {
            try await engine.changeSetting(field.key, to: definition.isList ? .list(items) : .text(items.first ?? ""), in: field.kind, slot: 0)
            // The engine may write the value differently: "20" becomes "20%".
            await reload(field.kind)
            changed()
        } catch {
            let text = items.indices.contains(field.index) ? items[field.index] : ""
            refusals[field] = Refusal(text: text, message: error.message)
        }
    }

    private func reload(_ kind: PresetKind) async {
        if let settings = try? await engine.settings(kind, slot: 0) { presets[kind] = settings }
    }

    /// Runs changes one after another.
    private func enqueue(_ work: @escaping () async -> Void) async {
        let previous = queue
        let task = Task {
            await previous?.value
            await work()
        }
        queue = task
        await task.value
    }
}

extension SettingDefinition {
    /// Label for a line of its own.
    var title: String {
        if let label, !label.isEmpty { return label }
        if let fullLabel, !fullLabel.isEmpty { return fullLabel }
        return key
    }

    var isNumber: Bool { [.int, .float, .percent, .floatOrPercent].contains(type) }

    /// Keyboards offer a decimal comma in many regions; the engine always uses a point.
    func normalized(_ text: String) -> String {
        isNumber ? text.replacing(",", with: ".").trimmingCharacters(in: .whitespaces) : text
    }

    /// Typed on a number pad. That has no minus and no percent sign.
    var usesNumberPad: Bool {
        guard let min, min >= 0 else { return false }
        return [.int, .float, .percent].contains(type)
    }

    /// Percentages come with their sign, which then is not repeated as the unit.
    func unit(for value: String) -> String? {
        guard let unit, !unit.isEmpty, !value.hasSuffix("%") else { return nil }
        return unit
    }

    func label(forValue value: String) -> String {
        guard let index = values.firstIndex(of: value) else { return value }
        return valueLabels.indices.contains(index) ? valueLabels[index] : value
    }

    /// A value as a person reads it.
    func display(_ value: String) -> String {
        if value == "nil" { return "Not set" }
        if type == .bool { return value == "1" ? "On" : "Off" }
        return [label(forValue: value), unit(for: value)].compactMap(\.self).joined(separator: " ")
    }
}

extension SettingDefinition.Mode {
    var title: String {
        switch self {
        case .simple: "Simple"
        case .advanced: "Advanced"
        case .expert: "Expert"
        case .develop: "Developer"
        }
    }
}
