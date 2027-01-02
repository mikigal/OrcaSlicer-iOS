import Foundation
import SlicerEngine

/// What a printer has said about itself so far. Newer models and the X1 always send everything, the P1 and A1 series only
/// what has changed.
///
/// The names of the fields and what they mean are from upstream's `MachineObject::parse_json` and `DeviceCore`.
struct BambuReport: Sendable, Equatable {
    private(set) var print = JSON.object([:])
    /// The answer to `get_version`.
    private(set) var info = JSON.object([:])
    /// Everything was sent at least once.
    private(set) var isComplete = false
    /// The stage that was there when a print was stopped. The printer goes on naming it although nothing happens any more
    /// (ha-bambulab, unofficial).
    private var leftStage: Int?

    /// Takes over a message. False when it says nothing about the state.
    mutating func take(_ message: JSON) -> Bool {
        if let info = message["info"], info["command"] == "get_version", info["module"]?.list?.isEmpty == false {
            self.info = info
            return true
        }
        guard let new = message["print"], new["command"] == "push_status" else { return false }
        let before = print["gcode_state"]
        defer { if print["gcode_state"] != "FAILED" { leftStage = nil } else if before != "FAILED" { leftStage = stage } }
        switch new["msg"]?.int {
        case 0:
            print = new
            isComplete = true
        case nil:
            // Upstream takes a message without `msg` for a complete one. Merging does no harm if it is, and does not lose
            // anything if it is not.
            print.merge(new)
            if new["gcode_state"] != nil, new["ams"] != nil || new["vt_tray"] != nil || new["vir_slot"] != nil { isComplete = true }
        default: print.merge(new)
        }
        return true
    }

    // MARK: Who it is

    var identity: PrinterIdentity {
        let main = module("ota")
        return PrinterIdentity(model: model, serialNumber: main?["sn"]?.text.flatMap { $0.isEmpty ? nil : $0 }, firmware: main?["sw_ver"]?.text)
    }

    private func module(_ name: String) -> JSON? { info["module"]?.list?.first { $0["name"]?.text == name } }

    /// Newer firmware says its name. For older one the board and the project number tell the model (from ha-bambulab, unofficial).
    private var model: String? {
        let modules = info["module"]?.list ?? []
        if let name = modules.lazy.compactMap({ $0["product_name"]?.text }).first(where: { $0.hasPrefix("Bambu Lab ") }) {
            return name == "Bambu Lab X1C" ? "Bambu Lab X1 Carbon" : name
        }
        let board = modules.first { $0["hw_ver"]?.text?.hasPrefix("AP0") == true }
        switch (board?["hw_ver"]?.text, board?["project_name"]?.text ?? "") {
        case ("AP02", _): return "Bambu Lab X1E"
        case (_, "N1"): return "Bambu Lab A1 mini"
        case ("AP04", "C11"): return "Bambu Lab P1P"
        case ("AP04", "C12"): return "Bambu Lab P1S"
        case ("AP05", "N2S"): return "Bambu Lab A1"
        case ("AP05", ""): return "Bambu Lab X1 Carbon"
        default: return nil
        }
    }

    /// What is known about the model. nil for a new one, and before the printer has told its name.
    var abilities: BambuModel? { model.flatMap { BambuModel.all[$0] } }

    /// The printer wants orders that are signed by Bambu Lab's own programs, so Developer Mode is off: bit 29 of `fun`, known
    /// from ha-bambulab only. Firmware without this field is older than the signatures.
    var needsSignedOrders: Bool {
        guard let text = print["fun"]?.text, let bits = UInt64(text, radix: 16) else { return false }
        return bits & 1 << 29 != 0
    }

    // MARK: Camera

