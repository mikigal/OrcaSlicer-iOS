import SwiftUI

/// One option: its name, a control that fits its type, and help.
struct SettingRow: View {
    let option: OptionDefinition
    let title: String
    let isCode: Bool
    let draft: SettingsDraft
    @State private var showsHelp = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            // Side by side where it fits, below each other for long names and large text.
            if isCode || option.multiline == true {
                NavigationLink {
                    CodeEditorScreen(option: option, title: title, draft: draft)
                } label: {
                    HStack {
                        name
                        Spacer()
                        Text(draft.value(option).isEmpty ? "Empty" : "Edit").foregroundStyle(Color.subdued)
                    }
                }
                .accessibilityIdentifier(AccessibilityID.Settings.control(option.key))
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { name.fixedSize(); Spacer(minLength: 8); control.fixedSize() }
                    VStack(alignment: .leading, spacing: 6) {
                        name
                        control.frame(maxWidth: .infinity, alignment: .trailing)
                    }
                }
            }
            if let problem = option.problem(with: draft.value(option)), !draft.value(option).isEmpty {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .accessibilityIdentifier(AccessibilityID.Settings.problem(option.key))
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if draft.isChanged(option) {
                Button("Reset", systemImage: "arrow.uturn.backward") { draft.reset(option) }
            }
        }
        .sheet(isPresented: $showsHelp) {
            SettingHelp(option: option, title: title, draft: draft)
        }
    }

    private var name: some View {
        Button { showsHelp = true } label: {
            HStack(spacing: 6) {
                if draft.isChanged(option) {
                    Circle().fill(.orange).frame(width: 8, height: 8).accessibilityHidden(true)
                }
                Text(title).multilineTextAlignment(.leading)
            }
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityValue(draft.isChanged(option) ? "Changed" : "")
        .accessibilityHint("Shows what this setting does")
        .accessibilityIdentifier(AccessibilityID.Settings.name(option.key))
    }

    @ViewBuilder private var control: some View {
        let value = Binding(get: { draft.value(option) }, set: { draft.set($0, for: option) })
        Group {
            switch option.type {
            case .bool where !option.list:
                Toggle(title, isOn: Binding(get: { value.wrappedValue == "1" }, set: { value.wrappedValue = $0 ? "1" : "0" }))
                    .labelsHidden()
            case .enum where !option.list && !option.values.isEmpty:
                Picker(title, selection: value) {
                    ForEach(option.values, id: \.self) { Text(option.label(forValue: $0)).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.menu)
            default:
                HStack(spacing: 4) {
                    ValueField(option: option, title: title, value: value)
                    if let unit = option.unit, !unit.isEmpty {
                        Text(unit).foregroundStyle(Color.subdued).accessibilityHidden(true)
                    }
                }
            }
        }
        .accessibilityIdentifier(AccessibilityID.Settings.control(option.key))
    }
}

/// Text field for numbers and short texts. Selects its content when editing starts, so typing replaces the old value.
/// While it has the focus it shows exactly what was typed: changing the text during typing can lose characters.
private struct ValueField: View {
    let option: OptionDefinition
    let title: String
    @Binding var value: String
    @State private var typed = ""
    @State private var selection: TextSelection?
    @FocusState private var isFocused: Bool

    var body: some View {
        TextField(title, text: $typed, selection: $selection,
                  prompt: Text("Not set"))
            .focused($isFocused)
            .multilineTextAlignment(.trailing)
            .keyboardType(option.usesNumberPad ? (option.type == .int ? .numberPad : .decimalPad) : .default)
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .frame(minWidth: option.isShort ? 70 : 130, minHeight: 44)
            .onChange(of: isFocused) {
                if !isFocused {
                    typed = value
                } else if !typed.isEmpty {
                    selection = TextSelection(range: typed.startIndex..<typed.endIndex)
                }
            }
            .onChange(of: typed) { if isFocused { value = option.normalized(typed) } }
            .onChange(of: value, initial: true) {
                // A reset changes the value from outside; typing already matches it.
                if option.normalized(typed) != value { typed = value }
            }
    }
}

/// What a setting does, its default and its limits.
private struct SettingHelp: View {
    let option: OptionDefinition
    let title: String
    let draft: SettingsDraft
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                // First, so that it is visible without scrolling on a small iPhone.
                if draft.isChanged(option) {
                    Button("Reset to Default") { draft.reset(option); dismiss() }
                        .accessibilityIdentifier(AccessibilityID.Settings.reset)
                }
                if let tooltip = option.tooltip, !tooltip.isEmpty {
                    Text(tooltip)
                }
                Section {
                    if let value = option.defaultValue, !value.isEmpty {
                        LabeledContent("Default", value: option.type == .bool && !option.list
                            ? (value == "1" ? "On" : "Off") : [option.label(forValue: value), option.unit ?? ""].joined(separator: " "))
                    }
                    if let min = option.min { LabeledContent("Smallest", value: min.formatted()) }
                    if let max = option.max { LabeledContent("Largest", value: max.formatted()) }
                    LabeledContent("Name in presets", value: option.key)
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

private struct CodeEditorScreen: View {
    let option: OptionDefinition
    let title: String
    let draft: SettingsDraft

    var body: some View {
        TextEditor(text: Binding(get: { draft.value(option) }, set: { draft.set($0, for: option) }))
            .font(.system(.body, design: .monospaced))
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .padding(.horizontal, 12)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .accessibilityIdentifier(AccessibilityID.Settings.codeEditor)
    }
}
