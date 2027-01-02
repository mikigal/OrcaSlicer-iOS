import SlicerEngine
import SwiftUI

/// The test prints of the desktop app's menu "Calibration", and what was found on those that are printed. Kinds, fields and texts
/// come from the engine.
struct CalibrationSheet: View {
    let workspace: Workspace
    @Environment(\.dismiss) private var dismiss
    @State private var kinds: [Calibration]?

    var body: some View {
        NavigationStack {
            List {
                if !workspace.calibrationPrints.isEmpty {
                    Section {
                        ForEach(workspace.calibrationPrints) { print in
                            NavigationLink { CalibrationReading(workspace: workspace, print: print) { dismiss() } } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(print.info.name.translated)
                                    Text("\(print.info.filament), \(print.date.formatted(date: .abbreviated, time: .shortened))").font(.footnote).foregroundStyle(Color.subdued)
                                }
                            }
                            .accessibilityIdentifier(AccessibilityID.Calibration.made(print.info.kind.rawValue))
                        }
                        .onDelete { offsets in for print in offsets.map({ workspace.calibrationPrints[$0] }) { workspace.forget(print) } }
                    } header: {
                        Text("Enter the Result").foregroundStyle(Color.subdued)
                    }
                }
                if let kinds {
                    Section {
                        ForEach(kinds) { kind in
                            NavigationLink { CalibrationForm(workspace: workspace, calibration: kind) { dismiss() } } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(title(kind))
                                    if let problem = kind.problem { Text(problem.translated).font(.footnote).foregroundStyle(Color.subdued) }
                                }
                            }
                            .disabled(kind.problem != nil)
                            .accessibilityIdentifier(AccessibilityID.Calibration.kind(kind.kind.rawValue))
                        }
                    } header: {
                        Text("New Test Print").foregroundStyle(Color.subdued)
                    } footer: {
                        Text("For \(workspace.selection.printer) and \(workspace.selection.filaments.first ?? "").").foregroundStyle(Color.subdued)
                    }
                } else {
                    ProgressView().frame(maxWidth: .infinity)
                }
            }
            .navigationTitle("Calibration")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() }.accessibilityIdentifier(AccessibilityID.Calibration.close) } }
            .task { kinds = await workspace.calibrations() }
        }
        .blocksMenuBar()
    }

    private func title(_ kind: Calibration) -> String { [kind.group, kind.name].compactMap { $0?.translated }.joined(separator: ": ") }
}

/// What a person can choose for one test.
private struct CalibrationForm: View {
    let workspace: Workspace
    let calibration: Calibration
    let done: () -> Void
    @State private var values: CalibrationValues = [:]
    @State private var check: CalibrationCheck?
    @State private var problem: String?
    @State private var isMaking = false

    var body: some View {
        Form {
            if !calibration.notes.isEmpty {
                Section { ForEach(calibration.notes, id: \.self) { Text($0.translated).font(.footnote) } }
            }
            Section {
                ForEach(calibration.fields) { field in
                    CalibrationInput(field: field, value: Binding(get: { values[field.key] }, set: { set(field, $0) }))
                }
            }
            if let text = problem ?? check?.problem {
                Section { Label(text.translated, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).accessibilityIdentifier(AccessibilityID.Calibration.problem) }
            }
            if let notes = check?.notes, !notes.isEmpty {
                Section { ForEach(notes, id: \.self) { Text($0.translated).font(.footnote) } }
            }
            Section {
                Button { make() } label: {
                    HStack {
                        Text("Put on a New Plate")
                        Spacer()
                        if isMaking { ProgressView() }
                    }
                }
                .disabled(isMaking || check?.problem != nil)
                .accessibilityIdentifier(AccessibilityID.Calibration.make)
                Link("Read About This Test", destination: calibration.guide)
            } footer: {
                Text("Slice and print it like any other plate. Then come back here to enter what you see on it.").foregroundStyle(Color.subdued)
            }
        }
        .tint(.actionText)
        .navigationTitle(calibration.name.translated)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { KeyboardDone() }
        .onAppear { if values.isEmpty { values = Dictionary(uniqueKeysWithValues: calibration.fields.compactMap { field in field.value.map { (field.key, $0) } }) } }
        .task(id: values) {
            // While somebody types.
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled, !values.isEmpty else { return }
            check = await workspace.check(calibration.kind, values)
        }
    }

    private func set(_ field: CalibrationField, _ value: SettingValue?) {
        values[field.key] = value
        problem = nil
        // A choice brings the usual values of others along.
        if field.type == .choice, let choice = field.choices?.first(where: { $0.value == value?.texts.first }), let others = choice.values { values.merge(others) { $1 } }
    }

    private func make() {
        isMaking = true
        problem = nil
        AppNavigation.shared.finishTyping {
            Task {
                problem = await workspace.addCalibration(calibration.kind, values)
                isMaking = false
                guard problem == nil else { return }
                AppNavigation.shared.tab = .plate
                done()
            }
        }
    }
}

