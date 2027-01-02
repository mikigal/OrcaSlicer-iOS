import SlicerEngine
import SwiftUI

/// The printer by hand, laid out like in Bambu Lab's own app: the nozzles on a wide card, and a card for everything else. Shows only
/// what the printer says it can do now.
struct ControlPanel: View {
    private enum Editing: Identifiable, Hashable {
        case nozzles, bed, chamber, motion
        case fan(PrinterFan)
        var id: Self { self }
    }

    let store: PrinterStore
    let printer: Printer
    let state: PrinterState
    /// Why the printer did not take the last order. The page shows it at the top, where nobody has to scroll to.
    @Binding var problem: String?
    @State private var editing: Editing?
    @Environment(\.dynamicTypeSize) private var textSize

    private var controls: PrinterControls { state.controls }

    var body: some View {
        Section {
            VStack(spacing: 10) {
                if !nozzles.isEmpty { nozzleCard }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: textSize.isAccessibilitySize ? 1 : 2), spacing: 10) { cards }
            }
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            // Not at the section: a list would attach it to each of its rows.
            .sheet(item: $editing) { sheet($0) }
        } header: {
            Text("Control").foregroundStyle(Color.subdued)
        }
    }

    private var nozzles: [PrinterState.Nozzle] { state.nozzles.isEmpty ? state.nozzle.map { [.init($0)] } ?? [] : state.nozzles }

    // MARK: Cards

    private var nozzleCard: some View {
        Button { editing = .nozzles } label: {
            VStack(alignment: .leading, spacing: 8) {
                CardTitle(title: String(localized: "Nozzle and Extruder"), opens: controls.nozzle != nil)
                HStack {
                    ForEach(Array(nozzles.enumerated()), id: \.offset) { i, nozzle in
                        if i > 0 { Spacer() }
                        VStack(spacing: 2) {
                            Text("\(Int(nozzle.temperature.current.rounded()))").font(.title.weight(.semibold).monospacedDigit()).foregroundStyle(nozzle.temperature.target > 0 ? Color.changed : Color.primary)
                            Text("/ \(Int(nozzle.temperature.target.rounded())) °C").font(.footnote.monospacedDigit()).foregroundStyle(Color.subdued)
                            if let kind = nozzle.kind { Text(kind.fromPrinter).font(.caption).foregroundStyle(Color.subdued).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true) }
                        }
                        // One nozzle stands in the middle, two stand where they are in the printer.
                        .frame(maxWidth: .infinity)
                    }
                }
            }
            .card()
        }
        .buttonStyle(.plain)
        .disabled(controls.nozzle == nil)
        .accessibilityIdentifier(AccessibilityID.Control.heater("nozzle"))
    }

    @ViewBuilder private var cards: some View {
        heater("Bed", state.bed, controls.bed, .bed)
        heater("Chamber", state.chamber, controls.chamber, .chamber)
        card(String(localized: "Move"), "XYZ", canChange: controls.canMove, AccessibilityID.Control.motion) { editing = .motion }
        if let isOn = state.isLightOn {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Light").font(.footnote).foregroundStyle(Color.subdued)
                    Text(isOn ? "On" : "Off").font(.headline)
                }
                Spacer(minLength: 0)
                Toggle("Light", isOn: Binding(get: { isOn }, set: { perform(.light($0)) })).labelsHidden().disabled(!controls.hasLight)
                    .accessibilityIdentifier(AccessibilityID.Control.light)
            }
            .card()
        }
        ForEach(PrinterFan.allCases.filter { state.fans[$0] != nil }, id: \.self) { fan in
            card(fan.title, Self.percent(state.fans[fan] ?? 0), canChange: controls.fans.contains(fan), AccessibilityID.Control.fan(fan.rawValue)) { editing = .fan(fan) }
        }
        if let speed = state.speed {
            Menu {
                Picker("Speed", selection: Binding(get: { speed }, set: { perform(.speed($0)) })) { ForEach(PrintSpeed.allCases, id: \.self) { Text($0.title).tag($0) } }
            } label: {
                CardContent(title: String(localized: "Speed"), value: speed.title, opens: controls.hasSpeed)
            }
            .disabled(!controls.hasSpeed)
            .accessibilityIdentifier(AccessibilityID.Control.speed)
        }
    }

    @ViewBuilder private func heater(_ title: LocalizedStringResource, _ temperature: PrinterState.Temperature?, _ limit: Double?, _ kind: Editing) -> some View {
        if let temperature {
            let now = Int(temperature.current.rounded())
            card(String(localized: title), limit == nil && temperature.target == 0 ? "\(now) °C" : "\(now) / \(Int(temperature.target.rounded())) °C", canChange: limit != nil, AccessibilityID.Control.heater("\(kind)")) { editing = kind }
        }
    }

    private func card(_ title: String, _ value: String, canChange: Bool, _ identifier: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { CardContent(title: title, value: value, opens: canChange) }
            .buttonStyle(.plain)
            .disabled(!canChange)
            .accessibilityIdentifier(identifier)
    }

    @ViewBuilder private func sheet(_ kind: Editing) -> some View {
        switch kind {
        case .nozzles: NozzleSheet(nozzles: nozzles, controls: controls, perform: send)
        case .bed: TemperatureSheet(title: String(localized: "Bed"), current: state.bed, limit: controls.bed ?? 0, usual: [("PLA", 55), ("PETG", 70), ("ABS", 90)]) { perform(.bedTemperature($0)) }
        case .chamber: TemperatureSheet(title: String(localized: "Chamber"), current: state.chamber, limit: controls.chamber ?? 0, usual: []) { perform(.chamberTemperature($0)) }
        case .motion: MotionSheet(controls: controls, perform: send)
        case .fan(let fan): FanSheet(title: fan.title, value: state.fans[fan] ?? 0) { perform(.fan(fan, $0)) }
        }
    }

    private static func percent(_ part: Double) -> String { part > 0 ? part.formatted(.percent.precision(.fractionLength(0))) : String(localized: "Off") }

    private func perform(_ command: PrinterCommand) { Task { problem = await send(command) } }

    /// Returns why the printer did not take it.
    private func send(_ command: PrinterCommand) async -> String? {
        do throws(PrinterError) {
            try await store.perform(command, on: printer)
            return nil
        } catch { return error.message.fromPrinter }
    }
}