    /// Where the live picture comes from. nil as long as only the model can tell and is not known yet.
    ///
    /// The fields and their order are from upstream's `MachineObject::parse_json`, and so are the models: `liveview` in
    /// resources/printers.
    var camera: BambuCameraSource? {
        let camera = print["ipcam"]
        if let isThere = camera?["ipcam_dev"]?.int, isThere != 1 { return .missing }
        if let url = camera?["rtsp_url"]?.text, !url.isEmpty {
            return url == "disable" ? .off : url.hasPrefix("rtsps") ? .video : .unencrypted
        }
        switch camera?["liveview"]?["local"]?.text {
        case "local": return .pictures
        case "rtsps": return .video
        case "rtsp": return .unencrypted
        case "disabled": return .off
        default: break
        }
        guard info["module"] != nil else { return nil }
        // The others say it in `rtsp_url`, and if they do not, their firmware is too old.
        return ["Bambu Lab A1", "Bambu Lab A1 mini", "Bambu Lab A2L", "Bambu Lab P1P", "Bambu Lab P1S"].contains(model) ? .pictures : .unknown
    }

    // MARK: State

    private var stage: Int? { print["stg_cur"]?.int }
    var errorCode: Int { print["print_error"]?.int ?? 0 }

    /// Why the last print did not start or finish.
    func failure(_ texts: BambuErrorTexts, serialNumber: String?) -> String? {
        if errorCode != 0 { return texts.text(for: errorCode, serialNumber: serialNumber) }
        return print["gcode_state"] == "FAILED" ? "The print did not finish." : nil
    }

    /// Also while it is paused or still reads the file.
    var isPrinting: Bool { ["RUNNING", "PAUSE", "PREPARE", "SLICING"].contains(print["gcode_state"]?.text) }

    /// What the AMS is doing, as in upstream's `_parse_ams_status`. 0 is nothing, 1 a change of filament, 3 the help with the
    /// filament that it gives all the time. Without an AMS some printers do not have the field.
    private var amsStatus: Int { (print["ams_status"]?.int ?? 0) >> 8 & 255 }

    /// Filament is being loaded or unloaded, or a person has to help with it. Upstream starts no print then. A P1S has refused one
    /// because "filament loading/unloading not completed".
    var isChangingFilament: Bool { amsStatus == 1 }

    /// Without a folder, as it was sent.
    var file: String? { print["gcode_file"]?.text?.split(separator: "/").last.map(String.init) }

    func state(_ texts: BambuErrorTexts, serialNumber: String?) -> PrinterState {
        var state = PrinterState(activity(texts, serialNumber: serialNumber))
        // What is left of the last print does not belong to a change of filament.
        if state.activity != .idle, isPrinting || !isChangingFilament {
            let name = print["subtask_name"]?.text ?? ""
            state.job = name.isEmpty ? file : name
            state.progress = print["mc_percent"]?.number.map { min(max($0 / 100, 0), 1) }
            // In minutes.
            state.remaining = print["mc_remaining_time"]?.number.map { $0 * 60 }
            if let count = print["total_layer_num"]?.int, count > 0 {
                state.layerCount = count
                state.layer = print["layer_num"]?.int
            }
        }
        state.nozzle = nozzle
        state.bed = bed
        state.chamber = chamber
        (state.units, state.trays) = filament(texts)
        state.nozzles = nozzles
        state.fans = fans
        state.isLightOn = isLightOn
        state.speed = speed
        state.controls = (try? BambuControls(self))?.offered ?? PrinterControls()
        return state
    }

    private func activity(_ texts: BambuErrorTexts, serialNumber: String?) -> PrinterState.Activity {
        let failure = failure(texts, serialNumber: serialNumber)
        if !isPrinting, isChangingFilament { return .preparing(BambuStage.changingFilament) }
        switch print["gcode_state"]?.text {
        case "RUNNING":
            // The same stages come before the print and in the middle of it, for example to change the filament.
            let hasStarted = (print["layer_num"]?.int ?? 0) > 0 && (print["mc_percent"]?.int ?? 0) > 0
            let isWorking = stage == nil || stage == 0 || stage == -1 || stage == 255
            return hasStarted || isWorking ? .printing : .preparing(BambuStage.preparing(stage))
        case "PREPARE": return .preparing("Reading the file")
        case "SLICING": return .preparing("Slicing")
        case "PAUSE": return .paused(failure ?? BambuStage.paused(stage))
        case "FINISH": return .finished
        // A print that could not start leaves only its error.
        default: return failure.map { .failed($0) } ?? .idle
        }
    }

