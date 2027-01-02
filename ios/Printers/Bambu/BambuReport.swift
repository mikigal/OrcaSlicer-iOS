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

    /// Takes over a message. False when it says nothing about the state.
    mutating func take(_ message: JSON) -> Bool {
        if let info = message["info"], info["command"] == "get_version", info["module"]?.list?.isEmpty == false {
            self.info = info
            return true
        }
        guard let new = message["print"], new["command"] == "push_status" else { return false }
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
    /// Without a folder, as it was sent.
    var file: String? { print["gcode_file"]?.text?.split(separator: "/").last.map(String.init) }

    func state(_ texts: BambuErrorTexts, serialNumber: String?) -> PrinterState {
        let error = errorCode == 0 ? nil : texts.text(for: errorCode, serialNumber: serialNumber)
        var state = PrinterState(activity(error))
        if state.activity != .idle {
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
        state.bed = packedTemperature(print["device"]?["bed_temp"]) ?? temperature("bed_temper", target: "bed_target_temper")
        state.chamber = chamber
        state.trays = trays
        return state
    }

    private func activity(_ error: String?) -> PrinterState.Activity {
        switch print["gcode_state"]?.text {
        case "RUNNING":
            // The same stages come before the print and in the middle of it, for example to change the filament.
            let hasStarted = (print["layer_num"]?.int ?? 0) > 0 && (print["mc_percent"]?.int ?? 0) > 0
            let isWorking = stage == nil || stage == 0 || stage == -1 || stage == 255
            return hasStarted || isWorking ? .printing : .preparing(BambuStage.preparing(stage))
        case "PREPARE": return .preparing("Reading the file")
        case "SLICING": return .preparing("Slicing")
        case "PAUSE": return .paused(error ?? BambuStage.paused(stage))
        case "FINISH": return .finished
        case "FAILED": return .failed(error ?? "The print did not finish.")
        // A print that could not start leaves only its error.
        default: return error.map { .failed($0) } ?? .idle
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

    /// The one in use, on printers with two.
    private var nozzle: PrinterState.Temperature? {
        let extruders = print["device"]?["extruder"]
        if let all = extruders?["info"]?.list, all.count > 1 {
            let current = (extruders?["state"]?.int ?? 0) >> 4 & 15
            return packedTemperature((all.first { $0["id"]?.int == current } ?? all[0])["temp"])
        }
        return temperature("nozzle_temper", target: "nozzle_target_temper")
    }

    private var chamber: PrinterState.Temperature? {
        if let packed = packedTemperature(print["device"]?["ctc"]?["info"]?["temp"]) { return packed }
        guard let known = temperature("chamber_temper", target: "ctt") else { return nil }
        // Printers without a sensor always say 5 (community notes, unofficial).
        return known.current == 5 || known.current == 0 ? nil : known
    }

    // MARK: Filament

    /// The numbers of the trays are those of `ams_mapping`: four for each AMS, the number of the unit for an AMS HT, and 255 and
    /// 254 for the spool holders.
    private var trays: [PrinterState.Tray] {
        var result: [PrinterState.Tray] = []
        let exists = print["ams"]?["tray_exist_bits"]?.text.flatMap { UInt64($0, radix: 16) }
        for unit in print["ams"]?["ams"]?.list ?? [] {
            guard let id = unit["id"]?.int, let places = unit["tray"]?.list else { continue }
            let isMixed = BambuTray.isMixedLite(unit: id)
            for place in places {
                guard let slot = place["id"]?.int, let letter = UnicodeScalar(65 + (id >= 128 ? id - 128 : isMixed ? 0 : id)) else { continue }
                let number = id >= 128 ? id : isMixed ? BambuTray.firstMixedLite + slot : id * 4 + slot
                // Upstream counts an AMS HT from bit 16 on.
                let isThere = exists.map { $0 >> UInt64(id >= 128 ? 16 + id - 128 : number) & 1 == 1 } ?? false
                result.append(tray(number, id >= 128 ? "HT-\(letter)" : "\(letter)\(slot + 1)", place, isThere: isThere))
            }
        }
        if let holders = print["vir_slot"]?.list, !holders.isEmpty {
            for holder in holders {
                guard let id = holder["id"]?.int else { continue }
                result.append(tray(id, holders.count == 1 ? "External" : id == BambuTray.external ? "External right" : "External left", holder, isThere: false))
            }
        } else if let holder = print["vt_tray"] {
            result.append(tray(BambuTray.external, "External", holder, isThere: false))
        }
        return result
    }

    private func tray(_ id: Int, _ label: String, _ values: JSON, isThere: Bool) -> PrinterState.Tray {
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
        return .init(id: id, label: label, material: material, color: color.count >= 6 && color != "00000000" ? String(color.prefix(6)) : nil)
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
