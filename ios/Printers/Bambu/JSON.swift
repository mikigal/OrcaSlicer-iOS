import Foundation

/// Any JSON value. Printers leave out fields, and some send numbers as texts, so nothing is read with a fixed structure.
enum JSON: Sendable, Equatable {
    case null, bool(Bool), number(Double), text(String), list([JSON]), object([String: JSON])

    subscript(key: String) -> JSON? {
        if case .object(let values) = self { values[key] } else { nil }
    }

    var object: [String: JSON]? { if case .object(let values) = self { values } else { nil } }
    var list: [JSON]? { if case .list(let values) = self { values } else { nil } }
    var text: String? { if case .text(let value) = self { value } else { nil } }
    var bool: Bool? { if case .bool(let value) = self { value } else { nil } }

    /// Also from a text like "12".
    var number: Double? {
        switch self {
        case .number(let value): value
        case .text(let text): Double(text)
        default: nil
        }
    }

    var int: Int? { number.flatMap { Int(exactly: $0.rounded(.towardZero)) } }

    /// Takes over the values of `changes`: objects key by key, everything else as a whole. Upstream's `json_diff` does the same.
    mutating func merge(_ changes: JSON) {
        guard case .object(var values) = self, case .object(let new) = changes else {
            self = changes
            return
        }
        for (key, value) in new { values[key, default: value].merge(value) }
        self = .object(values)
    }
}

extension JSON: ExpressibleByStringLiteral, ExpressibleByBooleanLiteral, ExpressibleByIntegerLiteral, ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral {
    init(stringLiteral value: String) { self = .text(value) }
    init(booleanLiteral value: Bool) { self = .bool(value) }
    init(integerLiteral value: Int) { self = .number(Double(value)) }
    init(arrayLiteral elements: JSON...) { self = .list(elements) }
    init(dictionaryLiteral elements: (String, JSON)...) { self = .object(Dictionary(elements) { $1 }) }
}

extension JSON: Codable {
    init(from decoder: any Decoder) throws {
        let value = try decoder.singleValueContainer()
        if value.decodeNil() { self = .null }
        else if let bool = try? value.decode(Bool.self) { self = .bool(bool) }
        else if let number = try? value.decode(Double.self) { self = .number(number) }
        else if let text = try? value.decode(String.self) { self = .text(text) }
        else if let list = try? value.decode([JSON].self) { self = .list(list) }
        else { self = .object(try value.decode([String: JSON].self)) }
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .number(let value): if let whole = Int(exactly: value) { try container.encode(whole) } else { try container.encode(value) }
        case .text(let value): try container.encode(value)
        case .list(let values): try container.encode(values)
        case .object(let values): try container.encode(values)
        }
    }

    /// nil when it is no JSON. Printers sometimes cut names in the middle of a letter, which upstream repairs too.
    init?(_ data: Data) {
        let decoder = JSONDecoder()
        guard let value = (try? decoder.decode(JSON.self, from: data)) ?? (try? decoder.decode(JSON.self, from: Data(String(decoding: data, as: UTF8.self).utf8))) else { return nil }
        self = value
    }

    var data: Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        // Numbers come from `JSON(_:)` or from whole numbers, so they are finite and this cannot fail.
        return (try? encoder.encode(self)) ?? Data()
    }
}