    // MARK: Temperatures

    private func temperature(_ current: String, target: String) -> PrinterState.Temperature? {
        print[current]?.number.map { .init(current: $0, target: print[target]?.number ?? 0) }
    }

    /// Newer models put both into one number: the target in the upper half.
    private func packedTemperature(_ value: JSON?) -> PrinterState.Temperature? {
        value?.int.map { .init(current: Double($0 & 0xFFFF), target: Double($0 >> 16 & 0xFFFF)) }
    }

    var bed: PrinterState.Temperature? { packedTemperature(print["device"]?["bed_temp"]) ?? temperature("bed_temper", target: "bed_target_temper") }

    /// The one in use, on printers with two.
    var nozzle: PrinterState.Temperature? {
        let extruders = print["device"]?["extruder"]
        if let all = extruders?["info"]?.list, all.count > 1 {
            let current = (extruders?["state"]?.int ?? 0) >> 4 & 15
            return packedTemperature((all.first { $0["id"]?.int == current } ?? all[0])["temp"])
        }
        return temperature("nozzle_temper", target: "nozzle_target_temper")
    }

    /// The number of the nozzle in use on printers with two: 0 is the right one, on the X2D the auxiliary one. nil when there is
    /// one only, and when the printer does not say it, for example while it changes from one to the other.
    var extruder: Int? {
        let extruders = print["device"]?["extruder"]
        guard let all = extruders?["info"]?.list, all.count > 1, let state = extruders?["state"]?.int, state >> 12 & 7 == 0 else { return nil }
        let current = state >> 4 & 15
        return all.contains { $0["id"]?.int == current } ? current : nil
    }

    /// The lower one of a limit and the end of a range that the printer may report itself.
    func lowered(_ limit: Double, by range: String) -> Double {
        guard let range = print[range]?.list, range.count > 1, let end = range[1].number else { return limit }
        return min(limit, end)
    }

    private var chamber: PrinterState.Temperature? {
        if let packed = packedTemperature(print["device"]?["ctc"]?["info"]?["temp"]) { return packed }
        guard let known = temperature("chamber_temper", target: "ctt") else { return nil }
        // Printers without a sensor always say 5 (community notes, unofficial).
        return known.current == 5 || known.current == 0 ? nil : known
    }

    // MARK: By hand

    /// Bit numbers in `fun`: the printer wants a command of its own for this instead of G-code.
    enum Ability: Int { case homing = 32, moving = 38, bedTemperature = 39 }

    private func bits(_ name: String) -> UInt64? { print[name]?.text.flatMap { UInt64($0, radix: 16) } }

    /// The newer way to report, which goes with newer commands. Upstream's `check_enable_np`; only then the bits of `fun` count.
    var isNew: Bool { ["cfg", "fun", "aux", "stat"].allSatisfy { print[$0] != nil } }

    func can(_ ability: Ability) -> Bool { isNew && (bits("fun") ?? 0) >> UInt64(ability.rawValue) & 1 == 1 }

    /// nil when the printer does not say it.
    var isAt220V: Bool? {
        if isNew, let bits = bits("fun") { return bits >> 2 & 1 == 1 }
        return print["home_flag"]?.int.map { $0 >> 3 & 1 == 1 }
    }

    /// The printer knows where this axis is. Without the field it does not say so, and then the answer is no; upstream says yes.
    func isHome(_ axis: PrinterAxis) -> Bool {
        let bit = switch axis { case .x: 0 case .y: 1 case .z: 2 }
        return (print["home_flag"]?.int ?? 0) >> bit & 1 == 1
    }