private extension View {
    func card() -> some View {
        frame(maxWidth: .infinity, minHeight: 50, alignment: .topLeading)
            .padding(14)
            .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 16))
            .contentShape(.rect)
    }
}

private struct CardTitle: View {
    let title: String
    let opens: Bool

    var body: some View {
        HStack {
            Text(title).font(.footnote).foregroundStyle(Color.subdued)
            Spacer(minLength: 0)
            if opens { Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(Color.subdued).accessibilityHidden(true) }
        }
    }
}

private struct CardContent: View {
    let title: String
    let value: String
    let opens: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            CardTitle(title: title, opens: opens)
            Text(value).font(.headline.monospacedDigit()).foregroundStyle(Color.primary)
        }
        .card()
        .accessibilityElement(children: .combine)
    }
}

/// Stays at the top of the page until a person closes it or the next order works.
struct ProblemBanner: View {
    let text: String
    let close: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Label(text, systemImage: "exclamationmark.triangle.fill").font(.subheadline).foregroundStyle(Color.warningText)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 12)
                .accessibilityIdentifier(AccessibilityID.Control.problem)
            Button(action: close) { Image(systemName: "xmark").font(.footnote.weight(.semibold)).frame(width: 44, height: 44).contentShape(.rect) }
                .buttonStyle(.plain)
                .foregroundStyle(Color.subdued)
                .accessibilityLabel("Close")
                .accessibilityIdentifier(AccessibilityID.Control.closeProblem)
        }
        .padding(.leading, 16)
        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 16))
        .shadow(color: .black.opacity(0.2), radius: 8)
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
    }
}

private struct ControlProblem: View {
    let text: String

    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle.fill").font(.footnote).foregroundStyle(Color.warningText)
            .accessibilityIdentifier(AccessibilityID.Control.problem)
    }
}

