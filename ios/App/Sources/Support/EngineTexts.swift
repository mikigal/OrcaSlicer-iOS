import Foundation

/// Translations of what the engine says in English: names, help, units and choices of settings, pages and groups of
/// layout.json, slicing stages and messages. ios/scripts/app/extract_translations.py takes them from upstream's catalogs.
/// The app's own texts are in Localizable.xcstrings.
nonisolated struct EngineTexts: Sendable {
    /// For the language the app runs in.
    static let current = EngineTexts(language: Bundle.main.preferredLocalizations.first ?? "en")

    private let translations: [String: String]

    init(language: String) {
        let url = Bundle.main.url(forResource: "Translations", withExtension: nil)?.appending(path: "\(language).json")
        translations = url.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
    }

    /// The English text itself when it has no translation.
    subscript(english: String) -> String { translations[english] ?? english }
}

nonisolated extension String {
    /// A text of the engine in the language of the app. Everything else goes through `String(localized:)`.
    var translated: String { EngineTexts.current[self] }
}
