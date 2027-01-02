import SlicerEngine
import SwiftUI

/// The filament and the settings of the process for one model alone, and for its parts. What is not changed here follows the
/// process.
struct ObjectSettingsSheet: View {
    let workspace: Workspace
    let session: Workspace.ObjectSettingsSession
    @Environment(\.dismiss) private var dismiss

    private var model: Workspace.Model? { workspace.models.first { $0.id == session.id } }
    /// More than the model itself.
    private var parts: [ModelPart] { model.map { $0.object.parts.count > 1 ? $0.object.parts : [] } ?? [] }
    private var ranges: [LayerRange] { model?.object.layerRanges.sorted { ($0.from, $0.to) < ($1.from, $1.to) } ?? [] }
    /// Why the last change did not work.
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            List {
                OwnSettings(settings: session.settings, intro: "What you change here is for this model only. Everything else follows the process.",
                            question: "Let this model follow the process again?") {
                    if let model { Section { NameRow(name: model.object.name) { await workspace.rename(nil, to: $0, in: session) } } }
                    if let model, workspace.selection.filaments.count > 1 {
                        Section {
                            FilamentPicker(workspace: workspace, slot: Binding(get: { model.object.filament }, set: { slot in Task { await workspace.selectFilament(slot, in: session) } }), model: nil)
                        }
                    }
                    if !parts.isEmpty {
                        Section {
                            ForEach(parts) { part in
                                NavigationLink { PartSettings(workspace: workspace, session: session, part: part.id) { dismiss() } } label: { row(part) }
                                    .accessibilityIdentifier(AccessibilityID.ObjectSettings.part(part.name))
                            }
                        } header: {
                            Text("Parts").foregroundStyle(Color.subdued)
                        }
                    }
                    Section {
                        ForEach(Array(ranges.enumerated()), id: \.element.id) { index, range in
                            NavigationLink { RangeSettings(workspace: workspace, session: session, range: range.id) } label: { row(range) }
                                .accessibilityIdentifier(AccessibilityID.ObjectSettings.range(index))
                        }
                        Button("Add Height Range", systemImage: "plus") { Task { problem = await workspace.addLayerRange(in: session) } }
                            .accessibilityIdentifier(AccessibilityID.ObjectSettings.addRange)
                        if let problem { ProblemLabel(text: problem) }
                    } header: {
                        Text("Height Ranges").foregroundStyle(Color.subdued)
                    } footer: {
                        Text("Layers between two heights can have their own layer height, filament and settings.").foregroundStyle(Color.subdued)
                    }
                }
            }
            .tint(.actionText)
            .navigationTitle(((model?.object.name ?? "") as NSString).deletingPathExtension)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { AppNavigation.shared.finishTyping { dismiss() } }.accessibilityIdentifier(AccessibilityID.ObjectSettings.done) }
            }
        }
        .blocksMenuBar()
    }

    private func row(_ part: ModelPart) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(part.title(in: model?.object))
            let details = [part.type == .part ? nil : part.type.title,
                           part.filament.map { String(localized: "Filament \($0 + 1)") },
                           part.changed.isEmpty ? nil : String(localized: "\(part.changed.count) changed settings")].compactMap(\.self)
            if !details.isEmpty { Text(details.joined(separator: " · ")).font(.footnote).foregroundStyle(Color.subdued) }
        }
    }

    private func row(_ range: LayerRange) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(range.title)
            // The layer height is always one of them.
            let details = [range.filament.map { String(localized: "Filament \($0 + 1)") }, range.changed.count < 2 ? nil : String(localized: "\(range.changed.count - 1) changed settings")].compactMap(\.self)
            if !details.isEmpty { Text(details.joined(separator: " · ")).font(.footnote).foregroundStyle(Color.subdued) }
        }
    }
}

private extension LayerRange {
    var title: String {
        let style = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...2))
        return String(localized: "\(from.formatted(style)) to \(to.formatted(style)) mm", comment: "Heights above the plate")
    }
}

