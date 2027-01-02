import SlicerEngine
import SwiftUI

/// What two presets do differently, by the pages of the settings.
struct ComparePresets: View {
    struct Difference: Identifiable {
        let definition: SettingDefinition
        let values: [[String]]
        var id: String { definition.key }
    }

    struct Page: Identifiable {
        let id: String
        let title: String
        let differences: [Difference]
    }

    let workspace: Workspace
    let kind: PresetKind
    @State var first: String
    @State var second: String
    @State private var pages: [Page]?

    var body: some View {
        List {
            Section {
                picker("First", $first, AccessibilityID.Presets.compareFirst)
                picker("Second", $second, AccessibilityID.Presets.compareSecond)
            } footer: {
                Text("Settings you changed but did not save are not compared.").foregroundStyle(Color.subdued)
            }
            if let pages {
                if pages.isEmpty { Section { Text("These presets have the same settings.").accessibilityIdentifier(AccessibilityID.Presets.same) } }
                ForEach(pages) { page in
                    Section {
                        ForEach(page.differences) { row($0) }
                    } header: {
                        Text(page.title).foregroundStyle(Color.subdued)
                    }
                }
            } else {
                ProgressView().frame(maxWidth: .infinity)
            }
        }
        .navigationTitle("Compare Presets")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier(AccessibilityID.Presets.comparison)
        .task(id: [first, second]) {
            do {
                let a = try await workspace.storedSettings(kind, first), b = try await workspace.storedSettings(kind, second)
                pages = Self.pages(a, b, kind, workspace.settings.definitions)
            } catch {
                pages = []
                workspace.show(error)
            }
        }
    }

    private func picker(_ title: LocalizedStringKey, _ name: Binding<String>, _ identifier: String) -> some View {
        // Like the system's picker, whose grey is too pale for its text.
        NavigationLink {
            Names(names: (workspace.presets[kind] ?? []).filter { $0.compatible || $0.name == name.wrappedValue }.map(\.name), selection: name)
        } label: {
            LabeledContent(title) { Text(name.wrappedValue).foregroundStyle(Color.subdued) }
        }
        .accessibilityIdentifier(identifier)
    }

    private struct Names: View {
        let names: [String]
        @Binding var selection: String
        @Environment(\.dismiss) private var dismiss

        var body: some View {
            List(names, id: \.self) { name in
                Button {
                    selection = name
                    dismiss()
                } label: {
                    HStack {
                        Text(name).foregroundStyle(Color.primary)
                        Spacer()
                        if name == selection { Image(systemName: "checkmark").accessibilityHidden(true) }
                    }
                }
                .accessibilityAddTraits(name == selection ? .isSelected : [])
                .accessibilityIdentifier(AccessibilityID.Presets.preset(name))
            }
        }
    }

    private func row(_ difference: Difference) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(difference.definition.title)
            ForEach(Array(difference.values.enumerated()), id: \.offset) { i, items in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(verbatim: "\(i + 1)").font(.caption.monospacedDigit().weight(.semibold)).foregroundStyle(Color.subdued)
                    // G-code can be long.
                    Text(Self.text(items, difference.definition)).font(.subheadline).lineLimit(4)
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(AccessibilityID.Presets.difference(difference.id))
    }

    static func text(_ items: [String], _ definition: SettingDefinition) -> String {
        // The same for every nozzle needs to be said once.
        let shown = Set(items).count == 1 ? Array(items.prefix(1)) : items
        let text = shown.map(definition.display).joined(separator: ", ")
        return text.isEmpty ? String(localized: "Empty (setting)", defaultValue: "Empty", comment: "A setting without a value") : text
    }

    /// In the order of the settings. What is on no page comes last.
    static func pages(_ a: PresetSettings, _ b: PresetSettings, _ kind: PresetKind, _ definitions: [String: SettingDefinition]) -> [Page] {
        var left = Set(a.values.keys).union(b.values.keys).filter { (a.values[$0]?.texts ?? []) != (b.values[$0]?.texts ?? []) && definitions[$0] != nil }
        func differences(_ keys: [String]) -> [Difference] {
            keys.compactMap { key in
                guard left.remove(key) != nil, let definition = definitions[key] else { return nil }
                return Difference(definition: definition, values: [a, b].map { $0.values[key]?.texts ?? [] })
            }
        }
        var pages: [Page] = []
        if case .success(let layout) = SettingsLayout.bundled, let preset = layout.presets.first(where: { $0.preset == kind }) {
            pages = preset.pages.map { page in Page(id: page.id, title: page.title.translated, differences: differences(page.groups.flatMap(\.lines).flatMap(\.options).map(\.key))) }
        }
        pages.append(Page(id: "rest", title: String(localized: "Other"), differences: differences(left.sorted())))
        return pages.filter { !$0.differences.isEmpty }
    }
}
