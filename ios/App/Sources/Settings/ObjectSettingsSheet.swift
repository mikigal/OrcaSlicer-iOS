import SlicerEngine
import SwiftUI

/// The filament and the settings of the process for one model alone, and for its parts. What is not changed here follows the
/// process.
struct ObjectSettingsSheet: View {
    let workspace: Workspace
    let session: Workspace.ObjectSettingsSession
    @Environment(\.dismiss) private var dismiss

    private var model: Workspace.Model? { workspace.models.first { $0.id == session.id } }
    /// More than the model itself. The other types of parts have no settings.
    private var parts: [ModelPart] { model.map { $0.object.parts.count > 1 ? $0.object.parts.filter(\.hasSettings) : [] } ?? [] }

    var body: some View {
        NavigationStack {
            List {
                OwnSettings(settings: session.settings, intro: "What you change here is for this model only. Everything else follows the process.",
                            question: "Let this model follow the process again?") {
                    if let model, workspace.selection.filaments.count > 1 {
                        Section {
                            FilamentPicker(workspace: workspace, slot: Binding(get: { model.object.filament }, set: { slot in Task { await workspace.selectFilament(slot, in: session) } }), model: nil)
                        }
                    }
                    if !parts.isEmpty {
                        Section {
                            ForEach(parts) { part in
                                NavigationLink { PartSettings(workspace: workspace, session: session, part: part.id) } label: { row(part) }
                                    .accessibilityIdentifier(AccessibilityID.ObjectSettings.part(part.name))
                            }
                        } header: {
                            Text("Parts").foregroundStyle(Color.subdued)
                        }
                    }
                }
            }
            .navigationTitle(((model?.object.name ?? "") as NSString).deletingPathExtension)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.accessibilityIdentifier(AccessibilityID.ObjectSettings.done) }
            }
        }
        .blocksMenuBar()
    }

    private func row(_ part: ModelPart) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(part.title(in: model?.object))
            let details = [part.type == .modifier ? String(localized: "Changes what it overlaps") : nil,
                           part.filament.map { String(localized: "Filament \($0 + 1)") },
                           part.changed.isEmpty ? nil : String(localized: "\(part.changed.count) changed settings")].compactMap(\.self)
            if !details.isEmpty { Text(details.joined(separator: " · ")).font(.footnote).foregroundStyle(Color.subdued) }
        }
    }
}

/// The same for one part. What is not changed here follows its model.
private struct PartSettings: View {
    let workspace: Workspace
    let session: Workspace.ObjectSettingsSession
    let part: PartID
    @State private var settings: SettingsModel?

    private var model: Workspace.Model? { workspace.models.first { $0.id == session.id } }

    var body: some View {
        let shown = model?.object.parts.first { $0.id == part }
        List {
            if let settings, let model, let shown {
                OwnSettings(settings: settings, intro: "What you change here is for this part only. Everything else follows the model.",
                            question: "Let this part follow the model again?") {
                    if workspace.selection.filaments.count > 1 {
                        Section {
                            FilamentPicker(workspace: workspace, slot: Binding(get: { shown.filament }, set: { slot in Task { await workspace.selectFilament(slot, part: part, in: session) } }), model: model.object.filament)
                        }
                    }
                }
            }
        }
        .navigationTitle(shown?.title(in: model?.object) ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .task { if settings == nil { settings = await workspace.settings(of: part, in: session) } }
        // The list of parts says how many are changed.
        .onDisappear { Task { await workspace.refresh() } }
    }
}

private extension ModelPart {
    /// The engine calls what it has split or cut "cube.stl_A".
    func title(in object: ModelObject?) -> String {
        guard let object, name.hasPrefix(object.name + "_") else { return name }
        return String(localized: "Part \(String(name.dropFirst(object.name.count + 1)))")
    }
}

private struct FilamentPicker: View {
    let workspace: Workspace
    @Binding var slot: Int?
    /// The slot of the model, for a part that can follow it.
    let model: Int?

    var body: some View {
        Picker("Filament", selection: $slot) {
            if let model { Text("Like the Model (\(model + 1))").tag(Int?.none) }
            ForEach(Array(workspace.selection.filaments.enumerated()), id: \.offset) { slot, name in Text("\(slot + 1): \(name)").tag(Int?.some(slot)) }
        }
        .accessibilityIdentifier(AccessibilityID.ObjectSettings.filament)
    }
}

/// An introduction, a way back, something in between, and the pages of settings.
private struct OwnSettings<Middle: View>: View {
    let settings: SettingsModel
    let intro, question: LocalizedStringKey
    @ViewBuilder let middle: Middle
    @State private var isResetting = false
    @AppStorage("settingsMode") private var mode: SettingDefinition.Mode = .simple

    var body: some View {
        let changes = settings.presets[.process]?.changed.count ?? 0
        Section {
            Text(intro).font(.footnote)
            if changes > 0 {
                Button("Reset \(changes) Changes", role: .destructive) { isResetting = true }
                    .accessibilityIdentifier(AccessibilityID.ObjectSettings.reset)
                    .confirmationDialog(question, isPresented: $isResetting, titleVisibility: .visible) {
                        Button("Reset Changes", role: .destructive) { Task { await settings.reset(nil, in: .process) } }
                    }
            }
        }
        middle
        if case .success(let layout) = SettingsLayout.bundled, let process = layout.presets.first(where: { $0.kind == .process }) {
            Section {
                ForEach(process.pages.filter { !SettingsPageScreen.content($0, .process, settings, .develop).groups.isEmpty }) { page in
                    NavigationLink(page.title.translated) { SettingsPageScreen(page: page, kind: .process, model: settings, mode: $mode) }
                        .accessibilityIdentifier(AccessibilityID.Settings.link(page.id))
                }
            }
        }
    }
}
