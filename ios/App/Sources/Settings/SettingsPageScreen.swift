import SlicerEngine
import SwiftUI

/// One generated page: groups of settings, filtered by mode.
struct SettingsPageScreen: View {
    let page: SettingsPage
    let kind: PresetKind
    let model: SettingsModel
    @Binding var mode: SettingDefinition.Mode
    /// Opens the list of all changes. nil where they are not saved in a preset.
    var save: (() -> Void)?
    /// Also the settings that do not fit the others now.
    @State private var showsAll = false

    /// What the page shows now, and how many settings of this mode it leaves out.
    static func content(_ page: SettingsPage, _ kind: PresetKind, _ model: SettingsModel, _ mode: SettingDefinition.Mode) -> (groups: [SettingsGroup], hidden: Int) {
        func count(_ groups: [SettingsGroup]) -> Int { groups.flatMap(\.lines).map(\.options.count).reduce(0, +) }
        let missing = model.missing
        let all = page.groups.compactMap { $0.filtered(mode, model.definitions, without: missing) }
        let groups = page.groups.compactMap { $0.filtered(mode, model.definitions, without: model.hidden(in: kind).union(missing)) }
        return (groups, count(all) - count(groups))
    }

    var body: some View {
        let content = Self.content(page, kind, model, mode)
        let groups = showsAll ? page.groups.compactMap { $0.filtered(mode, model.definitions, without: model.missing) } : content.groups
        List {
            if groups.isEmpty, content.hidden == 0 {
                Text("All settings on this page need a higher mode. Change it in the corner.")
                    .accessibilityIdentifier(AccessibilityID.Settings.nothingInMode)
            }
            ForEach(Array(groups.enumerated()), id: \.offset) { _, group in
                Section {
                    ForEach(Array(group.lines.enumerated()), id: \.offset) { _, line in
                        SettingLineView(line: line, kind: kind, model: model)
                    }
                } header: {
                    if let title = group.title { Text(title.translated).foregroundStyle(Color.subdued) }
                }
            }
            if content.hidden > 0 {
                Section {
                    Button(showsAll ? "Hide \(content.hidden) Settings Without Effect" : "Show \(content.hidden) Settings Without Effect") { showsAll.toggle() }
                        .tint(.actionText)
                        .accessibilityIdentifier(AccessibilityID.Settings.hidden)
                }
            }
        }
        .accessibilityIdentifier(AccessibilityID.Settings.page(page.id))
        .navigationTitle(page.title.translated)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let save, model.changeCount > 0 {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Save Changes", systemImage: "square.and.arrow.down") { AppNavigation.shared.finishTyping(then: save) }
                        .accessibilityIdentifier(AccessibilityID.SavePreset.openOnPage)
                }
            }
            ModeMenu(mode: $mode)
            KeyboardDone()
        }
        .scrollDismissesKeyboard(.interactively)
    }
}

/// A line with one option is a row. A line with several, such as first and other layers, gets its own heading.
private struct SettingLineView: View {
    let line: SettingsLine
    let kind: PresetKind
    let model: SettingsModel

    var body: some View {
        let options = line.options.compactMap { ref in model.definitions[ref.key].map { (ref, $0) } }
        if let label = line.label, options.count > 1 {
            Text(label.translated).font(.subheadline.weight(.semibold)).listRowSeparator(.hidden, edges: .bottom)
        }
        ForEach(options, id: \.0.key) { ref, definition in
            SettingRow(definition: definition, kind: kind, title: title(ref, definition, alone: options.count == 1),
                       isCode: ref.code == true, model: model)
        }
    }

    private func title(_ ref: OptionReference, _ definition: SettingDefinition, alone: Bool) -> String {
        if alone, let label = line.label { return label.translated }
        return ref.label?.translated ?? definition.title
    }
}

struct ModeMenu: ToolbarContent {
    @Binding var mode: SettingDefinition.Mode

    var body: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Picker("Mode", selection: $mode) {
                    ForEach(SettingDefinition.Mode.allCases, id: \.self) { Text($0.title).tag($0) }
                }
            } label: {
                Text(mode.shortTitle)
            }
            .accessibilityLabel("Settings mode: \(mode.title)")
            .accessibilityIdentifier(AccessibilityID.Settings.mode)
        }
    }
}
