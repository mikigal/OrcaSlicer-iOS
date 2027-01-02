import CSlicerCore
import Foundation
import simd

/// How MockEngine behaves, so tests and previews can exercise slow, failing or instant slices.
public struct MockBehavior: Sendable {
    /// Pause between progress steps while slicing.
    public var stepDelay: Duration
    /// When set, slicing fails with this error halfway through.
    public var sliceFailure: EngineError?

    public init(stepDelay: Duration = .milliseconds(150), sliceFailure: EngineError? = nil) {
        self.stepDelay = stepDelay
        self.sliceFailure = sliceFailure
    }

    public static let instant = MockBehavior(stepDelay: .zero)
}

/// Sample models and presets bundled with the engine framework for MockEngine, tests and debug builds.
public enum MockFixtures {
    public static func url(_ name: String) -> URL? {
        Bundle(for: BundleToken.self).url(forResource: "Fixtures", withExtension: nil)?.appending(path: name)
    }

    public static func modelURL(_ name: String) -> URL? {
        url("Models/\(name)")
    }

    private final class BundleToken {}
}

/// `SlicerEngine` without the core. It follows the rules of slicer_core.h and builds the same JSON documents the
/// core returns, which then go through the same decoding as the live engine's.
public actor MockEngine: SlicerEngine {
    public nonisolated let contractVersion: Int32 = SC_CONTRACT_VERSION
    public nonisolated let engineVersion: String

    private let behavior: MockBehavior
    private var fixture: PresetFixture // with the presets a person saved, until the app ends
    private var installedVendors: Set<String>
    private var selected: PresetFixture.Selection
    private var settings: MockSettings
    private var plates: [String: BuildPlate] // by printer, with the chosen types
    private var projects: [ProjectID: [MockObject]] = [:]
    /// Names and settings. Missing for a plate that has neither.
    private var ownPlates: [ProjectID: MockPlate] = [:]
    private var nextProjectID: UInt64 = 1
    private var embossFiles = MockEmbossFiles()
    private var paintings: [PaintingID: MockPainting] = [:]
    private var nextPaintingID: UInt64 = 1
    private var measurings: [MeasuringID: MockMeasuring] = [:]
    private var nextMeasuringID: UInt64 = 1
    private var nextObjectID: ObjectID = 1
    /// All since the start, for snapshots from before.
    private var removedFilaments: [Int] = []
    private var isSlicing = false

    public init(behavior: MockBehavior = MockBehavior()) throws(EngineError) {
        guard let url = MockFixtures.url("mock-presets.json"), let data = try? Data(contentsOf: url) else {
            throw EngineError(.fileError, "The mock presets are missing from the app bundle.")
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        do {
            fixture = try decoder.decode(PresetFixture.self, from: data)
        } catch {
            throw EngineError(.presetError, "The mock presets are damaged: \(error)")
        }
        let recording = try MockRecording.load()
        settings = MockSettings(recording)
        plates = Dictionary(uniqueKeysWithValues: recording.plates.map { ($0.printer, $0.plate) })
        self.behavior = behavior
        engineVersion = fixture.engineVersion
        installedVendors = Set(fixture.vendors.filter(\.installed).map(\.id))
        selected = fixture.selection
    }

    // MARK: Presets

    public func vendors() throws(EngineError) -> [Vendor] {
        try ContractJSON.decode([Vendor].self, from: vendorsJSON(), function: "sc_vendors_json")
    }

    public func installVendor(id: String) throws(EngineError) {
        guard fixture.vendors.contains(where: { $0.id == id }) else {
            throw EngineError(.invalidArgument, "There is no vendor with the ID \(id).")
        }
        installedVendors.insert(id)
    }

    public func presets(_ kind: PresetKind) throws(EngineError) -> [Preset] {
        try ContractJSON.decode([Preset].self, from: presetsJSON(kind), function: "sc_presets_json")
    }

    public func selectPreset(_ kind: PresetKind, slot: Int, name: String) throws(EngineError) {
        switch kind {
        case .printer:
            guard slot == 0 else { throw EngineError(.invalidArgument, "Printers use slot 0.") }
            guard let printer = available(fixture.printers).first(where: { $0.name == name }) else {
                throw EngineError(.presetError, "There is no printer preset named \(name).")
            }
            selected.printer = printer.name
            // Replace what does not fit the new printer, as the contract describes.
            if !fits(selected.process, in: fixture.processes) {
                selected.process = available(fixture.processes).first { $0.fits(basePrinter) }?.name ?? selected.process
            }
            for i in selected.filaments.indices where !fits(selected.filaments[i], in: fixture.filaments) {
                selected.filaments[i] = available(fixture.filaments).first { $0.fits(basePrinter) }?.name ?? selected.filaments[i]
            }
        case .process:
            guard slot == 0 else { throw EngineError(.invalidArgument, "Processes use slot 0.") }
            try checkCompatible(name, in: fixture.processes, kind: "process")
            selected.process = name
        case .filament:
            guard (0...selected.filaments.count).contains(slot) else {
                throw EngineError(.invalidArgument, "Filament slot \(slot) does not exist.")
            }
            try checkCompatible(name, in: fixture.filaments, kind: "filament")
            if slot == selected.filaments.count {
                selected.filaments.append(name)
                fitPlates()
            } else {
                selected.filaments[slot] = name
            }
        }
        dropChanges()
    }

    public func removeFilament(slot: Int) throws(EngineError) {
        guard selected.filaments.indices.contains(slot) else {
            throw EngineError(.invalidArgument, "Filament slot \(slot) does not exist.")
        }
        guard selected.filaments.count > 1 else {
            throw EngineError(.invalidArgument, "This printer needs all its filament slots.")
        }
        selected.filaments.remove(at: slot)
        removedFilaments.append(slot)
        dropChanges()
        paintings = paintings.filter { $0.value.kind != .filaments } // their values mean other filaments now
        for (project, objects) in projects {
            projects[project] = objects.map { object in
                var object = object
                object.forgetFilament(slot)
                return object
            }
        }
        for project in ownPlates.keys { ownPlates[project]!.forgetFilament(slot) }
        // As the settings of objects.
        let process = try settings.settings(.process, selected.process).values
        var named = MockOwnSettings(changes: process.filter { MockOwnSettings.filamentKeys.contains($0.key) })
        let before = named.changes
        named.forgetFilament(slot)
        for key in before.keys where named.changes[key] != before[key] {
            try settings.set(key, to: named.changes[key] ?? .text("0"), .process, selected.process)
        }
    }

    private func dropChanges() {
        settings.keepChanges(of: [.printer: [selected.printer], .filament: selected.filaments, .process: [selected.process]])
    }

    public func selection() throws(EngineError) -> PresetSelection {
        try ContractJSON.decode(PresetSelection.self, from: selectionJSON(), function: "sc_selection_json")
    }

    public func plate() throws(EngineError) -> BuildPlate {
        guard var plate = plates[selected.printer] else {
            throw EngineError(.internalError, "The selected printer has no plate.")
        }
        let printer = try settings.settings(.printer, selected.printer)
        if printer.changed["printable_area"] != nil {
            plate.shape = (printer.values["printable_area"]?.texts ?? []).compactMap { text in
                let numbers = text.split(separator: "x").compactMap { Double($0) }
                return numbers.count == 2 ? PlatePoint(x: numbers[0], y: numbers[1]) : nil
            }
        }
        return plate
    }

    public func selectPlateType(_ id: PlateType.ID) throws(EngineError) {
        guard try plate().types.contains(where: { $0.id == id }) else {
            throw EngineError(.invalidArgument, "This printer has no plate type \"\(id)\" to choose.")
        }
        plates[selected.printer]?.type = id
    }

    // MARK: Settings

    public func settingDefinitions() throws(EngineError) -> [SettingDefinition] {
        settings.definitions
    }

    public func settings(_ kind: PresetKind, slot: Int) throws(EngineError) -> PresetSettings {
        try settings.settings(kind, selectedName(kind, slot))
    }

    public func presetSettings(_ kind: PresetKind, name: String) throws(EngineError) -> PresetSettings {
        guard offered(kind).contains(where: { $0.name == name }) else {
            throw EngineError(.presetError, "There is no preset named \"\(name)\".")
        }
        return try settings.stored(kind, name)
    }

    public func settingRules(_ kind: PresetKind, slot: Int) throws(EngineError) -> [SettingRule] {
        let rules = MockSettingRules.rules(for: kind, try settings(kind, slot: slot).values, definitions: settings.definitions)
        return try ContractJSON.decode([SettingRule].self, from: ContractJSON.encode(rules), function: "sc_setting_rules_json")
    }

    public func changeSetting(_ key: String, to value: SettingValue, in kind: PresetKind, slot: Int) throws(EngineError) {
        try settings.set(key, to: value, kind, selectedName(kind, slot))
    }

    public func resetSetting(_ key: String?, in kind: PresetKind, slot: Int) throws(EngineError) {
        try settings.reset(key, kind, selectedName(kind, slot))
    }

    private func selectedName(_ kind: PresetKind, _ slot: Int) throws(EngineError) -> String {
        let names = switch kind {
        case .printer: [selected.printer]
        case .filament: selected.filaments
        case .process: [selected.process]
        }
        guard names.indices.contains(slot) else {
            throw EngineError(.invalidArgument, "There is no \(kind.contractName) slot \(slot).")
        }
        return names[slot]
    }

    // MARK: Presets of the user

    public func checkPresetName(_ name: String, for kind: PresetKind, slot: Int) throws(EngineError) -> PresetNameCheck {
        let own = try selectedName(kind, slot), presets = offered(kind), users = presets.filter { $0.parent != nil }.map(\.name)
        let json: [String: Any] = [
            "problem": MockPresetName.problem(with: name, own: users.contains(own) ? own : nil,
                                              system: presets.filter { $0.parent == nil }.map(\.name)) ?? NSNull(),
            "exists": name != own && users.contains(name),
        ]
        return try ContractJSON.decode(PresetNameCheck.self, from: ContractJSON.encode(json), function: "sc_preset_name_json")
    }

    public func savePreset(_ kind: PresetKind, slot: Int, as name: String, replacing: Bool) throws(EngineError) {
        let old = try selectedName(kind, slot), check = try checkPresetName(name, for: kind, slot: slot)
        if let problem = check.problem { throw EngineError(.validationError, problem) }
        guard replacing || !check.exists else { throw EngineError(.presetError, "Preset \"\(name)\" already exists.") }
        try settings.save(kind, old, as: name)
        switch kind {
        case .printer:
            fixture.printers.save(old, as: name)
            plates[name] = plates[old]
        case .filament: fixture.filaments.save(old, as: name)
        case .process: fixture.processes.save(old, as: name)
        }
        replaceSelected(kind, old, with: name)
    }

    public func deletePreset(_ kind: PresetKind, name: String) throws(EngineError) {
        guard let preset = offered(kind).first(where: { $0.name == name }) else {
            throw EngineError(.presetError, "There is no preset named \"\(name)\".")
        }
        guard let parent = preset.parent else {
            throw EngineError(.presetError, "\"\(name)\" is not your own preset, so it cannot be deleted.")
        }
        replaceSelected(kind, name, with: parent)
        settings.delete(kind, name)
        switch kind {
        case .printer:
            fixture.printers.removeAll { $0.name == name }
            plates[name] = nil
        case .filament: fixture.filaments.removeAll { $0.name == name }
        case .process: fixture.processes.removeAll { $0.name == name }
        }
    }

    // MARK: Files with presets of the user

    public func exportPresets(_ presets: PresetNames, to url: URL) throws(EngineError) -> PresetNames {
        let ending = url.pathExtension.lowercased(), count = PresetKind.allCases.reduce(0) { $0 + (presets[$1]?.count ?? 0) }
        func refuse(_ reason: String) -> EngineError { EngineError(.invalidArgument, reason) }
        if !MockPresetFile.isArchive(url), ending != "json" { throw refuse("There is no file with presets that ends in \".\(ending)\".") }
        if count == 0 { throw refuse("No preset is chosen.") }
        if ending == "json", count != 1 { throw refuse("A .json file holds one preset.") }
        if ending == "orca_filament", presets.filaments?.count != count { throw refuse("An .orca_filament file holds only filaments.") }
        if ending == "orca_printer", presets.printers?.count != 1 { throw refuse("An .orca_printer file holds one printer.") }

        var names = PresetNames(printers: [], filaments: [], processes: []), files: [MockPresetFile.Settings] = []
        for kind in PresetKind.allCases {
            var wanted = presets[kind] ?? []
            if ending == "orca_printer", presets[kind] == nil, let printer = presets.printers?.first {
                wanted = offered(kind).filter { $0.parent != nil && $0.fits(base(.printer, printer)) }.map(\.name)
            }
            for name in wanted where names[kind]?.contains(name) == false {
                guard let preset = offered(kind).first(where: { $0.name == name }) else {
                    throw EngineError(.presetError, "There is no preset named \"\(name)\".")
                }
                guard let parent = preset.parent else {
                    throw EngineError(.presetError, "\"\(name)\" is not your own preset, so it cannot be exported.")
                }
                let leftOut = MockPresetFile.scripts.union(MockPresetFile.platePictures).union(MockPresetFile.connection)
                var file = try settings.storedDifferences(kind, name, from: parent).filter { !leftOut.contains($0.key) }
                file.merge(["name": .text(name), "version": .text(fixture.engineVersion + ".0"), "from": .text("User"), "inherits": .text(parent),
                            MockPresetFile.idKey(kind): kind == .filament ? .list([name]) : .text(name)]) { $1 }
                files.append(file)
                names[kind]?.append(name)
            }
        }
        try MockPresetFile.write(files, to: url)
        return names
    }

    public func presetsInFile(_ url: URL) throws(EngineError) -> [FilePreset] {
        let json = ["presets": try found(in: url).map(\.json)]
        return try ContractJSON.decode(FilePresets.self, from: ContractJSON.encode(json), function: "sc_presets_file_json").presets
    }

    public func importPresets(_ url: URL, replacing: PresetNames) throws(EngineError) -> [FilePreset] {
        var json: [[String: Any]] = []
        for preset in try found(in: url) {
            let wanted = preset.problem == nil && (!preset.exists || replacing[preset.kind]?.contains(preset.name) == true)
            json.append(preset.json.merging(["imported": wanted]) { $1 })
            guard wanted else { continue }
            if let vendor = preset.vendor { installedVendors.insert(vendor) }
            switch preset.kind {
            case .printer:
                fixture.printers.save(preset.parent, as: preset.name)
                plates[preset.name] = plates[preset.name] ?? plates[preset.parent]
            case .filament: fixture.filaments.save(preset.parent, as: preset.name)
            case .process: fixture.processes.save(preset.parent, as: preset.name)
            }
            settings.store(preset.values, from: preset.parent, preset.kind, preset.name)
        }
        return try ContractJSON.decode(FilePresets.self, from: ContractJSON.encode(["presets": json]), function: "sc_presets_import").presets
    }

    private struct FoundPreset {
        let kind: PresetKind, name: String, parent: String, exists: Bool
        var problem: String?, vendor: String?
        var gcode: [String] = [], warnings: [[String: Any]] = []
        var values: [String: SettingValue] = [:]

        var json: [String: Any] {
            ["kind": kind.contractName, "name": name, "parent": parent.isEmpty ? NSNull() : parent, "exists": exists,
             "problem": problem ?? NSNull(), "vendor": vendor ?? NSNull(), "gcode": gcode, "warnings": warnings]
        }

        mutating func warn(_ text: String, _ key: String? = nil) { warnings.append(["text": text, "setting": key ?? NSNull()]) }
    }

    /// The mock takes only presets that are based on one of the system.
    private func found(in url: URL) throws(EngineError) -> [FoundPreset] {
        var found: [FoundPreset] = []
        for file in try MockPresetFile.read(url) {
            guard let kind = PresetKind.allCases.first(where: { file[MockPresetFile.idKey($0)] != nil }) else { continue }
            let all: [any FixturePreset] = switch kind {
            case .printer: fixture.printers
            case .filament: fixture.filaments
            case .process: fixture.processes
            }
            let name = file["name"]?.texts.first ?? "", parentName = file["inherits"]?.texts.first ?? ""
            let parent = all.first { $0.name == parentName && $0.parent == nil }
            var preset = FoundPreset(kind: kind, name: name, parent: parentName, exists: all.contains { $0.name == name && $0.parent != nil })
            preset.problem = MockPresetName.problem(with: name, own: nil, system: all.filter { $0.parent == nil }.map(\.name), imported: true)
            if preset.problem == nil, parent == nil {
                preset.problem = "There is no preset named \"\(parentName)\", on which this one is based."
            }
            if let parent, preset.problem == nil {
                if !offered(kind).contains(where: { $0.name == parent.name }) { preset.vendor = parent.vendor }
                try read(file, into: &preset)
            }
            found.append(preset)
        }
        return PresetKind.allCases.flatMap { kind in found.filter { $0.kind == kind } }
    }

    private func read(_ file: MockPresetFile.Settings, into preset: inout FoundPreset) throws(EngineError) {
        var trial = settings, unknown: [String] = []
        try trial.reset(nil, preset.kind, preset.parent)
        let usual = try trial.settings(preset.kind, preset.parent).values
        for (key, value) in file.sorted(by: { $0.key < $1.key }) where !MockPresetFile.header.contains(key) && !MockPresetFile.connection.contains(key) {
            if PresetKind.allCases.contains(where: { MockPresetFile.idKey($0) == key }) { continue }
            if MockPresetFile.scripts.contains(key) || MockPresetFile.platePictures.contains(key) {
                guard value.texts.contains(where: { !$0.isEmpty }) else { continue }
                preset.warn(MockPresetFile.scripts.contains(key) ? "The preset has scripts or plugins. They do not run on this device."
                    : "The preset has its own picture or model of the plate. This app does not show it.", key)
            } else if usual[key] == nil {
                unknown.append(key)
            } else {
                do {
                    try trial.set(key, to: value, preset.kind, preset.parent)
                } catch {
                    preset.warn("\(error.message) The usual value is used.", key)
                }
            }
        }
        if !unknown.isEmpty { preset.warn("This app does not have these settings of the preset: \(unknown.joined(separator: ", ")).") }
        let new = try trial.settings(preset.kind, preset.parent)
        preset.values = new.values
        preset.gcode = new.changed.keys.filter { $0.hasSuffix("_gcode") }.sorted()
    }

    private func replaceSelected(_ kind: PresetKind, _ old: String, with new: String) {
        switch kind {
        case .printer: if selected.printer == old { selected.printer = new }
        case .filament: selected.filaments = selected.filaments.map { $0 == old ? new : $0 }
        case .process: if selected.process == old { selected.process = new }
        }
        dropChanges()
    }

    private func offered(_ kind: PresetKind) -> [any FixturePreset] {
        switch kind {
        case .printer: available(fixture.printers)
        case .filament: available(fixture.filaments)
        case .process: available(fixture.processes)
        }
    }

    /// The preset of the system that this one is, or is based on.
    private func base(_ kind: PresetKind, _ name: String) -> String {
        offered(kind).first { $0.name == name }?.parent ?? name
    }

    // MARK: Settings of a 3MF project

    public func fileSettings(_ url: URL) throws(EngineError) -> FileSettings? {
        guard let saved = try MockProjectFile.read(url) else { return nil }
        let printer = preset(.printer, saved.printer, in: saved)
        let vendor = fixture.printers.first { $0.name == printer }?.vendor
        let json: [String: Any] = [
            "printer": saved.printer, "process": saved.process, "filaments": saved.filaments,
            "vendor": vendor ?? NSNull(), "installed": vendor.map(installedVendors.contains) ?? false,
        ]
        return try ContractJSON.decode(FileSettings?.self, from: ContractJSON.encode(json), function: "sc_file_settings_json")
    }

    public func applyFileSettings(_ url: URL) throws(EngineError) -> AppliedFileSettings {
        guard let saved = try MockProjectFile.read(url) else {
            throw EngineError(.unsupported, "This file has no settings that this app can take over.")
        }
        let printerName = preset(.printer, saved.printer, in: saved)
        guard let printer = fixture.printers.first(where: { $0.name == printerName }) else {
            throw EngineError(.presetError, "This app does not know the printer \"\(saved.printer)\".")
        }
        installedVendors.insert(printer.vendor)
        selected = .init(printer: printer.name, process: preset(.process, saved.process, in: saved),
                         filaments: saved.filaments.map { preset(.filament, $0, in: saved) })
        settings.keepChanges(of: [:])
        func apply(_ kind: PresetKind, _ name: String, to settings: inout MockSettings) {
            settings.apply(saved.changes[kind.contractName]?[name] ?? [:], from: saved.parents?[kind.contractName]?[name] ?? name,
                           kind, preset(kind, name, in: saved))
        }
        apply(.printer, saved.printer, to: &settings)
        apply(.process, saved.process, to: &settings)
        var warnings: [[String: Any]] = []
        for (slot, name) in selected.filaments.enumerated() {
            guard let first = selected.filaments.firstIndex(of: name), first < slot else {
                apply(.filament, saved.filaments[slot], to: &settings)
                continue
            }
            // Slots with the same preset share their changes.
            var other = settings
            apply(.filament, saved.filaments[slot], to: &other)
            if try other.settings(.filament, name) != settings.settings(.filament, name) {
                warnings.append(["text": "The project changes the filament \"\(name)\" in a different way for filament \(slot + 1).", "setting": NSNull()])
            }
        }
        plates[printer.name]?.type = saved.plateType
        for (project, objects) in projects { projects[project] = objects.map { $0.fitting(selected.filaments.count) } }
        fitPlates()

        func match(_ kind: PresetKind, _ name: String) -> [String: Any] { ["name": name, "preset": preset(kind, name, in: saved)] }
        var changed: Set<String> = []
        for kind in [PresetKind.printer, .process] { changed.formUnion(try settings(kind, slot: 0).changed.keys) }
        for slot in selected.filaments.indices { changed.formUnion(try settings(.filament, slot: slot).changed.keys) }
        let json: [String: Any] = [
            "printer": match(.printer, saved.printer), "process": match(.process, saved.process),
            "filaments": saved.filaments.map { match(.filament, $0) },
            "gcode": changed.filter { $0.hasSuffix("_gcode") }.sorted(), "warnings": warnings,
        ]
        return try ContractJSON.decode(AppliedFileSettings.self, from: ContractJSON.encode(json), function: "sc_file_settings_apply")
    }

    /// The preset to select for one in a project: the same, or the one it is based on when it is not on this device.
    private func preset(_ kind: PresetKind, _ name: String, in project: MockProjectFile) -> String {
        let all: [any FixturePreset] = switch kind {
        case .printer: fixture.printers
        case .filament: fixture.filaments
        case .process: fixture.processes
        }
        return all.contains { $0.name == name } ? name : project.parents?[kind.contractName]?[name] ?? name
    }

    // MARK: Projects

    public func createProject() throws(EngineError) -> ProjectID {
        let id = ProjectID(rawValue: nextProjectID)
        nextProjectID += 1
        projects[id] = []
        return id
    }

    public func destroyProject(_ project: ProjectID) {
        projects[project] = nil
        ownPlates[project] = nil
    }

    public func filePlates(_ url: URL) throws(EngineError) -> [FilePlate] {
        let list: [[String: Any]] = try MockProjectFile.read(url)?.plateList ?? []
        return try ContractJSON.decode([FilePlate].self, from: ContractJSON.encode(list), function: "sc_file_plates_json")
    }

    public func addFile(_ url: URL, plate number: Int?, to project: ProjectID) throws(EngineError) {
        _ = try objectsOf(project)
        try refuseCalibration(project, "Nothing can be added to")
        // Of the 3MF files it reads only its own.
        let file = try? MockProjectFile.read(url)
        if let number, file?.plateList.indices.contains(number - 1) != true {
            throw EngineError(.invalidArgument, "\(url.lastPathComponent) has no plate \(number).")
        }
        var found = file?.objects.filter { number == nil || $0.plate ?? 1 == number } ?? []
        if found.isEmpty {
            guard number == nil else { throw EngineError(.fileError, "The plate is empty.") }
            let mesh = try MeshFileReader.read(url)
            found = [.init(name: url.lastPathComponent, positions: mesh.positions.flatMap { [$0.x, $0.y, $0.z] }, indices: mesh.indices)]
        }
        let middle = try plate().middle
        // The places in the file are measured from the middle of its plate.
        let fileMiddle = file.flatMap { plates[preset(.printer, $0.printer, in: $0)]?.middle } ?? middle
        // Together in the middle of the plate.
        let boxes = found.map { MockObject.box($0.mesh.positions.lazy.map { SIMD3<Double>($0) }) }
        let first = boxes.map(\.min).reduce(SIMD3(repeating: .infinity), pointwiseMin), last = boxes.map(\.max).reduce(SIMD3(repeating: -.infinity), pointwiseMax)
        for (object, box) in zip(found, boxes) {
            let center = (box.min + box.max) / 2, place = center - (first + last) / 2 + middle
            let parts = object.allParts.map { part in
                MockPart(id: newID(), name: part.name, type: part.type, positions: part.mesh.positions.map { SIMD3<Double>($0) - center },
                         indices: part.indices, matrix: part.matrix.map { .moving(by: -center) * simd_double4x4(numbers: $0) } ?? matrix_identity_double4x4,
                         origin: center, emboss: part.emboss)
            }
            var source: MockFileObject?
            if file != nil {
                source = MockFileObject(own: object.own ?? .init(filament: 0), parts: object.allParts.map { ($0.type, $0.own ?? .init()) },
                                        layerRanges: object.layerRanges ?? [], painted: MockPaint(named: object.painted ?? [:]),
                                        position: SIMD3(center.x, center.y, box.min.z) - fileMiddle + middle)
            }
            projects[project, default: []].append(MockObject(id: newID(), name: object.name, parts: parts, center: [place.x, place.y], source: source))
        }
    }

    public func takeOver(_ content: FileContent, for object: ObjectID, in project: ProjectID) throws(EngineError) -> [AppliedFileSettings.Warning] {
        let index = try index(of: object, in: project)
        guard content.subtracting([.settings, .painting, .places]).isEmpty else {
            throw EngineError(.invalidArgument, "There is no such content of a file.")
        }
        let warnings = projects[project]![index].takeOver(content, filaments: selected.filaments.count, newID: newID)
        return try ContractJSON.decode(TakenOver.self, from: ContractJSON.encode(["warnings": warnings]), function: "sc_project_object_take_over").warnings
    }

    public func objects(in project: ProjectID) throws(EngineError) -> [ModelObject] {
        let list: [[String: Any]] = try objectsOf(project).map {
            ["id": $0.id, "name": $0.name, "instances": 1, "triangles": $0.indices.count / 3,
             "size": numbers($0.box.max - $0.box.min), "position": numbers($0.placement.position),
             "rotation": numbers($0.placement.rotation), "scale": numbers($0.placement.scale),
             "matrix": (0..<4).flatMap { [object = $0] column in (0..<4).map { object.matrix[column][$0] } }].merging($0.description) { $1 }
        }
        return try ContractJSON.decode([ModelObject].self, from: ContractJSON.encode(list), function: "sc_project_objects_json")
    }

    public func placeObject(_ object: ObjectID, at placement: ObjectPlacement, in project: ProjectID) throws(EngineError) {
        let index = try index(of: object, in: project)
        try check(placement)
        projects[project]?[index].place(placement)
    }

    public func removeObject(_ object: ObjectID, from project: ProjectID) throws(EngineError) {
        let index = try index(of: object, in: project)
        projects[project]?.remove(at: index)
    }

    public func snapshot(of project: ProjectID) throws(EngineError) -> any ProjectSnapshot {
        MockSnapshot(objects: try objectsOf(project), removedFilaments: removedFilaments.count, plate: ownPlates[project] ?? MockPlate())
    }

    public func restore(_ snapshot: any ProjectSnapshot, in project: ProjectID) throws(EngineError) {
        _ = try objectsOf(project)
        guard let snapshot = snapshot as? MockSnapshot else { throw EngineError(.invalidArgument, "The snapshot is from another engine.") }
        let removed = removedFilaments.dropFirst(snapshot.removedFilaments)
        projects[project] = snapshot.objects.map { object in
            var object = object
            for slot in removed { object.forgetFilament(slot) }
            return object.fitting(selected.filaments.count)
        }
        var plate = snapshot.plate
        for slot in removed { plate.forgetFilament(slot) }
        plate.fit(selected.filaments.count)
        ownPlates[project] = plate
    }

    // MARK: Plates

    public func moveObject(_ object: ObjectID, from project: ProjectID, to target: ProjectID) throws(EngineError) -> ObjectID {
        let index = try index(of: object, in: project), taken = try objectsOf(target).reduce(into: Set()) { $0.formUnion($1.allIDs) }
        guard project != target else { throw EngineError(.invalidArgument, "The object is on this plate already.") }
        try refuseCalibrations(project, target)
        var moved = projects[project]!.remove(at: index)
        if !moved.allIDs.isDisjoint(with: taken) { moved = moved.copy(newID: newID) }
        projects[target]!.append(moved)
        return moved.id
    }

    public func copyObject(_ object: ObjectID, from project: ProjectID, to target: ProjectID) throws(EngineError) -> ObjectID {
        let index = try index(of: object, in: project)
        _ = try objectsOf(target)
        try refuseCalibrations(project, target)
        let copy = projects[project]![index].copy(newID: newID)
        projects[target]!.append(copy)
        return copy.id
    }

    public func plateName(of project: ProjectID) throws(EngineError) -> String {
        _ = try objectsOf(project)
        return ownPlates[project]?.name ?? ""
    }

    public func setPlateName(_ name: String, of project: ProjectID) throws(EngineError) {
        _ = try objectsOf(project)
        try MockPlate.check(name: name)
        ownPlates[project, default: MockPlate()].name = name
    }

    public func plateSettings(of project: ProjectID) throws(EngineError) -> ObjectSettings {
        _ = try objectsOf(project)
        let process = try process(of: project), plate = try plate(), own = ownPlates[project]?.used(on: plate) ?? [:]
        var below = process.values.filter { PlateSetting(rawValue: $0.key) != nil }
        below[PlateSetting.plateType.rawValue] = .text(plate.type)
        for key in [PlateSetting.firstLayerOrder, .otherLayersOrder] { below[key.rawValue] = .list([]) }
        return ObjectSettings(values: below.merging(own) { $1 }, changed: below.filter { own[$0.key] != nil }, variants: process.variants)
    }

    public func changePlateSetting(_ key: String, to value: SettingValue, of project: ProjectID) throws(EngineError) {
        _ = try objectsOf(project)
        var changed = ownPlates[project] ?? MockPlate()
        try changed.set(key, to: value, settings: settings, plate: plate(), filaments: selected.filaments.count)
        ownPlates[project] = changed
    }

    public func resetPlateSetting(_ key: String?, of project: ProjectID) throws(EngineError) {
        _ = try objectsOf(project)
        guard let key else {
            ownPlates[project]?.changes = [:]
            return
        }
        try MockPlate.check(key: key)
        ownPlates[project]?.changes[key] = nil
    }

    public func plateSettingRules(of project: ProjectID) throws(EngineError) -> [SettingRule] {
        let own = try plateSettings(of: project).values, values = try process(of: project).values.merging(own) { $1 }
        var rules = MockSettingRules.rules(for: .process, values, definitions: settings.definitions, ofObject: true).filter { own[$0["key"] as! String] != nil }
        if try plate().types.isEmpty {
            rules.insert(["key": PlateSetting.plateType.rawValue, "enabled": false, "visible": true,
                          "reason": "The selected printer does not support multiple bed types."], at: 0)
        }
        return try ContractJSON.decode([SettingRule].self, from: ContractJSON.encode(rules), function: "sc_project_setting_rules_json")
    }

    public func layerActions(of project: ProjectID) throws(EngineError) -> [LayerAction] {
        _ = try objectsOf(project)
        let list = ownPlates[project]?.layerActions.map { action in
            ["height": action.height, "type": action.type.rawValue, "filament": action.filament ?? NSNull(), "text": action.text ?? NSNull()] as [String: Any]
        }
        return try ContractJSON.decode([LayerAction].self, from: ContractJSON.encode(list ?? []), function: "sc_project_layer_actions_json")
    }

    public func removeLayerAction(at index: Int, of project: ProjectID) throws(EngineError) {
        _ = try objectsOf(project)
        guard ownPlates[project]?.layerActions.indices.contains(index) == true else {
            throw EngineError(.invalidArgument, "The plate has no pause or change with the number \(index).")
        }
        ownPlates[project]!.layerActions.remove(at: index)
    }

    /// Only the mock has this, to make files with them: in the real core they come from projects of the desktop app.
    public func setLayerActions(_ actions: [LayerAction], of project: ProjectID) throws(EngineError) {
        _ = try objectsOf(project)
        ownPlates[project, default: MockPlate(filaments: selected.filaments.count)].layerActions = actions.sorted { $0.height < $1.height }
    }

    public func takeOverPlate(_ number: Int, of url: URL, in project: ProjectID) throws(EngineError) -> [AppliedFileSettings.Warning] {
        _ = try objectsOf(project)
        guard let file = try MockProjectFile.read(url), file.plateList.indices.contains(number - 1) else {
            throw EngineError(.invalidArgument, "\(url.lastPathComponent) has no plate \(number).")
        }
        try refuseCalibration(project, "The settings of a file cannot be taken over for")
        var plate = MockPlate(name: file.plates?[number - 1] ?? "", changes: file.plateSettings?[number - 1] ?? [:], filaments: file.filaments.count)
        let used = plate.used(on: try self.plate()), slots = selected.filaments.count
        var warnings: [[String: Any]] = plate.changes.keys.filter { used[$0] == nil }.map {
            ["text": "This printer has no such plate type to choose. The selected type is used.", "setting": $0]
        }
        plate.changes = used
        for key in [PlateSetting.firstLayerOrder.rawValue, PlateSetting.otherLayersOrder.rawValue] where used[key] != nil && plate.filaments > slots {
            warnings.append(["text": "The file has \(plate.filaments) filaments. Those that are missing here are left out.", "setting": key])
        }
        plate.layerActions = file.layerActions?[number - 1] ?? []
        let missing = plate.layerActions.filter { $0.filament ?? 0 >= slots }.map(MockLayerActions.describe)
        if !missing.isEmpty {
            warnings.append(["text": "The plate uses filaments of its file that are missing here. This is left out: \(missing.joined(separator: ", ")).",
                             "setting": NSNull()])
        }
        if plate.layerActions.contains(where: { $0.type == .gcode }) {
            warnings.append(["text": "The plate has G-code of its own at some layers in its file. The printer gets it as it is, so print it only when you trust the file.",
                             "setting": NSNull()])
        }
        plate.fit(slots)
        ownPlates[project] = plate
        return try ContractJSON.decode(TakenOver.self, from: ContractJSON.encode(["warnings": warnings]), function: "sc_project_plate_take_over").warnings
    }

    private func fitPlates() {
        for project in ownPlates.keys { ownPlates[project]!.fit(selected.filaments.count) }
    }

    /// The plate with the type that this project has.
    private func plate(of project: ProjectID) throws(EngineError) -> BuildPlate {
        var plate = try plate()
        if case .text(let type)? = ownPlates[project]?.used(on: plate)[PlateSetting.plateType.rawValue] { plate.type = type }
        return plate
    }

    public func splitIntoObjects(_ object: ObjectID, in project: ProjectID) throws(EngineError) -> SplitResult {
        let index = try index(of: object, in: project), old = projects[project]![index]
        let pieces = old.parts.count == 1 ? old.parts[0].pieces : old.parts.filter { $0.type == .part }
        var new: [MockObject] = [], dropped: [ObjectID] = []
        for (number, piece) in pieces.enumerated() where pieces.count > 1 {
            let name = old.parts.count == 1 ? "\(old.name)_\(number + 1)" : piece.name
            new.append(MockObject(id: newID(), name: name, piece: piece, part: newID(), of: old))
            if old.height(of: piece) > 0.05 { dropped.append(new.last!.id) }
        }
        if !new.isEmpty {
            projects[project]!.remove(at: index)
            projects[project]! += new
        }
        return try ContractJSON.decode(SplitResult.self, from: ContractJSON.encode(["objects": new.map(\.id), "dropped": dropped]),
                                       function: "sc_project_split_to_objects")
    }

    public func splitIntoParts(_ object: ObjectID, in project: ProjectID) throws(EngineError) -> Int? {
        let index = try index(of: object, in: project), old = projects[project]![index].parts
        var new: [MockPart] = []
        for part in old {
            let pieces = part.type == .part ? part.pieces : []
            guard pieces.count > 1 else { new.append(part); continue }
            for (number, piece) in pieces.enumerated() {
                new.append(MockPart(id: newID(), name: "\(part.name)_\(number + 1)", type: .part, positions: piece.positions, indices: piece.indices,
                                    matrix: piece.matrix, own: part.own))
            }
        }
        guard new.count > old.count else { return nil }
        projects[project]![index].replaceParts(new)
        return new.count { $0.type == .part }
    }

    /// For objects, their parts and ranges of their layers.
    private func newID() -> UInt64 {
        nextObjectID += 1
        return nextObjectID
    }

    public func checkCut(_ object: ObjectID, with cut: ObjectCut, in project: ProjectID) throws(EngineError) -> CutCheck {
        let index = try index(of: object, in: project), object = projects[project]![index]
        try MockCut.checkValues(cut)
        let sides = MockCut(object, cut.plane, onPlate: true), problems = sides.problems(cut.connectors)
        return CutCheck(hits: sides.hits, section: sides.section, connectors: zip(cut.connectors, problems).map {
            .init(problem: $1, outline: sides.outline(of: $0, corners: 60))
        }, grooveFits: cut.groove.map { sides.hits && sides.fits($0) } ?? true)
    }

    public func cut(_ object: ObjectID, with cut: ObjectCut, in project: ProjectID) throws(EngineError) -> CutResult? {
        let index = try index(of: object, in: project), old = projects[project]![index]
        try MockCut.checkValues(cut)
        try MockCut.checkHalves(cut)
        guard cut.plane.cuts(old.positions.flatMap { [Float($0.x), Float($0.y), Float($0.z)] }, matrix: old.matrix) else { return nil }
        if cut.asParts {
            let whole = MockCut(old, cut.plane, onPlate: false).parts(newID: newID)
            projects[project]![index] = whole
            return CutResult(upper: object, lower: object, dowels: [], open: [])
        }
        let sides = MockCut(old, cut.plane, onPlate: true)
        if let (number, problem) = zip(1..., sides.problems(cut.connectors)).first(where: { $1 != nil }) {
            throw EngineError(.invalidArgument, "Connector \(number) cannot be there: \(problem!.rawValue).")
        }
        if let groove = cut.groove, !sides.fits(groove) { throw EngineError(.invalidArgument, "The groove does not fit into the object.") }
        let new = sides.objects(cut, newID: newID)
        let all = [new.upper, new.lower].compactMap(\.self) + new.dowels
        projects[project]!.remove(at: index)
        projects[project]! += all
        return CutResult(upper: new.upper?.id, lower: new.lower?.id, dowels: new.dowels.map(\.id), open: [])
    }

    public func orient(_ objects: [ObjectID]?, in project: ProjectID) throws(EngineError) {
        for index in try indices(of: objects, in: project) { MockPlateTools.orient(&projects[project]![index]) }
    }

    public func arrange(_ objects: [ObjectID]?, in project: ProjectID, options: ArrangeOptions) throws(EngineError) -> [ObjectID] {
        var all = try objectsOf(project)
        guard options.spacing.isFinite, options.spacing >= 0 else {
            throw EngineError(.invalidArgument, "The spacing must be a number that is not below 0.")
        }
        if ownPlates[project]?.calibration?.kind == .pressureAdvancePattern {
            try refuseCalibration(project, "The patterns already have their places. Nothing can be arranged in")
        }
        let moving = Set(try indices(of: objects, in: project).map { all[$0].id })
        let outside = MockPlateTools.arrange(&all, moving: moving, on: try plate(), options: options)
        projects[project] = all
        return try ContractJSON.decode(ArrangeResult.self, from: ContractJSON.encode(["outside": outside]), function: "sc_project_arrange").outside
    }

    /// Nil stands for all objects.
    private func indices(of objects: [ObjectID]?, in project: ProjectID) throws(EngineError) -> [Int] {
        guard let objects else { return Array(try objectsOf(project).indices) }
        var indices: [Int] = []
        for object in Set(objects) { indices.append(try index(of: object, in: project)) }
        return indices
    }

    public func simplify(_ object: ObjectID, in project: ProjectID, to limit: SimplifyLimit) throws(EngineError) -> Int {
        let index = try index(of: object, in: project)
        guard limit.maxError.isFinite, limit.maxError >= 0, (0...1).contains(limit.keep), limit.maxError > 0 || limit.keep > 0 else {
            throw EngineError(.invalidArgument, "Simplifying needs an error above 0 or a share of the triangles between 0 and 1.")
        }
        projects[project]![index].simplify(to: limit)
        return projects[project]![index].indices.count / 3
    }

    public func mesh(of object: ObjectID, part: PartID?, in project: ProjectID) throws(EngineError) -> ObjectMesh {
        let target = try objectsOf(project)[index(of: object, in: project)]
        guard let part else { return ObjectMesh(positions: target.onPlate(target.positions), indices: target.indices) }
        guard let found = target.parts.first(where: { $0.id == part }) else {
            throw EngineError(.invalidArgument, "\"\(target.name)\" has no part with the ID \(part).")
        }
        return ObjectMesh(positions: target.onPlate(found.positions), indices: found.indices)
    }

    // MARK: Parts of an object

    public func defaultSize(of shape: PartShape, in project: ProjectID) throws(EngineError) -> [Double] {
        _ = try objectsOf(project)
        let (least, most) = try plate().bounds, side = 0.1 * max(most.x - least.x, most.y - least.y)
        switch shape {
        case .cube: return [side, side, side]
        case .cylinder, .cone: return [side, side]
        case .sphere: return [side]
        case .disc: return [side, 0.2]
        case .torus: return [0.75 * side, 0.25 * side]
        case .slab: return []
        }
    }

    public func addShape(_ shape: PartShape, size: [Double]?, as type: ModelPart.PartType, to object: ObjectID, in project: ProjectID)
        throws(EngineError) -> PartID {
        _ = try type.known()
        let index = try index(of: object, in: project), normal = try defaultSize(of: shape, in: project), size = size ?? normal
        try shape.checkCount(of: size)
        guard size.allSatisfy({ $0 >= 0.001 && $0 <= 10000 }) else { throw EngineError(.invalidArgument, "The size must be between 0.001 and 10000 mm.") }
        let id = newID()
        projects[project]![index].addShape(shape, size: size, as: type, id: id)
        return id
    }

    public func addPart(_ url: URL, as type: ModelPart.PartType, to object: ObjectID, in project: ProjectID) throws(EngineError) -> PartID {
        _ = try type.known()
        let index = try index(of: object, in: project), file = try? MockProjectFile.read(url)
        let meshes = file == nil ? [try MeshFileReader.read(url)] : file!.objects.map(\.mesh)
        var all = MockShape()
        for mesh in meshes {
            all.add(MockShape(positions: mesh.positions.map { SIMD3<Double>($0) }, indices: mesh.indices))
        }
        guard !all.indices.isEmpty else { throw EngineError(.fileError, "There is no model in this file.") }
        let box = MockObject.box(all.positions), middle = (box.min + box.max) / 2, id = newID()
        all.positions = all.positions.map { $0 - middle }
        projects[project]![index].addMesh(all, origin: middle, fits: file == nil, as: type, id: id, name: url.lastPathComponent)
        return id
    }

    public func placePart(_ part: PartID, of object: ObjectID, at placement: ObjectPlacement, in project: ProjectID) throws(EngineError) {
        try check(placement)
        try change(object, in: project) { object throws(EngineError) in try object.placePart(part, at: placement) }
    }

    public func changeType(of part: PartID, to type: ModelPart.PartType, of object: ObjectID, in project: ProjectID) throws(EngineError) {
        _ = try type.known()
        try change(object, in: project) { object throws(EngineError) in try object.changeType(of: part, to: type) }
    }

    public func removePart(_ part: PartID, of object: ObjectID, in project: ProjectID) throws(EngineError) {
        try change(object, in: project) { object throws(EngineError) in try object.removePart(part) }
    }

    public func rename(_ object: ObjectID, part: PartID?, to name: String, in project: ProjectID) throws(EngineError) {
        try change(object, in: project) { object throws(EngineError) in try object.rename(part, to: name) }
    }

    /// Changes nothing when it fails.
    private func change(_ object: ObjectID, in project: ProjectID, _ change: (inout MockObject) throws(EngineError) -> Void) throws(EngineError) {
        let index = try index(of: object, in: project)
        var changed = projects[project]![index]
        try change(&changed)
        projects[project]![index] = changed
    }

    private func check(_ placement: ObjectPlacement) throws(EngineError) {
        for numbers in [placement.position, placement.rotation, placement.scale] where !(0..<3).allSatisfy({ numbers[$0].isFinite }) {
            throw EngineError(.invalidArgument, "Position, rotation and scale must be numbers.")
        }
        guard placement.scale.min() > 0 else { throw EngineError(.invalidArgument, "The scale must be more than 0.") }
    }

    // MARK: Calibrations

    public func calibrations() throws(EngineError) -> [Calibration] {
        let presets = try calibrationPresets()
        return try MockCalibration.recorded(for: base(.printer, selected.printer)).map { $0.calibration.adjusted(to: presets) }
    }

    public func checkCalibration(_ kind: Calibration.Kind, values: CalibrationValues) throws(EngineError) -> CalibrationCheck {
        try calibration(kind).check(values, calibrationPresets()).check
    }

    public func createCalibration(_ kind: Calibration.Kind, values: CalibrationValues) throws(EngineError) -> ProjectID {
        let calibration = try calibration(kind), presets = try calibrationPresets(), (checked, result) = try calibration.check(values, presets)
        if let problem = result.problem { throw EngineError(calibration.calibration.problem == nil ? .validationError : .unsupported, problem) }
        let (info, objects) = try calibration.make(checked, presets, selection()), project = try createProject()
        projects[project] = objects.map { object in
            let box = PartShape.cube.mesh(object.size, slab: .zero)
            return MockObject(id: newID(), name: object.name, parts: [MockPart(id: newID(), name: object.name, type: .part, shape: box)],
                              center: [object.position[0], object.position[1]])
        }
        ownPlates[project] = MockPlate(name: info.name, filaments: selected.filaments.count, calibration: info)
        return project
    }

    public func calibration(of project: ProjectID) throws(EngineError) -> CalibrationInfo? {
        _ = try objectsOf(project)
        guard let calibration = ownPlates[project]?.calibration else { return nil }
        for (kind, name, now) in [("printer", calibration.printer, selected.printer), ("filament", calibration.filament, selected.filaments[0])] where name != now {
            return calibration.with(problem: "This calibration was made for the \(kind) \"\(name)\". Select it again, or make a new calibration.")
        }
        return calibration
    }

    public func calibrationResult(_ calibration: CalibrationInfo, reading: CalibrationValues) throws(EngineError) -> [CalibrationResult] {
        var results: [CalibrationResult] = []
        for change in try calibration.changes(for: reading) {
            let preset = calibration.preset(change.kind)
            guard let before = try settings.settings(change.kind, preset).values[change.key] else { continue }
            if change.onlyWithoutValue, let text = before.texts.first, Double(text) ?? 0 > 0 { continue }
            results.append(CalibrationResult(change, preset: preset, before: before))
        }
        return results
    }

    private func calibration(_ kind: Calibration.Kind) throws(EngineError) -> MockCalibration {
        guard let found = try MockCalibration.recorded(for: base(.printer, selected.printer)).first(where: { $0.calibration.kind == kind }) else {
            throw EngineError(.presetError, "The mock has no calibrations for \(selected.printer).")
        }
        return found
    }

    private func calibrationPresets() throws(EngineError) -> MockCalibrationPresets {
        MockCalibrationPresets(printer: try settings(.printer, slot: 0).values, filament: try settings(.filament, slot: 0).values, plate: try plate())
    }

    /// Nil for a project that is none.
    private func usableCalibration(of project: ProjectID) throws(EngineError) -> CalibrationInfo? {
        let calibration = try calibration(of: project)
        if let problem = calibration?.problem { throw EngineError(.presetError, problem) }
        return calibration
    }

    private func refuseCalibration(_ project: ProjectID, _ what: String) throws(EngineError) {
        if ownPlates[project]?.calibration != nil { throw EngineError(.unsupported, "\(what) a calibration.") }
    }

    private func refuseCalibrations(_ project: ProjectID, _ target: ProjectID) throws(EngineError) {
        try refuseCalibration(project, "Objects cannot be taken from")
        try refuseCalibration(target, "Nothing can be added to")
    }

    /// The selected process, with the settings of the calibration.
    private func process(of project: ProjectID) throws(EngineError) -> PresetSettings {
        let process = try settings(.process, slot: 0), test = ownPlates[project]?.calibration?.settings.process ?? [:]
        return PresetSettings(preset: process.preset, values: process.values.merging(test) { $1 }, changed: process.changed, variants: process.variants)
    }

    // MARK: Ranges of layers

    public func addLayerRange(from: Double, to: Double, of object: ObjectID, in project: ProjectID) throws(EngineError) -> LayerRange.ID {
        let height = try layerHeight(of: object, in: project), least = try layerHeights().lowerBound, id = newID()
        try change(object, in: project) { object throws(EngineError) in try object.addRange([from, to], id: id, height: height, least: least) }
        return id
    }

    public func addLayerRange(after range: LayerRange.ID, of object: ObjectID, in project: ProjectID) throws(EngineError) -> LayerRange.ID? {
        let height = try layerHeight(of: object, in: project), least = try layerHeights().lowerBound, id = newID()
        var added = false
        try change(object, in: project) { object throws(EngineError) in added = try object.addRange(after: range, id: id, height: height, least: least) }
        return added ? id : nil
    }

    public func moveLayerRange(_ range: LayerRange.ID, from: Double, to: Double, of object: ObjectID, in project: ProjectID) throws(EngineError) {
        let least = try layerHeights().lowerBound
        try change(object, in: project) { object throws(EngineError) in try object.moveRange(range, to: [from, to], least: least) }
    }

    public func removeLayerRange(_ range: LayerRange.ID, of object: ObjectID, in project: ProjectID) throws(EngineError) {
        try change(object, in: project) { object throws(EngineError) in object.layerRanges.remove(at: try object.rangeIndex(range)) }
    }

    /// Those the printer can print. The same defaults as in the engine, for a limit of 0.
    private func layerHeights() throws(EngineError) -> ClosedRange<Double> {
        let printer = try settings(.printer, slot: 0).values
        func numbers(_ key: String) -> [Double] { printer[key]?.texts.compactMap(Double.init) ?? [] }
        let least = numbers("min_layer_height").map { $0 > 0 ? $0 : 0.07 }.min() ?? 0.07
        let nozzles = numbers("nozzle_diameter"), most = zip(numbers("max_layer_height"), nozzles).map { $0 > 0 ? $0 : 0.75 * $1 }.max() ?? 0.3
        return least...max(least, most)
    }

    /// For a range that has none yet.
    private func layerHeight(of object: ObjectID, in project: ProjectID) throws(EngineError) -> SettingValue {
        let height = try settings(of: object, part: nil, in: project).values[MockLayerRange.height]
        if let text = height?.texts.first, let number = Double(text), number > 1e-4 { return .text(text) }
        return .text(String(try layerHeights().lowerBound))
    }

    // MARK: Settings of objects, parts and ranges of layers

    public func settings(of object: ObjectID, part: PartID?, in project: ProjectID) throws(EngineError) -> ObjectSettings {
        let object = try objectsOf(project)[index(of: object, in: project)], process = try process(of: project)
        let whole = settings.own(object.own, over: process.values, of: .object, variants: process.variants)
        guard let part else { return whole }
        return settings.own(try object.own(part), over: whole.values, of: object.scope(of: part), variants: process.variants)
    }

    public func changeSetting(_ key: String, to value: SettingValue, of object: ObjectID, part: PartID?, in project: ProjectID) throws(EngineError) {
        let now = try settings(of: object, part: part, in: project).values[key], scope = try scope(of: part, in: object, project)
        let new = try settings.ownValue(key, value, of: scope, now: now)
        if scope == .layers, key == MockLayerRange.height, let height = new?.texts.first.flatMap(Double.init) {
            let heights = try layerHeights()
            guard height >= heights.lowerBound - 1e-4, height <= heights.upperBound + 1e-4 else {
                throw EngineError(.validationError, "This printer can print layers of \(heights.lowerBound) to \(heights.upperBound) mm, and not of \(height) mm.",
                                  settingKey: key)
            }
        }
        try change(object, part, in: project) { $0.changes[key] = new }
    }

    public func resetSetting(_ key: String?, of object: ObjectID, part: PartID?, in project: ProjectID) throws(EngineError) {
        let scope = try scope(of: part, in: object, project)
        if let key { try settings.checkOwn(key, of: scope) }
        let height = scope == .layers && key ?? MockLayerRange.height == MockLayerRange.height ? try layerHeight(of: object, in: project) : nil
        try change(object, part, in: project) { own in
            if let key { own.changes[key] = nil } else { own.changes = [:] }
            if let height { own.changes[MockLayerRange.height] = height }
        }
    }

    private func scope(of part: PartID?, in object: ObjectID, _ project: ProjectID) throws(EngineError) -> MockScope {
        try objectsOf(project)[index(of: object, in: project)].scope(of: part)
    }

    public func settingRules(of object: ObjectID, part: PartID?, in project: ProjectID) throws(EngineError) -> [SettingRule] {
        let own = try settings(of: object, part: part, in: project).values
        let values = try process(of: project).values.merging(own) { $1 }
        let rules = MockSettingRules.rules(for: .process, values, definitions: settings.definitions, ofObject: true).filter { own[$0["key"] as! String] != nil }
        return try ContractJSON.decode([SettingRule].self, from: ContractJSON.encode(rules), function: "sc_project_setting_rules_json")
    }

    public func selectFilament(_ slot: Int?, for object: ObjectID, part: PartID?, in project: ProjectID) throws(EngineError) {
        let index = try index(of: object, in: project)
        guard slot.map(selected.filaments.indices.contains) ?? true else {
            throw EngineError(.invalidArgument, "Filament slot \(slot!) does not exist.")
        }
        var changed = projects[project]![index]
        try changed.selectFilament(slot, for: part)
        projects[project]![index] = changed
    }

    private func change(_ object: ObjectID, _ part: PartID?, in project: ProjectID, _ change: (inout MockOwnSettings) -> Void) throws(EngineError) {
        let index = try index(of: object, in: project)
        var changed = projects[project]![index]
        try changed.change(part, change)
        projects[project]![index] = changed
    }

    // MARK: Text and drawings

    public func openFont(_ url: URL, number: Int) throws(EngineError) -> FontID { try embossFiles.openFont(url, number: number) }

    public func info(of font: FontID, for text: String) throws(EngineError) -> FontInfo { try embossFiles.info(of: font, for: text) }

    public func closeFont(_ font: FontID) { embossFiles.close(font) }

    public func openDrawing(_ url: URL) throws(EngineError) -> DrawingID { embossFiles.add(try MockDrawing(url)) }

    public func openDrawing(of part: PartID, of object: ObjectID, in project: ProjectID) throws(EngineError) -> DrawingID {
        let parts = try objectsOf(project)[index(of: object, in: project)].parts
        guard let drawing = parts.first(where: { $0.id == part })?.emboss?.drawing else { throw EngineError(.invalidArgument, "This part is not a drawing.") }
        return embossFiles.add(drawing)
    }

    public func info(of drawing: DrawingID) throws(EngineError) -> DrawingInfo { try embossFiles.info(of: drawing) }

    public func closeDrawing(_ drawing: DrawingID) { embossFiles.close(drawing) }

    public func previewEmboss(_ emboss: Emboss?, on target: EmbossTarget, in project: ProjectID) throws(EngineError) -> ObjectMesh {
        let (object, part) = try embossed(emboss, on: target, in: project)
        return ObjectMesh(positions: object.onPlate(part.positions), indices: part.indices)
    }

    public func emboss(_ emboss: Emboss?, on target: EmbossTarget, in project: ProjectID) throws(EngineError) -> (object: ObjectID, part: PartID) {
        let (object, part) = try embossed(emboss, on: target, in: project)
        if let index = projects[project]!.firstIndex(where: { $0.id == object.id }) {
            projects[project]![index] = object
        } else {
            projects[project]!.append(object)
        }
        return (object.id, part.id)
    }

    /// The object as it would be, and the text or drawing in it. Changes nothing.
    private func embossed(_ emboss: Emboss?, on target: EmbossTarget, in project: ProjectID) throws(EngineError) -> (object: MockObject, part: MockPart) {
        let (id, part, type, place) = target.ids, objects = try objectsOf(project)
        _ = try type.known()
        var made: (emboss: MockEmboss, shape: MockShape)?
        if let emboss { made = try embossFiles.make(emboss) }
        guard !Task.isCancelled else { throw EngineError(.canceled, "Canceled.") }
        if case .newObject = target {
            try refuseCalibration(project, "Nothing can be added to")
            guard let made else { throw EngineError(.invalidArgument, "Something new needs a shape and a place.") }
            let middle = try plate().middle, object = try MockObject(id: newID(), embossed: made, part: newID(), center: [middle.x, middle.y])
            return (object, object.parts[0])
        }
        var object = objects[try index(of: id, in: project)]
        guard part == 0 || object.parts.contains(where: { $0.id == part }) else {
            throw EngineError(.invalidArgument, "\"\(object.name)\" has no part with the ID \(part).")
        }
        let changed = part == 0 ? newID() : part
        try object.emboss(made, as: changed, type: type, at: place)
        return (object, object.parts.first { $0.id == changed }!)
    }

    public func embossed(_ part: PartID, of object: ObjectID, in project: ProjectID) throws(EngineError) -> EmbossedPart? {
        let object = try objectsOf(project)[index(of: object, in: project)]
        guard let description = try object.describeEmboss(of: part) else { return nil }
        return try ContractJSON.decode(EmbossedPart.self, from: ContractJSON.encode(description), function: "sc_project_part_emboss_json")
    }

    public func openPainting(_ kind: PaintKind, of object: ObjectID, in project: ProjectID) throws(EngineError) -> PaintingID {
        let target = try objectsOf(project)[index(of: object, in: project)], id = PaintingID(rawValue: nextPaintingID)
        nextPaintingID += 1
        paintings[id] = MockPainting(project: project, object: object, indices: target.indices, kind: kind, values: target.painted[kind] ?? [:])
        return id
    }

    public func closePainting(_ painting: PaintingID) {
        paintings[painting] = nil
    }

    public func paint(_ hits: [SurfaceHit], with brush: PaintBrush, in painting: PaintingID) throws(EngineError) {
        let (open, object) = try opened(painting)
        try check(brush.value, for: open.kind)
        try paintings[painting]?.paint(hits, with: brush, on: object)
    }

    public func clearPainting(_ painting: PaintingID) throws(EngineError) {
        _ = try opened(painting)
        paintings[painting]?.values = [:]
    }

    public func paintedMesh(_ value: Int, in painting: PaintingID) throws(EngineError) -> ObjectMesh {
        let (open, object) = try opened(painting)
        try check(value, for: open.kind)
        return open.mesh(value, of: object)
    }

    public func applyPainting(_ painting: PaintingID) throws(EngineError) -> Bool {
        let (open, object) = try opened(painting)
        guard object.painted[open.kind] ?? [:] != open.values else { return false }
        let index = try index(of: open.object, in: open.project)
        projects[open.project]?[index].painted[open.kind] = open.values.isEmpty ? nil : open.values
        return true
    }

    private func opened(_ painting: PaintingID) throws(EngineError) -> (MockPainting, MockObject) {
        guard let open = paintings[painting] else { throw EngineError(.invalidArgument, "This painting is not open.") }
        let object = try objectsOf(open.project)[index(of: open.object, in: open.project)]
        guard object.indices == open.indices else {
            throw EngineError(.invalidArgument, "The shape of the object has changed since its painting was opened.")
        }
        return (open, object)
    }

    private func check(_ value: Int, for kind: PaintKind) throws(EngineError) {
        let last = switch kind {
        case .supports, .seam: 2
        case .filaments: selected.filaments.count
        case .fuzzySkin: 1
        }
        guard (0...last).contains(value) else { throw EngineError(.invalidArgument, "This cannot be painted: \(value)") }
    }

    public func openMeasuring(in project: ProjectID) throws(EngineError) -> MeasuringID {
        _ = try objectsOf(project)
        let id = MeasuringID(rawValue: nextMeasuringID)
        nextMeasuringID += 1
        measurings[id] = MockMeasuring(project: project)
        return id
    }

    public func closeMeasuring(_ measuring: MeasuringID) {
        measurings[measuring] = nil
    }

    public func findFeature(at hit: SurfaceHit, within distance: Double, on object: ObjectID, in measuring: MeasuringID) throws(EngineError) -> MeasuredFeature {
        var open = try opened(measuring)
        let feature = try open.find(at: hit, within: distance, on: try objectsOf(open.project)[index(of: object, in: open.project)])
        measurings[measuring] = open
        return feature
    }

    public func addPoint(_ point: SIMD3<Double>, in measuring: MeasuringID) throws(EngineError) -> MeasuredFeature {
        var open = try opened(measuring)
        guard (0..<3).allSatisfy({ point[$0].isFinite }) else { throw EngineError(.invalidArgument, "This point cannot be used for measuring.") }
        defer { measurings[measuring] = open }
        return open.add(.point(point))
    }

    public func surface(of feature: MeasuredFeature.ID, in measuring: MeasuringID) throws(EngineError) -> ObjectMesh {
        try opened(measuring).known(feature).surface
    }

    public func measure(from first: MeasuredFeature.ID, to second: MeasuredFeature.ID, in measuring: MeasuringID) throws(EngineError) -> MeasuringResult {
        let open = try opened(measuring)
        return MockMeasuring.measure(try open.known(first).feature.shape, try open.known(second).feature.shape)
    }

    private func opened(_ measuring: MeasuringID) throws(EngineError) -> MockMeasuring {
        guard let open = measurings[measuring] else { throw EngineError(.invalidArgument, "This measuring is not open.") }
        return open
    }

    /// Not a real 3MF file, only something to share and to open again here: other apps cannot read it.
    public func exportProject(_ project: ProjectID, to url: URL, pictures: PlatePictureSource?) throws(EngineError) {
        guard let pictures else { return try exportProjects([project], to: url, pictures: nil) }
        try exportProjects([project], to: url) { _, picture in pictures(picture) }
    }

    public func exportProjects(_ projects: [ProjectID], to url: URL, pictures: ProjectPictureSource?) throws(EngineError) {
        guard !projects.isEmpty, Set(projects).count == projects.count else {
            throw EngineError(.invalidArgument, projects.isEmpty ? "There is no plate to save." : "A project can only be one plate of the file.")
        }
        if projects.count > 1 {
            for project in projects { try refuseCalibration(project, "Other plates cannot be in the same file as") }
        }
        guard projects.count <= 36 else { throw EngineError(.validationError, "A file can have at most 36 plates.") }
        let calibration = try usableCalibration(of: projects[0])
        let plate = try plate()
        var objects: [MockProjectFile.Object] = [], drawn: [String] = []
        for (number, project) in zip(1..., projects) {
            let placed = try objectsOf(project)
            objects += placed.map { object in
                MockProjectFile.Object(name: object.name, positions: object.onPlate(object.positions), indices: object.indices, own: object.own,
                                       parts: object.parts.map {
                                           .init(name: $0.name, type: $0.type, positions: object.onPlate($0.positions), indices: $0.indices, own: $0.own,
                                                 emboss: $0.emboss, matrix: $0.emboss == nil ? nil : (object.matrix * $0.matrix).numbers)
                                       }, layerRanges: object.layerRanges, painted: object.painted.named, plate: number)
            }
            if let pictures, !draw([.in3MF(.front)], of: placed, on: plate, with: { pictures(project, $0) }).isEmpty {
                drawn.append("Metadata/plate_\(number).png")
            }
        }
        var changes: MockProjectFile.Changes = [:], parents: [String: [String: String]] = [:]
        for (kind, names) in [(PresetKind.printer, [selected.printer]), (.process, [selected.process]), (.filament, selected.filaments)] {
            for (slot, name) in names.enumerated() {
                let test = slot == 0 ? calibration?.settings[kind] ?? [:] : [:]
                let base = base(kind, name), differences = try settings.differences(kind, name, from: base, with: test)
                if !differences.isEmpty { changes[kind.contractName, default: [:]][name] = differences }
                if base != name { parents[kind.contractName, default: [:]][name] = base }
            }
        }
        let file = MockProjectFile(printer: selected.printer, process: selected.process, filaments: selected.filaments,
                                   plateType: plate.type, changes: changes, parents: parents, objects: objects,
                                   plates: projects.map { ownPlates[$0]?.name ?? "" }, plateSettings: projects.map { ownPlates[$0]?.used(on: plate) ?? [:] },
                                   layerActions: projects.map { ownPlates[$0]?.layerActions ?? [] },
                                   picture: drawn.isEmpty ? "none" : drawn.joined(separator: ", "))
        do {
            try file.data().write(to: url, options: .atomic)
        } catch {
            throw EngineError(.fileError, "The project could not be written.")
        }
    }

    private func index(of object: ObjectID, in project: ProjectID) throws(EngineError) -> Int {
        guard let index = try objectsOf(project).firstIndex(where: { $0.id == object }) else {
            throw EngineError(.invalidArgument, "The project has no object with the ID \(object).")
        }
        return index
    }

    // MARK: Slicing

    public func slice(_ project: ProjectID, pictures: PlatePictureSource?, progress: @escaping @Sendable (SliceProgress) -> Void)
        async throws(EngineError) -> any SliceResult {
        guard !isSlicing else { throw EngineError(.busy, "Another slice is running.") }
        // Copy everything the job needs, so the project and the selection can change meanwhile.
        let objects = try objectsOf(project)
        _ = try usableCalibration(of: project)
        let plate = try plate(of: project)
        let selection = selected
        // The only setting the mock's toolpaths follow, and only in the process.
        let layerHeight = try process(of: project).values["layer_height"]?.texts.first.flatMap(Float.init) ?? 0.2
        let heights = try layerHeights()
        let layerActions = ownPlates[project]?.layerActions ?? [], printerValues = try settings(.printer, slot: 0).values
        let plateValues = try process(of: project).values.merging(ownPlates[project]?.used(on: plate) ?? [:]) { $1 }

        // What is below the plate or beside it is not printed.
        let (least, most) = plate.bounds
        let beside = objects.filter { $0.box.min.x > most.x || $0.box.max.x < least.x || $0.box.min.y > most.y || $0.box.max.y < least.y }
        let printed = objects.filter { object in object.box.max.z > 0 && !beside.contains { $0.id == object.id } }

        let drawn = draw(try wantedPictures(), of: printed, on: plate, with: pictures)
        let drawnFor3MF = draw(PlatePicture.View.allCases.map(MockPicture.in3MF), of: printed, on: plate, with: pictures)

        isSlicing = true
        defer { isSlicing = false }

        let boxes = printed.flatMap { object in
            object.parts.filter { $0.type == .part }.map { part in
                let (lo, hi) = object.box(of: part)
                return MockToolpaths.Box(minX: Float(lo.x), minY: Float(lo.y), sizeX: Float(hi.x - lo.x), sizeY: Float(hi.y - lo.y),
                                         height: Float(hi.z), filament: part.own.filament ?? object.own.filament ?? 0)
            }
        }
        try validate(boxes, on: plate)
        for slot in Set(boxes.map(\.filament)).sorted() { try checkFilament(slot, on: plate) }

        let stages = ["Slicing mesh", "Generating walls", "Generating infill", "Generating support material",
                      "Generating skirt and brim", "Generating G-code"]
        for (index, stage) in stages.enumerated() {
            progress(SliceProgress(percent: index * 100 / stages.count, stage: stage))
            try await pause()
            if index == stages.count / 2, let failure = behavior.sliceFailure { throw failure }
        }

        let actions = MockLayerActions(layerActions, boxes: boxes, layerHeight: layerHeight, process: plateValues, printer: printerValues)
        let paths = MockToolpaths.generate(boxes: boxes, settings: .init(layerHeight: layerHeight), actions: actions.byLayer)
        let filament = selection.filaments.first ?? ""
        let summary: [String: Any] = [
            "time": paths.totalTime,
            "layers": paths.layers.count,
            "filaments": paths.usedFilaments,
            "warnings": beside.map {
                ["text": "\"\($0.name)\" is outside the plate and will not be printed.", "setting": NSNull(), "blocking": false] as [String: Any]
            } + printed.flatMap { $0.describeRanges(outside: heights) }.map {
                ["text": $0, "setting": MockLayerRange.height, "blocking": false]
            } + actions.warnings,
            "filename": "\((objects[0].name as NSString).deletingPathExtension)_\(Self.filamentType(base(.filament, filament)))_\(Self.printTime(paths.totalTime)).gcode",
        ]
        let result = MockSliceResult(
            summary: try ContractJSON.decode(SliceSummary.self, from: ContractJSON.encode(summary), function: "sc_result_summary_json"),
            moves: paths.moves, layers: paths.layers,
            header: ["generated by MockEngine, not for printing", "printer: \(selection.printer)",
                     "process: \(selection.process)", "filament: \(filament)"] + drawn.flatMap(\.header),
            pictures: drawnFor3MF.map(\.entry))
        progress(SliceProgress(percent: 100, stage: "Done"))
        return result
    }

    /// The pictures for the G-code. Printers of Bambu Lab want none.
    private func wantedPictures() throws(EngineError) -> [MockPicture] {
        guard fixture.printers.first(where: { $0.name == selected.printer })?.vendor != "BBL" else { return [] }
        return try settings(.printer, slot: 0).values["thumbnails"]?.texts.first.map(MockPicture.list) ?? []
    }

    /// Those the source has. They are not kept: the mock's files only say which ones a real file would have.
    private func draw(_ wanted: [MockPicture], of objects: [MockObject], on plate: BuildPlate, with source: PlatePictureSource?) -> [MockPicture] {
        guard let source, !objects.isEmpty else { return [] }
        let (least, most) = plate.bounds
        return wanted.filter { picture in
            // All of the plate, in the middle of the picture.
            let width = Double(picture.width), height = Double(picture.height)
            let pixel = max((most.x - least.x) / width, (most.y - least.y) / height)
            let x = (least.x + most.x) / 2, y = (least.y + most.y) / 2
            let drawn = source(PlatePicture(
                view: picture.view, width: picture.width, height: picture.height,
                area: (PlatePoint(x: x - width * pixel / 2, y: y - height * pixel / 2), PlatePoint(x: x + width * pixel / 2, y: y + height * pixel / 2)),
                objects: objects.map { object in
                    // The colour the engine starts with. The mock's filaments all have it.
                    let number = { (bits: UInt64) in UInt8(truncatingIfNeeded: object.id >> bits) }
                    return .init(id: object.id, matrix: object.matrix,
                                 color: picture.view == .topFlat ? [number(0), number(8), number(16), 255] : [0x26, 0xA6, 0x9A, 255])
                }))
            return drawn?.count == picture.width * picture.height * 4
        }
    }

    private func pause() async throws(EngineError) {
        do {
            if behavior.stepDelay > .zero {
                try await Task.sleep(for: behavior.stepDelay)
            } else {
                try Task.checkCancellation()
            }
        } catch {
            throw EngineError(.canceled, "Slicing was canceled.")
        }
    }

    private func validate(_ boxes: [MockToolpaths.Box], on plate: BuildPlate) throws(EngineError) {
        guard !boxes.isEmpty else {
            throw EngineError(.validationError, "There is nothing to slice. Add a model to the plate first.")
        }
        if boxes.contains(where: { Double($0.height) > plate.height }) {
            throw EngineError(.validationError, "An object is taller than the printer can print.", settingKey: "printable_height")
        }
        let (lo, hi) = plate.bounds
        if boxes.contains(where: { Double($0.minX) < lo.x || Double($0.minY) < lo.y
                || Double($0.minX + $0.sizeX) > hi.x || Double($0.minY + $0.sizeY) > hi.y }) {
            throw EngineError(.validationError, "An object is outside the plate.", settingKey: "printable_area")
        }
    }

    /// The setting with the bed temperature for each plate type; 0 means that the filament does not fit it.
    private static let bedTemperatures = [
        "Cool Plate": "cool_plate_temp", "Engineering Plate": "eng_plate_temp", "High Temp Plate": "hot_plate_temp",
        "Textured PEI Plate": "textured_plate_temp", "Textured Cool Plate": "textured_cool_plate_temp",
        "Supertack Plate": "supertack_plate_temp",
    ]

    private func checkFilament(_ slot: Int, on plate: BuildPlate) throws(EngineError) {
        guard !plate.types.isEmpty, let key = Self.bedTemperatures[plate.type],
              try settings(.filament, slot: slot).values[key]?.texts.first == "0" else { return }
        throw EngineError(.validationError, "Plate 1: \(plate.type) does not support filament \(slot + 1)")
    }

    // MARK: Contract JSON

    private func vendorsJSON() -> String {
        ContractJSON.encode(fixture.vendors.map { ["id": $0.id, "name": $0.name, "installed": installedVendors.contains($0.id)] })
    }

    private func presetsJSON(_ kind: PresetKind) -> String {
        let list: [[String: Any]]
        switch kind {
        case .printer:
            list = available(fixture.printers).map {
                describe($0, selected: $0.name == selected.printer).merging(["model": $0.model, "nozzle": $0.nozzle]) { $1 }
            }
        case .filament:
            list = available(fixture.filaments).map { describe($0, selected: selected.filaments.contains($0.name)) }
        case .process:
            list = available(fixture.processes).map { describe($0, selected: $0.name == selected.process) }
        }
        return ContractJSON.encode(list)
    }

    private func describe(_ preset: some FixturePreset, selected: Bool) -> [String: Any] {
        var item: [String: Any] = ["name": preset.name, "vendor": preset.vendor, "system": preset.parent == nil,
                                   "compatible": preset.fits(basePrinter), "selected": selected]
        if let parent = preset.parent {
            item["vendor"] = NSNull()
            item["parent"] = parent
        }
        return item
    }

    private func selectionJSON() -> String {
        ContractJSON.encode(["printer": selected.printer, "process": selected.process, "filaments": selected.filaments])
    }

    // MARK: Helpers

    /// Presets of installed vendors, plus library presets whose vendor is not listed (like OrcaFilamentLibrary).
    private func available<P: FixturePreset>(_ presets: [P]) -> [P] {
        let listed = Set(fixture.vendors.map(\.id))
        return presets.filter { installedVendors.contains($0.vendor) || !listed.contains($0.vendor) }
    }

    private func fits<P: FixturePreset>(_ name: String, in presets: [P]) -> Bool {
        available(presets).contains { $0.name == name && $0.fits(basePrinter) }
    }

    /// Presets name the printers of the system they fit. A person's own printer takes what fits the one it is based on.
    private var basePrinter: String { base(.printer, selected.printer) }

    private func checkCompatible<P: FixturePreset>(_ name: String, in presets: [P], kind: String) throws(EngineError) {
        guard let preset = available(presets).first(where: { $0.name == name }) else {
            throw EngineError(.presetError, "There is no \(kind) preset named \(name).")
        }
        guard preset.fits(basePrinter) else {
            throw EngineError(.presetError, "\(name) does not fit \(selected.printer).")
        }
    }

    private func objectsOf(_ project: ProjectID) throws(EngineError) -> [MockObject] {
        guard let list = projects[project] else {
            throw EngineError(.invalidArgument, "The project does not exist.")
        }
        return list
    }

    private func numbers(_ v: SIMD3<Double>) -> [Double] { [v.x, v.y, v.z] }

    static func filamentType(_ preset: String) -> String {
        ["PETG", "PLA", "ABS", "ASA", "TPU", "PA", "PC"].first { preset.contains($0) } ?? "PLA"
    }

    /// Like upstream's file names: "20m34s", "1h5m12s".
    static func printTime(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        let h = total / 3600, m = total % 3600 / 60, s = total % 60
        return h > 0 ? "\(h)h\(m)m\(s)s" : (m > 0 ? "\(m)m\(s)s" : "\(s)s")
    }
}

extension BuildPlate {
    var middle: SIMD3<Double> {
        let (lo, hi) = bounds
        return [(lo.x + hi.x) / 2, (lo.y + hi.y) / 2, 0]
    }
}

/// What MockEngine writes in place of a 3MF project.
private struct MockProjectFile: Codable {
    struct Part: Codable {
        let name: String
        let type: ModelPart.PartType
        let positions: [Float]
        let indices: [UInt32]
        var own: MockOwnSettings?
        var emboss: MockEmboss?
        /// To the plate. Only for a text or a drawing.
        var matrix: [Double]?

        var mesh: MeshFileReader.Mesh { MockProjectFile.mesh(positions, indices) }
    }

    struct Object: Codable {
        let name: String
        /// As it stands on the plate, three numbers for each corner. Only the printed parts.
        let positions: [Float]
        let indices: [UInt32]
        var own: MockOwnSettings?
        /// One part with the shape of the object when nil.
        var parts: [Part]?
        var layerRanges: [MockLayerRange]?
        /// See `MockPaint`.
        var painted: [String: [Int: Int]]?
        /// The number of its plate, 1 when nil.
        var plate: Int?

        var mesh: MeshFileReader.Mesh { MockProjectFile.mesh(positions, indices) }
        var allParts: [Part] { parts ?? [Part(name: name, type: .part, positions: positions, indices: indices)] }
    }

    private static func mesh(_ positions: [Float], _ indices: [UInt32]) -> MeshFileReader.Mesh {
        let points = stride(from: 0, to: positions.count - 2, by: 3).map { (i: Int) -> SIMD3<Float> in SIMD3(positions[i], positions[i + 1], positions[i + 2]) }
        return .init(positions: points, indices: indices)
    }

    /// By kind and preset.
    typealias Changes = [String: [String: [String: SettingValue]]]

    private static let title = "Written by MockEngine, not a 3MF file.\n"

    let printer: String
    let process: String
    let filaments: [String]
    let plateType: String
    /// From the preset itself, or from its parent when it has one.
    let changes: Changes
    /// Of a person's own presets, by kind and preset.
    let parents: [String: [String: String]]?
    let objects: [Object]
    /// The names of the plates. One without a name when nil.
    var plates: [String]?
    /// The settings of their own, one for each of `plates`.
    var plateSettings: [[String: SettingValue]]?
    /// What happens at their layers, one list for each of `plates`.
    var layerActions: [[LayerAction]]?
    let picture: String

    /// The document of `sc_file_plates_json`.
    var plateList: [[String: Any]] {
        (plates ?? [""]).enumerated().map { index, name in
            ["number": index + 1, "name": name, "objects": objects.filter { $0.plate ?? 1 == index + 1 }.map(\.name),
             "settings": plateSettings?[index].keys.sorted() ?? []] as [String: Any]
        }
    }

    func data() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return Data(Self.title.utf8) + (try encoder.encode(self))
    }

    /// Nil when the file has no settings. The mock cannot read real 3MF files, so it finds none in them.
    static func read(_ url: URL) throws(EngineError) -> MockProjectFile? {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else {
            throw EngineError(.fileError, "\(url.lastPathComponent) cannot be read.")
        }
        guard url.pathExtension.lowercased() == "3mf", !data.starts(with: Data("PK".utf8)) else { return nil }
        guard data.starts(with: Data(title.utf8)),
              let file = try? JSONDecoder().decode(Self.self, from: data.dropFirst(title.utf8.count)) else {
            throw EngineError(.fileError, "This is not a 3MF file, or it is damaged.")
        }
        return file
    }
}

