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

    /// What the plate was sliced with, and below it what is in the printer.
    private func mapping(_ trays: [PrinterState.Tray]) -> some View {
        Section {
            ForEach(used, id: \.slot) { filament in
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        FilamentSwatch(color: filament.color)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(used.count > 1 ? "\(filament.slot + 1): \(filament.product)" : filament.product).font(.subheadline.weight(.semibold))
                            Text(FilamentText.details(filament.material, filament.color, of: filament.product)).font(.footnote).foregroundStyle(Color.subdued)
                        }
                    }
                    .accessibilityElement(children: .combine)
                    Text("Print with").font(.footnote).foregroundStyle(Color.subdued)
                    ForEach(trays) { tray in row(tray, for: filament.slot) }
                }
                .padding(.vertical, 4)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier(AccessibilityID.Print.tray(filament.slot))
            }
        } header: {
            Text("Filament").foregroundStyle(Color.subdued)
        }
        .disabled(store.isSending)
    }

    private func row(_ tray: PrinterState.Tray, for slot: Int) -> some View {
        let isChosen = options.trays.indices.contains(slot) && options.trays[slot] == tray.id
        return Button {
            if options.trays.indices.contains(slot) { options.trays[slot] = tray.id }
        } label: {
            HStack(spacing: 10) {
                FilamentSwatch(color: tray.color, size: 34)
                VStack(alignment: .leading, spacing: 1) {
                    Text("\(tray.label.fromPrinter): \(tray.product ?? tray.material ?? String(localized: "Empty"))").foregroundStyle(Color.primary)
                    if let material = tray.material { Text(FilamentText.details(material, tray.color, of: tray.product ?? material)).font(.footnote).foregroundStyle(Color.subdued) }
                }
                Spacer(minLength: 0)
                if isChosen { Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.actionText).accessibilityHidden(true) }
            }
            .padding(8)
            .background(Color(.tertiarySystemFill), in: .rect(cornerRadius: 10))
            .overlay { if isChosen { RoundedRectangle(cornerRadius: 10).strokeBorder(Color.actionText, lineWidth: 2) } }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(tray.material == nil)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
        .accessibilityIdentifier(AccessibilityID.Print.choice(slot, tray.id))
    }

    @ViewBuilder private var problems: some View {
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
            // Here, because above it can be out of sight.
            if case .failed(let error) = store.sending {
                Label(error.message.fromPrinter, systemImage: "exclamationmark.triangle.fill").font(.footnote).foregroundStyle(Color.warningText)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier(AccessibilityID.Print.failure)
            }
            if !store.canStartPrints(on: printer) {
                Text(printer.link == .bambuLAN ? "Start the print at the printer, or allow starting from here on the printer's page." : "Start the print at the printer. From here it comes after tests with real printers.").font(.footnote)
            } else if printer.abilities.contains(.startAfterSending) {
                Button { isConfirming = true } label: { Label("Print", systemImage: "printer").frame(maxWidth: .infinity, minHeight: 34) }
                    .buttonStyle(.borderedProminent)
                    .tint(.action)
                    .disabled(!canStart)
                    .accessibilityIdentifier(AccessibilityID.Print.start)
                if let obstacle { Text(obstacle).font(.footnote).accessibilityIdentifier(AccessibilityID.Print.obstacle) }
            }
            Button { send(starts: false) } label: { Text(store.canStartPrints(on: printer) ? "Only Send the File" : "Send the File").frame(maxWidth: .infinity, minHeight: 34) }
                .buttonStyle(.bordered)
                .tint(.actionText)
                .disabled(!canSend)
                .accessibilityIdentifier(AccessibilityID.Print.send)
        }
    }

    // MARK: Checks

    private var used: [(slot: Int, material: String, product: String, color: String?)] {
        output.summary.filaments.map { use in
            let values = workspace.settings.filaments.indices.contains(use.slot) ? workspace.settings.filaments[use.slot].values : [:]
            let color = values["default_filament_colour"]?.texts.first
            // Without the printers it is for: "Bambu PLA Basic @BBL X1C".
            let product = workspace.selectedName(.filament, slot: use.slot).map { $0.split(separator: " @").first.map(String.init) ?? $0 }, material = values["filament_type"]?.texts.first ?? "Filament"
            return (use.slot, material, product ?? material, color?.isEmpty == false ? color : nil)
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
    private var canStart: Bool { canSend && warnings.isEmpty && printer != nil && obstacle == nil }

    /// Why a print cannot start, when no warning says it. A pale button alone explains nothing.
    private var obstacle: String? {
        guard let printer else { return nil }
        if workspace.isOutdated { return String(localized: "The plate has changed. Slice it again.") }
        if let warning = output.blockingWarnings.first { return warning.text.translated }
        if !warnings.isEmpty { return warnings[0] }
        guard printer.abilities.contains(.status) else { return nil }
        guard let state else { return String(localized: "Waiting for the printer.") }
        guard state.isFree else {
            if state.isChangingFilament { return "The printer is changing its filament. Wait until this is done, or look at its screen if it needs help.".fromPrinter }
            switch state.activity {
            case .connecting: return String(localized: "Connecting to the printer.")
            case .offline(let reason): return reason.fromPrinter
            default: return String(localized: "The printer is busy: \(state.title)")
            }
        }
        let isChosen = state.trays.isEmpty || used.allSatisfy { options.trays.indices.contains($0.slot) && options.trays[$0.slot] != nil }
        return isChosen ? nil : String(localized: "Choose what to print with for each filament.")
    }

    private func send(starts: Bool) {
        guard let printer else { return }
        options.startsPrinting = starts
        let output = output, link = printer.link
        store.send({ try await output.printerFile(for: link) }, as: name.trimmingCharacters(in: .whitespaces) + (link != .bambuLAN && output.hostsNeed3MF ? ".gcode" : ""), to: printer, options: options) {
            guard starts else { return sent = printer }
            // A person wants to see the first layer.
            store.showsPicture = true
            store.wanted = printer.id
            AppNavigation.shared.tab = .printers
            dismiss()
        }
    }
}
