import SlicerEngine
import SwiftUI

/// The changed settings of one preset.
struct PresetChanges: Identifiable {
    struct Change: Identifiable {
        let definition: SettingDefinition
        let old, new: [String]
        var id: String { definition.key }
    }

    let kind: PresetKind
    /// The first one with this preset.
    let slot: Int
    let preset: String
    let changes: [Change]
    /// As the engine takes them.
    let values: [String: SettingValue]
    var id: String { "\(kind) \(preset)" }
}

extension SettingsModel {
    /// Everything that is changed and not saved, in the order of the desktop app. Slots with the same filament share their changes.
    var unsaved: [PresetChanges] {
        let filaments = filaments.enumerated().filter { slot, filament in !self.filaments.prefix(slot).contains { $0.preset == filament.preset } }
        let all = [(PresetKind.process, 0, presets[.process])] + filaments.map { (.filament, $0.offset, $0.element) } + [(.printer, 0, presets[.printer])]
        return all.compactMap { kind, slot, settings in
            guard let settings, !settings.changed.isEmpty else { return nil }
            let changes = settings.changed.compactMap { key, old in
                definitions[key].map { PresetChanges.Change(definition: $0, old: old.texts, new: settings.values[key]?.texts ?? []) }
            }
            return PresetChanges(kind: kind, slot: slot, preset: settings.preset, changes: changes.sorted { ($0.definition.title, $0.id) < ($1.definition.title, $1.id) },
                                 values: settings.values.filter { settings.changed[$0.key] != nil })
        }
    }
}

/// Lists what is changed, like the desktop app, and saves it. Each setting can go back to the value of its preset.
struct SaveChangesSheet: View {
    /// What a person decided before something else replaces the changes.
    enum Decision { case saved, discarded, transferred }

    let workspace: Workspace
    /// Only the changes of the preset in this place. nil lists all.
    var only: (kind: PresetKind, slot: Int)?
    /// The preset that comes next and can take the changes over.
    var next: String?
    /// Something waits for the decision. nil only saves.
    var decided: ((Decision) -> Void)?

    /// By group. What is not in here has the suggested name.
    @State private var names: [String: String] = [:]
    @State private var checks: [String: PresetNameCheck] = [:]
    @State private var problem: String?
    @State private var isSaving = false
    @State private var asksToReplace = false
    @Environment(\.dismiss) private var dismiss

    private var groups: [PresetChanges] {
        let all = workspace.settings.unsaved
        guard let only else { return all }
        let preset = workspace.selectedName(only.kind, slot: only.slot)
        return all.filter { $0.kind == only.kind && $0.preset == preset }
    }

    private func isOwn(_ group: PresetChanges) -> Bool { workspace.presets[group.kind]?.first { $0.name == group.preset }?.system == false }

    /// As the desktop app suggests it. A preset of the manufacturer cannot change.
    private func name(_ group: PresetChanges) -> String {
        names[group.id] ?? (isOwn(group) ? group.preset : String(localized: "\(group.preset) - Copy", comment: "The suggested name for a preset of one's own"))
    }