private struct MockPicture {
    let width: Int
    let height: Int
    var format = "PNG"
    var view = PlatePicture.View.front

    static func in3MF(_ view: PlatePicture.View) -> MockPicture { MockPicture(width: 512, height: 512, view: view) }

    /// Its name in a 3MF with a sliced plate.
    var entry: String {
        switch view {
        case .front: "Metadata/plate_1.png"
        case .frontFlat: "Metadata/plate_no_light_1.png"
        case .top: "Metadata/top_1.png"
        case .topFlat: "Metadata/pick_1.png"
        }
    }

    /// From the setting, for example "48x48/PNG, 300x300/QOI".
    static func list(_ setting: String) -> [MockPicture] {
        setting.split(separator: ",").compactMap { item in
            let parts = item.trimmingCharacters(in: .whitespaces).split(separator: "/"), size = parts.first?.split(separator: "x").compactMap { Int($0) }
            guard let size, size.count == 2 else { return nil }
            return MockPicture(width: size[0], height: size[1], format: parts.count > 1 ? String(parts[1]) : "PNG")
        }
    }

    /// Like the block in real G-code, but empty.
    var header: [String] {
        let tag = format == "PNG" ? "thumbnail" : "thumbnail_\(format)"
        return ["\(tag) begin \(width)x\(height) 0", "\(tag) end"]
    }
}

