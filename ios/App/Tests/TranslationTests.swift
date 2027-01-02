import Foundation
import SlicerPrinters
import SlicerEngine
import Testing
@testable import SlicerApp

/// Reads the string catalogs in the repository, because the app holds them in compiled form only.
struct CatalogTests {
    private struct Catalog: Decodable {
        struct Entry: Decodable {
            let shouldTranslate: Bool?
            let extractionState: String?
            let localizations: [String: Localization]?
        }

        struct Localization: Decodable {
            struct Unit: Decodable {
                let state: String
                let value: String
            }

            struct Form: Decodable {
                let stringUnit: Unit
            }

            let stringUnit: Unit?
            let variations: [String: [String: Form]]?
            var plural: [String: Unit]? { variations?["plural"]?.mapValues(\.stringUnit) }
        }

        let sourceLanguage: String
        let strings: [String: Entry]
    }

    /// The plural forms a language needs. A language that is not here needs at least "other".
    private static let pluralForms = ["pl": Set(["one", "few", "many", "other"])]

    private static func catalog(_ name: String) throws -> Catalog {
        let url = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(path: "Resources/\(name).xcstrings")
        return try JSONDecoder().decode(Catalog.self, from: Data(contentsOf: url))
    }

    private static func languages(_ catalog: Catalog) -> Set<String> {
        Set(catalog.strings.values.flatMap { ($0.localizations ?? [:]).keys }).subtracting([catalog.sourceLanguage])
    }

    /// "%2$@" is the second value, and "%@" the next one.
    private static func placeholders(_ text: String) -> [Int: String] {
        var found: [Int: String] = [:]
        for match in text.matches(of: /%(?:(\d+)\$)?(@|lld|lf|%)/) where match.2 != "%" {
            found[match.1.flatMap { Int($0) } ?? found.count + 1] = String(match.2)
        }
        return found
    }

    @Test(arguments: ["Localizable", "InfoPlist"]) func everyTextIsTranslated(name: String) throws {
        let catalog = try Self.catalog(name), languages = Self.languages(catalog)
        #expect(languages.contains("pl"))
        for (key, entry) in catalog.strings where entry.shouldTranslate != false {
            #expect(entry.extractionState != "stale", "\(key): not in the code any more")
            let english = entry.localizations?[catalog.sourceLanguage]
            let expected = Self.placeholders(english?.stringUnit?.value ?? english?.plural?["other"]?.value ?? key)
            for language in languages {
                guard let translation = entry.localizations?[language] else {
                    Issue.record("\(language): \(key) has no translation")
                    continue
                }
                if let forms = translation.plural {
                    let missing = Self.pluralForms[language, default: ["other"]].subtracting(forms.keys)
                    #expect(missing.isEmpty, "\(language): \(key) lacks \(missing)")
                } else {
                    #expect(english?.plural == nil, "\(language): \(key) needs plural forms")
                }
                for unit in translation.plural.map({ Array($0.values) }) ?? [translation.stringUnit].compactMap(\.self) {
                    #expect(unit.state == "translated" && !unit.value.isEmpty, "\(language): \(key) is not finished")
                    #expect(Self.placeholders(unit.value) == expected, "\(language): \(key) has other placeholders: \(unit.value)")
                }
            }
        }
    }

    @Test func placeholdersAreComparedByTheirPosition() {
        #expect(Self.placeholders("%2$@ of %1$lld") == [1: "lld", 2: "@"])
        #expect(Self.placeholders("%lld: %@, 100%%") == [1: "lld", 2: "@"])
    }

    /// What the app does with the forms, in the compiled catalog.
    @Test func polishCounts() throws {
        let polish = try #require(Bundle.main.path(forResource: "pl", ofType: "lproj").flatMap(Bundle.init(path:))), locale = Locale(identifier: "pl_PL")
        let texts = [1, 2, 5, 12, 22].map { String(localized: "\($0) models", bundle: polish, locale: locale) }
        #expect(texts == ["1 model", "2 modele", "5 modeli", "12 modeli", "22 modele"])
        #expect([1, 3].map { String(localized: "\($0) models", locale: Locale(identifier: "en_US")) } == ["1 model", "3 models"])
    }

    /// Without its file the engine's texts would stay in English, and nobody would notice.
    @Test func everyLanguageHasTheTextsOfTheEngine() throws {
        for language in try Self.languages(Self.catalog("Localizable")) {
            #expect(EngineTexts(language: language)["Layer height"] != "Layer height", "\(language)")
        }
    }
}

