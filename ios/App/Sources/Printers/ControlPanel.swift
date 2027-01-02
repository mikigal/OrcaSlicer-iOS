import SlicerEngine
import SwiftUI

/// The printer by hand, laid out like in Bambu Lab's own app: what is warm, what blows, the light, and moving. Shows only what the
/// printer says it can do now.
struct ControlPanel: View {
    private enum Editing: Identifiable, Hashable {
        case nozzle, bed, chamber
        case fan(PrinterFan)
        var id: Self { self }
    }

    let store: PrinterStore
    let printer: Printer
    let state: PrinterState
    @State private var editing: Editing?
    @State private var distance = 10.0
    @State private var isHoming = false
    @State private var problem: String?
    @Environment(\.dynamicTypeSize) private var textSize

    private var controls: PrinterControls { state.controls }

    var body: some View {
        Section {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: textSize.isAccessibilitySize ? 1 : 2), spacing: 10) { tiles }
                .listRowInsets(EdgeInsets(top: 10, leading: 10, bottom: 10, trailing: 10))
                // Not at the section: a list would attach it to each of its rows.
                .sheet(item: $editing) { sheet($0) }
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill").font(.footnote).foregroundStyle(Color.warningText)
                    .accessibilityIdentifier(AccessibilityID.Control.problem)
            }
        } header: {
            Text("Control").foregroundStyle(Color.subdued)
        }
        if !controls.isEmpty { Section { movement } header: { Text("Move").foregroundStyle(Color.subdued) } footer: { movementNote } }
    }

    // MARK: Tiles

    @ViewBuilder private var tiles: some View {
        heater("Nozzle", "arrow.down.to.line", state.nozzle, controls.nozzle, .nozzle, details: state.nozzleKind)
        heater("Bed", "square.bottomhalf.filled", state.bed, controls.bed, .bed)
        heater("Chamber", "cube.transparent", state.chamber, controls.chamber, .chamber)
        ForEach(PrinterFan.allCases.filter { state.fans[$0] != nil }, id: \.self) { fan in
            tile(fan.title, "fan", Self.percent(state.fans[fan] ?? 0), isOn: (state.fans[fan] ?? 0) > 0, canChange: controls.fans.contains(fan), AccessibilityID.Control.fan(fan.rawValue)) { editing = .fan(fan) }
        }
        if let isOn = state.isLightOn {
            tile(String(localized: "Light"), isOn ? "lightbulb.fill" : "lightbulb", isOn ? String(localized: "On") : String(localized: "Off"), isOn: isOn, canChange: controls.hasLight, AccessibilityID.Control.light) { perform(.light(!isOn)) }
        }
        if let speed = state.speed {
            Menu {
                Picker("Speed", selection: Binding(get: { speed }, set: { perform(.speed($0)) })) { ForEach(PrintSpeed.allCases, id: \.self) { Text($0.title).tag($0) } }
            } label: {
                TileContent(title: String(localized: "Speed"), symbol: "gauge.with.dots.needle.50percent", value: speed.title, details: nil, isOn: false, canChange: controls.hasSpeed)
            }
            .disabled(!controls.hasSpeed)
            .accessibilityIdentifier(AccessibilityID.Control.speed)
        }
    }

    @ViewBuilder private func heater(_ title: LocalizedStringResource, _ symbol: String, _ temperature: PrinterState.Temperature?, _ limit: Double?, _ kind: Editing, details: String? = nil) -> some View {
        if let temperature {
            let now = Int(temperature.current.rounded())
            let value = temperature.target > 0 ? "\(now) / \(Int(temperature.target.rounded())) °C" : "\(now) °C"
            tile(String(localized: title), symbol, value, details: details, isOn: temperature.target > 0, canChange: limit != nil, AccessibilityID.Control.heater("\(kind)")) { editing = kind }
        }
    }

    private func tile(_ title: String, _ symbol: String, _ value: String, details: String? = nil, isOn: Bool, canChange: Bool, _ identifier: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { TileContent(title: title, symbol: symbol, value: value, details: details, isOn: isOn, canChange: canChange) }
            .buttonStyle(.plain)
            .disabled(!canChange)
            .accessibilityIdentifier(identifier)
    }

    @ViewBuilder private func sheet(_ kind: Editing) -> some View {
        switch kind {
        case .nozzle: TemperatureSheet(title: String(localized: "Nozzle"), current: state.nozzle, limit: controls.nozzle ?? 0, usual: [("PLA", 220), ("PETG", 245), ("ABS", 260)]) { perform(.nozzleTemperature($0)) }
        case .bed: TemperatureSheet(title: String(localized: "Bed"), current: state.bed, limit: controls.bed ?? 0, usual: [("PLA", 55), ("PETG", 70), ("ABS", 90)]) { perform(.bedTemperature($0)) }
        case .chamber: TemperatureSheet(title: String(localized: "Chamber"), current: state.chamber, limit: controls.chamber ?? 0, usual: []) { perform(.chamberTemperature($0)) }
        case .fan(let fan): FanSheet(title: fan.title, value: state.fans[fan] ?? 0) { perform(.fan(fan, $0)) }
        }
    }

    private static func percent(_ part: Double) -> String { part > 0 ? part.formatted(.percent.precision(.fractionLength(0))) : String(localized: "Off") }

    // MARK: Moving

    private var movement: some View {
        VStack(spacing: 14) {
            Picker("Distance", selection: $distance) {
                ForEach([1.0, 10, 50], id: \.self) { Text("\(Int($0)) mm").tag($0) }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier(AccessibilityID.Control.distance)
            HStack(spacing: 20) {
                pad
                column("Z", "plus", "minus", String(localized: "Nozzle and plate apart"), String(localized: "Nozzle and plate together"), isEnabled: controls.canMove) { perform(.move(.z, $0 * min(distance, 10))) }
                // As slowly as a person can watch it.
                column(String(localized: "Filament"), "chevron.up", "chevron.down", String(localized: "Pull the filament back"), String(localized: "Push the filament"), isEnabled: controls.canExtrude) { perform(.extrude(-$0 * 10)) }
            }
            .frame(maxWidth: .infinity)
        }
        .padding(.vertical, 6)
        .confirmationDialog("The toolhead and the plate move to their start. Is nothing in their way?", isPresented: $isHoming, titleVisibility: .visible) {
            Button("Home") { perform(.home) }.accessibilityIdentifier(AccessibilityID.Control.homeConfirm)
        }
    }

    @ViewBuilder private var movementNote: some View {
        if !controls.canMove {
            Text("The printer can only be moved while it does not print.").foregroundStyle(Color.subdued)
        } else if !controls.canExtrude {
            Text("Filament can only be moved with a warm nozzle.").foregroundStyle(Color.subdued)
        }
    }

    /// X and Y around the button for home.
    private var pad: some View {
        ZStack {
            Circle().fill(Color(.tertiarySystemFill))
            arrow("chevron.up", "Y +", .y, 1).offset(y: -54)
            arrow("chevron.down", "Y −", .y, -1).offset(y: 54)
            arrow("chevron.left", "X −", .x, -1).offset(x: -54)
            arrow("chevron.right", "X +", .x, 1).offset(x: 54)
            Button { isHoming = true } label: { Image(systemName: "house.fill").frame(width: 48, height: 48).background(Color(.systemBackground), in: .circle).contentShape(.circle) }
                .accessibilityLabel("Home")
                .accessibilityIdentifier(AccessibilityID.Control.home)
        }
        .buttonStyle(.plain)
        .foregroundStyle(controls.canMove ? Color.actionText : Color.secondary)
        .frame(width: 160, height: 160)
        .disabled(!controls.canMove)
    }

    private func arrow(_ symbol: String, _ label: String, _ axis: PrinterAxis, _ direction: Double) -> some View {
        Button { perform(.move(axis, direction * distance)) } label: { Image(systemName: symbol).font(.title3.weight(.semibold)).frame(width: 48, height: 48).contentShape(.rect) }
            .accessibilityLabel(Text(verbatim: label))
            .accessibilityIdentifier(AccessibilityID.Control.move(label))
    }

    private func column(_ title: String, _ up: String, _ down: String, _ upLabel: String, _ downLabel: String, isEnabled: Bool, move: @escaping (Double) -> Void) -> some View {
        VStack(spacing: 6) {
            Button { move(1) } label: { Image(systemName: up).font(.title3.weight(.semibold)).frame(width: 52, height: 56).contentShape(.rect) }.accessibilityLabel(upLabel)
            Text(title).font(.footnote).foregroundStyle(Color.subdued).fixedSize()
            Button { move(-1) } label: { Image(systemName: down).font(.title3.weight(.semibold)).frame(width: 52, height: 56).contentShape(.rect) }.accessibilityLabel(downLabel)
        }
        .buttonStyle(.plain)
        .foregroundStyle(isEnabled ? Color.actionText : Color.secondary)
        .background(Color(.tertiarySystemFill), in: .rect(cornerRadius: 16))
        .disabled(!isEnabled)
    }

    private func perform(_ command: PrinterCommand) {
        Task {
            problem = nil
            do throws(PrinterError) { try await store.perform(command, on: printer) } catch { problem = error.message.fromPrinter }
        }
    }
}