/// An object as read from its file, around its own centre, and its place on the plate.
struct MockObject: Sendable {
    var id: ObjectID
    var name: String
    /// Of the printed parts.
    private(set) var positions: [SIMD3<Double>] = []
    private(set) var indices: [UInt32] = []
    /// The middle of the printed parts, around which it is turned.
    private var middle = SIMD3<Double>.zero
    var parts: [MockPart]
    var own: MockOwnSettings
    var layerRanges: [MockLayerRange] = []
    var painted: MockPaint = [:]
    /// What its file says about it.
    private(set) var source: MockFileObject?
    private(set) var placement: ObjectPlacement
    private(set) var matrix = matrix_identity_double4x4
    /// Around the object as it stands on the plate.
    private(set) var box = (min: SIMD3<Double>.zero, max: SIMD3<Double>.zero)

    init(id: ObjectID, name: String, parts: [MockPart], center: SIMD2<Double>, source: MockFileObject? = nil) {
        self.init(id: id, name: name, parts: parts, own: MockOwnSettings(filament: 0), placement: ObjectPlacement(position: [center.x, center.y, 0]))
        self.source = source
    }

    /// From parts that are around the object's centre.
    init(id: ObjectID, name: String, parts: [MockPart], own: MockOwnSettings, placement: ObjectPlacement) {
        (self.id, self.name, self.parts, self.own, self.placement) = (id, name, parts, own, placement)
        joinParts()
        place(placement)
    }

