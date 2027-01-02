import SlicerEngine
import SwiftUI

/// One setting: its name with help, and a control for each of its values.
struct SettingRow: View {
    let definition: SettingDefinition
    let kind: PresetKind
    let title: String
    let isCode: Bool
    let model: SettingsModel

    init(definition: SettingDefinition, kind: PresetKind, title: String, isCode: Bool, model: SettingsModel) {
        self.definition = definition
        self.kind = kind
        self.title = model.rule(definition.key, in: kind)?.label?.translated ?? title
        self.isCode = isCode
        self.model = model
    }

    var body: some View {
        let items = model.items(definition, in: kind)
        if definition.isList && definition.scope == nil {
            // Any number of values: their own screen.
            NavigationLink {
                ListEditorScreen(definition: definition, kind: kind, title: title, model: model)
            } label: {
                HStack {
                    SettingName(definition: definition, kind: kind, title: title, model: model)
                    Spacer()
                    Text(items.isEmpty ? "None" : "\(items.count)").foregroundStyle(Color.subdued)
                }
            }
            .accessibilityIdentifier(AccessibilityID.Settings.control(definition.key))
        } else if items.isEmpty {
            HStack {
                SettingName(definition: definition, kind: kind, title: title, model: model)
                Spacer()
                Text("Not in this preset").foregroundStyle(Color.subdued)
            }
        } else if items.count == 1 {
            ValueRow(definition: definition, field: field(0), title: title, isCode: isCode, model: model) {
                SettingName(definition: definition, kind: kind, title: title, model: model)
            }
        } else {
            SettingName(definition: definition, kind: kind, title: title, model: model)
                .listRowSeparator(.hidden, edges: .bottom)
            ForEach(items.indices, id: \.self) { index in
                let name = model.itemName(definition, in: kind, index: index)
                ValueRow(definition: definition, field: field(index), title: "\(title), \(name)", isCode: isCode, model: model) {
                    Text(name).foregroundStyle(Color.subdued).padding(.leading, 12)
                }
            }
        }
    }

    private func field(_ index: Int) -> SettingsModel.Field {
        model.field(definition.key, in: kind, index: index)
    }
}

/// The name of a setting, with a marker when it is changed. Opens the help.
private struct SettingName: View {
    let definition: SettingDefinition
    let kind: PresetKind
    let title: String
    let model: SettingsModel
    @State private var showsHelp = false

    /// Why the setting has no effect now, if it has none.
    private var reason: String? {
        guard let rule = model.rule(definition.key, in: kind), !rule.isEnabled || !rule.isVisible else { return nil }
        return rule.reason?.translated ?? String(localized: "This setting has no effect with the current values of other settings.")
    }

    var body: some View {
        let isChanged = model.isChanged(definition, in: kind)
        HStack(spacing: 2) {
            help(isChanged)
            if isChanged {
                RevertButton(title: title, identifier: AccessibilityID.Settings.revert(definition.key)) { await model.reset(definition, in: kind) }
            }
        }
    }

    private func help(_ isChanged: Bool) -> some View {
        Button { showsHelp = true } label: {
            HStack(spacing: 6) {
                if isChanged { ChangedDot() }
                Text(title).multilineTextAlignment(.leading).foregroundStyle(reason == nil ? Color.primary : Color.subdued)
            }
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityValue(isChanged ? "Changed" : "")
        .accessibilityHint(reason ?? String(localized: "Shows what this setting does"))
        .accessibilityIdentifier(AccessibilityID.Settings.name(definition.key))
        .sheet(isPresented: $showsHelp) {
            SettingHelp(definition: definition, kind: kind, title: title, reason: reason, model: model)
        }
    }
}

/// One value: a label, the control, and why the engine refused the last text.
private struct ValueRow<Name: View>: View {
    let definition: SettingDefinition
    let field: SettingsModel.Field
    let title: String
    let isCode: Bool
    let model: SettingsModel
    @ViewBuilder let name: Name

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if definition.isNullable {
                override
            } else {
                labeled { ValueControl(definition: definition, field: field, title: title, isCode: isCode, model: model) }
            }
            if let refusal = model.refusals[field] {
                Label(refusal.message, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .accessibilityIdentifier(AccessibilityID.Settings.problem(field.key))
            }
        }
    }

    /// A filament can leave the printer's value as it is, or set its own.
    @ViewBuilder private var override: some View {
        let value = model.value(field) ?? "nil", inherited = model.inherited(field)
        let isOn = Binding(get: { value != "nil" }, set: { isOn in
            let start = inherited ?? definition.defaultValue.texts.first { $0 != "nil" } ?? "0"
            Task { await model.change(field, to: isOn ? start : "nil") }
        })
        labeled {
            Toggle("Override \(title)", isOn: isOn).labelsHidden()
                .disabled(model.rule(field.key, in: field.kind, index: field.index).map { !$0.isEnabled } ?? false)
                .accessibilityIdentifier(AccessibilityID.Settings.override(field.key))
        }
        if isOn.wrappedValue {
            ValueControl(definition: definition, field: field, title: title, isCode: isCode, model: model)
                .frame(maxWidth: .infinity, alignment: .trailing)
        } else if let inherited {
            Text("From the printer or process: \(definition.display(inherited))").font(.footnote).foregroundStyle(Color.subdued)
        }
    }