    var body: some View {
        let groups = groups
        NavigationStack {
            Form {
                if let decided { decision(decided, isEmpty: groups.isEmpty) }
                if let problem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Color.warningText)
                }
                ForEach(groups) { section($0) }
            }
            .tint(.actionText)
            .navigationTitle(decided == nil ? "Save Changes" : "Unsaved Changes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.accessibilityIdentifier(AccessibilityID.SavePreset.cancel) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { if groups.contains(where: { checks[$0.id]?.exists == true }) { asksToReplace = true } else { save(groups, replacing: false) } }
                        .disabled(isSaving || groups.isEmpty || groups.contains { checks[$0.id].map { $0.problem != nil } ?? true })
                        .accessibilityIdentifier(AccessibilityID.SavePreset.save)
                }
            }
            .confirmationDialog("You have presets with these names already: \(groups.filter { checks[$0.id]?.exists == true }.map(name).formatted(.list(type: .and))).", isPresented: $asksToReplace, titleVisibility: .visible) {
                Button("Replace Them", role: .destructive) { save(groups, replacing: true) }
            }
            .task(id: groups.map(name)) {
                checks = [:]
                for group in groups {
                    let found = try? await workspace.checkPresetName(name(group), for: group.kind, slot: group.slot)
                    // The answer for an earlier text is of no use.
                    if Task.isCancelled { return }
                    checks[group.id] = found
                }
            }
            // All of them went back, and nothing waits.
            .onChange(of: groups.isEmpty) { if groups.isEmpty, decided == nil, !isSaving { dismiss() } }
            .interactiveDismissDisabled(isSaving)
        }
        .blocksMenuBar()
    }

    @ViewBuilder private func decision(_ decided: @escaping (Decision) -> Void, isEmpty: Bool) -> some View {
        Section {
            Text(isEmpty ? "Nothing is changed any more." : next == nil ? "These changes get lost unless you save them." : "These changes get lost unless you save them or take them along.").font(.footnote)
            if isEmpty {
                Button("Continue") { finish(decided, .discarded) }.accessibilityIdentifier(AccessibilityID.SavePreset.discard)
            } else {
                if let next {
                    Button("Transfer Them to “\(next)”") { finish(decided, .transferred) }.accessibilityIdentifier(AccessibilityID.SavePreset.transfer)
                }
                Button("Discard Changes", role: .destructive) { finish(decided, .discarded) }
                    .foregroundStyle(Color.warningText)
                    .accessibilityIdentifier(AccessibilityID.SavePreset.discard)
            }
        }
        .disabled(isSaving)
    }

    private func finish(_ decided: (Decision) -> Void, _ decision: Decision) {
        dismiss()
        decided(decision)
    }

    private func section(_ group: PresetChanges) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 4) {
                Text("Save as").font(.footnote).foregroundStyle(Color.subdued)
                TextField("Name", text: Binding(get: { name(group) }, set: { names[group.id] = $0 }))
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .accessibilityIdentifier(AccessibilityID.SavePreset.name("\(group.kind)"))
                if let text = checks[group.id]?.problem?.translated {
                    Label(text, systemImage: "exclamationmark.triangle.fill").font(.footnote).foregroundStyle(Color.warningText)
                        .accessibilityIdentifier(AccessibilityID.SavePreset.problem)
                }
            }
            ForEach(group.changes) { change in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(change.definition.title)
                        // G-code can be long.
                        Text("\(ComparePresets.text(change.old, change.definition)) → \(ComparePresets.text(change.new, change.definition))")
                            .font(.footnote).foregroundStyle(Color.subdued).lineLimit(4)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier(AccessibilityID.SavePreset.change(change.id))
                    Spacer()
                    RevertButton(title: change.definition.title, identifier: AccessibilityID.SavePreset.revert(change.id)) {
                        await workspace.settings.reset(change.definition, in: group.kind, slot: group.slot)
                    }
                }
            }
        } header: {
            VStack(alignment: .leading, spacing: 2) {
                Text(group.kind == .process ? "Process" : group.kind == .filament ? "Filament" : "Printer")
                Text(group.preset).font(.footnote)
            }
            .foregroundStyle(Color.subdued)
        }
        .disabled(isSaving)
    }

    private func save(_ groups: [PresetChanges], replacing: Bool) {
        isSaving = true
        problem = nil
        let named = groups.map { ($0, name($0)) }
        Task {
            defer { isSaving = false }
            for (group, name) in named {
                do { try await workspace.savePreset(group.kind, slot: group.slot, as: name, replacing: replacing) } catch {
                    // What is saved is not in the list any more.
                    return problem = (error as? EngineError)?.message.translated ?? error.localizedDescription
                }
            }
            dismiss()
            decided?(.saved)
        }
    }
}

/// Brings back the value of the preset.
struct RevertButton: View {
    let title: String
    let identifier: String
    let action: () async -> Void

    var body: some View {
        Button { Task { await action() } } label: {
            Image(systemName: "arrow.uturn.backward").font(.body.weight(.medium)).foregroundStyle(Color.changed).frame(minWidth: 44, minHeight: 44).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Revert \(title)")
        .accessibilityIdentifier(identifier)
    }
}

/// Marks what is changed.
struct ChangedDot: View {
    var body: some View { Circle().fill(Color.changed).frame(width: 8, height: 8).accessibilityHidden(true) }
}

/// Opens a page of settings, with a dot when something on it is changed.
struct SettingsPageLabel: View {
    let page: SettingsPage
    let changed: Set<String>

    var body: some View {
        let isChanged = page.groups.flatMap(\.lines).flatMap(\.options).contains { changed.contains($0.key) }
        HStack {
            Text(page.title.translated)
            Spacer()
            if isChanged { ChangedDot() }
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(isChanged ? "Changed" : "")
    }
}
