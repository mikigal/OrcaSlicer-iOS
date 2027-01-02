import SlicerEngine
import SlicerPrinters
import SwiftUI

/// One printer: what it is doing, and how to stop it.
struct PrinterScreen: View {
    private struct Watched: Equatable {
        let printer: Printer
        let saves: Int
    }

    let store: PrinterStore
    let id: UUID
    /// Made once for each printer, because it holds a connection.
    @State private var camera: (any PrinterCamera)?
    @State private var isLarge = false
    @State private var isAllowing = false
    @State private var isAllowingControl = false
    @State private var isStopping = false
    @State private var isRemoving = false
    @State private var isEditing = false
    @State private var isWaiting = false
    @State private var failure: String?
    @State private var problem: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        if let printer = store.printers.first(where: { $0.id == id }) {
            List {
                if store.isSimulated { SimulatedNote() }
                if let state = store.states[id] {
                    // The picture comes first, as in Bambu Lab's own app, and is never so high that it hides how to stop a print.
                    if store.showsPicture { picture }
                    status(printer, state)
                    if !store.showsPicture { picture }
                    if state.controls.isEmpty || !store.canControl(printer) { temperatures(state) } else { ControlPanel(store: store, printer: printer, state: state, problem: $problem) }
                    if !state.trays.isEmpty { spools(state, printer) }
                } else if !printer.abilities.contains(.status) {
                    Text("This printer can receive files. What it is doing is shown on its own page.")
                }
                if printer.link == .bambuLAN, !store.isSimulated { starting }
                details(printer)
            }
            .navigationTitle(printer.name)
            .navigationBarTitleDisplayMode(.inline)
            .accessibilityIdentifier(AccessibilityID.Printers.detail)
            // After the identifier, which would take the place of those in here.
            .safeAreaInset(edge: .top, spacing: 0) { if let problem { ProblemBanner(text: problem) { self.problem = nil }.frame(maxWidth: 720) } }
            .animation(.default, value: problem)
            .task(id: Watched(printer: printer, saves: store.saves)) {
                camera = store.camera(printer)
                await store.watch(printer)
            }
            .fullScreenCover(isPresented: $isLarge) { if let camera { LargeCameraView(camera: camera) } }
            .sheet(isPresented: $isEditing) { AddPrinterSheet(store: store, editing: printer) }
            .alert("The Printer Did Not Do That", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                Button("OK") {}
            } message: {
                Text(failure ?? "")
            }
            .confirmationDialog("Stop this print? It cannot be continued.", isPresented: $isStopping, titleVisibility: .visible) {
                Button("Stop Print", role: .destructive) { perform { () async throws(PrinterError) in try await store.stop(printer) } }
            }
            .confirmationDialog("Remove this printer? Its access data is deleted from this device.", isPresented: $isRemoving, titleVisibility: .visible) {
                Button("Remove Printer", role: .destructive) {
                    store.remove(id)
                    dismiss()
                }
            }
        }
    }

    private var starting: some View {
        Section {
            Toggle("Start Prints from This App", isOn: Binding(get: { store.allowsPrints }, set: { if $0 { isAllowing = true } else { store.allowsPrints = false } }))
                .accessibilityIdentifier(AccessibilityID.Printers.allowPrints)
            Toggle("Heat and Move from This App", isOn: Binding(get: { store.allowsControl }, set: { if $0 { isAllowingControl = true } else { store.allowsControl = false } }))
                .accessibilityIdentifier(AccessibilityID.Printers.allowControl)
                .confirmationDialog("Only while you stand at the printer: keep your hands out of it, check that nothing is in the way, and be ready to turn it off.", isPresented: $isAllowingControl, titleVisibility: .visible) {
                    Button("Allow") { store.allowsControl = true }
                }
        } footer: {
            Text("This is new and has hardly met real printers. Stay at the printer when you try it.").foregroundStyle(Color.subdued)
        }
        .confirmationDialog("Only for prints that you watch: check that the plate is empty, and be ready to stop the printer on its screen.", isPresented: $isAllowing, titleVisibility: .visible) {
            Button("Allow") { store.allowsPrints = true }
        }
    }

    @ViewBuilder private var picture: some View {
        if let camera {
            Section {
                if store.showsPicture {
                    CameraView(camera: camera, hide: { store.showsPicture = false }, enlarge: { isLarge = true })
                        .id(ObjectIdentifier(camera))
                        .frame(maxWidth: .infinity, maxHeight: 320)
                        .background(.black)
                        .listRowInsets(EdgeInsets())
                } else {
                    Button("Show Live Picture", systemImage: "video") { store.showsPicture = true }
                        .tint(.actionText)
                        .accessibilityIdentifier(AccessibilityID.Printers.showPicture)
                }
            }
        }
    }

    private func status(_ printer: Printer, _ state: PrinterState) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                Label(state.title, systemImage: state.symbol).font(.headline)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(state.title)
                    .accessibilityIdentifier(AccessibilityID.Printers.status)
                if let reason = state.reason { Text(reason).font(.subheadline) }
                if let job = state.job, state.activity != .idle { Text(job).font(.subheadline).foregroundStyle(Color.subdued) }
                if state.hasPrint, let progress = state.progress {
                    ProgressView(value: progress).accessibilityHidden(true)
                    HStack {
                        Text(state.progressText ?? "")
                        Spacer()
                        if let layer = state.layer, let count = state.layerCount { Text("Layer \(layer) of \(count)") }
                    }
                    .font(.footnote.monospacedDigit())
                }
            }
            if printer.abilities.contains(.control), state.hasPrint {
                switch state.activity {
                case .paused:
                    Button("Resume", systemImage: "play.fill") { perform { () async throws(PrinterError) in try await store.resume(printer) } }
                        .accessibilityIdentifier(AccessibilityID.Printers.resume)
                case .printing:
                    Button("Pause", systemImage: "pause.fill") { perform { () async throws(PrinterError) in try await store.pause(printer) } }
                        .accessibilityIdentifier(AccessibilityID.Printers.pause)
                default: EmptyView()
                }
                Button("Stop", systemImage: "stop.fill", role: .destructive) { isStopping = true }
                    .accessibilityIdentifier(AccessibilityID.Printers.stop)
            }
        }
        .disabled(isWaiting)
    }

    private func perform(_ action: @escaping () async throws(PrinterError) -> Void) {
        isWaiting = true
        Task {
            do throws(PrinterError) { try await action() } catch { failure = error.message.fromPrinter }
            isWaiting = false
        }
    }

    @ViewBuilder private func temperatures(_ state: PrinterState) -> some View {
        let all = [(String(localized: "Nozzle"), state.nozzle), (String(localized: "Bed"), state.bed), (String(localized: "Chamber"), state.chamber)].compactMap { name, value in value.map { (name, $0) } }
        if !all.isEmpty {
            Section {
                ForEach(all, id: \.0) { name, t in
                    LabeledContent(name, value: t.target > 0 ? String(localized: "\(Int(t.current.rounded())) °C of \(Int(t.target.rounded())) °C") : "\(Int(t.current.rounded())) °C")
                }
            } header: {
                Text("Temperatures").foregroundStyle(Color.subdued)
            }
        }
    }

    private func spools(_ state: PrinterState, _ printer: Printer) -> some View {
        Section {
            SpoolsView(state: state, controls: store.canControl(printer) ? state.controls : .init()) { command in
                Task { do throws(PrinterError) { try await store.perform(command, on: printer); problem = nil } catch { problem = error.message.fromPrinter } }
            }
        } header: {
            Text("Filament").foregroundStyle(Color.subdued)
        }
    }

    private func details(_ printer: Printer) -> some View {
        Section {
            if let model = printer.model { LabeledContent("Model", value: model) }
            LabeledContent("Connection", value: printer.link.title)
            LabeledContent("Address", value: printer.address)
            if printer.abilities.contains(.webPage), let url = URL(string: printer.address.contains("://") ? printer.address : "http://\(printer.address)") {
                Link("Open Its Web Page", destination: url)
            }
            Button("Edit") { isEditing = true }.accessibilityIdentifier(AccessibilityID.Printers.edit)
            Button("Remove Printer", role: .destructive) { isRemoving = true }.accessibilityIdentifier(AccessibilityID.Printers.remove)
        }
        .tint(.actionText)
    }
}