    /// Side by side where it fits, below each other for long names and large text.
    private func labeled(@ViewBuilder _ control: () -> some View) -> some View {
        let control = control()
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { name.fixedSize(); Spacer(minLength: 8); control.fixedSize() }
            VStack(alignment: .leading, spacing: 6) {
                name
                control.frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .frame(minHeight: 44)
    }
}

/// A control that fits the type of the setting.
private struct ValueControl: View {
    let definition: SettingDefinition
    let field: SettingsModel.Field
    let title: String
    let isCode: Bool
    let model: SettingsModel

    var body: some View {
        let value = model.value(field) ?? "", rule = model.rule(field.key, in: field.kind, index: field.index)
        Group {
            if isCode || definition.isMultiline {
                NavigationLink {
                    CodeEditorScreen(title: title, field: field, model: model)
                } label: {
                    Text(value.isEmpty ? "Empty" : "Edit").foregroundStyle(Color.subdued)
                }
            } else if definition.type == .bool {
                Toggle(title, isOn: Binding(get: { value == "1" }, set: { change($0 ? "1" : "0") })).labelsHidden()
            } else if definition.type == .enum {
                Picker(title, selection: Binding(get: { value }, set: { change($0) })) {
                    let choices = definition.choices(rule)
                    ForEach(choices, id: \.value) { Text($0.label).tag($0.value) }
                    // A value that cannot be chosen now, or that this version does not offer.
                    if !choices.contains(where: { $0.value == value }) { Text(definition.label(forValue: value)).tag(value) }
                }
                .labelsHidden()
                .pickerStyle(.menu)
            } else {
                HStack(spacing: 4) {
                    ValueField(definition: definition, title: title, value: model.refusals[field]?.text ?? value) { change($0) }
                        // Another preset gets a new field, so that an unfinished text stays with the old one.
                        .id(field)
                    if !definition.values.isEmpty { suggestions }
                    if let unit = definition.unit(for: value) {
                        Text(unit).foregroundStyle(Color.subdued).accessibilityHidden(true)
                    }
                }
            }
        }
        .disabled(rule.map { !$0.isEnabled } ?? false)
        .accessibilityIdentifier(AccessibilityID.Settings.control(field.key, index: field.index))
    }

    private var suggestions: some View {
        Menu("Suggestions", systemImage: "chevron.up.chevron.down") {
            ForEach(definition.values, id: \.self) { value in Button(definition.label(forValue: value)) { change(value) } }
        }
        .labelStyle(.iconOnly)
        .frame(minWidth: 44, minHeight: 44)
    }

    private func change(_ text: String) {
        Task { await model.change(field, to: text) }
    }
}

/// Text field for numbers and short texts. Selects its content when editing starts, so typing replaces the old value.
/// Hands the text over when editing ends, and until then shows exactly what was typed.
private struct ValueField: View {
    let definition: SettingDefinition
    let title: String
    let value: String
    let commit: (String) -> Void
    /// Fixed for numbers: the field's own width follows its title, which can be long.
    @ScaledMetric private var numberWidth = 64.0
    @State private var typed = ""
    @State private var selection: TextSelection?
    @State private var id = UUID()
    @FocusState private var isFocused: Bool
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        TextField(title, text: $typed, selection: $selection, prompt: Text("Empty"))
            .focused($isFocused)
            .multilineTextAlignment(.trailing)
            .foregroundStyle(isEnabled ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
            .keyboardType(definition.usesNumberPad ? (definition.type == .int ? .numberPad : .decimalPad) : .default)
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .frame(width: definition.isNumber ? numberWidth : nil)
            .frame(minWidth: definition.isNumber ? nil : 130, minHeight: 44)
            .onChange(of: isFocused) {
                if !isFocused {
                    finish()
                    AppNavigation.shared.endedEditing(id)
                } else {
                    AppNavigation.shared.beganEditing(id)
                    if !typed.isEmpty { selection = TextSelection(range: typed.startIndex..<typed.endIndex) }
                }
            }
            .onDisappear {
                if isFocused { finish() }
                AppNavigation.shared.endedEditing(id)
            }
            .onChange(of: value, initial: true) { if !isFocused { typed = value } }
    }

