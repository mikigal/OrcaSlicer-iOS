import Foundation
import SlicerEngine

/// Finds settings by their name, the group they are in, or their name in preset files. Names count in the language of the
/// app and in English, which guides and forums use.
struct SettingsSearch {
    struct Hit: Identifiable {
        let definition: SettingDefinition
        let title: String
        let isCode: Bool
        var id: String { definition.key }
    }

    /// Hits of one group of a page.
    struct Group: Identifiable {
        let kind: PresetKind
        /// For example "Process, Quality, Layer height".
        let path: String
        var hits: [Hit]
        var id: String { path }
    }

    private struct Entry {
        let hit: Hit
        let kind: PresetKind
        let path: String
        let titles: [String]
        /// Everything to look in, folded like the query.
        let text: String
    }

    private let entries: [Entry]

    init(layout: SettingsLayout, definitions: [String: SettingDefinition], texts: EngineTexts = .current) {
        var entries: [Entry] = []
        for section in layout.presets {
            for page in section.pages {
                for group in page.groups {
                    let path = [section.title, texts[page.title], group.title.map { texts[$0] }].compactMap(\.self).joined(separator: ", ")
                    for line in group.lines {
                        for option in line.options {
                            guard let definition = definitions[option.key] else { continue }
                            func title(_ text: (String) -> String) -> String {
                                let own = text(option.label ?? definition.englishTitle)
                                // "Other layers" alone says nothing; its line is "Nozzle".
                                return line.label.map { line.options.count > 1 ? "\(text($0)): \(own)" : text($0) } ?? own
                            }
                            let titles = [title { texts[$0] }, title { $0 }]
                            let others = [definition.fullLabel, group.title, page.title].compactMap(\.self)
                            let text = titles + others.map { texts[$0] } + others + [definition.key, definition.key.replacing("_", with: " ")]
                            entries.append(Entry(hit: Hit(definition: definition, title: titles[0], isCode: option.code == true),
                                                 kind: section.preset, path: path, titles: titles.map(Self.fold), text: Self.fold(text.joined(separator: " "))))
                        }
                    }
                }
            }
        }
        self.entries = entries
    }

    /// Groups with the best hits first. All words of the query must be there, in any order.
    func groups(for query: String, limit: Int = 60) -> [Group] {
        let query = Self.fold(query).trimmingCharacters(in: .whitespaces)
        let words = query.split(separator: " ")
        guard !words.isEmpty else { return [] }
        let hits = entries.enumerated().compactMap { index, entry -> (score: Int, index: Int)? in
            guard words.allSatisfy({ entry.text.contains($0) }) else { return nil }
            let score = entry.titles.map { title in title == query ? 0 : title.hasPrefix(query) ? 1 : words.allSatisfy { title.contains($0) } ? 2 : 3 }.min()
            return (score ?? 3, index)
        }.sorted { ($0.score, $0.index) < ($1.score, $1.index) }

        var groups: [Group] = []
        for hit in hits.prefix(limit) {
            let entry = entries[hit.index]
            if let i = groups.firstIndex(where: { $0.path == entry.path }) {
                groups[i].hits.append(entry.hit)
            } else {
                groups.append(Group(kind: entry.kind, path: entry.path, hits: [entry.hit]))
            }
        }
        return groups
    }

    /// Upper case, accents and punctuation do not matter.
    private static func fold(_ text: String) -> String {
        // For Unicode the line through the Polish l is no accent.
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en")).replacing("ł", with: "l")
            .map { $0.isLetter || $0.isNumber || $0 == "_" ? String($0) : " " }.joined()
            .split(separator: " ").joined(separator: " ")
    }
}
