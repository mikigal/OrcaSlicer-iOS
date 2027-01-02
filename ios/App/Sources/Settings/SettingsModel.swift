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
        /// The preset it was shown for. A change that arrives after another one was selected is dropped.
        var preset: String?
    }

    struct Refusal: Equatable {
        /// What was typed. The engine keeps the old value.
        let text: String
        let message: String
    }

    private(set) var definitions: [String: SettingDefinition] = [:]
    /// The selected presets. For filaments the one in `filamentSlot`.
    private(set) var presets: [PresetKind: PresetSettings] = [:]
    /// Of every filament slot. Slots with the same preset share their changes.
    private(set) var filaments: [PresetSettings] = []
    private(set) var filamentSlot = 0
    private(set) var refusals: [Field: Refusal] = [:]
    /// What the current values mean for settings, by key. Only settings that are not as usual have one.
    private var rules: [PresetKind: [String: [SettingRule]]] = [:]
    /// Shown until the engine has answered, so that switches do not jump back.
    private var pending: [Field: String] = [:]
    /// Called after the engine has taken a change.
    var changed: (PresetKind) -> Void = { _ in }
    private let engine: any SlicerEngine
    private var queue: Task<Void, Never>?
    /// Only for the process: the settings of one model, which follow those of the process until they are changed, or of a part of
    /// it, which follow those of the model.
    private let object: (id: ObjectID, part: PartID?, project: ProjectID)?
    var isOfObject: Bool { object != nil }
    private var kinds: [PresetKind] { isOfObject ? [.process] : PresetKind.allCases }

    init(engine: any SlicerEngine, object: ObjectID? = nil, part: PartID? = nil, in project: ProjectID? = nil) {
        self.engine = engine
        self.object = object.flatMap { id in project.map { (id, part, $0) } }
    }

    /// Reads everything again. Call it after another preset is selected.
    func load() async throws {
        if definitions.isEmpty {
            definitions = Dictionary(uniqueKeysWithValues: try await engine.settingDefinitions().map { ($0.key, $0) })
        }
        for kind in kinds { try await read(kind) }
        refusals = [:]
        await readRules()
    }

    private func read(_ kind: PresetKind) async throws {
        if let object {
            presets[.process] = PresetSettings(try await engine.settings(of: object.id, part: object.part, in: object.project), preset: "\(object.id)")
            return
        }
        guard kind == .filament else {
            presets[kind] = try await engine.settings(kind, slot: 0)
            return
        }
        var all: [PresetSettings] = []
        for slot in try await engine.selection().filaments.indices { all.append(try await engine.settings(.filament, slot: slot)) }
        filaments = all
        showFilament(min(filamentSlot, max(0, all.count - 1)))
    }

    /// Chooses the filament whose settings are shown and changed.
    func showFilament(_ slot: Int) {
        guard filaments.indices.contains(slot) else { return }
        filamentSlot = slot
        presets[.filament] = filaments[slot]
        rules[.filament] = [:]
        Task { await readRules() }
    }

    // MARK: Rules

    /// A change can matter for the settings of the other presets too.
    private func readRules() async {
        for kind in kinds {
            let slot = slot(kind)
            // Without rules every setting can be changed, as the engine allows it anyway.
            let list = (object == nil ? try? await engine.settingRules(kind, slot: slot) : try? await engine.settingRules(of: object!.id, part: object!.part, in: object!.project)) ?? []
            if slot == self.slot(kind) { rules[kind] = Dictionary(grouping: list, by: \.key) }
        }
    }

    /// For one value of a list, or for the setting as a whole.
    func rule(_ key: String, in kind: PresetKind, index: Int? = nil) -> SettingRule? {
        let list = rules[kind]?[key] ?? []
        return list.first { $0.index != nil && $0.index == index } ?? list.first { $0.index == nil }
    }

    /// Settings that one model cannot have for itself.
    var missing: Set<String> { isOfObject ? Set(definitions.keys).subtracting(presets[.process].map { Array($0.values.keys) } ?? []) : [] }

    /// Settings that do not fit the others now.
    func hidden(in kind: PresetKind) -> Set<String> {
        Set((rules[kind] ?? [:]).compactMap { key, list in list.contains { $0.index == nil && !$0.isVisible } ? key : nil })
    }

    private func slot(_ kind: PresetKind) -> Int { kind == .filament ? filamentSlot : 0 }

    /// All changed settings of the selected presets.
    var changeCount: Int {
        let shared = Dictionary(filaments.map { ($0.preset, $0.changed.count) }, uniquingKeysWith: { a, _ in a })
        return (presets[.printer]?.changed.count ?? 0) + (presets[.process]?.changed.count ?? 0) + shared.values.reduce(0, +)
    }

    /// Whether changes may get lost when another preset is selected here, or a filament slot is removed. Each printer keeps its
    /// own, see `Workspace.printers`.
    func losesChanges(_ kind: PresetKind, slot: Int) -> Bool {
        switch kind {
        case .printer: return false
        case .process: return presets[.process]?.changed.isEmpty == false
        case .filament:
            guard filaments.indices.contains(slot), !filaments[slot].changed.isEmpty else { return false }
            return !filaments.indices.contains { $0 != slot && filaments[$0].preset == filaments[slot].preset }
        }
    }

    // MARK: Values

    /// The items of a list, or the one value. Empty when the preset stores none.
    func items(_ definition: SettingDefinition, in kind: PresetKind) -> [String] {
        let stored = presets[kind]?.values[definition.key]?.texts ?? []
        return stored.enumerated().map { pending[field(definition.key, in: kind, index: $0)] ?? $1 }
    }

    func field(_ key: String, in kind: PresetKind, index: Int = 0) -> Field {
        Field(kind: kind, key: key, index: index, preset: presets[kind]?.preset)
    }

    /// nil when the preset has no value there, which can change while a row is still on the screen.
    func value(_ field: Field) -> String? {
        guard let definition = definitions[field.key] else { return nil }
        let items = items(definition, in: field.kind)
        return items.indices.contains(field.index) ? items[field.index] : nil
    }

    private func isCurrent(_ field: Field) -> Bool { field.preset == nil || field.preset == presets[field.kind]?.preset }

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
            guard variants.indices.contains(i) else { return String(localized: "Value \(i + 1)") }
            let extruders = Set(variants.compactMap(\.extruder)).count
            let name = Self.distinctNames(variants.map(\.name))[i].translated
            return extruders > 1 ? String(localized: "Extruder \((variants[i].extruder ?? 0) + 1), \(name)") : name
        }
        switch definition.scope {
        case .variant: return variantName(index)
        case .variantMode:
            let mode = index % 2 == 0 ? String(localized: "Normal") : String(localized: "Silent")
            return variants.count > 1 ? "\(variantName(index / 2)), \(mode)" : mode
        case .extruder: return String(localized: "Extruder \(index + 1)")
        case .filament, .other, nil: return String(localized: "Value \(index + 1)")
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
        guard let definition = definitions[field.key], isCurrent(field) else { return }
        let text = definition.normalized(text)
        refusals[field] = nil
        pending[field] = text
        await enqueue { [self] in
            defer { if pending[field] == text { pending[field] = nil } }
            // Read now, not when the change was made: an earlier change may have altered the same list.
            guard isCurrent(field), var items = presets[field.kind]?.values[field.key]?.texts, items.indices.contains(field.index),
                  items[field.index] != text else { return }
            items[field.index] = text
            if isOfObject, definition.scope == .variant {
                // Only this value is the model's own. The others go on following the process.
                let other = (presets[field.kind]?.changed[field.key] ?? presets[field.kind]?.values[field.key])?.texts ?? []
                for i in items.indices where i != field.index && other.indices.contains(i) && items[i] == other[i] { items[i] = "nil" }
            }
            await send(definition, items, field)
        }
    }

    /// Replaces a list whose length can change.
    func replace(_ definition: SettingDefinition, in kind: PresetKind, with items: [String]) async {
        let field = field(definition.key, in: kind)
        refusals[field] = nil
        await enqueue { [self] in if isCurrent(field) { await send(definition, items, field) } }
    }

    /// Goes back to the preset's value, for all settings of the preset when `definition` is nil.
    /// - Parameter slot: of a filament; nil is the one that is shown.
    func reset(_ definition: SettingDefinition?, in kind: PresetKind, slot: Int? = nil) async {
        refusals = refusals.filter { $0.key.kind != kind || (definition != nil && $0.key.key != definition?.key) }
        await enqueue { [self] in
            if let object {
                try? await engine.resetSetting(definition?.key, of: object.id, part: object.part, in: object.project)
            } else {
                try? await engine.resetSetting(definition?.key, in: kind, slot: slot ?? self.slot(kind))
            }
            try? await read(kind)
            await readRules()
            changed(kind)
        }
    }

    private func send(_ definition: SettingDefinition, _ items: [String], _ field: Field) async {
        do {
            let value: SettingValue = definition.isList ? .list(items) : .text(items.first ?? "")
            if let object {
                try await engine.changeSetting(field.key, to: value, of: object.id, part: object.part, in: object.project)
            } else {
                try await engine.changeSetting(field.key, to: value, in: field.kind, slot: slot(field.kind))
            }
            // The engine may write the value differently: "20" becomes "20%".
            try? await read(field.kind)
            await readRules()
            changed(field.kind)
        } catch {
            let text = items.indices.contains(field.index) ? items[field.index] : ""
            refusals[field] = Refusal(text: text, message: error.message.translated)
        }
    }

    /// Waits until the engine has all changes.
    func finishChanges() async {
        while let task = queue {
            await task.value
            if queue == task { queue = nil }
        }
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
    var title: String { englishTitle.translated }

    var englishTitle: String {
        if let label, !label.isEmpty { return label }
        if let fullLabel, !fullLabel.isEmpty { return fullLabel }
        return key
    }

    var isNumber: Bool { [.int, .float, .percent, .floatOrPercent].contains(type) }

    /// What the engine can read. Keyboards offer a decimal comma in many regions, and turn the quotes and dashes of G-code
    /// into typographic ones. Notes keep what was typed.
    func normalized(_ text: String) -> String {
        if isNumber { return text.replacing(",", with: ".").trimmingCharacters(in: .whitespaces) }
        guard type == .string, !key.hasSuffix("notes") else { return text }
        return [("\u{201C}", "\""), ("\u{201D}", "\""), ("\u{201E}", "\""), ("\u{2018}", "'"), ("\u{2019}", "'"), ("\u{2014}", "--")]
            .reduce(text) { $0.replacing($1.0, with: $1.1) }
    }

    /// Typed on a number pad. That has no minus and no percent sign.
    var usesNumberPad: Bool {
        guard let min, min >= 0 else { return false }
        return [.int, .float, .percent].contains(type)
    }

    /// Percentages come with their sign, which then is not repeated as the unit.
    func unit(for value: String) -> String? {
        guard let unit, !unit.isEmpty, !value.hasSuffix("%") else { return nil }
        return unit.translated
    }

    /// What can be chosen now, with names: a rule can leave fewer of them.
    func choices(_ rule: SettingRule?) -> [(value: String, label: String)] {
        guard let values = rule?.values else { return values.map { ($0, label(forValue: $0)) } }
        let labels = rule?.valueLabels ?? []
        return values.enumerated().map { ($1, labels.indices.contains($0) ? labels[$0].translated : label(forValue: $1)) }
    }

    func label(forValue value: String) -> String {
        guard let index = values.firstIndex(of: value) else { return value }
        return valueLabels.indices.contains(index) ? valueLabels[index].translated : value
    }

    /// A value as a person reads it.
    func display(_ value: String) -> String {
        if value == "nil" { return String(localized: "Not set") }
        if type == .bool { return value == "1" ? String(localized: "On") : String(localized: "Off") }
        return [label(forValue: value), unit(for: value)].compactMap(\.self).joined(separator: " ")
    }
}

extension SettingDefinition.Mode {
    var title: String {
        switch self {
        case .simple: String(localized: "Simple")
        case .advanced: String(localized: "Advanced")
        case .expert: String(localized: "Expert")
        case .develop: String(localized: "Developer")
        }
    }

    /// For the corner, where a long word leaves too little room for the title of the page.
    var shortTitle: String {
        switch self {
        case .simple: title
        case .advanced: String(localized: "Advanced (short)", defaultValue: "Advanced", comment: "Settings mode, 10 letters at most")
        case .expert: String(localized: "Expert (short)", defaultValue: "Expert", comment: "Settings mode, 10 letters at most")
        case .develop: String(localized: "Developer (short)", defaultValue: "Developer", comment: "Settings mode, 10 letters at most")
        }
    }
}