    private mutating func joinParts() {
        let printed = parts.filter { $0.type == .part }
        positions = printed.flatMap(\.positions)
        indices = printed.reduce(into: (list: [UInt32](), corners: UInt32(0))) { all, part in
            all.list += part.indices.map { [corners = all.corners] in $0 + corners }
            all.corners += UInt32(part.positions.count)
        }.list
        let (lo, hi) = Self.box(positions)
        middle = (lo + hi) / 2
    }

    /// In the same place. What was painted, and what the file says, belongs to the old triangles.
    mutating func replaceParts(_ new: [MockPart]) {
        parts = new
        (painted, source) = ([:], nil)
        joinParts()
        settle()
    }

    /// Puts them into the order of the contract. Parts keep what is painted on them. What the file says only fits the same parts.
    mutating func changeParts(_ new: [MockPart], keepsSource: Bool = false) {
        var paints: [PartID: MockPaint] = [:], first = 0
        for part in parts where part.type == .part {
            let triangles = first..<(first + part.indices.count / 3)
            paints[part.id] = painted.mapValues { values in
                Dictionary(uniqueKeysWithValues: values.filter { triangles.contains($0.key) }.map { ($0.key - triangles.lowerBound, $0.value) })
            }
            first = triangles.upperBound
        }
        let order: [ModelPart.PartType] = [.part, .negative, .modifier, .supportBlocker, .supportEnforcer, .seam]
        parts = order.flatMap { type in new.filter { $0.type == type } }
        (painted, first) = ([:], 0)
        for index in parts.indices {
            let paint = paints[parts[index].id] ?? parts[index].hiddenPaint
            parts[index].hiddenPaint = parts[index].type == .part ? [:] : paint
            guard parts[index].type == .part else { continue }
            for (kind, values) in paint where !values.isEmpty {
                painted[kind, default: [:]].merge(values.map { ($0.key + first, $0.value) }) { $1 }
            }
            first += parts[index].indices.count / 3
        }
        if !keepsSource { source = nil }
        joinParts()
        settle()
    }