/// The name of a model or part, to change it.
private struct NameRow: View {
    let name: String
    /// Returns why it did not work.
    let rename: (String) async -> String?
    @State private var typed = ""
    @State private var id = UUID()
    /// On its way to the engine.
    @State private var sent: String?
    @State private var problem: String?
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack {
            Text("Name")
            TextField("Name", text: $typed)
                .multilineTextAlignment(.trailing)
                .autocorrectionDisabled()
                .focused($isFocused)
                .submitLabel(.done)
                .accessibilityIdentifier(AccessibilityID.ObjectSettings.name)
        }
        .onChange(of: name, initial: true) { if !isFocused { typed = name } }
        .onChange(of: isFocused) {
            if isFocused { AppNavigation.shared.beganEditing(id) } else {
                finish()
                AppNavigation.shared.endedEditing(id)
            }
        }
        .onDisappear {
            finish()
            AppNavigation.shared.endedEditing(id)
        }
        if let problem { ProblemLabel(text: problem) }
    }

    private func finish() {
        let wanted = typed.trimmingCharacters(in: .whitespaces)
        guard typed != name, wanted != name, wanted != sent else { return }
        sent = wanted
        Task {
            problem = await rename(wanted)
            sent = nil
            if problem != nil { typed = name }
        }
    }
}

private struct ProblemLabel: View {
    let text: String

    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle.fill").font(.footnote).foregroundStyle(Color.warningText)
            .accessibilityIdentifier(AccessibilityID.ObjectSettings.problem)
    }
}

/// The same for one part. What is not changed here follows its model.
private struct PartSettings: View {
    let workspace: Workspace
    let session: Workspace.ObjectSettingsSession
    let part: PartID
    /// Of the whole sheet.
    let close: () -> Void
    @State private var settings: SettingsModel?
    @State private var problem: String?
    @Environment(\.dismiss) private var dismiss

    private var model: Workspace.Model? { workspace.models.first { $0.id == session.id } }

