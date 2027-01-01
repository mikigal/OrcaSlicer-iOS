import SwiftUI

/// One generated page: groups of settings, filtered by mode.
struct SettingsPageScreen: View {
    let page: SettingsPage
    let definitions: [String: OptionDefinition]
    let draft: SettingsDraft
    @Binding var mode: SettingsMode

    var body: some View {
        let groups = page.groups.compactMap { $0.filtered(mode, definitions) }
        List {
            if groups.isEmpty {
                Text("All settings on this page need a higher mode. Change it in the corner.")
                    .accessibilityIdentifier(AccessibilityID.Settings.nothingInMode)
            }
            ForEach(Array(groups.enumerated()), id: \.offset) { _, group in
                Section {
                    ForEach(Array(group.lines.enumerated()), id: \.offset) { _, line in
                        SettingLineView(line: line, definitions: definitions, draft: draft)
                    }
                } header: {
                    if let title = group.title { Text(title).foregroundStyle(Color.subdued) }
                }
            }
        }
        .accessibilityIdentifier(AccessibilityID.Settings.page(page.id))
        .navigationTitle(page.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ModeMenu(mode: $mode)
            // The number pad has no return key.
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") {
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                }
                .accessibilityIdentifier(AccessibilityID.Settings.keyboardDone)
            }
        }
        .scrollDismissesKeyboard(.interactively)
    }
}

/// A line with one option is a row. A line with several, such as first and other layers, gets its own heading.
private struct SettingLineView: View {
    let line: SettingsLine
    let definitions: [String: OptionDefinition]
    let draft: SettingsDraft

    var body: some View {
        let options = line.options.compactMap { ref in definitions[ref.key].map { (ref, $0) } }
        if let label = line.label, options.count > 1 {
            Text(label).font(.subheadline.weight(.semibold)).listRowSeparator(.hidden, edges: .bottom)
        }
        ForEach(options, id: \.0.key) { ref, option in
            SettingRow(option: option, title: title(ref, option, alone: options.count == 1), isCode: ref.code == true, draft: draft)
        }
    }

    private func title(_ ref: OptionReference, _ option: OptionDefinition, alone: Bool) -> String {
        if alone, let label = line.label { return label }
        return ref.label ?? option.title
    }
}

struct ModeMenu: ToolbarContent {
    @Binding var mode: SettingsMode

    var body: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Picker("Mode", selection: $mode) {
                    ForEach(SettingsMode.allCases, id: \.self) { Text($0.title).tag($0) }
                }
            } label: {
                Text(mode.title)
            }
            .accessibilityLabel("Settings mode: \(mode.title)")
            .accessibilityIdentifier(AccessibilityID.Settings.mode)
        }
    }
}