    private func finish() {
        if typed != value { commit(typed) }
    }
}

/// What a setting does, the preset's value and the limits.
private struct SettingHelp: View {
    let definition: SettingDefinition
    let kind: PresetKind
    let title: String
    let reason: String?
    let model: SettingsModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if let reason { Label(reason, systemImage: "info.circle").accessibilityIdentifier(AccessibilityID.Settings.reason) }
                // First, so that it is visible without scrolling on a small iPhone.
                if model.isChanged(definition, in: kind) {
                    Button(model.isOfObject ? "Follow the Process" : "Reset to Preset") {
                        Task { await model.reset(definition, in: kind) }
                        dismiss()
                    }
                    .accessibilityIdentifier(AccessibilityID.Settings.reset)
                }
                if let tooltip = definition.tooltip, !tooltip.isEmpty {
                    Text(tooltip.translated)
                }
                Section {
                    let original = model.original(definition, in: kind)
                    if !definition.isMultiline, !original.isEmpty, original != [""] {
                        LabeledContent(model.isOfObject ? "In the process" : "In the preset", value: original.map(definition.display).joined(separator: ", "))
                    }
                    if let min = definition.min { LabeledContent("Smallest", value: min.formatted()) }
                    if let max = definition.max { LabeledContent("Largest", value: max.formatted()) }
                    LabeledContent("Name in preset files", value: definition.key)
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.accessibilityIdentifier(AccessibilityID.Settings.helpDone)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .blocksMenuBar()
    }
}

/// G-code and other long texts. Hands the text over when typing ends or the screen closes, and closes when another preset is selected:
/// its text belongs to the preset it was opened for.
private struct CodeEditorScreen: View {
    let title: String
    let model: SettingsModel
    // State, because SwiftUI makes this view again with the field of the new preset while the screen stays open.
    @State private var field: SettingsModel.Field
    @State private var original: String
    @State private var text: String
    @State private var id = UUID()
    @FocusState private var isFocused: Bool
    @Environment(\.dismiss) private var dismiss

    init(title: String, field: SettingsModel.Field, model: SettingsModel) {
        self.title = title
        self.model = model
        let value = model.value(field) ?? ""
        _field = State(initialValue: field)
        _original = State(initialValue: value)
        _text = State(initialValue: value)
    }

    var body: some View {
        TextEditor(text: $text)
            .font(.system(.body, design: .monospaced))
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .padding(.horizontal, 12)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .accessibilityIdentifier(AccessibilityID.Settings.codeEditor)
            .focused($isFocused)
            .onChange(of: isFocused) { if isFocused { AppNavigation.shared.beganEditing(id) } else { save() } }
            .onChange(of: model.presets[field.kind]?.preset) { dismiss() }
            .onDisappear(perform: save)
    }

    private func save() {
        defer { AppNavigation.shared.endedEditing(id) }
        guard text != original else { return }
        original = text
        Task { await model.change(field, to: text) }
    }
}

/// A list with any number of values, such as the corners of the plate. The whole list goes to the engine at once.
private struct ListEditorScreen: View {
    /// Keeps its identity when rows above it are deleted, so that an unfinished text stays in its row.
    private struct Row: Identifiable {
        let id = UUID()
        var text: String
    }

    let definition: SettingDefinition
    let kind: PresetKind
    let title: String
    let model: SettingsModel
    @State private var rows: [Row] = []

    var body: some View {
        let items = model.items(definition, in: kind)
        List {
            // The message names the value, and the refused text stays in its row.
            if let refusal = model.refusals[model.field(definition.key, in: kind)] {
                Label(refusal.message, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
                    .accessibilityIdentifier(AccessibilityID.Settings.problem(definition.key))
            }
            ForEach(rows) { row in
                ValueField(definition: definition, title: String(localized: "Value"), value: row.text) { text in
                    guard let i = rows.firstIndex(where: { $0.id == row.id }) else { return }
                    rows[i].text = definition.normalized(text)
                    save()
                }
            }
            .onDelete { offsets in
                rows.remove(atOffsets: offsets)
                save()
            }
            Button("Add Value", systemImage: "plus") {
                rows.append(Row(text: rows.last?.text ?? (definition.isNumber ? "0" : definition.type == .point ? "0x0" : "")))
                save()
            }
            .accessibilityIdentifier(AccessibilityID.Settings.addValue)
        }
        .onChange(of: items, initial: true) {
            guard rows.map(\.text) != items else { return }
            // The engine may write a value differently; the rows are still the same.
            if rows.count == items.count { for i in items.indices { rows[i].text = items[i] } } else { rows = items.map { Row(text: $0) } }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { KeyboardDone() }
    }

    private func save() {
        let texts = rows.map(\.text)
        Task { await model.replace(definition, in: kind, with: texts) }
    }
}

/// The number pad has no return key.
struct KeyboardDone: ToolbarContent {
    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .keyboard) {
            Spacer()
            Button("Done") {
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            }
            .accessibilityIdentifier(AccessibilityID.Settings.keyboardDone)
        }
    }
}
