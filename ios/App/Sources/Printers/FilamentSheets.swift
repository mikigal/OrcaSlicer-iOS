import SlicerEngine
import SwiftUI

/// The spools of a printer, and what a person can do with them: load, unload and dry. Only what the printer offers now.
struct SpoolsView: View {
    private enum Opened: Identifiable, Hashable {
        case tray(Int), drying(Int)
        var id: Self { self }
    }

    let state: PrinterState
    /// Nothing is offered when a person has not allowed it.
    var controls = PrinterControls()
    var perform: (FilamentCommand) -> Void = { _ in }
    @State private var opened: Opened?
    @State private var ending: Int?
    @Environment(\.dynamicTypeSize) private var textSize

    private var units: [PrinterState.FilamentUnit] { state.units.isEmpty ? [.init(id: 0, label: "", trays: state.trays.map(\.id))] : state.units }

    var body: some View {
        ForEach(units) { unit in
            VStack(alignment: .leading, spacing: 12) {
                if !unit.label.isEmpty { header(unit) }
                let trays = unit.trays.compactMap { id in state.trays.first { $0.id == id } }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .top), count: textSize.isAccessibilitySize ? 2 : max(4, min(trays.count, 4))), spacing: 14) {
                    ForEach(trays) { tray in place(tray) }
                }
                drying(unit)
            }
            .padding(.vertical, 6)
            // Not at the section: a list would attach them to each of its rows.
            .sheet(item: Binding(get: { opened.flatMap { belongs($0, to: unit) ? $0 : nil } }, set: { opened = $0 })) { sheet($0, unit) }
            .confirmationDialog("Stop drying?", isPresented: Binding(get: { ending == unit.id }, set: { if !$0 { ending = nil } }), titleVisibility: .visible) {
                Button("Stop Drying", role: .destructive) { perform(.stopDrying(unit: unit.id)) }
            }
        }
    }

    private func belongs(_ opened: Opened, to unit: PrinterState.FilamentUnit) -> Bool {
        switch opened {
        case .tray(let id): unit.trays.contains(id)
        case .drying(let id): unit.id == id
        }
    }

    private func header(_ unit: PrinterState.FilamentUnit) -> some View {
        HStack {
            Text(unit.label.fromPrinter).font(.subheadline.weight(.semibold))
            if let nozzle = unit.nozzle, state.nozzles.count == 2 { Text(nozzle == 0 ? "Left" : "Right").font(.footnote).foregroundStyle(Color.subdued) }
            Spacer()
            if let humidity = unit.humidity {
                Label(humidity.formatted(.percent.precision(.fractionLength(0))), systemImage: "humidity").font(.footnote.monospacedDigit()).foregroundStyle(Color.subdued)
            }
        }
    }

    // MARK: Drying

    @ViewBuilder private func drying(_ unit: PrinterState.FilamentUnit) -> some View {
        if let drying = unit.drying {
            HStack {
                Label(text(drying), systemImage: "heat.waves").font(.footnote.monospacedDigit())
                    .accessibilityIdentifier(AccessibilityID.Control.drying)
                Spacer()
                if controls.stopsDrying.contains(unit.id) {
                    Button("Stop Drying") { ending = unit.id }
                        .font(.footnote.weight(.semibold))
                        .buttonStyle(.borderless)
                        .tint(.warningText)
                        .accessibilityIdentifier(AccessibilityID.Control.stopDrying)
                }
            }
            .frame(minHeight: 44)
        } else if controls.drying[unit.id] != nil {
            Button("Dry Filament…", systemImage: "heat.waves") { opened = .drying(unit.id) }
                .font(.subheadline)
                .buttonStyle(.borderless)
                .tint(.actionText)
                .frame(minHeight: 44)
                .accessibilityIdentifier(AccessibilityID.Control.dry)
        } else if let reason = controls.dryingObstacles[unit.id] {
            Label(reason.fromPrinter, systemImage: "heat.waves").font(.footnote).foregroundStyle(Color.subdued)
        }
    }

    private func text(_ drying: PrinterState.Drying) -> String {
        var parts = [String(localized: "Drying")]
        if let degrees = drying.temperature { parts.append("\(Int(degrees.rounded())) °C") }
        if let left = drying.remaining { parts.append(String(localized: "\(Format.duration(left)) left")) }
        return parts.joined(separator: ", ")
    }

    // MARK: Spools

    @ViewBuilder private func place(_ tray: PrinterState.Tray) -> some View {
        if controls.loading.contains(tray.id) || controls.unloading.contains(tray.id) {
            Button { opened = .tray(tray.id) } label: { spool(tray).contentShape(.rect) }
                .buttonStyle(.plain)
                .accessibilityIdentifier(AccessibilityID.Control.spool(tray.label))
        } else {
            spool(tray)
        }
    }

    private func spool(_ tray: PrinterState.Tray) -> some View {
        let isLoaded = state.loaded.contains(tray.id)
        return VStack(spacing: 4) {
            Spool(color: tray.color)
            // Right below the spool: names have one or two lines, and the bars stay at one height.
            ZStack { if let remaining = tray.remaining { ProgressView(value: remaining).tint(Color.actionText).accessibilityLabel("Left on the spool") } }
                .frame(width: 44, height: 6)
            Text(tray.label.fromPrinter).font(.footnote.weight(.semibold))
                .foregroundStyle(isLoaded ? Color.white : .primary)
                .padding(.horizontal, 8)
                .padding(.vertical, 1)
                .background(isLoaded ? Color.action : .clear, in: .capsule)
                .accessibilityValue(isLoaded ? Text("In the nozzle") : Text(verbatim: ""))
            Text(Self.name(tray)).font(.caption)
            if let color = Self.color(tray) { Text(color).font(.caption).foregroundStyle(Color.subdued) }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    static func name(_ tray: PrinterState.Tray) -> String { tray.product?.replacing("Bambu ", with: "") ?? tray.material ?? String(localized: "Empty") }
    static func color(_ tray: PrinterState.Tray) -> String? {
        guard let material = tray.material, let color = tray.color else { return nil }
        return FilamentColors.bundled.name(color, of: tray.product ?? material)
    }

    @ViewBuilder private func sheet(_ opened: Opened, _ unit: PrinterState.FilamentUnit) -> some View {
        switch opened {
        case .tray(let id):
            if let tray = state.trays.first(where: { $0.id == id }) {
                TraySheet(tray: tray, canLoad: controls.loading.contains(id), canUnload: controls.unloading.contains(id), replaces: !state.loaded.isEmpty && !state.loaded.contains(id), perform: perform)
            }
        case .drying(let id):
            if let limits = controls.drying[id] { DryingSheet(unit: unit, limits: limits, perform: perform) }
        }
    }
}

private struct TraySheet: View {
    let tray: PrinterState.Tray
    let canLoad: Bool
    let canUnload: Bool
    /// Another filament goes out first.
    let replaces: Bool
    let perform: (FilamentCommand) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 16) {
                        Spool(color: tray.color)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(tray.product ?? tray.material ?? String(localized: "Empty")).font(.headline)
                            if let color = SpoolsView.color(tray) { Text(color).font(.subheadline).foregroundStyle(Color.subdued) }
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
                Section {
                    if canLoad { button("Load into the Nozzle", "arrow.down.to.line", AccessibilityID.Control.load, .load(tray: tray.id)) }
                    if canUnload { button("Unload from the Nozzle", "arrow.up.to.line", AccessibilityID.Control.unload, .unload(tray: tray.id)) }
                } footer: {
                    Text(replaces && canLoad ? "The nozzle heats up, and the filament that is in it goes out first. This takes a few minutes. Look at the printer's screen if it asks for help."
                         : "The nozzle heats up for this. It takes a few minutes. Look at the printer's screen if it asks for help.").foregroundStyle(Color.subdued)
                }
            }
            .tint(.actionText)
            .navigationTitle(tray.label.fromPrinter)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(Color(.systemGroupedBackground))
        .blocksMenuBar()
    }

    private func button(_ title: LocalizedStringKey, _ symbol: String, _ identifier: String, _ command: FilamentCommand) -> some View {
        Button(title, systemImage: symbol) {
            perform(command)
            dismiss()
        }
        .accessibilityIdentifier(identifier)
    }
}

