import SlicerEngine
import SwiftUI

struct PrintersScreen: View {
    let store: PrinterStore
    @Environment(\.scenePhase) private var phase
    @State private var isAdding = false
    @State private var shown: UUID?
    @Environment(\.horizontalSizeClass) private var sizeClass
    private var isWide: Bool { sizeClass == .regular }

    var body: some View {
        Group {
            if store.printers.isEmpty {
                NavigationStack { empty.modifier(title) }
            } else {
                // One split view for every width, see SettingsScreen.
                NavigationSplitView(columnVisibility: .constant(.all)) {
                    list.modifier(title).toolbar(removing: .sidebarToggle)
                } detail: {
                    // A new screen for each printer: a question about the old one must not act on the new one.
                    NavigationStack { if let shown { PrinterScreen(store: store, id: shown).readableRows(isWide) } }.id(shown)
                }
                .navigationSplitViewStyle(.balanced)
                .ignoresSafeArea(.container, edges: isWide ? .top : [])
                .background(Color(.systemGroupedBackground))
            }
        }
        .sheet(isPresented: $isAdding) { AddPrinterSheet(store: store) }
        .accessibilityIdentifier(AccessibilityID.Printers.screen)
        .onChange(of: Selection(isWide: isWide, printers: store.printers.map(\.id)), initial: true) {
            if let id = shown, !store.printers.contains(where: { $0.id == id }) { shown = nil }
            // Two columns with an empty one look broken.
            if isWide, shown == nil { shown = store.printers.first?.id }
        }
        .onChange(of: store.wanted, initial: true) {
            guard let id = store.wanted else { return }
            shown = id
            store.wanted = nil
        }
        .task(id: phase) {
            while phase == .active, !Task.isCancelled {
                store.sync()
                try? await Task.sleep(for: .seconds(5))
            }
        }
        // Only while the list is there: every connection costs the printer and the battery.
        .task(id: store.printers) {
            await withTaskGroup(of: Void.self) { group in
                for printer in store.printers { group.addTask { await store.watch(printer) } }
            }
        }
    }

    /// What decides which printer is shown.
    private struct Selection: Equatable {
        let isWide: Bool
        let printers: [UUID]
    }

    private var title: Title { Title { isAdding = true } }

    private struct Title: ViewModifier {
        let add: () -> Void

        func body(content: Content) -> some View {
            content
                .navigationTitle("Printers")
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Add Printer", systemImage: "plus", action: add).accessibilityIdentifier(AccessibilityID.Printers.add)
                    }
                }
        }
    }

    private var empty: some View {
        VStack(spacing: 16) {
            EmptyStateView(title: "No Printers Yet", systemImage: "printer", message: "Add your printer to send prints to it and see what it is doing.")
                .accessibilityIdentifier(AccessibilityID.Printers.emptyState)
                .fixedSize(horizontal: false, vertical: true)
            Button("Add Printer") { isAdding = true }
                .buttonStyle(.borderedProminent)
                .tint(.action)
                .accessibilityIdentifier(AccessibilityID.Printers.addFirst)
            if store.canSync { syncing.frame(maxWidth: 480) }
            if store.isSimulated { SimulatedNote() }
        }
        .padding()
    }

    private var syncing: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle("Same Printers on All My Devices", isOn: Binding(get: { store.syncs }, set: { store.syncs = $0 }))
                .accessibilityIdentifier(AccessibilityID.Printers.sync)
            Text("With their access codes, over your iCloud Keychain. A new one needs a moment to appear.").font(.footnote).foregroundStyle(Color.subdued)
        }
    }

    private var list: some View {
        List(selection: Binding(get: { shown }, set: { if $0 != nil || !isWide { shown = $0 } })) {
            if store.isSimulated { SimulatedNote() }
            ForEach(store.printers) { printer in
                NavigationLink(value: printer.id) { PrinterRow(printer: printer, state: store.states[printer.id], isSelected: isWide && printer.id == shown) }
                    .accessibilityIdentifier(AccessibilityID.Printers.printer(printer.name))
            }
            if store.canSync { Section { syncing } }
        }
        .tint(isWide ? .action : nil)
        .inSidebar(isWide)
    }
}

/// Said wherever a pretended printer could be taken for a real one.
struct SimulatedNote: View {
    var body: some View {
        Note(symbol: "testtube.2", text: "Test build: these printers are simulated. Nothing is sent to a real one.")
    }
}

/// A few lines of text beside a symbol.
struct Note: View {
    let symbol: String
    let text: LocalizedStringKey

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol).accessibilityHidden(true)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
        .font(.footnote)
    }
}

struct PrinterRow: View {
    let printer: Printer
    let state: PrinterState?
    /// In the list beside the printer. Its background is blue, and its text white.
    var isSelected = false

    private var secondary: AnyShapeStyle { isSelected ? AnyShapeStyle(.primary) : AnyShapeStyle(Color.subdued) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(printer.name).font(.headline)
            if let state {
                Label(state.progressText.map { "\(state.title), \($0)" } ?? state.title, systemImage: state.symbol)
                    .font(.subheadline)
                    .foregroundStyle(secondary)
                if state.hasPrint, let progress = state.progress { ProgressView(value: progress).accessibilityHidden(true) }
            } else {
                Text(printer.link.title).font(.subheadline).foregroundStyle(secondary)
            }
        }
        .padding(.vertical, 4)
    }
}
