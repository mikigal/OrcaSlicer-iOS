import Foundation

/// Decodes the JSON documents of slicer_core.h. The live engine and MockEngine both go through it, so the mock
/// exercises the same decoding as the real core.
enum ContractJSON {
    static func decode<T: Decodable>(_ type: T.Type, from json: String, function: String) throws(EngineError) -> T {
        do {
            return try JSONDecoder().decode(T.self, from: Data(json.utf8))
        } catch {
            throw EngineError(.internalError, "The engine returned malformed JSON from \(function): \(error)")
        }
    }

    static func encode(_ value: SettingValue) -> String {
        String(decoding: try! JSONEncoder().encode(value), as: UTF8.self) // texts always encode
    }

    static func encode(_ names: PresetNames) -> String {
        String(decoding: try! JSONEncoder().encode(names), as: UTF8.self)
    }

    /// Serialises a JSON value built from dictionaries, arrays, strings, numbers and booleans.
    static func encode(_ value: Any) -> String {
        // Only called with values MockEngine builds itself, so failure is a programming error.
        let data = try! JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
        return String(decoding: data, as: UTF8.self)
    }
}
