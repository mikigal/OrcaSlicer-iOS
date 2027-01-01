import Observation

/// Values being edited. Until the engine can read and change presets (contract version 2), they start from upstream's
/// defaults and are not saved.
@Observable
final class SettingsDraft {
    private var changes: [String: String] = [:]

    func value(_ option: OptionDefinition) -> String {
        changes[option.key] ?? option.defaultValue ?? ""
    }

    func set(_ value: String, for option: OptionDefinition) {
        changes[option.key] = value == (option.defaultValue ?? "") ? nil : value
    }

    func isChanged(_ option: OptionDefinition) -> Bool {
        changes[option.key] != nil
    }

    func reset(_ option: OptionDefinition) {
        changes[option.key] = nil
    }
}
