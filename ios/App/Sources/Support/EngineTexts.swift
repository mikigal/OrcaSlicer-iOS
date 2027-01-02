import Foundation

/// Translations of what the engine says in English: names, help, units and choices of settings, pages and groups of
/// layout.json, slicing stages and messages. ios/scripts/app/extract_translations.py takes them from upstream's catalogs.
/// The app's own texts are in Localizable.xcstrings.
nonisolated struct EngineTexts: Sendable {
    /// For the language the app runs in.
    static let current = EngineTexts(language: Bundle.main.preferredLocalizations.first ?? "en")

    private let translations: [String: String]
    /// Those with "%@" for any text, the most exact ones first.
    private let templates: [(pieces: [String], translation: String)]

    init(language: String) {
        let url = Bundle.main.url(forResource: "Translations", withExtension: nil)?.appending(path: "\(language).json")
        translations = url.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
        templates = translations.filter { $0.key.contains("%@") }.map { ($0.key.components(separatedBy: "%@"), $0.value) }
            .sorted { ($0.0.joined().count, $0.1) > ($1.0.joined().count, $1.1) }
    }

    /// The English text itself when it has no translation.
    subscript(english: String) -> String { translations[english] ?? english }

    /// For what printers say, where names, addresses and answers are filled in already.
    func filled(_ english: String) -> String {
        if let exact = translations[english] { return exact }
        // What the host itself says comes after the sentence that is ours.
        for end in [" It says: ", " If the printer has no safe connection"] {
            guard let range = english.range(of: end), let template = templates.first(where: { $0.pieces.first == "" && $0.pieces.dropFirst().first?.hasPrefix(end) == true }) else { continue }
            let rest = template.pieces.count > 2 ? [String(english[range.upperBound...])] : []
            return Self.fill(template.translation, [filled(String(english[..<range.lowerBound]))] + rest)
        }
        // A reason is a sentence too. A name stays as it is, also when a setting has the same.
        for (pieces, translation) in templates {
            if let values = Self.values(of: english, in: pieces) { return Self.fill(translation, values.map { $0.hasSuffix(".") ? filled($0) : $0 }) }
        }
        return english
    }

    /// What stands between the pieces, or nil when the text is another one.
    private static func values(of text: String, in pieces: [String]) -> [String]? {
        guard let first = pieces.first, let last = pieces.last, text.hasPrefix(first), text.hasSuffix(last), text.count > first.count + last.count else { return nil }
        var rest = text.dropFirst(first.count), values: [String] = []
        for piece in pieces.dropFirst().dropLast() {
            guard let range = rest.range(of: piece), range.lowerBound > rest.startIndex else { return nil }
            values.append(String(rest[..<range.lowerBound]))
            rest = rest[range.upperBound...]
        }
        guard rest.count > last.count else { return nil }
        return values + [String(rest.dropLast(last.count))]
    }

    private static func fill(_ template: String, _ values: [String]) -> String {
        let pieces = template.components(separatedBy: "%@")
        return zip(pieces, values + [""]).map { $0 + $1 }.joined()
    }
}

nonisolated extension String {
    /// A text of the engine in the language of the app. Everything else goes through `String(localized:)`.
    var translated: String { EngineTexts.current[self] }
    /// A text of the clients for printers.
    var fromPrinter: String { EngineTexts.current.filled(self) }
}
