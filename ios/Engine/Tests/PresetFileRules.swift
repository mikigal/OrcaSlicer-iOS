import Foundation
import Testing
@testable import SlicerEngine

/// What the contract promises about files with a person's own presets, for MockEngine and the real core. Needs an engine with the
/// X1 Carbon and its usual presets selected, without changes and without own presets, and leaves it that way.
func checkPresetFileRules(_ engine: any SlicerEngine) async throws {
    struct Everything: Equatable {
        let selection: PresetSelection, plate: BuildPlate, settings: [PresetSettings], presets: [[String]]
    }
    func everything() async throws -> Everything {
        let selection = try await engine.selection()
        var settings = [try await engine.settings(.printer, slot: 0), try await engine.settings(.process, slot: 0)], presets: [[String]] = []
        for slot in selection.filaments.indices { settings.append(try await engine.settings(.filament, slot: slot)) }
        for kind in PresetKind.allCases { presets.append(try await engine.presets(kind).map(\.name).sorted()) }
        return try await Everything(selection: selection, plate: engine.plate(), settings: settings, presets: presets)
    }
    func refuses(_ kind: EngineError.Kind, at location: SourceLocation = #_sourceLocation, _ call: () async throws -> Void) async throws {
        let before = try await everything()
        do {
            try await call()
            Issue.record("Nothing was refused.", sourceLocation: location)
        } catch {
            let error = error as? EngineError
            #expect(error?.kind == kind && error?.message.isEmpty == false, sourceLocation: location)
        }
        #expect(try await everything() == before, sourceLocation: location)
    }
    let x1c = "Bambu Lab X1 Carbon 0.4 nozzle", standard = "0.20mm Standard @BBL X1C", pla = "Bambu PLA Basic @BBL X1C"
    let strong = "Zażółć 5% & 'strong'"
    let folder = URL.temporaryDirectory.appending(path: "PresetFiles-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    /// A preset as someone else could have made it.
    func file(_ name: String, _ settings: [String: Any]) throws -> URL {
        let url = folder.appending(path: name)
        let header: [String: Any] = ["version": "2.5.5.0", "from": "User", "inherits": standard, "print_settings_id": ""]
        try JSONSerialization.data(withJSONObject: header.merging(settings) { $1 }).write(to: url)
        return url
    }
    let original = try await everything()

    // One of each kind
    try await engine.changeSetting("wall_loops", to: .text("5"), in: .process, slot: 0)
    try await engine.changeSetting("outer_wall_speed", to: .list(["100", "120"]), in: .process, slot: 0)
    try await engine.savePreset(.process, slot: 0, as: strong, replacing: false)
    try await engine.changeSetting("filament_cost", to: .list(["77"]), in: .filament, slot: 0)
    try await engine.savePreset(.filament, slot: 0, as: "My PLA", replacing: false)
    try await engine.changeSetting("printable_height", to: .text("200"), in: .printer, slot: 0)
    try await engine.changeSetting("machine_end_gcode", to: .text("M84\n; \"end\""), in: .printer, slot: 0)
    try await engine.savePreset(.printer, slot: 0, as: "Low", replacing: false)
    let saved = try await everything()
    try await engine.changeSetting("wall_loops", to: .text("9"), in: .process, slot: 0) // not in the files

    let all = PresetNames(printers: ["Low"], filaments: ["My PLA"], processes: [strong])
    let complete = folder.appending(path: "Low & co.orca_printer")
    #expect(try await engine.exportPresets(PresetNames(printers: ["Low"]), to: complete) == all) // with what fits it
    #expect(try await engine.exportPresets(PresetNames(printers: ["Low"], filaments: []), to: folder.appending(path: "b.orca_printer")).filaments == [])
    try await engine.exportPresets(all, to: folder.appending(path: "c.zip"))
    try await engine.exportPresets(all, to: folder.appending(path: "d.orca_bundle"))
    try await engine.exportPresets(PresetNames(filaments: ["My PLA"]), to: folder.appending(path: "e.orca_filament"))
    try await engine.exportPresets(PresetNames(processes: [strong]), to: folder.appending(path: "f.json"))

    // What a kind of file cannot hold
    for (names, name, kind) in [(PresetNames(), "x.zip", EngineError.Kind.invalidArgument), (all, "x.3mf", .invalidArgument), (all, "x.json", .invalidArgument),
                                (all, "x.orca_filament", .invalidArgument), (PresetNames(filaments: ["My PLA"]), "x.orca_printer", .invalidArgument),
                                (PresetNames(processes: [standard]), "x.zip", .presetError), (PresetNames(processes: ["Low"]), "x.zip", .presetError)] {
        try await refuses(kind) { try await engine.exportPresets(names, to: folder.appending(path: name)) }
        #expect(!FileManager.default.fileExists(atPath: folder.appending(path: name).path(percentEncoded: false)))
    }

    // Nothing that is here is replaced without asking.
    let changed = try await everything()
    for preset in try await engine.importPresets(complete, replacing: PresetNames()) {
        #expect(preset.exists && !preset.imported && preset.problem == nil)
    }
    #expect(try await everything() == changed)

    // Away and back again
    try await engine.deletePreset(.printer, name: "Low")
    try await engine.deletePreset(.filament, name: "My PLA")
    try await engine.deletePreset(.process, name: strong)
    try await engine.changeSetting("top_shell_layers", to: .text("8"), in: .process, slot: 0)
    let without = try await everything()
    for name in ["Low & co.orca_printer", "c.zip", "d.orca_bundle"] {
        let url = folder.appending(path: name), presets = try await engine.presetsInFile(url)
        #expect(presets.map(\.name) == ["Low", "My PLA", strong] && presets.map(\.kind) == [.printer, .filament, .process], "\(name)")
        #expect(presets.map(\.parent) == [x1c, pla, standard] && presets.map(\.gcode) == [["machine_end_gcode"], [], []])
        #expect(presets.allSatisfy { !$0.exists && $0.problem == nil && $0.vendor == nil && $0.warnings.isEmpty && !$0.imported })
        #expect(try await everything() == without)

        #expect(try await engine.importPresets(url, replacing: PresetNames()).allSatisfy(\.imported))
        let now = try await everything()
        #expect(now.selection == without.selection && now.settings == without.settings && now.plate == without.plate)
        #expect(now.presets == saved.presets)
        try await engine.selectPreset(.printer, slot: 0, name: "Low")
        try await engine.selectPreset(.filament, slot: 0, name: "My PLA")
        try await engine.selectPreset(.process, slot: 0, name: strong)
        #expect(try await everything().settings == saved.settings)
        for (kind, name) in [(PresetKind.printer, "Low"), (.filament, "My PLA"), (.process, strong)] {
            try await engine.deletePreset(kind, name: name)
        }
        try await engine.changeSetting("top_shell_layers", to: .text("8"), in: .process, slot: 0)
        #expect(try await everything() == without)
    }
    #expect(try await engine.importPresets(folder.appending(path: "e.orca_filament"), replacing: PresetNames()).map(\.name) == ["My PLA"])
    #expect(try await engine.importPresets(folder.appending(path: "f.json"), replacing: PresetNames()).map(\.name) == [strong])

    // A selected preset that is replaced keeps the values it had.
    try await engine.selectPreset(.process, slot: 0, name: strong)
    try await engine.changeSetting("top_shell_layers", to: .text("8"), in: .process, slot: 0)
    let inUse = try await engine.settings(.process, slot: 0)
    let other = try file("other.json", ["name": strong, "wall_loops": "3", "top_shell_layers": "6"])
    #expect(try await engine.presetsInFile(other).map(\.exists) == [true])
    #expect(try await engine.importPresets(other, replacing: PresetNames(filaments: [strong])).map(\.imported) == [false]) // another kind
    #expect(try await engine.settings(.process, slot: 0) == inUse)
    #expect(try await engine.importPresets(other, replacing: PresetNames(processes: [strong])).map(\.imported) == [true])
    let replaced = try await engine.settings(.process, slot: 0)
    #expect(replaced.values == inUse.values && replaced.changed["wall_loops"] == .text("3") && replaced.changed["top_shell_layers"] == .text("6"))
    #expect(replaced.changed.keys.sorted() == ["outer_wall_speed", "top_shell_layers", "wall_loops"])
    try await engine.resetSetting(nil, in: .process, slot: 0)
    #expect(try await engine.settings(.process, slot: 0).values["wall_loops"] == .text("3"))
    try await engine.deletePreset(.process, name: strong)
    try await engine.deletePreset(.filament, name: "My PLA")
    #expect(try await everything() == original)

    // What cannot be imported
    for (name, parent) in [("../../evil", standard), ("", standard), (standard, standard), ("New", "Nobody's"), ("New", pla)] {
        let presets = try await engine.importPresets(try file("bad.json", ["name": name, "inherits": parent]), replacing: PresetNames())
        #expect(presets.count == 1 && presets[0].problem?.isEmpty == false && !presets[0].imported, "\(name)")
    }
    let model = folder.appending(path: "model.stl"), app = folder.appending(path: "app.json"), text = folder.appending(path: "text.json")
    try Data("solid".utf8).write(to: model)
    try Data(#"{"name": "my-app", "version": "1.0.0"}"#.utf8).write(to: app)
    try Data("This is not a file with presets.".utf8).write(to: text)
    try Data("This is not a file with presets.".utf8).write(to: folder.appending(path: "text.zip"))
    for (url, kind) in [(model, EngineError.Kind.unsupported), (app, .unsupported), (text, .fileError), (folder.appending(path: "text.zip"), .fileError),
                        (folder.appending(path: "missing.zip"), .fileError)] {
        try await refuses(kind) { _ = try await engine.presetsInFile(url) }
        try await refuses(kind) { try await engine.importPresets(url, replacing: PresetNames()) }
    }
    #expect(try await everything() == original)

    // What is left out
    let odd = try file("odd.json", ["name": "Odd", "wall_loops": "-5", "top_shell_layers": "6", "post_process": ["/Users/somebody/script.py"],
                                    "setting_of_tomorrow": "1", "print_host": "192.0.2.7"])
    let warnings = try await engine.importPresets(odd, replacing: PresetNames())[0].warnings
    #expect(Set(warnings.map(\.setting)).isSuperset(of: ["wall_loops", "post_process", nil]))
    #expect(!warnings.contains { $0.text.contains("192.0.2.7") || $0.text.contains("/Users/") })
    try await engine.selectPreset(.process, slot: 0, name: "Odd")
    let values = try await engine.settings(.process, slot: 0).values
    #expect(values["wall_loops"] == original.settings[1].values["wall_loops"] && values["top_shell_layers"] == .text("6"))
    try await engine.deletePreset(.process, name: "Odd")
    #expect(try await everything() == original)
}
