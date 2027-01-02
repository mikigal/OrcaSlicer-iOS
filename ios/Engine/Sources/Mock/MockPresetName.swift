import Foundation

/// Which names MockEngine takes for a person's own presets: the rules and texts of find_problem() in
/// ios/Core/src/user_presets.cpp, without the one about files.
enum MockPresetName {
    /// - Parameters:
    ///   - own: the name of the preset to save, when it is a person's own.
    ///   - system: the names of the system's presets of this kind.
    ///   - imported: whether the preset comes from a file. It can then have the short name of another one.
    static func problem(with name: String, own: String?, system: [String], imported: Bool = false) -> String? {
        if name.isEmpty { return "The name field is not allowed to be empty." }
        let symbols = "<>[]:/\\|?*\""
        if name.contains(where: symbols.contains) { return "Name is invalid; illegal characters: \(symbols)" }
        if name.contains(" (modified)") { return "Name is invalid; illegal suffix: (modified)" }
        if ["Default Setting", "Default Filament", "Default Printer"].contains(name) { return "Name is unavailable." }
        if system.contains(name) { return "Overwriting a system profile is not allowed." }
        if name == own { return nil }
        if name.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) {
            return "Name is invalid; control characters are not allowed."
        }
        if name.uppercased().wholeMatch(of: /(CON|PRN|AUX|NUL|COM[0-9]|LPT[0-9]) *(\..*)?/) != nil {
            return "The name is a reserved system name."
        }
        if name.utf8.count > 230 || name.utf16.count > 150 { return "The name is too long." }
        if name.hasPrefix(" ") { return "The name is not allowed to start with a space." }
        if name.hasSuffix(" ") { return "The name is not allowed to end with a space." }
        // The desktop app shows "Bambu PLA Basic" for "Bambu PLA Basic @BBL X1C".
        if !imported, system.contains(where: { $0.contains("@") && $0.prefix { $0 != "@" }.trimmingCharacters(in: .whitespaces) == name }) {
            return "The name cannot be the same as a preset alias name."
        }
        if [".json", ".ini"].contains(where: name.lowercased().hasSuffix) {
            return "The name is not allowed to end with \".json\" or \".ini\"."
        }
        return nil
    }
}