private struct TileContent: View {
    let title: String
    let symbol: String
    let value: String
    let details: String?
    let isOn: Bool
    let canChange: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Image(systemName: symbol).foregroundStyle(isOn ? Color.changed : Color.subdued)
                Text(title).font(.footnote).foregroundStyle(Color.subdued)
                Spacer(minLength: 0)
                if canChange { Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(Color.subdued).accessibilityHidden(true) }
            }
            Text(value).font(.headline.monospacedDigit()).foregroundStyle(Color.primary)
            if let details { Text(details.fromPrinter).font(.caption).foregroundStyle(Color.subdued) }
        }
        .frame(maxWidth: .infinity, minHeight: 62, alignment: .topLeading)
        .padding(10)
        .background(Color(.tertiarySystemFill), in: .rect(cornerRadius: 12))
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

private struct TemperatureSheet: View {
    let title: String
    let current: PrinterState.Temperature?
    let limit: Double
    let usual: [(material: String, degrees: Double)]
    let set: (Double) -> Void
    @State private var wanted: Double?
    @Environment(\.dismiss) private var dismiss

    private var value: Double { wanted ?? current?.target ?? 0 }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Text("Target")
                        Spacer()
                        NumberField(title: String(localized: "Target"), value: value, unit: "°C", digits: 0) { wanted = min(max($0, 0), limit) }
                            .accessibilityIdentifier(AccessibilityID.Control.target)
                    }
                    Slider(value: Binding(get: { value }, set: { wanted = $0.rounded() }), in: 0...max(limit, 1)) { Text("Target") }
                } footer: {
                    Text("Up to \(Int(limit)) °C. Now it has \(Int((current?.current ?? 0).rounded())) °C.").foregroundStyle(Color.subdued)
                }
                Section {
                    ForEach(usual, id: \.material) { entry in
                        Button("\(entry.material), \(Int(entry.degrees)) °C") { wanted = min(entry.degrees, limit) }
                    }
                    Button("Off", role: .destructive) { send(0) }.foregroundStyle(Color.warningText).accessibilityIdentifier(AccessibilityID.Control.off)
                }
            }
            .tint(.actionText)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Set") { AppNavigation.shared.finishTyping { send(value) } }.accessibilityIdentifier(AccessibilityID.Control.set) }
            }
        }
        .presentationDetents([.medium, .large])
        .blocksMenuBar()
    }

    private func send(_ degrees: Double) {
        set(degrees)
        dismiss()
    }
}