    /// After its printed parts have changed. The object stays where it is, unless it would float.
    private mutating func settle() {
        box = Self.box(positions.lazy.map { [self] in onPlate($0) })
        if box.min.z > 0 {
            matrix[3].z -= box.min.z
            box = (SIMD3(box.min.x, box.min.y, 0), SIMD3(box.max.x, box.max.y, box.max.z - box.min.z))
        }
        let now = onPlate(middle)
        placement.position = [now.x, now.y, abs(box.min.z) < 1e-6 ? 0 : box.min.z]
    }

    mutating func simplify(to limit: SimplifyLimit) {
        var simpler = parts, changed = false
        for (index, part) in parts.enumerated() where part.type == .part {
            guard let mesh = MockSimplify.simplify((part.positions, part.indices), to: limit) else { continue }
            (simpler[index].positions, simpler[index].indices) = mesh
            changed = true
        }
        if changed { replaceParts(simpler) }
    }

    mutating func place(_ wanted: ObjectPlacement) {
        let shape = wanted.rotationMatrix * simd_double3x3(diagonal: wanted.scale)
        let (lo, hi) = Self.box(positions.lazy.map { shape * $0 })
        let height = min(wanted.position.z, 0) // nothing floats
        let middle = shape * middle, offset = SIMD3(wanted.position.x - middle.x, wanted.position.y - middle.y, height - lo.z)
        matrix = simd_double4x4(columns: (SIMD4(shape[0], 0), SIMD4(shape[1], 0), SIMD4(shape[2], 0), SIMD4(offset, 1)))
        box = (lo + offset, hi + offset)
        placement = ObjectPlacement(position: [wanted.position.x, wanted.position.y, height], rotation: ObjectPlacement.angles(of: wanted.rotationMatrix),
                                    scale: wanted.scale)
    }