@MainActor
struct EngineTextsTests {
    private let polish = EngineTexts(language: "pl")

    @Test func textsAreLookedUpAndFallBackToEnglish() {
        #expect(polish["Layer height"] == "Wysokość warstwy")
        #expect(polish["Generating walls"] == "Generowanie ścian")
        // From the supplement.
        #expect(polish["Setting Overrides"] == "Nadpisywanie ustawień")
        #expect(polish["Nobody translated this"] == "Nobody translated this")
        #expect(EngineTexts(language: "xx")["Layer height"] == "Layer height")
    }

    @Test(arguments: [
        ("Heating the nozzle", "Nagrzewanie dyszy"),
        ("192.168.1.5 does not accept the API key.", "192.168.1.5 nie przyjmuje klucza API."),
        ("The certificate of a.local is not known. Compare its fingerprint with the one the printer shows.", "Certyfikat a.local nie jest znany. Porównaj jego odcisk z tym, który pokazuje drukarka."),
        ("octopi.local refused the request (HTTP 415). It says: Could not upload file, invalid type.", "octopi.local odrzuca polecenie (HTTP 415). Odpowiedź: Could not upload file, invalid type."),
        ("Nobody answers at a.local. If the printer has no safe connection, use the address without https://.", "Nikt nie odpowiada pod adresem a.local. Jeśli drukarka nie ma bezpiecznego połączenia, użyj adresu bez https://."),
        ("The address is not valid: it cannot have the character \"?\".", "Adres jest nieprawidłowy: nie może mieć znaku „?”."),
        ("server has no printer with the name B. It has: A, C.", "server nie ma drukarki o nazwie B. Ma: A, C."),
        ("server has no printer with the name B. It has: Default.", "server nie ma drukarki o nazwie B. Ma: Default."),
        ("Failed to start a new task: filament loading/unloading not completed. [0502-400D]", "Nie udało się rozpocząć nowego zadania: załadunek/rozładunek filamentu nie został ukończony. [0502-400D]"),
        ("The nozzle is too cold to move filament. Heat it to 170 °C or more first.", "Dysza jest za zimna, żeby przesuwać filament. Najpierw rozgrzej ją do co najmniej 170 °C."),
        ("0.4 mm, hardened steel", "0.4 mm, stal hartowana"),
        ("Something new.", "Something new."), ("", ""),
    ]) func whatPrintersSayIsTranslated(english: String, expected: String) {
        #expect(polish.filled(english) == expected)
        #expect(EngineTexts(language: "en").filled(english) == english)
    }

    /// From upstream's own texts for error codes.
    @Test func errorCodesHaveTranslations() throws {
        let file = try #require(Bundle(for: BambuPrinterService.self).url(forResource: "Printers", withExtension: nil)?.appending(path: "bambu-errors.json"))
        struct Texts: Decodable { let texts: [String: String] }
        let texts = try JSONDecoder().decode(Texts.self, from: Data(contentsOf: file)).texts.values
        #expect(texts.count > 1000 && texts.count { polish[$0] == $0 } < texts.count / 20)
    }

    /// All names of pages and settings: an upgrade may bring new ones.
    @Test func polishNamesAreComplete() async throws {
        let layout = try SettingsLayout.bundled.get(), model = SettingsModel(engine: try MockEngine(behavior: .instant))
        try await model.load()
        let pages = layout.presets.flatMap(\.pages).map(\.title), names = model.definitions.values.compactMap(\.tooltip)
        // Some are the same in both languages, for example "Filament".
        let same = Set(pages + names).filter { polish[$0] == $0 }
        #expect(same.subtracting(["Filament"]) == [])
    }

    @Test func searchFindsPolishAndEnglishNames() async throws {
        let model = SettingsModel(engine: try MockEngine(behavior: .instant))
        try await model.load()
        let search = SettingsSearch(layout: try SettingsLayout.bundled.get(), definitions: model.definitions, texts: polish)
        func keys(_ query: String) -> [String] { search.groups(for: query).flatMap(\.hits).map(\.id) }
        #expect(keys("Wysokość warstwy").first == "layer_height")
        #expect(keys("Layer height").first == "layer_height")
        // Without accents, as many people type.
        #expect(keys("gestosc wypelnienia").first == "sparse_infill_density")
        #expect(keys("szew").contains("seam_position") && keys("seam").contains("seam_position"))
        #expect(keys("dysza pozostale warstwy").contains("nozzle_temperature"))
        #expect(search.groups(for: "layer height").first?.hits.first?.title == "Wysokość warstwy")
    }
}