/// Each nozzle, its temperature and its filament.
private struct NozzleSheet: View {
    let nozzles: [PrinterState.Nozzle]
    let controls: PrinterControls
    let perform: (PrinterCommand) async -> String?
    @State private var chosen = 0
    @State private var wanted: Double?
    @State private var problem: String?
    @Environment(\.dismiss) private var dismiss

    private var limit: Double { controls.nozzle ?? 0 }
    private var temperature: PrinterState.Temperature { nozzles.indices.contains(chosen) ? nozzles[chosen].temperature : .init(current: 0, target: 0) }

    var body: some View {
        NavigationStack {
            Form {
                if nozzles.count == 2 {
                    Picker("Nozzle", selection: Binding(get: { chosen }, set: { (chosen, wanted) = ($0, nil) })) {
                        Text("Left").tag(0)
                        Text("Right").tag(1)
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                }
                TemperatureFields(current: temperature, limit: limit, usual: [("PLA", 220), ("PETG", 245), ("ABS", 260)], wanted: $wanted) { send(.nozzleTemperature($0, nozzle: chosen)) }
                Section {
                    HStack(spacing: 12) {
                        Button("Pull Back 10 mm", systemImage: "chevron.up") { send(.extrude(-10, nozzle: chosen)) }
                        Button("Push 10 mm", systemImage: "chevron.down") { send(.extrude(10, nozzle: chosen)) }
                    }
                    .labelStyle(.titleAndIcon)
                    .buttonStyle(.bordered)
                    .disabled(!controls.extruding.contains(chosen))
                } header: {
                    Text("Filament").foregroundStyle(Color.subdued)
                } footer: {
                    if !controls.extruding.contains(chosen) { Text("Filament can only be moved with a warm nozzle, and not while it prints.").foregroundStyle(Color.subdued) }
                }
                if let problem { ControlProblem(text: problem) }
            }
            .tint(.actionText)
            .navigationTitle("Nozzle and Extruder")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { AppNavigation.shared.finishTyping { dismiss() } }.accessibilityIdentifier(AccessibilityID.Control.done) } }
        }
        .presentationDetents([.medium, .large])
        .blocksMenuBar()
    }

    private func send(_ command: PrinterCommand) { Task { problem = await perform(command) } }
}

/// A target, the usual ones, and off.
private struct TemperatureFields: View {
    let current: PrinterState.Temperature?
    let limit: Double
    let usual: [(material: String, degrees: Double)]
    @Binding var wanted: Double?
    let set: (Double) -> Void

    private var value: Double { wanted ?? current?.target ?? 0 }

    var body: some View {
        Section {
            HStack {
                Text("Target")
                Spacer()
                NumberField(title: String(localized: "Target"), value: value, unit: "°C", digits: 0) { wanted = min(max($0, 0), limit) }
                    .accessibilityIdentifier(AccessibilityID.Control.target)
            }
            Slider(value: Binding(get: { value }, set: { wanted = $0.rounded() }), in: 0...max(limit, 1)) { Text("Target") }
            ScrollView(.horizontal) {
                HStack {
                    ForEach(usual.filter { $0.degrees <= limit }, id: \.material) { entry in
                        Button("\(entry.material) \(Int(entry.degrees)) °C") { wanted = entry.degrees }.buttonStyle(.bordered)
                    }
                }
            }
            .scrollIndicators(.hidden)
            HStack {
                Button("Turn Off", role: .destructive) {
                    wanted = nil
                    set(0)
                }
                .foregroundStyle(Color.warningText)
                .accessibilityIdentifier(AccessibilityID.Control.off)
                Spacer()
                Button("Set") { AppNavigation.shared.finishTyping { set(value) } }.buttonStyle(.borderedProminent).tint(.action).accessibilityIdentifier(AccessibilityID.Control.set)
            }
            .buttonStyle(.borderless)
        } header: {
            Text("Now \(Int((current?.current ?? 0).rounded())) °C, up to \(Int(limit)) °C").foregroundStyle(Color.subdued)
        }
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

    var body: some View {
        NavigationStack {
            Form {
                TemperatureFields(current: current, limit: limit, usual: usual, wanted: $wanted) { degrees in
                    set(degrees)
                    dismiss()
                }
            }
            .tint(.actionText)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
        .blocksMenuBar()
    }
}

/// The toolhead and the plate by hand.
private struct MotionSheet: View {
    let controls: PrinterControls
    let perform: (PrinterCommand) async -> String?
    @State private var distance = 10.0
    @State private var isHoming = false
    @State private var problem: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 24) {
                Picker("Distance", selection: $distance) {
                    ForEach([1.0, 10, 50], id: \.self) { Text("\(Int($0)) mm").tag($0) }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier(AccessibilityID.Control.distance)
                HStack(spacing: 40) {
                    pad
                    column
                }
                if let problem { ControlProblem(text: problem) }
                if !controls.canMove { Text("The printer can only be moved while it does not print.").font(.footnote).foregroundStyle(Color.subdued) }
                Spacer(minLength: 0)
            }
            .padding()
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Move")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.accessibilityIdentifier(AccessibilityID.Control.done) } }
            .confirmationDialog("The toolhead and the plate move to their start. Is nothing in their way?", isPresented: $isHoming, titleVisibility: .visible) {
                Button("Home") { send(.home) }.accessibilityIdentifier(AccessibilityID.Control.homeConfirm)
            }
        }
        .presentationDetents([.medium, .large])
        .blocksMenuBar()
    }

