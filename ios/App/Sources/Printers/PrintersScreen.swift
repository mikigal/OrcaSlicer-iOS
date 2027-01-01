import SlicerEngine
import SwiftUI

struct PrintersScreen: View {
    let store: PrinterStore
    @State private var isAdding = false

    var body: some View {
        NavigationStack {
            Group {
                if store.printers.isEmpty { empty } else { list }
            }
            .navigationTitle("Printers")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Add Printer", systemImage: "plus") { isAdding = true }.accessibilityIdentifier(AccessibilityID.Printers.add)
                }
            }
            .sheet(isPresented: $isAdding) { AddPrinterSheet(store: store) }
            .navigationDestination(for: UUID.self) { PrinterScreen(store: store, id: $0) }
        }
        .accessibilityIdentifier(AccessibilityID.Printers.screen)
        // Only while the list is there: every connection costs the printer and the battery.
        .task(id: store.printers) {
            await withTaskGroup(of: Void.self) { group in
                for printer in store.printers { group.addTask { await store.watch(printer) } }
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
            if store.isSimulated { SimulatedNote() }
        }
        .padding()
    }

    private var list: some View {
        List {
            if store.isSimulated { SimulatedNote() }
            ForEach(store.printers) { printer in
                NavigationLink(value: printer.id) { PrinterRow(printer: printer, state: store.states[printer.id]) }
                    .accessibilityIdentifier(AccessibilityID.Printers.printer(printer.name))
            }
        }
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

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(printer.name).font(.headline)
            if let state {
                Label(state.progressText.map { "\(state.title), \($0)" } ?? state.title, systemImage: state.symbol)
                    .font(.subheadline)
                    .foregroundStyle(Color.subdued)
                if state.hasPrint, let progress = state.progress { ProgressView(value: progress).accessibilityHidden(true) }
            } else {
                Text(printer.link.title).font(.subheadline).foregroundStyle(Color.subdued)
            }
        }
        .padding(.vertical, 4)
    }
}
