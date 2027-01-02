import Foundation

/// What MockEngine reads and writes as files with presets. A .json is like the ones of the real engine, so each can read those of
/// the other. In place of an archive the mock writes a list of them, which other apps cannot read.
enum MockPresetFile {
    typealias Settings = [String: SettingValue]

    static let archives = ["zip", "orca_printer", "orca_filament", "orca_bundle"]

    /// What is never in a file, as in the core.
    static let scripts: Set = ["post_process", "slicing_pipeline_plugin", "print_plugin_config_overrides", "filament_plugin_config_overrides",
                               "printer_plugin_config_overrides"]
    static let platePictures: Set = ["bed_custom_model", "bed_custom_texture"]
    static let connection: Set = ["print_host", "print_host_webui", "printhost_apikey", "printhost_cafile", "printhost_user",
                                  "printhost_password", "printhost_port", "flashforge_serial_number"]
    /// What is no setting.
    static let header: Set = ["version", "name", "url", "type", "from", "setting_id", "filament_id", "description", "instantiation",
                              "is_custom_defined", "renamed_from", "inherits"]

    private static let title = Data("Written by MockEngine, not an archive.\n".utf8)

    static func idKey(_ kind: PresetKind) -> String {
        switch kind {
        case .printer: "printer_settings_id"
        case .filament: "filament_settings_id"
        case .process: "print_settings_id"
        }
    }

    static func write(_ presets: [Settings], to url: URL) throws(EngineError) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        do {
            let data = isArchive(url) ? title + (try encoder.encode(presets)) : try encoder.encode(presets[0])
            try data.write(to: url, options: .atomic)
        } catch {
            throw EngineError(.fileError, "The file could not be written. There may not be enough space.")
        }
    }

    static func isArchive(_ url: URL) -> Bool { archives.contains(url.pathExtension.lowercased()) }

    static func read(_ url: URL) throws(EngineError) -> [Settings] {
        guard let data = try? Data(contentsOf: url) else {
            throw EngineError(.fileError, "The file does not exist: \(url.path(percentEncoded: false))")
        }
        guard isArchive(url) || url.pathExtension.lowercased() == "json" else { throw EngineError(.unsupported, "This is not a file with presets.") }
        let damaged = EngineError(.fileError, "This file is damaged."), nothing = EngineError(.unsupported, "There are no presets in this file.")
        if isArchive(url) {
            guard data.starts(with: title), let presets = try? JSONDecoder().decode([Settings].self, from: data.dropFirst(title.count)) else {
                throw damaged
            }
            return presets
        }
        guard (try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)) != nil else { throw damaged }
        guard let preset = try? JSONDecoder().decode(Settings.self, from: data),
              PresetKind.allCases.contains(where: { preset[idKey($0)] != nil }) else { throw nothing }
        return [preset]
    }
}
