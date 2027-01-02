import SlicerEngine
import SwiftUI

/// The filament and the settings of the process for one model alone. What is not changed here follows the process.
struct ObjectSettingsSheet: View {
    let workspace: Workspace
    let session: Workspace.ObjectSettingsSession
    @State private var isResetting = false
    @AppStorage("settingsMode") private var mode: SettingDefinition.Mode = .simple
    @Environment(\.dismiss) private var dismiss

    private var model: Workspace.Model? { workspace.models.first { $0.id == session.id } }

    var body: some View {
        let settings = session.settings, changes = settings.presets[.process]?.changed.count ?? 0
        NavigationStack {
            List {
                Section {
                    Text("What you change here is for this model only. Everything else follows the process.").font(.footnote)
                    if changes > 0 {
                        Button("Reset \(changes) Changes of This Model", role: .destructive) { isResetting = true }
                            .accessibilityIdentifier(AccessibilityID.ObjectSettings.reset)
                    }
                }
                if let model, workspace.selection.filaments.count > 1 {
                    Section {
                        Picker("Filament", selection: Binding(get: { model.object.filament }, set: { slot in Task { await workspace.selectFilament(slot, in: session) } })) {
                            ForEach(Array(workspace.selection.filaments.enumerated()), id: \.offset) { slot, name in Text("\(slot + 1): \(name)").tag(slot) }
                        }
                        .accessibilityIdentifier(AccessibilityID.ObjectSettings.filament)
                    }
                }
                if case .success(let layout) = SettingsLayout.bundled, let process = layout.presets.first(where: { $0.kind == .process }) {
                    Section {
                        ForEach(process.pages.filter { !SettingsPageScreen.content($0, .process, settings, .develop).groups.isEmpty }) { page in
                            NavigationLink(page.title.translated) { SettingsPageScreen(page: page, kind: .process, model: settings, mode: $mode) }
                                .accessibilityIdentifier(AccessibilityID.Settings.link(page.id))
                        }
                    }
                }
            }
            .navigationTitle(((model?.object.name ?? "") as NSString).deletingPathExtension)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.accessibilityIdentifier(AccessibilityID.ObjectSettings.done) }
            }
            .confirmationDialog("Let this model follow the process again?", isPresented: $isResetting, titleVisibility: .visible) {
                Button("Reset Changes", role: .destructive) { Task { await settings.reset(nil, in: .process) } }
            }
        }
        .blocksMenuBar()
    }
}
