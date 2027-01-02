import Foundation
import SlicerEngine

/// Which pages, groups and lines the settings have. ios/scripts/app/extract_settings.py writes layout.json from
/// upstream's desktop pages; what each setting is comes from the engine. All texts are in English, see `EngineTexts`.
struct SettingsLayout: Decodable {
    let presets: [SettingsSection]

    static let bundled = Result {
        guard let url = Bundle.main.url(forResource: "Settings", withExtension: nil)?.appending(path: "layout.json") else {
            throw CocoaError(.fileNoSuchFile)
        }
        return try JSONDecoder().decode(SettingsLayout.self, from: Data(contentsOf: url))
    }

    func page(id: String) -> SettingsPage? {
        presets.lazy.flatMap(\.pages).first { $0.id == id }
    }
}

struct SettingsSection: Decodable, Identifiable {
    enum Kind: String, Decodable {
        case process, filament, printer
    }

    let kind: Kind
    let pages: [SettingsPage]
    var id: String { kind.rawValue }

    var title: String {
        switch kind {
        case .process: String(localized: "Process")
        case .filament: String(localized: "Filament")
        case .printer: String(localized: "Printer")
        }
    }

    /// Whole sentences: inside of one, the title would need another form in many languages.
    func resetTitle(changes: Int) -> String {
        switch kind {
        case .process: String(localized: "Reset \(changes) Changes in Process")
        case .filament: String(localized: "Reset \(changes) Changes in Filament")
        case .printer: String(localized: "Reset \(changes) Changes in Printer")
        }
    }

    func saveTitle(changes: Int) -> String {
        switch kind {
        case .process: String(localized: "Save \(changes) Changes in Process…")
        case .filament: String(localized: "Save \(changes) Changes in Filament…")
        case .printer: String(localized: "Save \(changes) Changes in Printer…")
        }
    }

    var resetTitle: String {
        switch kind {
        case .process: String(localized: "Reset Process")
        case .filament: String(localized: "Reset Filament")
        case .printer: String(localized: "Reset Printer")
        }
    }

    var preset: PresetKind {
        switch kind {
        case .process: .process
        case .filament: .filament
        case .printer: .printer
        }
    }
}

struct SettingsPage: Decodable, Identifiable {
    let id: String
    let title: String
    let groups: [SettingsGroup]
}

struct SettingsGroup: Decodable {
    let title: String?
    let lines: [SettingsLine]

    /// The group with only the lines that show something in this mode; nil when nothing is left.
    func filtered(_ mode: SettingDefinition.Mode, _ definitions: [String: SettingDefinition], without hidden: Set<String> = []) -> SettingsGroup? {
        let visible = lines.compactMap { line -> SettingsLine? in
            let options = line.options.filter { (definitions[$0.key]?.mode ?? .develop) <= mode && !hidden.contains($0.key) }
            return options.isEmpty ? nil : SettingsLine(label: line.label, options: options)
        }
        return visible.isEmpty ? nil : SettingsGroup(title: title, lines: visible)
    }
}

/// One line of the desktop's page. Most have one option and no label of their own.
struct SettingsLine: Decodable {
    let label: String?
    let options: [OptionReference]
}

struct OptionReference: Decodable {
    let key: String
    /// Replaces the setting's own label on this line.
    let label: String?
    /// Edited as G-code or another multi-line text.
    let code: Bool?
}