    func onPlate(_ p: SIMD3<Double>) -> SIMD3<Double> {
        let p = matrix * SIMD4(p, 1)
        return [p.x, p.y, p.z]
    }

    /// Three numbers for each corner.
    func onPlate(_ positions: [SIMD3<Double>]) -> [Float] {
        positions.flatMap { p in
            let p = onPlate(p)
            return [Float(p.x), Float(p.y), Float(p.z)]
        }
    }

    func box(of part: MockPart) -> (min: SIMD3<Double>, max: SIMD3<Double>) {
        Self.box(part.positions.lazy.map { onPlate($0) })
    }

    static func box(_ points: some Sequence<SIMD3<Double>>) -> (min: SIMD3<Double>, max: SIMD3<Double>) {
        points.reduce((min: SIMD3(repeating: .infinity), max: SIMD3(repeating: -.infinity))) {
            (pointwiseMin($0.min, $1), pointwiseMax($0.max, $1))
        }
    }
}

// MARK: Fixture file

private protocol FixturePreset {
    var name: String { get set }
    /// Of a person's own preset: the vendor of its parent.
    var vendor: String { get }
    /// What a person's own preset is based on. Nil for presets of the system.
    var parent: String? { get set }
    func fits(_ printer: String) -> Bool
}

extension Array where Element: FixturePreset {
    /// Adds a copy as a person's own preset. It replaces one with the same name.
    fileprivate mutating func save(_ old: String, as name: String) {
        guard name != old, var copy = first(where: { $0.name == old }) else { return }
        copy.parent = copy.parent ?? copy.name
        copy.name = name
        removeAll { $0.name == name }
        append(copy)
    }
}

private struct PresetFixture: Decodable, Sendable {
    struct VendorEntry: Decodable, Sendable {
        let id: String
        let name: String
        let installed: Bool
    }

    struct Printer: Decodable, Sendable, FixturePreset {
        var name: String
        let vendor: String
        var parent: String?
        let model: String
        let nozzle: String
        func fits(_ printer: String) -> Bool { true }
    }

    struct Dependent: Decodable, Sendable, FixturePreset {
        var name: String
        let vendor: String
        var parent: String?
        let compatiblePrinters: [String]
        func fits(_ printer: String) -> Bool { compatiblePrinters.contains(printer) }
    }

    struct Selection: Decodable, Sendable {
        var printer: String
        var process: String
        var filaments: [String]
    }

    let engineVersion: String
    let vendors: [VendorEntry]
    var printers: [Printer]
    var filaments: [Dependent]
    var processes: [Dependent]
    let selection: Selection
}
