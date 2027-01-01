import Foundation

/// The generated settings data: which pages, groups and lines exist (layout.json) and what each option is
/// (definitions.json). ios/scripts/app/extract_settings.py writes both from upstream's sources.
struct SettingsCatalog {
    let sections: [SettingsSection]
    let definitions: [String: OptionDefinition]

    static let bundled = Result { try SettingsCatalog(bundle: .main) }

    init(bundle: Bundle) throws {
        struct Layout: Decodable { let presets: [SettingsSection] }
        func read<T: Decodable>(_ type: T.Type, _ file: String) throws -> T {
            guard let url = bundle.url(forResource: "Settings", withExtension: nil)?.appending(path: file) else {
                throw CocoaError(.fileNoSuchFile)
            }
            return try JSONDecoder().decode(type, from: Data(contentsOf: url))
        }
        sections = try read(Layout.self, "layout.json").presets
        let list = try read([OptionDefinition].self, "definitions.json")
        definitions = Dictionary(uniqueKeysWithValues: list.map { ($0.key, $0) })
    }

    func page(id: String) -> SettingsPage? {
        sections.lazy.flatMap(\.pages).first { $0.id == id }
    }
}

struct SettingsSection: Decodable, Identifiable {
    enum Kind: String, Decodable {
        case process, filament, printer

        var title: String {
            switch self {
            case .process: "Process"
            case .filament: "Filament"
            case .printer: "Printer"
            }
        }
    }

    let kind: Kind
    let pages: [SettingsPage]
    var id: String { kind.rawValue }
}

struct SettingsPage: Decodable, Identifiable, Hashable {
    let id: String
    let title: String
    let groups: [SettingsGroup]

    static func == (a: SettingsPage, b: SettingsPage) -> Bool { a.id == b.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

struct SettingsGroup: Decodable {
    let title: String?
    let lines: [SettingsLine]

    /// The group with only the lines that show something in this mode; nil when nothing is left.
    func filtered(_ mode: SettingsMode, _ definitions: [String: OptionDefinition]) -> SettingsGroup? {
        let visible = lines.compactMap { line -> SettingsLine? in
            let options = line.options.filter { (definitions[$0.key]?.mode ?? .develop) <= mode }
            return options.isEmpty ? nil : SettingsLine(label: line.label, tooltip: line.tooltip, options: options)
        }
        return visible.isEmpty ? nil : SettingsGroup(title: title, lines: visible)
    }
}

/// One line of the desktop's page. Most have one option and no label of their own.
struct SettingsLine: Decodable {
    let label: String?
    let tooltip: String?
    let options: [OptionReference]
}

struct OptionReference: Decodable {
    let key: String
    /// Replaces the option's own label on this line.
    let label: String?
    /// Edited as G-code or another multi-line text.
    let code: Bool?
}

/// Which settings are shown. Raw values are upstream's names.
enum SettingsMode: String, Decodable, CaseIterable, Comparable {
    case simple, advanced, expert, develop

    var title: String {
        switch self {
        case .simple: "Simple"
        case .advanced: "Advanced"
        case .expert: "Expert"
        case .develop: "Developer"
        }
    }

    static func < (a: SettingsMode, b: SettingsMode) -> Bool {
        allCases.firstIndex(of: a)! < allCases.firstIndex(of: b)!
    }
}

/// Upstream's `ConfigOptionDef`.
struct OptionDefinition: Decodable {
    enum ValueType: String, Decodable {
        case bool, int, float, percent, floatOrPercent, string, `enum`, point, point3, points
    }

    let key: String
    let type: ValueType
    /// One value for each extruder, filament or similar.
    let list: Bool
    let mode: SettingsMode
    let values: [String]
    let valueLabels: [String]
    let label: String?
    let fullLabel: String?
    let tooltip: String?
    let unit: String?
    let min: Double?
    let max: Double?
    /// As text, the way upstream writes it into a preset. nil when the extractor could not read it.
    let defaultValue: String?
    let nullable: Bool?
    let multiline: Bool?

    enum CodingKeys: String, CodingKey {
        case key, type, list, mode, values, valueLabels, label, fullLabel, tooltip, unit, min, max, nullable, multiline
        case defaultValue = "default"
    }

    /// Label for a line of its own.
    var title: String {
        if let label, !label.isEmpty { return label }
        if let fullLabel, !fullLabel.isEmpty { return fullLabel }
        return key
    }

    func label(forValue value: String) -> String {
        guard let index = values.firstIndex(of: value) else { return value }
        return valueLabels.indices.contains(index) ? valueLabels[index] : value
    }

    private var isNumber: Bool { [.int, .float, .percent, .floatOrPercent].contains(type) }

    /// Keyboards offer a decimal comma in many regions; presets always use a point. In lists the comma separates.
    func normalized(_ text: String) -> String {
        isNumber && !list ? text.replacing(",", with: ".") : text
    }

    /// Typed on a number pad. That has no minus, percent or list separator.
    var usesNumberPad: Bool {
        guard !list, let min, min >= 0 else { return false }
        return [.int, .float, .percent].contains(type)
    }

    /// A short field is enough.
    var isShort: Bool { isNumber }

    /// Why `text` is not a value for this option, or nil when it is one.
    func problem(with text: String) -> String? {
        let parts = list ? text.split(separator: ",", omittingEmptySubsequences: false).map(String.init) : [text]
        return parts.lazy.compactMap { self.problem(withSingle: $0.trimmingCharacters(in: .whitespaces)) }.first
    }

    private func problem(withSingle text: String) -> String? {
        var number = text
        switch type {
        case .bool, .string, .enum, .point, .point3, .points: return nil
        case .int:
            guard Int(text) != nil else { return "Enter a whole number." }
        case .floatOrPercent:
            if number.hasSuffix("%") { number.removeLast() }
            guard Double(number) != nil else { return "Enter a number or a percentage." }
        case .float, .percent:
            guard Double(text) != nil else { return "Enter a number." }
        }
        guard !text.hasSuffix("%"), let value = Double(number) else { return nil }
        if let min, value < min { return "The smallest value is \(min.formatted())." }
        if let max, value > max { return "The largest value is \(max.formatted())." }
        return nil
    }
}
