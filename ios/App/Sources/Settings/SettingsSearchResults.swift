import SlicerEngine
import SwiftUI

/// What a search found. The settings can be changed right here, whatever mode they need.
struct SettingsSearchResults: View {
    let groups: [SettingsSearch.Group]
    let query: String
    let model: SettingsModel
    let mode: SettingDefinition.Mode

    var body: some View {
        List {
            ForEach(groups) { group in
                Section {
                    ForEach(group.hits) { hit in
                        SettingRow(definition: hit.definition, kind: group.kind, title: hit.title, isCode: hit.isCode, model: model)
                        if let rule = model.rule(hit.definition.key, in: group.kind), !rule.isVisible {
                            Text(rule.reason?.translated ?? String(localized: "This setting has no effect with the current values of other settings.")).font(.footnote).foregroundStyle(Color.subdued)
                        }
                        if hit.definition.mode > mode {
                            Text("Shown on its page in the mode \(hit.definition.mode.title)").font(.footnote).foregroundStyle(Color.subdued)
                        }
                    }
                } header: {
                    Text(group.path).foregroundStyle(Color.subdued)
                }
            }
        }
        .overlay {
            if groups.isEmpty { ContentUnavailableView.search(text: query) }
        }
        .scrollDismissesKeyboard(.interactively)
        .accessibilityIdentifier(AccessibilityID.Settings.results)
    }
}
