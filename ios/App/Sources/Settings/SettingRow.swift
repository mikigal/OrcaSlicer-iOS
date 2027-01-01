import SlicerEngine
import SwiftUI

/// One setting: its name with help, and a control for each of its values.
struct SettingRow: View {
    let definition: SettingDefinition
    let kind: PresetKind
    let title: String
    let isCode: Bool
    let model: SettingsModel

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
        .init(kind: kind, key: definition.key, index: index)
    }
}

/// The name of a setting, with a marker when it is changed. Opens the help.
private struct SettingName: View {
    let definition: SettingDefinition
    let kind: PresetKind
    let title: String
    let model: SettingsModel
    @State private var showsHelp = false

    var body: some View {
        let isChanged = model.isChanged(definition, in: kind)
        Button { showsHelp = true } label: {
            HStack(spacing: 6) {
                if isChanged {
                    Circle().fill(.orange).frame(width: 8, height: 8).accessibilityHidden(true)
                }
                Text(title).multilineTextAlignment(.leading)
            }
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityValue(isChanged ? "Changed" : "")
        .accessibilityHint("Shows what this setting does")
        .accessibilityIdentifier(AccessibilityID.Settings.name(definition.key))
        .sheet(isPresented: $showsHelp) {
            SettingHelp(definition: definition, kind: kind, title: title, model: model)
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
        let value = model.items(definition, in: field.kind)[field.index], inherited = model.inherited(field)
        let isOn = Binding(get: { value != "nil" }, set: { isOn in
            let start = inherited ?? definition.defaultValue.texts.first { $0 != "nil" } ?? "0"
            Task { await model.change(field, to: isOn ? start : "nil") }
        })
        labeled {
            Toggle("Override \(title)", isOn: isOn).labelsHidden()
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
        let value = model.items(definition, in: field.kind)[field.index]
        Group {
            if isCode || definition.isMultiline {
                NavigationLink {
                    CodeEditorScreen(title: title, text: value) { text in await model.change(field, to: text) }
                } label: {
                    Text(value.isEmpty ? "Empty" : "Edit").foregroundStyle(Color.subdued)
                }
            } else if definition.type == .bool {
                Toggle(title, isOn: Binding(get: { value == "1" }, set: { change($0 ? "1" : "0") })).labelsHidden()
            } else if definition.type == .enum {
                Picker(title, selection: Binding(get: { value }, set: { change($0) })) {
                    ForEach(definition.values, id: \.self) { Text(definition.label(forValue: $0)).tag($0) }
                    // A value this version does not offer, from an older preset.
                    if !definition.values.contains(value) { Text(value).tag(value) }
                }
                .labelsHidden()
                .pickerStyle(.menu)
            } else {
                HStack(spacing: 4) {
                    ValueField(definition: definition, title: title, value: model.refusals[field]?.text ?? value) { change($0) }
                    if !definition.values.isEmpty { suggestions }
                    if let unit = definition.unit(for: value) {
                        Text(unit).foregroundStyle(Color.subdued).accessibilityHidden(true)
                    }
                }
            }
        }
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
    @FocusState private var isFocused: Bool

    var body: some View {
        TextField(title, text: $typed, selection: $selection, prompt: Text("Empty"))
            .focused($isFocused)
            .multilineTextAlignment(.trailing)
            .keyboardType(definition.usesNumberPad ? (definition.type == .int ? .numberPad : .decimalPad) : .default)
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .frame(width: definition.isNumber ? numberWidth : nil)
            .frame(minWidth: definition.isNumber ? nil : 130, minHeight: 44)
            .onChange(of: isFocused) {
                if !isFocused {
                    finish()
                } else if !typed.isEmpty {
                    selection = TextSelection(range: typed.startIndex..<typed.endIndex)
                }
            }
            .onDisappear { if isFocused { finish() } }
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
    let model: SettingsModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                // First, so that it is visible without scrolling on a small iPhone.
                if model.isChanged(definition, in: kind) {
                    Button("Reset to Preset") {
                        Task { await model.reset(definition, in: kind) }
                        dismiss()
                    }
                    .accessibilityIdentifier(AccessibilityID.Settings.reset)
                }
                if let tooltip = definition.tooltip, !tooltip.isEmpty {
                    Text(tooltip)
                }
                Section {
                    let original = model.original(definition, in: kind)
                    if !definition.isMultiline, !original.isEmpty, original != [""] {
                        LabeledContent("In the preset", value: original.map(definition.display).joined(separator: ", "))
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
    }
}

/// G-code and other long texts. Hands the text over when the screen closes.
private struct CodeEditorScreen: View {
    let title: String
    @State var text: String
    let commit: (String) async -> Void

    var body: some View {
        TextEditor(text: $text)
            .font(.system(.body, design: .monospaced))
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .padding(.horizontal, 12)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .accessibilityIdentifier(AccessibilityID.Settings.codeEditor)
            .onDisappear { Task { await commit(text) } }
    }
}

/// A list with any number of values, such as the corners of the plate.
private struct ListEditorScreen: View {
    let definition: SettingDefinition
    let kind: PresetKind
    let title: String
    let model: SettingsModel

    var body: some View {
        let items = model.items(definition, in: kind)
        List {
            if let refusal = model.refusals[.init(kind: kind, key: definition.key, index: 0)] {
                Label(refusal.message, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
            }
            ForEach(items.indices, id: \.self) { index in
                ValueField(definition: definition, title: "Value \(index + 1)", value: items[index]) { text in
                    Task { await model.change(.init(kind: kind, key: definition.key, index: index), to: text) }
                }
            }
            .onDelete { offsets in
                var rest = items
                rest.remove(atOffsets: offsets)
                Task { await model.replace(definition, in: kind, with: rest) }
            }
            Button("Add Value", systemImage: "plus") {
                let new = items.last ?? (definition.isNumber ? "0" : definition.type == .point ? "0x0" : "")
                Task { await model.replace(definition, in: kind, with: items + [new]) }
            }
            .accessibilityIdentifier(AccessibilityID.Settings.addValue)
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { KeyboardDone() }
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