    /// X and Y around the button for home.
    private var pad: some View {
        ZStack {
            Circle().fill(Color(.tertiarySystemFill))
            arrow("chevron.up", "Y +", .y, 1).offset(y: -66)
            arrow("chevron.down", "Y −", .y, -1).offset(y: 66)
            arrow("chevron.left", "X −", .x, -1).offset(x: -66)
            arrow("chevron.right", "X +", .x, 1).offset(x: 66)
            Button { isHoming = true } label: { Image(systemName: "house.fill").font(.title3).frame(width: 58, height: 58).background(Color(.systemBackground), in: .circle).contentShape(.circle) }
                .accessibilityLabel("Home")
                .accessibilityIdentifier(AccessibilityID.Control.home)
        }
        .buttonStyle(.plain)
        .foregroundStyle(controls.canMove ? Color.actionText : Color.secondary)
        .frame(width: 196, height: 196)
        .disabled(!controls.canMove)
    }

    /// Never far at once: plate and nozzle can meet.
    private var column: some View {
        VStack(spacing: 10) {
            Button { send(.move(.z, min(distance, 10))) } label: { Image(systemName: "plus").font(.title3.weight(.semibold)).frame(width: 60, height: 64).contentShape(.rect) }.accessibilityLabel("Nozzle and plate apart")
            Text(verbatim: "Z").font(.footnote).foregroundStyle(Color.subdued)
            Button { send(.move(.z, -min(distance, 10))) } label: { Image(systemName: "minus").font(.title3.weight(.semibold)).frame(width: 60, height: 64).contentShape(.rect) }.accessibilityLabel("Nozzle and plate together")
        }
        .buttonStyle(.plain)
        .foregroundStyle(controls.canMove ? Color.actionText : Color.secondary)
        .background(Color(.tertiarySystemFill), in: .rect(cornerRadius: 20))
        .disabled(!controls.canMove)
    }

    private func arrow(_ symbol: String, _ label: String, _ axis: PrinterAxis, _ direction: Double) -> some View {
        Button { send(.move(axis, direction * distance)) } label: { Image(systemName: symbol).font(.title2.weight(.semibold)).frame(width: 56, height: 56).contentShape(.rect) }
            .accessibilityLabel(Text(verbatim: label))
            .accessibilityIdentifier(AccessibilityID.Control.move(label))
    }

    private func send(_ command: PrinterCommand) { Task { problem = await perform(command) } }
}

/// The spools in the printer, each box with how damp it is.
struct SpoolsView: View {
    let state: PrinterState
    @Environment(\.dynamicTypeSize) private var textSize

    private var units: [PrinterState.FilamentUnit] { state.units.isEmpty ? [.init(id: 0, label: "", trays: state.trays.map(\.id))] : state.units }