    /// The names are those before the installation on older firmware.
    var isUpdating: Bool {
        let update = print["upgrade_state"]
        return update?["dis_state"]?.int == 2
            || ["DOWNLOADING", "FLASHING", "UPGRADE_REQUEST", "PRE_FLASH_START", "PRE_FLASH_SUCCESS"].contains(update?["status"]?.text)
    }

    /// The printer does something without printing: homes, calibrates, changes filament or the nozzle. Also when it does not say.
    var isOccupied: Bool {
        guard let stage else { return true }
        // 0 is "printing", and what some models have after they were turned on (ha-bambulab, unofficial).
        let isResting = stage == -1 || stage == 255 || stage == 0 || stage == leftStage
        // Changes the nozzle, or loads filament.
        let extruders = print["device"]?["extruder"]?["state"]?.int ?? 0
        return !isResting || amsStatus != 0 && amsStatus != 3 || extruders >> 12 & 7 != 0 || extruders >> 19 & 1 != 0
    }

    /// The printer has dropped an order because it was not signed by Bambu Lab's own programs. Some say it only here and do not
    /// answer (bambuddy, unofficial). It stays there for a while, so it is no reason not to try.
    var hasMissedSignature: Bool { print["hms"]?.list?.contains { $0["attr"]?.int == 0x0500_0500 && $0["code"]?.int == 0x0001_0007 } ?? false }

    /// The mode of the air in the chamber, and the fans that a person can set in it. nil on printers without modes.
    var air: (mode: Int, free: Set<Int>)? {
        guard let air = print["device"]?["airduct"], let mode = air["modeCur"]?.int else { return nil }
        let current = air["modeList"]?.list?.first { $0["modeId"]?.int == mode }
        func numbers(_ key: String) -> Set<Int> { Set(current?[key]?.list?.compactMap { $0.int.map { $0 >> 4 } } ?? []) }
        return (mode, numbers("ctrl").subtracting(numbers("off")))
    }

    static let heatingMode = 1

    /// From 0 to 1, in steps of 0.1 as upstream shows them. Only those that the model has: an A1 names others too.
    var fans: [PrinterFan: Double] {
        let known = abilities?.fans ?? [.part]
        var speeds: [PrinterFan: Double] = [:]
        for fan in PrinterFan.allCases where known.contains(fan) {
            if let parts = print["device"]?["airduct"]?["parts"]?.list, !parts.isEmpty {
                // The lower bits say what it is, and 0 is a fan.
                speeds[fan] = parts.first { $0["id"]?.int == fan.number << 4 }?["state"]?.number.map { $0 / 10 }
            } else if let all = print["fan_gear"]?.int {
                speeds[fan] = Double(all >> ((fan.number - 1) * 8) & 255) / 25.5
            } else {
                let name = switch fan { case .part: "cooling_fan_speed" case .auxiliary: "big_fan1_speed" case .chamber: "big_fan2_speed" }
                // 0 to 15.
                speeds[fan] = print[name]?.number.map { ($0 / 1.5).rounded(.down) }
            }
        }
        // The printer can say that one is not built in.
        for (fan, name) in [(PrinterFan.auxiliary, "support_aux_fan"), (.auxiliary, "aux_part_fan"), (.chamber, "support_chamber_fan")] where print[name]?.bool == false {
            speeds[fan] = nil
        }
        return speeds.mapValues { min(max($0.rounded() / 10, 0), 1) }
    }

    /// nil when the printer does not say it, and then it cannot be set.
    var isLightOn: Bool? {
        if isNew, let bits = bits("cfg") { return bits >> 7 & 1 == 1 }
        return light("chamber_light").map { $0 != "off" }
    }

    /// The names for orders. The H2 has two parts that belong together.
    var lights: [String] { ["chamber_light"] + (light("chamber_light2") == nil ? [] : ["chamber_light2"]) }

    private func light(_ name: String) -> String? { print["lights_report"]?.list?.first { $0["node"]?.text == name }?["mode"]?.text }

    var speed: PrintSpeed? {
        let level = isNew ? bits("cfg").map { Int($0 >> 8 & 7) } : print["spd_lvl"]?.int
        return level.flatMap(PrintSpeed.init)
    }

