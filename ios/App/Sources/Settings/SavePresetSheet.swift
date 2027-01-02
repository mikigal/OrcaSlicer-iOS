import SlicerEngine
import SwiftUI

/// The form in a sheet of its own.
struct SavePresetSheet: View {
    let workspace: Workspace
    let kind: PresetKind
    let slot: Int
    /// Called after the preset is saved.
    var saved: () -> Void = {}
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            SavePresetForm(workspace: workspace, kind: kind, slot: slot, saved: saved)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.accessibilityIdentifier(AccessibilityID.SavePreset.cancel) }
                }
        }
        .blocksMenuBar()
    }
}

/// Saves the changed settings of a selected preset, in the preset itself when it is a person's own, or as a new one.
struct SavePresetForm: View {
    let workspace: Workspace
    let kind: PresetKind
    let slot: Int
    /// Called after the preset is saved.
    private let saved: () -> Void
    @State private var name: String
    @State private var check: PresetNameCheck?
    @State private var isSaving = false
    @State private var problem: String?
    @State private var asksToReplace = false
    @FocusState private var isFocused: Bool
    @Environment(\.dismiss) private var dismiss
    private let current: Preset?

    init(workspace: Workspace, kind: PresetKind, slot: Int, saved: @escaping () -> Void = {}) {
        self.saved = saved
        self.workspace = workspace
        self.kind = kind
        self.slot = slot
        let name = workspace.selectedName(kind, slot: slot) ?? ""
        current = workspace.presets[kind]?.first { $0.name == name }
        // As the desktop app suggests it.
        _name = State(initialValue: current?.system == false ? name : String(localized: "\(name) - Copy", comment: "The suggested name for a preset of one's own"))
    }

    var body: some View {
        Form {
            Section {
                TextField("Name", text: $name)
                    .focused($isFocused)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .accessibilityIdentifier(AccessibilityID.SavePreset.name)
            } footer: {
                Group {
                    if let text = problem ?? check?.problem?.translated {
                        Label(text, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
                            .accessibilityIdentifier(AccessibilityID.SavePreset.problem)
                    } else if current?.system == false, name == current?.name {
                        Text("The changes go into your preset.")
                    } else {
                        Text("A new preset with these settings. “\(current?.name ?? "")” stays as it is.")
                    }
                }
                .foregroundStyle(Color.subdued)
            }
        }
        .navigationTitle("Save Preset")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { if check?.exists == true { asksToReplace = true } else { save(replacing: false) } }
                    .disabled(isSaving || check == nil || check?.problem != nil)
                    .accessibilityIdentifier(AccessibilityID.SavePreset.save)
            }
        }
        .confirmationDialog("Another preset of yours has this name.", isPresented: $asksToReplace, titleVisibility: .visible) {
            Button("Replace It", role: .destructive) { save(replacing: true) }
        }
        .task(id: name) {
            problem = nil
            check = nil
            let found = try? await workspace.checkPresetName(name, for: kind, slot: slot)
            // The answer for an earlier text is of no use.
            if !Task.isCancelled { check = found }
        }
        .onAppear { isFocused = true }
        .interactiveDismissDisabled(isSaving)
    }

    private func save(replacing: Bool) {
        isSaving = true
        Task {
            do {
                try await workspace.savePreset(kind, slot: slot, as: name, replacing: replacing)
                dismiss()
                saved()
            } catch {
                problem = (error as? EngineError)?.message.translated ?? error.localizedDescription
            }
            isSaving = false
        }
    }
}