    var body: some View {
        let shown = model?.object.parts.first { $0.id == part }
        // A model needs something that is printed.
        let isNeeded = shown?.type == .part && model?.object.parts.count { $0.type == .part } == 1
        List {
            if let shown {
                Section {
                    NameRow(name: shown.name) { await workspace.rename(part, to: $0, in: session) }
                    if shown.type != .seam, !isNeeded {
                        Picker("Kind", selection: Binding(get: { shown.type }, set: { type in Task { problem = await workspace.changeType(of: part, to: type, in: session) } })) {
                            ForEach(ModelPart.PartType.choices, id: \.self) { Text($0.title).tag($0) }
                        }
                        .accessibilityIdentifier(AccessibilityID.ObjectSettings.partType)
                    }
                    Button("Move, Turn and Scale", systemImage: "move.3d") {
                        AppNavigation.shared.finishTyping {
                            session.placesNext = part
                            close()
                        }
                    }
                    .accessibilityIdentifier(AccessibilityID.ObjectSettings.place)
                    if !isNeeded {
                        Button("Remove Part", role: .destructive) {
                            Task {
                                problem = await workspace.removePart(part, in: session)
                                if problem == nil { dismiss() }
                            }
                        }
                        .foregroundStyle(Color.warningText)
                    .accessibilityIdentifier(AccessibilityID.ObjectSettings.removePart)
                    }
                    if let problem { ProblemLabel(text: problem) }
                }
            }
            if let settings, let model, let shown, shown.hasSettings {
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
        .tint(.actionText)
        .navigationTitle(shown?.title(in: model?.object) ?? "")
        .navigationBarTitleDisplayMode(.inline)
        // The type can change to one without settings, and back.
        .task(id: shown?.hasSettings) { settings = shown?.hasSettings == true ? await workspace.settings(of: part, in: session) : nil }
        // The list of parts says how many are changed.
        .onDisappear { Task { await workspace.refresh() } }
    }
}

/// The same for the layers between two heights.
private struct RangeSettings: View {
    let workspace: Workspace
    let session: Workspace.ObjectSettingsSession
    let range: LayerRange.ID
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var settings: SettingsModel?
    @State private var problem: String?
    @Environment(\.dismiss) private var dismiss

    private var model: Workspace.Model? { workspace.models.first { $0.id == session.id } }

    var body: some View {
        let shown = model?.object.layerRanges.first { $0.id == range }
        List {
            if let shown, let model {
                Section {
                    height("From", shown.from, AccessibilityID.ObjectSettings.from) { await workspace.moveLayerRange(range, from: $0, to: shown.to, in: session) }
                    height("To", shown.to, AccessibilityID.ObjectSettings.to) { await workspace.moveLayerRange(range, from: shown.from, to: $0, in: session) }
                    if let settings, let text = settings.presets[.process]?.values["layer_height"]?.texts.first, let value = Double(text) {
                        height("Layer Height", value, AccessibilityID.ObjectSettings.layerHeight) { number in
                            let field = settings.field("layer_height", in: .process)
                            await settings.change(field, to: "\(number)")
                            return settings.refusals[field]?.message
                        }
                    }
                    if workspace.selection.filaments.count > 1 {
                        FilamentPicker(workspace: workspace, slot: Binding(get: { shown.filament }, set: { slot in Task { await workspace.selectFilament(slot, part: range, in: session) } }), model: model.object.filament)
                    }
                    Button("Remove Height Range", role: .destructive) {
                        Task {
                            problem = await workspace.removeLayerRange(range, in: session)
                            if problem == nil { dismiss() }
                        }
                    }
                    .foregroundStyle(Color.warningText)
                    .accessibilityIdentifier(AccessibilityID.ObjectSettings.removeRange)
                    if let problem { ProblemLabel(text: problem) }
                }
                if let settings {
                    OwnSettings(settings: settings, intro: "What you change here is for these layers only. Everything else follows the model.",
                                question: "Let these layers follow the model again?", always: 1) {}
                }
            }
        }
        .tint(.actionText)
        .navigationTitle(shown?.title ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .task { if settings == nil { settings = await workspace.settings(of: range, in: session) } }
        .onDisappear { Task { await workspace.refresh() } }
    }

    private func height(_ title: LocalizedStringResource, _ value: Double, _ identifier: String, _ change: @escaping (Double) async -> String?) -> some View {
        // Not LabeledContent: for XCUITest and VoiceOver its field would fill the whole row.
        let layout = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
        return layout {
            Text(title)
            if !textSize.isAccessibilitySize { Spacer() }
            NumberField(title: String(localized: title), value: value, unit: "mm", digits: 2) { number in Task { problem = await change(number) } }
                .accessibilityIdentifier(identifier)
        }
    }
}

private extension ModelPart {
    /// The engine calls what it has split or cut "cube.stl_A".
    func title(in object: ModelObject?) -> String {
        // And what a person has added "Generic-Cylinder".
        if let shape = PartShape.allCases.first(where: { name.lowercased() == "generic-\($0)" }) { return shape.title }
        guard let object, name.hasPrefix(object.name + "_") else { return (name as NSString).deletingPathExtension }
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
    /// So many settings are changed in any case.
    var always = 0
    @ViewBuilder let middle: Middle
    @State private var isResetting = false
    @AppStorage("settingsMode") private var mode: SettingDefinition.Mode = .simple

    var body: some View {
        let changes = (settings.presets[.process]?.changed.count ?? 0) - always
        Section {
            Text(intro).font(.footnote)
            if changes > 0 {
                Button("Reset \(changes) Changes", role: .destructive) { isResetting = true }
                    .foregroundStyle(Color.warningText)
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
                    NavigationLink { SettingsPageScreen(page: page, kind: .process, model: settings, mode: $mode) } label: {
                        SettingsPageLabel(page: page, changed: Set(settings.presets[.process]?.changed.keys.map { $0 } ?? []))
                    }
                        .accessibilityIdentifier(AccessibilityID.Settings.link(page.id))
                }
            }
        }
    }
}