    /// From the left to the right. None when a model is not known that has two, or when one of them is missing in the report.
    var nozzles: [PrinterState.Nozzle] {
        guard let numbers = abilities?.nozzles else { return [] }
        let extruders = print["device"]?["extruder"]?["info"]?.list ?? []
        let all = numbers.compactMap { number in
            (numbers.count == 1 ? nozzle : packedTemperature(extruders.first { $0["id"]?.int == number }?["temp"])).map { PrinterState.Nozzle($0, kind: kind(ofNozzle: number, isOnly: numbers.count == 1)) }
        }
        return all.count == numbers.count ? all : []
    }

    /// For people.
    private func kind(ofNozzle number: Int, isOnly: Bool) -> String? {
        let device = print["device"]
        // The H2C has more nozzles than places for them, so each place says what is in it.
        let id = device?["extruder"]?["info"]?.list?.first { $0["id"]?.int == number }?["hnow"]?.int ?? number
        let nozzle = device?["nozzle"]?["info"]?.list?.first { $0["id"]?.int == id }
        // The fields without a number are for printers with one.
        guard let diameter = (nozzle?["diameter"] ?? (isOnly ? print["nozzle_diameter"] : nil))?.number, diameter > 0 else { return nil }
        let size = String(format: "%.1f", diameter)
        // A name, or a code like "HS01" with the flow in the second letter.
        let type = (nozzle?["type"] ?? (isOnly ? print["nozzle_type"] : nil))?.text ?? ""
        switch type.count == 4 ? String(type.suffix(2)) : type {
        case "00", "stainless_steel": return "\(size) mm, stainless steel"
        case "01", "hardened_steel": return "\(size) mm, hardened steel"
        case "05", "tungsten_carbide": return "\(size) mm, tungsten carbide"
        default: return "\(size) mm"
        }
    }

    // MARK: Filament

    /// The numbers of the trays are those of `ams_mapping`: four for each AMS, the number of the unit for an AMS HT, and 255 and
    /// 254 for the spool holders.
    private func filament(_ texts: BambuErrorTexts) -> (units: [PrinterState.FilamentUnit], trays: [PrinterState.Tray]) {
        var units: [PrinterState.FilamentUnit] = [], result: [PrinterState.Tray] = []
        let nozzles = abilities?.nozzles ?? [0]
        func index(ofNozzle number: Int?) -> Int? { nozzles.count == 1 ? nil : number.flatMap(nozzles.firstIndex(of:)) }
        let exists = print["ams"]?["tray_exist_bits"]?.text.flatMap { UInt64($0, radix: 16) }
        for unit in print["ams"]?["ams"]?.list ?? [] {
            guard let id = unit["id"]?.int, let places = unit["tray"]?.list else { continue }
            let isMixed = BambuTray.isMixedLite(unit: id), first = result.count
            for place in places {
                guard let slot = place["id"]?.int, let letter = UnicodeScalar(65 + (id >= 128 ? id - 128 : isMixed ? 0 : id)) else { continue }
                let number = id >= 128 ? id : isMixed ? BambuTray.firstMixedLite + slot : id * 4 + slot
                // Upstream counts an AMS HT from bit 16 on.
                let isThere = exists.map { $0 >> UInt64(id >= 128 ? 16 + id - 128 : number) & 1 == 1 } ?? false
                result.append(tray(number, id >= 128 ? "HT-\(letter)" : "\(letter)\(slot + 1)", place, isThere: isThere, texts))
            }
            guard result.count > first, let letter = UnicodeScalar(65 + (id >= 128 ? id - 128 : isMixed ? 0 : id)) else { continue }
            // Bits 0 to 3 are the kind, and 2 is an AMS lite, which cannot measure its air. Bits 8 to 11 name the nozzle, and 14
            // stands for both.
            let info = unit["info"]?.text.flatMap { Int($0, radix: 16) }
            // In percent. Older ones give only a level from 1 to 5, which is no number for people.
            let humidity = unit["humidity_raw"]?.number.flatMap { 1...100 ~= $0 && info.map { $0 & 15 } != 2 ? $0 / 100 : nil }
            units.append(.init(id: id, label: id >= 128 ? "AMS HT-\(letter)" : "AMS-\(letter)", trays: result[first...].map(\.id), humidity: humidity, nozzle: index(ofNozzle: info.map { $0 >> 8 & 15 })))
        }
        if let holders = print["vir_slot"]?.list, !holders.isEmpty {
            for holder in holders {
                guard let id = holder["id"]?.int else { continue }
                let label = holders.count == 1 ? "External" : id == BambuTray.external ? "External right" : "External left"
                result.append(tray(id, label, holder, isThere: false, texts))
                units.append(.init(id: id, label: label, trays: [id], nozzle: index(ofNozzle: BambuTray.external - id)))
            }
        } else if let holder = print["vt_tray"] {
            result.append(tray(BambuTray.external, "External", holder, isThere: false, texts))
            units.append(.init(id: BambuTray.external, label: "External", trays: [BambuTray.external]))
        }
        return (units, result)
    }

