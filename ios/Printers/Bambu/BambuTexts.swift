import Foundation

/// The printer's numbers as texts for people: its error codes, and the filaments that are named on its spools.
///
/// Upstream ships them in resources/hms and resources/printers. ios/scripts/core/printer_errors.py makes one small file of the
/// English ones, which the app can hand over. Without it only the most frequent codes have a text, and the others show their number.
public struct BambuErrorTexts: Sendable {
    private struct File: Decodable {
        let texts: [String: String]
        /// Texts that differ on some printers, by the first three characters of the serial number.
        let models: [String: [String: String]]
        /// "GFA00" -> "Bambu PLA Basic".
        let filaments: [String: String]?
    }

    private let file: File?

    /// - Parameter url: made by printer_errors.py.
    public init(contentsOf url: URL? = nil) {
        file = url.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(File.self, from: $0) }
    }

    /// For a `print_error` or `err_code` other than 0.
    func text(for code: Int, serialNumber: String?) -> String {
        let number = String(format: "%08X", UInt32(truncatingIfNeeded: code))
        let model = serialNumber.map { String($0.prefix(3)) } ?? ""
        guard let text = file?.models[model]?[number] ?? file?.texts[number] ?? Self.frequent[number] else {
            return "The printer reports error \(number.prefix(4))-\(number.suffix(4)). Its screen and Bambu Lab's wiki explain it."
        }
        // Several numbers have the same text, and the wiki goes by the number. The app finds the translation of a text in front of
        // something else only when it ends like a sentence; about 1 in 20 does not.
        return text.hasSuffix(".") ? "\(text) [\(number.prefix(4))-\(number.suffix(4))]" : text
    }

    /// The name of a filament. nil for one that is nothing more than its material.
    func product(_ number: String) -> String? { file?.filaments?[number] }

    private static let frequent = [
        "0300400C": "The print was stopped.", "0500400E": "The print was stopped.",
        "05004003": "The printer cannot read the file. Send it again.",
        "05004004": "The printer is busy with another task.",
        "05004006": "The printer has no space left for the print.",
        "07008011": "The filament in the AMS has run out. Put a new spool into the same place.",
        "07FF8011": "The filament on the spool holder has run out. Load a new spool.",
    ]
}

/// What a printer is doing, `stg_cur`. The numbers and their meaning are from upstream's `get_stage_string`.
enum BambuStage {
    static let changingFilament = "Changing filament"

    static func preparing(_ stage: Int?) -> String {
        switch stage {
        case 1, 40, 47, 48: "Levelling the bed"
        case 2, 54, 58: "Heating the bed"
        case 3, 36, 37, 38: "Measuring vibrations"
        case 4: changingFilament
        case 7: "Heating the nozzle"
        case 8, 19: "Calibrating the flow"
        case 9, 57: "Scanning the bed"
        case 10: "Checking the first layer"
        case 11, 44: "Checking the build plate"
        case 12, 18: "Calibrating the lidar"
        case 13: "Homing"
        case 14: "Cleaning the nozzle"
        case 15: "Checking the temperature"
        case 22: "Unloading filament"
        case 24: "Loading filament"
        case 25, 31: "Calibrating the motors"
        case 29: "Cooling the chamber"
        case 39: "Calibrating the nozzle offset"
        case 41, 42, 52, 55: "Checking the printer"
        case 45, 46, 53: "Calibrating the camera"
        case 49: "Heating the chamber"
        case 50: "Cooling the bed"
        case 51: "Printing calibration lines"
        default: "Preparing"
        }
    }

    /// nil when a person paused the print, or when the printer does not tell.
    static func paused(_ stage: Int?) -> String? {
        switch stage {
        case 6: "The filament has run out."
        case 17: "The front cover of the toolhead has come off."
        case 20: "The temperature of the nozzle is wrong."
        case 21: "The temperature of the bed is wrong."
        case 23: "The printer lost its position."
        case 26: "The AMS does not answer."
        case 27: "The fan of the hotend is too slow."
        case 28: "The temperature of the chamber is wrong."
        case 30: "The file asks for a pause here."
        case 32: "Filament sticks to the nozzle."
        case 33: "The filament cutter does not work."
        case 34: "The first layer has a fault."
        case 35: "The nozzle is clogged."
        default: nil
        }
    }
}
