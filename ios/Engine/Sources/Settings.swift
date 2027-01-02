import Foundation

// Settings of the presets, as in the section "Settings" of slicer_core.h.

/// The value of a setting, in the text the engine writes to preset files: "0.2", "1" for true, "15%", "gyroid".
public enum SettingValue: Codable, Sendable, Hashable {
    case text(String)
    /// For a definition with `isList`. An item can be "nil" when `isNullable`.
    case list([String])

    /// The items of a list, or the one text.
    public var texts: [String] {
        switch self {
        case .text(let text): [text]
        case .list(let items): items
        }
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let text = try? c.decode(String.self) {
            self = .text(text)
        } else {
            self = .list(try c.decode([String].self))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .text(let text): try c.encode(text)
        case .list(let items): try c.encode(items)
        }
    }
}

/// `sc_setting_definitions_json`
public struct SettingDefinition: Decodable, Sendable, Equatable, Identifiable {
    public enum ValueType: String, Decodable, Sendable {
        case bool, int, float, percent, floatOrPercent, string, `enum`, point, points
    }

    /// Each mode shows the settings of the ones before it too.
    public enum Mode: String, Decodable, Sendable, CaseIterable, Comparable {
        case simple, advanced, expert, develop

        public static func < (a: Mode, b: Mode) -> Bool {
            allCases.firstIndex(of: a)! < allCases.firstIndex(of: b)!
        }
    }

    /// What each value of a list belongs to. Such a list keeps its length.
    public enum Scope: String, Decodable, Sendable {
        /// An entry of `PresetSettings.variants`.
        case variant
        /// The same, with two values for each entry: for normal and for silent mode.
        case variantMode
        case extruder
        /// The filament, so there is one value.
        case filament
        /// Something the tooltip explains.
        case other
    }

    public let key: String
    /// The kinds of preset that have this setting.
    public let presets: [PresetKind]
    public let type: ValueType
    public let isList: Bool
    public let scope: Scope?
    public let mode: Mode
    public let defaultValue: SettingValue
    public let label: String?
    public let fullLabel: String?
    public let tooltip: String?
    public let category: String?
    public let unit: String?
    public let min: Double?
    public let max: Double?
    /// The choices of an enum. For other types these are suggestions.
    public let values: [String]
    /// One for each of `values`.
    public let valueLabels: [String]
    /// Items can be "nil". The filament then leaves the setting of the same name without "filament_" as it is.
    public let isNullable: Bool
    public let isMultiline: Bool
    public let isColor: Bool

    public var id: String { key }

    enum CodingKeys: String, CodingKey {
        case key, presets, type, mode, label, fullLabel, tooltip, category, unit, min, max, values, valueLabels
        case isList = "list", scope = "per", defaultValue = "default"
        case isNullable = "nullable", isMultiline = "multiline", isColor = "color"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = try c.decode(String.self, forKey: .key)
        presets = try c.decode([String].self, forKey: .presets).map { name in
            guard let kind = PresetKind(contractName: name) else {
                throw DecodingError.dataCorruptedError(forKey: .presets, in: c, debugDescription: "Unknown kind \(name)")
            }
            return kind
        }
        type = try c.decode(ValueType.self, forKey: .type)
        isList = try c.decode(Bool.self, forKey: .isList)
        scope = try c.decodeIfPresent(Scope.self, forKey: .scope)
        mode = try c.decode(Mode.self, forKey: .mode)
        defaultValue = try c.decode(SettingValue.self, forKey: .defaultValue)
        label = try c.decodeIfPresent(String.self, forKey: .label)
        fullLabel = try c.decodeIfPresent(String.self, forKey: .fullLabel)
        tooltip = try c.decodeIfPresent(String.self, forKey: .tooltip)
        category = try c.decodeIfPresent(String.self, forKey: .category)
        unit = try c.decodeIfPresent(String.self, forKey: .unit)
        min = try c.decodeIfPresent(Double.self, forKey: .min)
        max = try c.decodeIfPresent(Double.self, forKey: .max)
        values = try c.decodeIfPresent([String].self, forKey: .values) ?? []
        valueLabels = try c.decodeIfPresent([String].self, forKey: .valueLabels) ?? []
        isNullable = try c.decodeIfPresent(Bool.self, forKey: .isNullable) ?? false
        isMultiline = try c.decodeIfPresent(Bool.self, forKey: .isMultiline) ?? false
        isColor = try c.decodeIfPresent(Bool.self, forKey: .isColor) ?? false
    }
}

/// `sc_settings_json`
public struct PresetSettings: Decodable, Sendable, Equatable {
    /// An extruder with one of the nozzles it can have.
    public struct Variant: Decodable, Sendable, Equatable {
        /// Starts at 0. Missing for filaments.
        public let extruder: Int?
        /// For example "Direct Drive Standard".
        public let name: String
    }

    /// The name of the preset.
    public let preset: String
    /// Every setting of the preset with its current value.
    public let values: [String: SettingValue]
    /// The changed settings with the values stored in the preset.
    public let changed: [String: SettingValue]
    /// What the values of a list with the scope `variant` belong to.
    public let variants: [Variant]
}

extension PresetSettings {
    /// Settings of an object look like those of the process it follows.
    public init(_ settings: ObjectSettings, preset: String) {
        self.preset = preset
        values = settings.values
        changed = settings.changed
        variants = settings.variants
    }
}

/// `sc_project_settings_json`: the settings an object or part can have for itself.
public struct ObjectSettings: Decodable, Sendable, Equatable {
    /// Each with the value the object or part is printed with.
    public let values: [String: SettingValue]
    /// Its own settings, with the values it would have without them: those of the process, or for a part those of its object.
    public let changed: [String: SettingValue]
    /// What the values of a list with the scope `variant` belong to.
    public let variants: [PresetSettings.Variant]
}

/// `sc_setting_rules_json`: what the other values mean for a setting. Without a rule it is enabled and visible, and has its usual
/// name and choices.
public struct SettingRule: Decodable, Sendable, Equatable {
    public let key: String
    /// The value of a list this rule is for. Nil for the setting as a whole.
    public let index: Int?
    /// False when the setting has no effect now. The desktop app greys it out.
    public let isEnabled: Bool
    /// False when the setting does not fit the others now. The desktop app leaves it out.
    public let isVisible: Bool
    /// Why, in English as in upstream's translation files. Nil when the desktop app does not say either.
    public let reason: String?
    /// Replaces the name of the setting.
    public let label: String?
    /// The choices that are left of an enum, or nil for all. The current value can be another one.
    public let values: [String]?
    /// One for each of `values`.
    public let valueLabels: [String]?

    enum CodingKeys: String, CodingKey {
        case key, index, reason, label, values, valueLabels
        case isEnabled = "enabled", isVisible = "visible"
    }
}

extension PresetKind {
    /// The name in the contract's JSON documents.
    var contractName: String {
        switch self {
        case .printer: "printer"
        case .filament: "filament"
        case .process: "process"
        }
    }

    init?(contractName: String) {
        guard let kind = Self.allCases.first(where: { $0.contractName == contractName }) else { return nil }
        self = kind
    }
}