    private var measuresFilament: Bool {
        if isNew, let bits = bits("cfg") { return bits >> 17 & 1 == 1 }
        return print["ams"]?["calibrate_remain_flag"]?.bool ?? ((print["home_flag"]?.int ?? 0) >> 7 & 1 == 1)
    }

    private func tray(_ id: Int, _ label: String, _ values: JSON, isThere: Bool, _ texts: BambuErrorTexts) -> PrinterState.Tray {
        // Bambu Lab's own support filaments call themselves only "Support" or "PLA".
        let material = switch values["tray_info_idx"]?.text {
        case "GFS00": "PLA-S"
        case "GFS01": "PA-S"
        default: values["tray_type"]?.text ?? ""
        }
        guard !material.isEmpty else {
            // A spool that nobody has described at the printer; its screen shows a question mark too.
            return .init(id: id, label: label, material: isThere ? "?" : nil, color: nil)
        }
        let color = values["tray_color"]?.text ?? ""
        // Only the chip of a spool from Bambu Lab knows how much was on it. The printer counts when a person has allowed it
        // (upstream's `parse_ams_info`).
        let hasChip = values["tag_uid"]?.text?.contains { $0 != "0" } ?? false
        let remaining = hasChip && measuresFilament ? values["remain"]?.number.flatMap { 0...100 ~= $0 ? $0 / 100 : nil } : nil
        return .init(id: id, label: label, material: material, product: values["tray_info_idx"]?.text.flatMap(texts.product),
                     color: color.count >= 6 && color != "00000000" ? String(color.prefix(6)) : nil, remaining: remaining)
    }
}

enum BambuCameraSource: Sendable, Equatable {
    /// JPEG on a port of its own.
    case pictures
    /// RTSP with encryption.
    case video
    case unencrypted
    /// Switched off at the printer.
    case off
    case missing
    case unknown
}

/// The numbers of trays in orders and in `PrinterState.Tray.id`.
enum BambuTray {
    /// The spool holder, on printers with two the right one.
    static let external = 255
    static let externalLeft = 254
    /// The A2L counts its AMS lite as unit 16, with trays from 24 on (upstream's `GetTrayIndexMap`).
    static let firstMixedLite = 24

    static func isMixedLite(unit: Int) -> Bool { unit == 16 }

    /// How `ams_mapping` and `ams_mapping2` name it. Upstream's `get_ams_mapping_result` builds the same pairs.
    static func order(_ tray: Int?) -> (number: Int, unit: Int, slot: Int) {
        switch tray {
        case nil: (-1, 255, 255)
        case let holder? where holder == external || holder == externalLeft: (-1, holder, 0)
        case let single? where single >= 128: (single, single, 0)
        case let lite? where lite >= firstMixedLite: (lite, 16, lite - firstMixedLite)
        case let usual?: (usual, usual / 4, usual % 4)
        }
    }
}