private struct FanSheet: View {
    let title: String
    @State var value: Double
    let set: (Double) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Speed") { Text(value, format: .percent.precision(.fractionLength(0))).monospacedDigit() }
                    Slider(value: $value, in: 0...1, step: 0.1) { Text("Speed") }.accessibilityIdentifier(AccessibilityID.Control.target)
                }
            }
            .tint(.actionText)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Set") {
                        set(value)
                        dismiss()
                    }
                    .accessibilityIdentifier(AccessibilityID.Control.set)
                }
            }
        }
        .presentationDetents([.medium])
        .blocksMenuBar()
    }
}

extension PrinterFan {
    var title: String {
        switch self {
        case .part: String(localized: "Part Fan")
        case .auxiliary: String(localized: "Side Fan")
        case .chamber: String(localized: "Chamber Fan")
        }
    }
}

extension PrintSpeed {
    /// The printer's own names.
    var title: String {
        switch self {
        case .silent: String(localized: "Silent")
        case .standard: String(localized: "Standard")
        case .sport: String(localized: "Sport")
        case .ludicrous: String(localized: "Ludicrous")
        }
    }
}

/// The printer in the preview: what it is doing, and what a person needs there.
struct PrinterBar: View {
    let store: PrinterStore
    let workspace: Workspace
    let print: () -> Void
    @State private var isStopping = false
    @State private var isWaiting = false
    @State private var failure: String?

