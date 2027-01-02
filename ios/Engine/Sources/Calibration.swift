import Foundation

/// A test print that shows which value of a setting is best, with what a person can choose for it. `sc_calibrations_json`
public struct Calibration: Decodable, Sendable, Equatable, Identifiable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case temperature, maxFlowrate, pressureAdvanceTower, pressureAdvanceLine, pressureAdvancePattern, flowRatio, retraction, cornering
        case inputShapingFrequency, inputShapingDamping, vfa
    }

    public let kind: Kind
    public let name: String
    /// What several kinds have in common: "Pressure advance" or "Input Shaping". Nil for one that stands alone.
    public let group: String?
    /// A page of the desktop app's manual that explains the test.
    public let guide: URL
    /// Why the selected printer cannot do it. Then there are no fields.
    public let problem: String?
    /// To read before.
    public let notes: [String]
    public let fields: [CalibrationField]

    public var id: Kind { kind }
}

/// The values of a calibration or of a reading by `CalibrationField.key`. A switch has "0" or "1", and `.numbers` a list.
public typealias CalibrationValues = [String: SettingValue]

/// Something a person enters, before the print or after it.
public struct CalibrationField: Codable, Sendable, Equatable, Identifiable {
    public enum Input: String, Codable, Sendable {
        case number
        /// A list of numbers, which can be empty.
        case numbers
        case choice
        case toggle = "switch"
    }

    public struct Choice: Codable, Sendable, Equatable, Identifiable {
        public let value: String
        public let label: String
        /// What other fields usually have with this choice. Put them there when a person makes it.
        public let values: CalibrationValues?

        public var id: String { value }
    }

    public let key: String
    public let label: String
    public let type: Input
    /// The usual value. Nil for what was found on the print: a person has to enter it.
    public let value: SettingValue?
    public let unit: String?
    /// For the input alone. `SlicerEngine.checkCalibration` knows what fits together.
    public let min: Double?
    public let max: Double?
    /// Values are rounded down to a multiple of it.
    public let step: Double?
    public let note: String?
    public let choices: [Choice]?

    public var id: String { key }
}

/// `sc_calibration_check_json`
public struct CalibrationCheck: Decodable, Sendable, Equatable {
    /// Of all fields, as they will be used: rounded, and lowered to what the filament allows.
    public let values: CalibrationValues
    /// Why the test cannot be made, for the user. Nil when it can.
    public let problem: String?
    /// Warnings, and what will differ from the chosen values.
    public let notes: [String]
}

/// What a project tests. `sc_project_calibration_json`
///
/// Can be encoded and decoded again, so that the app can ask for the result when the project is gone. It has no paths.
public struct CalibrationInfo: Codable, Sendable, Equatable {
    /// What to look for on the print, and where to enter it.
    public struct Reading: Codable, Sendable, Equatable {
        public let text: String
        public let fields: [CalibrationField]
    }

    /// Settings of the test, which replace those of the selected presets in this project.
    public struct Settings: Codable, Sendable, Equatable {
        public let printer: [String: SettingValue]
        public let filament: [String: SettingValue]
        public let process: [String: SettingValue]
    }

    /// What the engine needs for the result.
    public enum Datum: Codable, Sendable, Equatable {
        case flag(Bool)
        case number(Double)

        public init(from decoder: any Decoder) throws {
            let c = try decoder.singleValueContainer()
            if let flag = try? c.decode(Bool.self) {
                self = .flag(flag)
            } else {
                self = .number(try c.decode(Double.self))
            }
        }

        public func encode(to encoder: any Encoder) throws {
            var c = encoder.singleValueContainer()
            switch self {
            case .flag(let flag): try c.encode(flag)
            case .number(let number): try c.encode(number)
            }
        }
    }

    public let kind: Calibration.Kind
    /// Also the name of the plate.
    public let name: String
    public let values: CalibrationValues
    /// The presets it was made with.
    public let printer: String
    public let filament: String
    public let process: String
    public let settings: Settings
    /// Set while `printer` or `filament` is not selected: then the project cannot be sliced or saved.
    public let problem: String?
    public let reading: Reading
    let data: [String: Datum]
}

/// A setting that a calibration found. `sc_calibration_result_json`
public struct CalibrationResult: Decodable, Sendable, Equatable, Identifiable {
    public let kind: PresetKind
    public let preset: String
    public let key: String
    /// For `SlicerEngine.changeSetting`, when the preset is selected. A list has all its values, also those that stay.
    public let value: SettingValue
    /// What the preset has now, with its changes.
    public let before: SettingValue

    public var id: String { "\(kind.contractName).\(key)" }

    enum CodingKeys: String, CodingKey { case kind, preset, key, value, before }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let name = try c.decode(String.self, forKey: .kind)
        guard let kind = PresetKind(contractName: name) else {
            throw DecodingError.dataCorruptedError(forKey: .kind, in: c, debugDescription: "Unknown kind \(name)")
        }
        self.kind = kind
        preset = try c.decode(String.self, forKey: .preset)
        key = try c.decode(String.self, forKey: .key)
        value = try c.decode(SettingValue.self, forKey: .value)
        before = try c.decode(SettingValue.self, forKey: .before)
    }
}

extension ContractJSON {
    static func encode(_ values: CalibrationValues) -> String {
        String(decoding: try! JSONEncoder().encode(values), as: UTF8.self) // texts always encode
    }

    static func encode(_ calibration: CalibrationInfo) throws(EngineError) -> String {
        do {
            return String(decoding: try JSONEncoder().encode(calibration), as: UTF8.self)
        } catch { // a number that JSON does not have
            throw EngineError(.invalidArgument, "The calibration cannot be read.")
        }
    }
}