/// What a person has found on a test print, and the settings that follow from it.
private struct CalibrationReading: View {
    let workspace: Workspace
    let print: CalibrationPrint
    let done: () -> Void
    @State private var values: CalibrationValues = [:]
    @State private var results: [CalibrationResult] = []
    @State private var problem: String?
    @State private var isForgetting = false
    @State private var isUsing = false

    private var fields: [CalibrationField] { print.info.reading.fields }

    /// The long name: the short one only makes sense on its page.
    private func name(of result: CalibrationResult) -> String {
        guard let definition = workspace.settings.definitions[result.key] else { return result.key }
        return (definition.fullLabel ?? definition.title).translated
    }

    var body: some View {
        Form {
            Section { Text(print.info.reading.text.translated).font(.subheadline) }
            Section {
                ForEach(fields) { field in CalibrationInput(field: field, value: Binding(get: { values[field.key] }, set: { values[field.key] = $0 })) }
            }
            if let problem {
                Section { Label(problem.translated, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).accessibilityIdentifier(AccessibilityID.Calibration.problem) }
            }
            if !results.isEmpty {
                Section {
                    ForEach(results) { result in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(name(of: result))
                            Text("\(result.before.texts.joined(separator: ", ")) → \(result.value.texts.joined(separator: ", "))").monospacedDigit()
                            Text(result.preset).font(.footnote).foregroundStyle(Color.subdued)
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier(AccessibilityID.Calibration.result(result.key))
                    }
                    Button("Use These Values") {
                        isUsing = true
                        Task {
                            await workspace.use(results, of: print)
                            done()
                        }
                    }
                    .disabled(isUsing)
                    .accessibilityIdentifier(AccessibilityID.Calibration.use)
                } footer: {
                    Text("They are changes of the preset. Save them in the settings to keep them.").foregroundStyle(Color.subdued)
                }
            }
            Section { Button("Forget This Test", role: .destructive) { isForgetting = true }.foregroundStyle(Color.warningText) }
        }
        .tint(.actionText)
        .navigationTitle(print.info.name.translated)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { KeyboardDone() }
        .confirmationDialog("Forget this test without a result?", isPresented: $isForgetting, titleVisibility: .visible) {
            Button("Forget This Test", role: .destructive) {
                workspace.forget(print)
                done()
            }
        }
        .onAppear { if values.isEmpty { values = Dictionary(uniqueKeysWithValues: fields.compactMap { field in field.value.map { (field.key, $0) } }) } }
        .task(id: values) {
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            (results, problem) = ([], nil)
            // Nobody is told off before everything is entered.
            guard fields.allSatisfy({ values[$0.key]?.texts.first?.isEmpty == false }) else { return }
            do { results = try await workspace.results(of: print, values) } catch { problem = (error as? EngineError)?.message ?? error.localizedDescription }
        }
    }
}

private struct CalibrationInput: View {
    let field: CalibrationField
    @Binding var value: SettingValue?

    private var text: String { value?.texts.joined(separator: ", ") ?? "" }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            switch field.type {
            case .choice:
                Picker(field.label.translated, selection: Binding(get: { text }, set: { value = .text($0) })) {
                    if value == nil { Text("Choose").tag("") }
                    ForEach(field.choices ?? []) { Text($0.label.translated).tag($0.value) }
                }
                .accessibilityIdentifier(AccessibilityID.Calibration.field(field.key))
            case .toggle:
                Toggle(field.label.translated, isOn: Binding(get: { text == "1" }, set: { value = .text($0 ? "1" : "0") }))
                    .accessibilityIdentifier(AccessibilityID.Calibration.field(field.key))
            case .number, .numbers:
                HStack {
                    Text(field.label.translated)
                    TextField(field.label.translated, text: Binding(get: { text }, set: { typed($0) }), prompt: Text(field.type == .numbers ? "None" : "Required"))
                        .multilineTextAlignment(.trailing)
                        .keyboardType(field.type == .numbers ? .numbersAndPunctuation : .decimalPad)
                        .accessibilityIdentifier(AccessibilityID.Calibration.field(field.key))
                    if let unit = field.unit, !unit.isEmpty { Text(unit).foregroundStyle(Color.subdued).accessibilityHidden(true) }
                }
            }
            if let note = field.note { Text(note.translated).font(.footnote).foregroundStyle(Color.subdued) }
        }
    }

    private func typed(_ text: String) {
        guard field.type == .numbers else {
            let text = text.replacing(",", with: ".").trimmingCharacters(in: .whitespaces)
            return value = text.isEmpty ? nil : .text(text)
        }
        // An unfinished list stays as it is typed: the last item can be empty.
        let items = text.replacing(";", with: ",").split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        value = .list(items == [""] ? [] : items)
    }
}
