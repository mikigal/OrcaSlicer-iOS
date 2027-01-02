import SlicerEngine
import SwiftUI

/// Sends the sliced plate to a printer.
struct PrintSheet: View {
    let store: PrinterStore
    let workspace: Workspace
    let output: Workspace.Output
    @State private var selected: UUID?
    @State private var name: String
    @State private var options = PrintOptions()
    @State private var isConfirming = false
    /// Which printer has the file now.
    @State private var sent: Printer?
    @Environment(\.dismiss) private var dismiss

    init(store: PrinterStore, workspace: Workspace, output: Workspace.Output) {
        self.store = store
        self.workspace = workspace
        self.output = output
        _name = State(initialValue: (output.file.lastPathComponent as NSString).deletingPathExtension)
        // The printer the plate was sliced for, when there is one.
        _selected = State(initialValue: (store.printers.first { $0.model == workspace.printerModel } ?? store.printers.first)?.id)
    }

    private var printer: Printer? { store.printers.first { $0.id == selected } }
    private var state: PrinterState? { selected.flatMap { store.states[$0] } }

    var body: some View {
        NavigationStack {
            Form {
                if store.isSimulated { SimulatedNote() }
                if let sent { result(sent) } else if store.printers.isEmpty { noPrinter } else { form }
            }
            .tint(.actionText)
            .safeAreaInset(edge: .bottom) { if sent == nil, printer != nil { actions } }
            .navigationTitle("Print")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(sent == nil ? "Close" : "Done") { dismiss() }
                        .disabled(store.isSending)
                        .accessibilityIdentifier(AccessibilityID.Print.close)
                }
            }
            .interactiveDismissDisabled(store.isSending)
            .task(id: selected) { if let printer { await store.watch(printer) } }
            .onChange(of: state?.trays, initial: true) { options.trays = matched }
            .onDisappear { store.forgetFailure() }
            .confirmationDialog("Is the build plate empty and clean? The printer starts as soon as it has the file.", isPresented: $isConfirming, titleVisibility: .visible) {
                Button("Start Print") { send(starts: true) }.accessibilityIdentifier(AccessibilityID.Print.confirm)
            }
        }
        .blocksMenuBar()
    }

    private var noPrinter: some View {
        Text("Add a printer in the Printers tab first.").accessibilityIdentifier(AccessibilityID.Print.noPrinter)
    }

    private func result(_ printer: Printer) -> some View {
        Section {
            Label(options.startsPrinting ? "\(printer.name) has the file and starts printing." : "\(printer.name) has the file.", systemImage: "checkmark.circle.fill")
                .accessibilityIdentifier(AccessibilityID.Print.sent)
            if options.startsPrinting { Text("Watch the first layer. You can stop the print in the Printers tab.").font(.footnote) }
        }
    }

    // MARK: Form

    @ViewBuilder private var form: some View {
        Section {
            Picker("Printer", selection: $selected) {
                ForEach(store.printers) { Text($0.name).tag(Optional($0.id)) }
            }
            .accessibilityIdentifier(AccessibilityID.Print.printer)
            if let state { LabeledContent("Status", value: state.title) }
            LabeledContent("File") {
                TextField("File", text: $name).multilineTextAlignment(.trailing).autocorrectionDisabled().accessibilityIdentifier(AccessibilityID.Print.name)
            }
        }
        .disabled(store.isSending)
        if let printer, store.canStartPrints(on: printer), printer.abilities.contains(.filamentMapping), let trays = state?.trays, !trays.isEmpty { mapping(trays) }
        if let printer, store.canStartPrints(on: printer), printer.abilities.contains(.preparation) {
            Section {
                Toggle("Level the Bed", isOn: $options.levelsBed)
                Toggle("Calibrate the Flow", isOn: $options.calibratesFlow)
                Toggle("Record a Timelapse", isOn: $options.recordsTimelapse)
            }
            .disabled(store.isSending)
        }
        problems
    }

    /// Always visible, also on a small iPhone.
    private var actions: some View {
        VStack(spacing: 8) { buttons }
            .padding(.horizontal)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity)
            .background(Color(.systemBackground))
    }

    private func mapping(_ trays: [PrinterState.Tray]) -> some View {
        Section {
            ForEach(used, id: \.slot) { filament in
                Picker(selection: Binding(get: { options.trays.indices.contains(filament.slot) ? options.trays[filament.slot] : nil }, set: { options.trays[filament.slot] = $0 })) {
                    Text("Choose").tag(Int?.none)
                    ForEach(trays.filter { $0.material != nil }) { Text("\($0.label): \($0.material ?? "")").tag(Optional($0.id)) }
                } label: {
                    HStack {
                        FilamentSwatch(color: filament.color)
                        Text(used.count > 1 ? "\(filament.slot + 1): \(filament.material)" : filament.material)
                    }
                }
                .accessibilityIdentifier(AccessibilityID.Print.tray(filament.slot))
            }
        } header: {
            Text("Filament").foregroundStyle(Color.subdued)
        }
        .disabled(store.isSending)
    }

    @ViewBuilder private var problems: some View {
        if case .failed(let error) = store.sending {
            Section { Label(error.message.fromPrinter, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).accessibilityIdentifier(AccessibilityID.Print.failure) }
        }
        ForEach(warnings, id: \.self) { text in
            Section { Label(text, systemImage: "exclamationmark.triangle").accessibilityIdentifier(AccessibilityID.Print.warning) }
        }
    }

    @ViewBuilder private var buttons: some View {
        if case .running(_, let progress) = store.sending {
            HStack(spacing: 12) {
                ProgressView(value: progress) { Text("Sending, \(progress.formatted(.percent.precision(.fractionLength(0))))") }
                    .accessibilityIdentifier(AccessibilityID.Print.progress)
                Button("Cancel") { store.cancelSending() }.buttonStyle(.bordered).accessibilityIdentifier(AccessibilityID.Print.cancel)
            }
            Text("Keep the app open until the file is sent.").font(.footnote)
        } else if let printer {
            if !store.canStartPrints(on: printer) {
                Text(printer.link == .bambuLAN ? "Start the print at the printer, or allow starting from here on the printer's page." : "Start the print at the printer. From here it comes after tests with real printers.").font(.footnote)
            } else if printer.abilities.contains(.startAfterSending) {
                Button { isConfirming = true } label: { Label("Print", systemImage: "printer").frame(maxWidth: .infinity, minHeight: 34) }
                    .buttonStyle(.borderedProminent)
                    .tint(.action)
                    .disabled(!canStart)
                    .accessibilityIdentifier(AccessibilityID.Print.start)
            }
            Button { send(starts: false) } label: { Text(store.canStartPrints(on: printer) ? "Only Send the File" : "Send the File").frame(maxWidth: .infinity, minHeight: 34) }
                .buttonStyle(.bordered)
                .tint(.actionText)
                .disabled(!canSend)
                .accessibilityIdentifier(AccessibilityID.Print.send)
        }
    }

    // MARK: Checks

    private var used: [(slot: Int, material: String, color: String?)] {
        output.summary.filaments.map { use in
            let values = workspace.settings.filaments.indices.contains(use.slot) ? workspace.settings.filaments[use.slot].values : [:]
            let color = values["default_filament_colour"]?.texts.first
            return (use.slot, values["filament_type"]?.texts.first ?? "Filament", color?.isEmpty == false ? color : nil)
        }
    }

    /// One entry for each slot of the plate.
    private var matched: [Int?] {
        let used = used
        var result = [Int?](repeating: nil, count: (used.map(\.slot).max() ?? -1) + 1)
        for (filament, tray) in zip(used, PrinterStore.match(used.map { ($0.material, $0.color) }, to: state?.trays ?? [])) { result[filament.slot] = tray }
        return result
    }

    private var isForAnotherPrinter: Bool {
        guard let model = printer?.model, let sliced = workspace.printerModel else { return false }
        return model != sliced
    }

    private var warnings: [String] {
        guard let printer else { return [] }
        var all: [String] = []
        if isForAnotherPrinter { all.append(String(localized: "This plate is sliced for a \(workspace.printerModel ?? ""), but \(printer.name) is a \(printer.model ?? ""). Choose its preset and slice again.")) }
        if let trays = state?.trays, !trays.isEmpty {
            for filament in used {
                let chosen = options.trays.indices.contains(filament.slot) ? options.trays[filament.slot] : nil
                guard let tray = trays.first(where: { $0.id == chosen }) else { continue }
                guard let material = tray.material else {
                    all.append(String(localized: "\(tray.label) holds nothing, but the plate is sliced for \(filament.material)."))
                    continue
                }
                if material.caseInsensitiveCompare(filament.material) != .orderedSame {
                    all.append(String(localized: "\(tray.label) holds \(material), but the plate is sliced for \(filament.material)."))
                }
            }
        }
        return all
    }

    private var canSend: Bool { !workspace.isOutdated && output.blockingWarnings.isEmpty && !name.trimmingCharacters(in: .whitespaces).isEmpty }

    /// Starting needs more than sending: a wrong start can damage a printer.
    private var canStart: Bool {
        guard canSend, warnings.isEmpty, let printer else { return false }
        guard printer.abilities.contains(.status) else { return true }
        guard let state, state.isFree else { return false }
        return state.trays.isEmpty || used.allSatisfy { options.trays.indices.contains($0.slot) && options.trays[$0.slot] != nil }
    }

    private func send(starts: Bool) {
        guard let printer else { return }
        options.startsPrinting = starts
        let output = output, link = printer.link
        store.send({ try await output.printerFile(for: link) }, as: name.trimmingCharacters(in: .whitespaces) + (link != .bambuLAN && output.hostsNeed3MF ? ".gcode" : ""), to: printer, options: options) { sent = printer }
    }
}
