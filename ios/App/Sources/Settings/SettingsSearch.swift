import Foundation
import SlicerEngine

/// Finds settings by their name, the group they are in, or their name in preset files.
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
        let title: String
        /// Everything to look in, folded like the query.
        let text: String
    }

    private let entries: [Entry]

    init(layout: SettingsLayout, definitions: [String: SettingDefinition]) {
        var entries: [Entry] = []
        for section in layout.presets {
            for page in section.pages {
                for group in page.groups {
                    let path = [section.title, page.title, group.title].compactMap(\.self).joined(separator: ", ")
                    for line in group.lines {
                        for option in line.options {
                            guard let definition = definitions[option.key] else { continue }
                            let own = option.label ?? definition.title
                            // "Other layers" alone says nothing; its line is "Nozzle".
                            let title = line.label.map { line.options.count > 1 ? "\($0): \(own)" : $0 } ?? own
                            let text = [title, definition.fullLabel ?? "", group.title ?? "", page.title, definition.key,
                                        definition.key.replacing("_", with: " ")].joined(separator: " ")
                            entries.append(Entry(hit: Hit(definition: definition, title: title, isCode: option.code == true),
                                                 kind: section.preset, path: path, title: Self.fold(title), text: Self.fold(text)))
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
            let score = entry.title == query ? 0 : entry.title.hasPrefix(query) ? 1 : words.allSatisfy { entry.title.contains($0) } ? 2 : 3
            return (score, index)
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
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en"))
            .map { $0.isLetter || $0.isNumber || $0 == "_" ? String($0) : " " }.joined()
            .split(separator: " ").joined(separator: " ")
    }
}