    /// The one the plate was sliced for, when there is one.
    private var printer: Printer? { store.printers.first { $0.model != nil && $0.model == workspace.printerModel } ?? store.printers.first }

    var body: some View {
        if let printer {
            let state = store.states[printer.id]
            HStack(spacing: 10) {
                Button { open(printer) } label: {
                    HStack(spacing: 8) {
                        Image(systemName: state?.symbol ?? "printer").foregroundStyle(Color.subdued)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(printer.name).font(.subheadline.weight(.semibold)).foregroundStyle(Color.primary)
                            if let state { Text(state.progressText ?? state.title).font(.footnote.monospacedDigit()).foregroundStyle(Color.subdued) }
                        }
                    }
                    .frame(minHeight: 44)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier(AccessibilityID.Preview.printer)
                Spacer(minLength: 0)
                if let state, state.hasPrint, printer.abilities.contains(.control) {
                    if case .paused = state.activity {
                        button("Resume", "play.fill", AccessibilityID.Printers.resume) { act { () async throws(PrinterError) in try await store.resume(printer) } }
                    } else if state.activity == .printing {
                        button("Pause", "pause.fill", AccessibilityID.Printers.pause) { act { () async throws(PrinterError) in try await store.pause(printer) } }
                    }
                    button("Stop", "stop.fill", AccessibilityID.Printers.stop) { isStopping = true }
                } else {
                    Button(store.canStartPrints(on: printer) ? "Print" : "Send", action: print)
                        .buttonStyle(.borderedProminent)
                        .tint(.action)
                        .disabled(!workspace.canExport)
                        .accessibilityIdentifier(AccessibilityID.Preview.printHere)
                }
            }
            .disabled(isWaiting)
            .task(id: printer) { await store.watch(printer) }
            .alert("The Printer Did Not Do That", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) { Button("OK") {} } message: { Text(failure ?? "") }
            .confirmationDialog("Stop this print? It cannot be continued.", isPresented: $isStopping, titleVisibility: .visible) {
                Button("Stop Print", role: .destructive) { act { () async throws(PrinterError) in try await store.stop(printer) } }
            }
        }
    }

    private func open(_ printer: Printer) {
        store.wanted = printer.id
        AppNavigation.shared.tab = .printers
    }

    private func button(_ title: LocalizedStringKey, _ symbol: String, _ identifier: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).frame(width: 44, height: 44).contentShape(.rect) }
            .tint(.actionText)
            .accessibilityLabel(title)
            .accessibilityIdentifier(identifier)
    }

    private func act(_ action: @escaping () async throws(PrinterError) -> Void) {
        isWaiting = true
        Task {
            do throws(PrinterError) { try await action() } catch { failure = error.message.fromPrinter }
            isWaiting = false
        }
    }
}
