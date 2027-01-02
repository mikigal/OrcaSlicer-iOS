import CSlicerCore
import Foundation
import Testing
@testable import SlicerEngine

/// Our Swift types against slicer_core.h. These fail when the contract changes in a way the app does not follow.
struct ContractTests {
    private final class BundleToken {}

    private func sample<T: Decodable>(_ type: T.Type, _ file: String) throws -> T {
        let url = try #require(Bundle(for: BundleToken.self).url(forResource: "ContractSamples", withExtension: nil))
        let json = try String(contentsOf: url.appending(path: file), encoding: .utf8)
        return try ContractJSON.decode(type, from: json, function: file)
    }

    @Test func contractVersionIsTheOneWeWereWrittenFor() {
        #expect(SC_CONTRACT_VERSION == 23)
    }

    @Test func statusesMapBothWays() {
        #expect(EngineError.Kind(status: SC_OK) == nil)
        for kind in EngineError.Kind.allCases {
            #expect(EngineError.Kind(status: kind.status) == kind)
        }
        #expect(EngineError.Kind.allCases.count == Int(SC_INTERNAL_ERROR.rawValue))
    }

    @Test func enumsHaveTheContractValues() {
        for kind in PresetKind.allCases {
            let c: sc_preset_kind = switch kind {
            case .printer: SC_PRESET_PRINTER
            case .filament: SC_PRESET_FILAMENT
            case .process: SC_PRESET_PROCESS
            }
            #expect(UInt32(kind.rawValue) == UInt32(c.rawValue))
        }
        for move in PreviewMoveType.allCases { #expect(UInt32(move.rawValue) == UInt32(move.cValue.rawValue)) }
        for role in PreviewRole.allCases { #expect(UInt32(role.rawValue) == UInt32(role.cValue.rawValue)) }
        for value in PreviewValue.allCases { #expect(value.rawValue == value.cValue.rawValue) }
        #expect([SC_PAINT_SUPPORTS, SC_PAINT_SEAM, SC_PAINT_FILAMENTS, SC_PAINT_FUZZY_SKIN].map { Int32($0.rawValue) } == PaintKind.allCases.map(\.rawValue))
    }

    @Test func previewStructsHaveTheDocumentedLayout() {
        #expect(MemoryLayout<sc_preview_move>.size == 32)
        #expect(MemoryLayout<sc_preview_move>.stride == 32)
        #expect(MemoryLayout<sc_preview_move>.offset(of: \.layer) == 24)
        #expect(MemoryLayout<sc_preview_move>.offset(of: \.move) == 28)
        #expect(MemoryLayout<sc_preview_layer>.stride == 16)
    }

    @Test func vendorsDecode() throws {
        let vendors = try sample([Vendor].self, "vendors.json")
        #expect(vendors.map(\.id) == ["BBL", "Broken"])
        #expect(vendors.map { $0.error == nil } == [true, false])
    }

    @Test func presetsDecode() throws {
        let printer = try #require(try sample([Preset].self, "presets-printer.json").first)
        #expect(printer.model == "Bambu Lab X1 Carbon")
        #expect(printer.nozzle == "0.4")
        let filament = try #require(try sample([Preset].self, "presets-filament.json").first)
        #expect(filament.compatible && filament.system && !filament.selected)
        #expect(filament.model == nil && filament.parent == nil && filament.attached == nil)

        let own = try sample([Preset].self, "presets-user.json")
        #expect(own.allSatisfy { !$0.system && $0.vendor == nil })
        #expect(own.map(\.parent) == ["Bambu Lab X1 Carbon 0.4 nozzle", nil])
        #expect(own.map(\.attached) == [nil, .init(filaments: ["Workshop PLA"], processes: [])])
    }

    @Test func presetNameChecksDecode() throws {
        let long = #"{"problem": "The name is too long.", "exists": false}"#, taken = #"{"problem": null, "exists": true}"#
        #expect(try ContractJSON.decode(PresetNameCheck.self, from: long, function: "test") == .init(problem: "The name is too long.", exists: false))
        #expect(try ContractJSON.decode(PresetNameCheck.self, from: taken, function: "test") == .init(problem: nil, exists: true))
    }

    @Test func actionsAtLayersDecode() throws {
        let json = #"[{"height": 6, "type": "pause", "filament": null, "text": "Put in the magnet"}, {"height": 10.2, "type": "filament", "filament": 1, "text": null}, {"height": 12, "type": "new", "filament": null, "text": null}]"#
        #expect(try ContractJSON.decode([LayerAction].self, from: json, function: "test") == [
            LayerAction(height: 6, type: .pause, text: "Put in the magnet"), LayerAction(height: 10.2, type: .filament, filament: 1), LayerAction(height: 12, type: .other),
        ])
    }

    @Test func filesWithPresetsDecode() throws {
        let presets = try sample(FilePresets.self, "presets-file.json").presets
        #expect(presets.map(\.kind) == [.printer, nil] && presets.map(\.vendor) == ["BBL", nil] && presets.map(\.imported) == [true, false])
        #expect(presets[0].gcode == ["machine_start_gcode"] && presets[0].warnings.map(\.setting) == ["post_process"] && presets[0].problem == nil)
        #expect(presets[1].problem == "This preset is damaged." && presets[1].parent == nil)

        // The core tells an empty list from a missing one.
        let names = PresetNames(printers: ["My \"X1C\""], processes: [])
        #expect(try JSONDecoder().decode([String: [String]].self, from: Data(ContractJSON.encode(names).utf8)) == ["printers": ["My \"X1C\""], "processes": []])
        #expect(try ContractJSON.decode(PresetNames.self, from: ContractJSON.encode(names), function: "test") == names)
    }

    @Test func selectionDecodes() throws {
        #expect(try sample(PresetSelection.self, "selection.json").filaments == ["Bambu PLA Basic @BBL X1C"])
    }

    @Test func fileSettingsDecode() throws {
        let settings = try #require(try sample(FileSettings?.self, "file-settings.json"))
        #expect(settings.printer == "My X1C" && settings.vendor == "BBL" && settings.installed)
        #expect(try ContractJSON.decode(FileSettings?.self, from: "null", function: "test") == nil)
        let unknown = #"{"printer": "P", "process": "", "filaments": [], "vendor": null, "installed": false}"#
        #expect(try ContractJSON.decode(FileSettings?.self, from: unknown, function: "test")?.vendor == nil)

        let applied = try sample(AppliedFileSettings.self, "file-settings-applied.json")
        #expect(applied.printer.name == "My X1C" && applied.printer.preset == "Bambu Lab X1 Carbon 0.4 nozzle")
        #expect(applied.filaments.count == 1 && applied.gcode == ["machine_start_gcode"])
        #expect(applied.warnings.map(\.setting) == ["post_process", nil])
    }

    @Test func calibrationsDecode() throws {
        let all = try sample([Calibration].self, "calibrations.json"), pattern = try #require(all.first)
        #expect(all.map(\.kind) == [.pressureAdvancePattern, .inputShapingFrequency] && pattern.group == "Pressure advance")
        #expect(pattern.problem == nil && all[1].problem != nil && all[1].fields.isEmpty)
        #expect(pattern.fields.map(\.type) == [.choice, .number, .number, .number, .numbers, .numbers])
        let extruder = pattern.fields[0], start = pattern.fields[1], speeds = pattern.fields[5]
        #expect(extruder.value == .text("direct") && extruder.choices?.map(\.value) == ["direct", "bowden"] && extruder.choices?[0].values?["start"] == .text("0"))
        #expect(start.min == 0 && start.max == nil && start.step == nil && start.choices == nil)
        #expect(speeds.key == "speeds" && speeds.value == .list([]))

        let check = try sample(CalibrationCheck.self, "calibration-check.json")
        #expect(check.problem == nil && check.values["start"] == .text("270") && check.notes.count == 1)

        let info = try sample(CalibrationInfo?.self, "calibration.json"), known = try #require(info)
        #expect(known.kind == .temperature && known.filament == "Bambu PLA Basic @BBL X1C" && known.problem == nil)
        #expect(known.settings.filament["nozzle_temperature"] == .list(["220", "220"]) && known.reading.fields[0].max == 220)
        #expect(known.data["linear"] == .flag(false) && known.data["variant"] == .number(0))
        #expect(try ContractJSON.decode(CalibrationInfo?.self, from: "null", function: "test") == nil)
        let again = try ContractJSON.decode(CalibrationInfo.self, from: ContractJSON.encode(known), function: "test")
        #expect(again == known)

        let results = try sample([CalibrationResult].self, "calibration-result.json")
        #expect(results.map(\.kind) == [.filament, .filament] && results.map(\.id) == ["filament.enable_pressure_advance", "filament.pressure_advance"])
        #expect(results[1].value == .list(["0.034", "0.02"]) && results[1].before == .list(["0.02", "0.02"]))
    }

    @Test func settingDefinitionsDecode() throws {
        let list = try sample([SettingDefinition].self, "setting-definitions.json")
        #expect(list.map(\.type) == [.float, .enum, .float, .string, .string])
        let height = list[0], hop = list[2]
        #expect(height.presets == [.process] && height.mode == .simple && height.unit == "mm")
        #expect(height.min == 0 && height.max == nil && !height.isList && !height.isNullable)
        #expect(height.defaultValue == .text("0.2"))
        #expect(list[1].values.count == list[1].valueLabels.count)
        #expect(hop.isList && hop.isNullable && hop.scope == .variant && hop.defaultValue == .list(["0.4"]))
        #expect(list[4].presets == [.filament, .process] && list[4].scope == nil)
    }

    @Test func settingsDecode() throws {
        let settings = try sample(PresetSettings.self, "settings.json")
        #expect(settings.values["outer_wall_speed"] == .list(["200", "350"]))
        #expect(settings.changed == ["layer_height": .text("0.2")])
        #expect(settings.variants.map(\.extruder) == [0, 0])
    }

    @Test func settingValuesEncode() {
        #expect(ContractJSON.encode(.text("a\n\"b")) == "\"a\\n\\\"b\"")
        #expect(ContractJSON.encode(.list(["1", "nil"])) == "[\"1\",\"nil\"]")
    }

    @Test func plateDecodes() throws {
        let plate = try sample(BuildPlate.self, "plate.json")
        #expect(plate.bounds.max == PlatePoint(x: 256, y: 256))
        #expect(plate.exclude.count == 4)
        #expect(plate.height == 250)
        #expect(plate.type == "Cool Plate")
        #expect(plate.types.map(\.label) == ["Smooth Cool Plate", "Textured PEI Plate"])
    }

    @Test func objectsDecode() throws {
        let object = try #require(try sample([ModelObject].self, "objects.json").first)
        #expect(object.id == 12 && object.size == [20, 20, 20])
        #expect(object.placement == ObjectPlacement(position: [128, 128, 0], rotation: [0, 0, 45], scale: [1, 1, 2]))
        #expect(object.matrix.columns.3 == [128, 128, 20, 1])
        #expect(object.filament == 1 && object.changed == ["wall_loops"] && object.painted == [.supports, .fuzzySkin])
        #expect(object.parts.map(\.type) == [.part, .modifier, .supportBlocker] && object.parts.map(\.filament) == [nil, 2, nil])
        #expect(object.parts.map(\.hasSettings) == [true, true, false])
        let modifier = object.parts[1]
        #expect(modifier.size == [10, 20, 30] && modifier.matrix.columns.3 == [130, 128, 15, 1] && modifier.matrix.columns.2.z == 3)
        #expect(modifier.placement == ObjectPlacement(position: [130, 128, 15], rotation: [0, 0, 90], scale: [1, 2, 3]))
        #expect(object.layerRanges == [LayerRange(id: 16, from: 0, to: 5.5, filament: nil, changed: ["layer_height"])])
        #expect(object.fileContent == [.settings, .places])
        #expect(FileContent.settings.rawValue == SC_FILE_SETTINGS.rawValue && FileContent.painting.rawValue == SC_FILE_PAINTING.rawValue)
        #expect(FileContent.places.rawValue == SC_FILE_PLACES.rawValue)
    }

    @Test func objectSettingsDecode() throws {
        let settings = try sample(ObjectSettings.self, "object-settings.json")
        #expect(settings.values["wall_loops"] == .text("4") && settings.changed["outer_wall_speed"] == .list(["200", "350"]))
        #expect(settings.variants.count == 2)
    }

    @Test func filePlatesDecode() throws {
        let plates = try sample([FilePlate].self, "file-plates.json")
        #expect(plates.map(\.number) == [1, 2] && plates[1].name == "Lids" && plates[1].objects.count == 2 && plates[1].settings == ["spiral_mode"])
    }

    @Test func summaryDecodes() throws {
        let summary = try sample(SliceSummary.self, "summary.json")
        #expect(summary.time == 1234.5)
        #expect(summary.filaments.first?.weight == 4.5)
        #expect(summary.warnings.map(\.setting) == ["layer_height", nil])
        #expect(summary.warnings.map(\.blocking) == [false, true])
    }

    @Test func malformedJSONBecomesAnInternalError() {
        #expect {
            try ContractJSON.decode([Vendor].self, from: "{", function: "sc_vendors_json")
        } throws: { ($0 as? EngineError)?.kind == .internalError }
    }
}