    var body: some View {
        ForEach(units) { unit in
            VStack(alignment: .leading, spacing: 12) {
                if !unit.label.isEmpty {
                    HStack {
                        Text(unit.label.fromPrinter).font(.subheadline.weight(.semibold))
                        if let nozzle = unit.nozzle, state.nozzles.count == 2 { Text(nozzle == 0 ? "Left" : "Right").font(.footnote).foregroundStyle(Color.subdued) }
                        Spacer()
                        if let humidity = unit.humidity {
                            Label(humidity.formatted(.percent.precision(.fractionLength(0))), systemImage: "humidity").font(.footnote.monospacedDigit()).foregroundStyle(Color.subdued)
                        }
                    }
                }
                let trays = unit.trays.compactMap { id in state.trays.first { $0.id == id } }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .top), count: textSize.isAccessibilitySize ? 2 : max(4, min(trays.count, 4))), spacing: 14) {
                    ForEach(trays) { tray in spool(tray) }
                }
            }
            .padding(.vertical, 6)
        }
    }

    private func spool(_ tray: PrinterState.Tray) -> some View {
        VStack(spacing: 4) {
            Spool(color: tray.color)
            // Right below the spool: names have one or two lines, and the bars stay at one height.
            ZStack { if let remaining = tray.remaining { ProgressView(value: remaining).tint(Color.actionText).accessibilityLabel("Left on the spool") } }
                .frame(width: 44, height: 6)
            Text(tray.label.fromPrinter).font(.footnote.weight(.semibold))
            Text(tray.product?.replacing("Bambu ", with: "") ?? tray.material ?? String(localized: "Empty")).font(.caption)
            if let material = tray.material, let color = tray.color { Text(FilamentColors.bundled.name(color, of: tray.product ?? material)).font(.caption).foregroundStyle(Color.subdued) }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

/// Filament around the core: round where it meets the flange at the back. The one in front hides the other end.
nonisolated private struct Winding: Shape {
    func path(in box: CGRect) -> Path {
        let depth = box.height * 0.2
        var path = Path()
        path.move(to: CGPoint(x: box.maxX, y: box.minY))
        path.addLine(to: CGPoint(x: box.minX + depth, y: box.minY))
        // Half of an ellipse, from above to below.
        let bend = box.height / 2 * 0.5523, side = depth * 0.5523
        path.addCurve(to: CGPoint(x: box.minX, y: box.midY), control1: CGPoint(x: box.minX + depth - side, y: box.minY), control2: CGPoint(x: box.minX, y: box.midY - bend))
        path.addCurve(to: CGPoint(x: box.minX + depth, y: box.maxY), control1: CGPoint(x: box.minX, y: box.midY + bend), control2: CGPoint(x: box.minX + depth - side, y: box.maxY))
        path.addLine(to: CGPoint(x: box.maxX, y: box.maxY))
        path.closeSubpath()
        return path
    }
}

/// A spool from the side, in the colour of its filament.
private struct Spool: View {
    /// "RRGGBB"; nil for an empty place.
    let color: String?

    var body: some View {
        let parts = color.flatMap(PrinterStore.components)
        ZStack {
            Ellipse().fill(Color(.systemGray3)).frame(width: 26, height: 62).offset(x: -13)
            if let parts {
                Winding().fill(Color(red: Double(parts[0]) / 255, green: Double(parts[1]) / 255, blue: Double(parts[2]) / 255))
                    .overlay { Winding().stroke(Color.subdued.opacity(0.5), lineWidth: 0.5) }
                    .frame(width: 36, height: 50).offset(x: -5)
            } else {
                // Only the core, which holds the two sides together.
                Winding().fill(Color(.systemGray5)).overlay { Winding().stroke(Color(.systemGray2), lineWidth: 0.5) }
                    .frame(width: 30, height: 22).offset(x: -2)
            }
            Ellipse().fill(Color(.systemGray2)).frame(width: 26, height: 62).offset(x: 13)
            Ellipse().fill(Color(.systemGray4)).frame(width: 7, height: 17).offset(x: 13)
        }
        .frame(width: 54, height: 64)
        .opacity(parts == nil ? 0.7 : 1)
        .accessibilityHidden(true)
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
            .buttonStyle(.borderless)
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