private struct DryingSheet: View {
    let unit: PrinterState.FilamentUnit
    let limits: PrinterDryingLimits
    let perform: (FilamentCommand) -> Void
    @State private var temperature: Double
    @State private var hours: Int
    @State private var rotates = false
    @Environment(\.dismiss) private var dismiss

    init(unit: PrinterState.FilamentUnit, limits: PrinterDryingLimits, perform: @escaping (FilamentCommand) -> Void) {
        (self.unit, self.limits, self.perform) = (unit, limits, perform)
        _temperature = State(initialValue: limits.usualTemperature)
        _hours = State(initialValue: limits.usualHours)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Stepper(value: $temperature, in: limits.temperature, step: 5) { LabeledContent("Temperature") { Text("\(Int(temperature)) °C").monospacedDigit() } }
                        .accessibilityIdentifier(AccessibilityID.Control.dryingTemperature)
                    Stepper(value: $hours, in: limits.hours) { LabeledContent("Time") { Text(Format.duration(Double(hours) * 3600)).monospacedDigit() } }
                        .accessibilityIdentifier(AccessibilityID.Control.dryingHours)
                    if limits.canRotate { Toggle("Turn the Spools", isOn: $rotates) }
                } footer: {
                    Text(limits.canRotate ? "Filament that softens early, like PLA and TPU, needs a low temperature. Turn the spools only when no filament is in the feeders."
                         : "Filament that softens early, like PLA and TPU, needs a low temperature.").foregroundStyle(Color.subdued)
                }
                Section {
                    Button("Start Drying") {
                        perform(.dry(unit: unit.id, temperature: temperature, hours: hours, rotates: rotates))
                        dismiss()
                    }
                    .accessibilityIdentifier(AccessibilityID.Control.startDrying)
                }
            }
            .tint(.actionText)
            .navigationTitle(unit.label.fromPrinter)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(Color(.systemGroupedBackground))
        .blocksMenuBar()
    }
}
