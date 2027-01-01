import SlicerEngine
import SwiftUI

/// One generated page: groups of settings, filtered by mode.
struct SettingsPageScreen: View {
    let page: SettingsPage
    let kind: PresetKind
    let model: SettingsModel
    @Binding var mode: SettingDefinition.Mode

    var body: some View {
        let groups = page.groups.compactMap { $0.filtered(mode, model.definitions) }
        List {
            if groups.isEmpty {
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
        }
        .accessibilityIdentifier(AccessibilityID.Settings.page(page.id))
        .navigationTitle(page.title.translated)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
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
