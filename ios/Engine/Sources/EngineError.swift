import CSlicerCore

/// A failure reported by the engine. Mirrors `sc_error` in slicer_core.h.
public struct EngineError: Error, Sendable, Equatable, CustomStringConvertible {
    /// Mirrors `sc_status`, without `SC_OK`.
    public enum Kind: Sendable, Equatable, CaseIterable {
        case invalidArgument
        case fileError
        case unsupported
        case presetError
        case validationError
        case slicingError
        case canceled
        case busy
        case outOfMemory
        case internalError

        /// nil for `SC_OK`. An unknown status from a newer core becomes `internalError`.
        public init?(status: sc_status) {
            switch status {
            case SC_OK: return nil
            case SC_INVALID_ARGUMENT: self = .invalidArgument
            case SC_FILE_ERROR: self = .fileError
            case SC_UNSUPPORTED: self = .unsupported
            case SC_PRESET_ERROR: self = .presetError
            case SC_VALIDATION_ERROR: self = .validationError
            case SC_SLICING_ERROR: self = .slicingError
            case SC_CANCELED: self = .canceled
            case SC_BUSY: self = .busy
            case SC_OUT_OF_MEMORY: self = .outOfMemory
            case SC_INTERNAL_ERROR: self = .internalError
            default: self = .internalError
            }
        }

        public var status: sc_status {
            switch self {
            case .invalidArgument: SC_INVALID_ARGUMENT
            case .fileError: SC_FILE_ERROR
            case .unsupported: SC_UNSUPPORTED
            case .presetError: SC_PRESET_ERROR
            case .validationError: SC_VALIDATION_ERROR
            case .slicingError: SC_SLICING_ERROR
            case .canceled: SC_CANCELED
            case .busy: SC_BUSY
            case .outOfMemory: SC_OUT_OF_MEMORY
            case .internalError: SC_INTERNAL_ERROR
            }
        }
    }

    public let kind: Kind
    /// For the user, in English.
    public let message: String
    /// The setting that causes the problem, for example "layer_height".
    public let settingKey: String?

    public init(_ kind: Kind, _ message: String, settingKey: String? = nil) {
        self.kind = kind
        self.message = message
        self.settingKey = settingKey
    }

    public var description: String {
        settingKey.map { "\(kind): \(message) [\($0)]" } ?? "\(kind): \(message)"
    }
}
