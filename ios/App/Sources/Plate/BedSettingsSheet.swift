import SlicerEngine
import SwiftUI

/// What only the shown plate does differently. Everything else follows the process and the printer.
struct BedSettingsSheet: View {
    let workspace: Workspace
    @State private var settings: ObjectSettings?
    @State private var problem: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section { Text("What you change here is for this plate only. Everything else follows the process and the printer.").font(.footnote) }
                if let settings {
                    Section {
                        if !workspace.plate.types.isEmpty {
                            picker("Plate", .plateType, settings, workspace.plate.types.map { ($0.id, $0.label.translated) })
                        }
                        if let sequence = definition(.printSequence) { picker("Print Order", .printSequence, settings, sequence.choices(nil)) }
                        picker("Spiral Vase", .spiralMode, settings, [("1", String(localized: "On")), ("0", String(localized: "Off"))])
                        if let angle = definition(.skirtStartAngle) { number(angle, settings) }
                    } footer: {
                        Text("A spiral vase prints well only without supports, with one wall and without infill at the top.").foregroundStyle(Color.subdued)
                    }
                    if let problem {
                        Label(problem, systemImage: "exclamationmark.triangle.fill").font(.footnote).foregroundStyle(Color.warningText)
                            .accessibilityIdentifier(AccessibilityID.Beds.problem)
                    }
                } else {
                    ProgressView()
                }
            }
            .tint(.actionText)
            .navigationTitle(workspace.title(workspace.beds[workspace.shown]))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { AppNavigation.shared.finishTyping { dismiss() } }.accessibilityIdentifier(AccessibilityID.Beds.settingsDone)
                }
            }
            .task { settings = await workspace.bedSettings() }
        }
        .blocksMenuBar()
    }

    private func definition(_ setting: PlateSetting) -> SettingDefinition? { workspace.settings.definitions[setting.rawValue] }

    private func change(_ setting: PlateSetting, _ value: String?) {
        Task {
            problem = await workspace.changeBed(setting, to: value.map { .text($0) })
            settings = await workspace.bedSettings()
        }
    }

    private func picker(_ title: LocalizedStringKey, _ setting: PlateSetting, _ settings: ObjectSettings, _ choices: [(value: String, label: String)]) -> some View {
        let key = setting.rawValue, own = settings.changed[key] != nil
        // Without its own, a plate shows what it follows.
        let followed = (settings.changed[key] ?? settings.values[key])?.texts.first ?? ""
        return Picker(title, selection: Binding(get: { own ? settings.values[key]?.texts.first : nil }, set: { change(setting, $0) })) {
            Text("As Usual (\(choices.first { $0.value == followed }?.label ?? followed))").tag(String?.none)
            ForEach(choices, id: \.value) { Text($0.label).tag(String?.some($0.value)) }
        }
        .accessibilityIdentifier(AccessibilityID.Beds.setting(key))
    }

    private func number(_ definition: SettingDefinition, _ settings: ObjectSettings) -> some View {
        HStack {
            Text(definition.title)
            Spacer()
            if settings.changed[definition.key] != nil {
                Button("Reset") { change(.skirtStartAngle, nil) }.buttonStyle(.borderless)
            }
            NumberField(title: definition.title, value: Double(settings.values[definition.key]?.texts.first ?? "") ?? 0, unit: definition.unit ?? "") { change(.skirtStartAngle, "\($0)") }
                .accessibilityIdentifier(AccessibilityID.Beds.setting(definition.key))
        }
    }
}
