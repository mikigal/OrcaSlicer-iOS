import SlicerEngine
import SwiftUI

/// Printer, plate type, filaments and process.
struct PresetsSheet: View {
    let workspace: Workspace
    /// A slot whose changed settings would go with it.
    @State private var removing: Int?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List { PresetSections(workspace: workspace, removing: $removing) }
            .confirmsRemoval(of: $removing, workspace)
            .navigationTitle("Presets")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.accessibilityIdentifier(AccessibilityID.Presets.done)
                }
            }
            .failureAlert(workspace)
        }
        .blocksMenuBar()
    }
}

/// The sections of a list with all presets, for the sheet and for the column of a wide window.
struct PresetSections: View {
    let workspace: Workspace
    @Binding var removing: Int?
    var isInColumn = false

    var body: some View {
        Section {
            PresetLink(workspace: workspace, kind: .printer, isInColumn: isInColumn) { Text(workspace.selection.printer) }
                .accessibilityIdentifier(AccessibilityID.Presets.printer)
            if !workspace.plate.types.isEmpty {
                Picker("Plate", selection: Binding(get: { workspace.plate.type }, set: { id in Task { await workspace.selectPlateType(id) } })) {
                    ForEach(workspace.plate.types) { Text($0.label.translated).tag($0.id) }
                }
                .accessibilityIdentifier(AccessibilityID.Presets.plateType)
            }
        } header: {
            header("Printer")
        }
        Section {
            let filaments = workspace.selection.filaments
            ForEach(filaments.indices, id: \.self) { slot in
                PresetLink(workspace: workspace, kind: .filament, slot: slot, isInColumn: isInColumn) {
                    HStack {
                        if filaments.count > 1 { Text("\(slot + 1)").foregroundStyle(Color.subdued).monospacedDigit() }
                        Text(filaments[slot])
                    }
                }
                .accessibilityIdentifier(AccessibilityID.Presets.filament(slot))
                .deleteDisabled(filaments.count < 2)
            }
            .onDelete { slots in
                guard let slot = slots.first else { return }
                if workspace.settings.losesChanges(.filament, slot: slot) { removing = slot } else { Task { await workspace.removeFilament(slot: slot) } }
            }
            Button("Add Filament", systemImage: "plus") { Task { await workspace.addFilament() } }
                .tint(isInColumn ? .actionText : nil)
                .accessibilityIdentifier(AccessibilityID.Presets.addFilament)
        } header: {
            header("Filament")
        }
        Section {
            PresetLink(workspace: workspace, kind: .process, isInColumn: isInColumn) { Text(workspace.selection.process) }
                .accessibilityIdentifier(AccessibilityID.Presets.process)
        } header: {
            header("Process")
        }
    }

    private func header(_ title: LocalizedStringKey) -> some View {
        // `.primary` is the style the system itself uses for headers.
        Text(title).foregroundStyle(isInColumn ? AnyShapeStyle(Color.subdued) : AnyShapeStyle(.primary))
    }
}

extension View {
    /// Asks before a filament slot goes that has changed settings.
    func confirmsRemoval(of removing: Binding<Int?>, _ workspace: Workspace) -> some View {
        confirmationDialog("The changed settings of this filament will be lost.", isPresented: Binding(get: { removing.wrappedValue != nil }, set: { if !$0 { removing.wrappedValue = nil } }),
                           titleVisibility: .visible, presenting: removing.wrappedValue) { slot in
            Button("Remove Filament", role: .destructive) { Task { await workspace.removeFilament(slot: slot) } }
        }
    }
}

/// Opens the choice of another preset: on the next screen of a sheet, or beside the column of a wide window.
private struct PresetLink<Name: View>: View {
    let workspace: Workspace
    let kind: PresetKind
    var slot = 0
    let isInColumn: Bool
    @ViewBuilder let name: Name
    @State private var isOpen = false
    /// Where to go after the changes are saved.
    @State private var savingBefore: String?

    var body: some View {
        if isInColumn {
            Button { isOpen = true } label: {
                HStack {
                    name.foregroundStyle(Color.primary)
                    Spacer()
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Color.subdued).accessibilityHidden(true)
                }
                .contentShape(.rect)
            }
            .popover(isPresented: $isOpen, arrowEdge: .trailing) {
                NavigationStack {
                    PresetPicker(workspace: workspace, kind: kind, slot: slot) { preset in
                        // The popover closes together with the question in it, so the form opens from here, after that.
                        isOpen = false
                        Task {
                            try? await Task.sleep(for: .milliseconds(600))
                            savingBefore = preset
                        }
                    }
                    .failureAlert(workspace)
                }
                    .frame(idealWidth: 400, idealHeight: 560)
                    // The models below would make the text hard to read.
                    .presentationBackground(Color(.systemGroupedBackground))
                    .blocksMenuBar()
            }
            .sheet(isPresented: Binding(get: { savingBefore != nil }, set: { if !$0 { savingBefore = nil } })) {
                let next = savingBefore
                SaveChangesSheet(workspace: workspace, only: (kind, slot), next: next) { decision in
                    if let next { Task { await workspace.select(kind, slot: slot, next, transferring: decision == .transferred) } }
                }
            }
        } else {
            NavigationLink { PresetPicker(workspace: workspace, kind: kind, slot: slot) } label: { name }
        }
    }
}

/// Chooses one preset. Filaments and processes that do not fit the printer are left out.
private struct PresetPicker: View {
    let workspace: Workspace
    let kind: PresetKind
    let slot: Int
    /// Asks elsewhere what becomes of changed settings. nil asks here.
    var saveFirst: ((String) -> Void)?
    @State private var search = ""
    @State private var deleting: Preset?
    /// The preset that waits for a decision about the changed settings.
    @State private var savingBefore: String?
    /// With the selected one.
    @State private var comparing: String?
    @Environment(\.dismiss) private var dismiss

    private var current: String? {
        switch kind {
        case .printer: workspace.selection.printer
        case .process: workspace.selection.process
        case .filament: workspace.selection.filaments.indices.contains(slot) ? workspace.selection.filaments[slot] : nil
        }
    }

    var body: some View {
        let mine = kind == .printer ? workspace.printers.filter { matches($0.id) } : []
        let presets = (workspace.presets[kind] ?? []).filter { preset in preset.compatible && matches(preset.name) && !mine.contains { $0.id == preset.name } }
        let connected = kind == .printer ? PinnedPresets.printers(.shared, workspace.presets[.printer] ?? []).filter { matches($0.preset) || matches($0.printer.name) } : []
        let printer = kind == .filament ? PinnedPresets.printer(.shared, model: workspace.printerModel) : nil
        let loaded = printer.flatMap { PrinterStore.shared?.states[$0.id] }.map { PinnedPresets.filaments($0.trays, workspace.presets[.filament] ?? []) }?.filter { matches($0.preset) } ?? []
        List {
            let own = presets.filter { !$0.system }
            if let printer, !loaded.isEmpty {
                Section { loadedFilaments(loaded) } header: { title("Loaded in \(printer.name)") }
            }
            if !connected.isEmpty { Section { connectedPrinters(connected) } header: { title("In Your Network") } }
            if !mine.isEmpty { Section { myPrinters(mine) } header: { title("My Printers") } }
            if !own.isEmpty { Section { rows(own) } header: { title("My Presets") } }
            if kind == .printer {
                Section {
                    rows(presets.filter(\.system))
                    NavigationLink("More Manufacturers") { VendorList(workspace: workspace) }
                        .accessibilityIdentifier(AccessibilityID.Presets.vendors)
                } header: {
                    title("Other Printers")
                }
            } else {
                Section { rows(presets.filter(\.system)) }
            }
        }
        .confirmationDialog(deleting.map(question) ?? "", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible, presenting: deleting) { preset in
            Button("Delete Preset", role: .destructive) { Task { await workspace.deletePreset(kind, preset.name) } }
        }
        // Only while the list is there.
        .task(id: printer) { if let printer { await PrinterStore.shared?.watch(printer) } }
        .searchable(text: $search)
        .navigationTitle(kind == .printer ? "Printer" : kind == .filament ? "Filament" : "Process")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: Binding(get: { savingBefore != nil }, set: { if !$0 { savingBefore = nil } })) {
            let next = savingBefore
            SaveChangesSheet(workspace: workspace, only: (kind, slot), next: next) { decision in
                if let next { select(next, transferring: decision == .transferred) }
            }
        }
        .navigationDestination(isPresented: Binding(get: { comparing != nil }, set: { if !$0 { comparing = nil } })) {
            if let comparing, let current { ComparePresets(workspace: workspace, kind: kind, first: current, second: comparing) }
        }
    }

    /// The system's color for headers is too pale in a popover.
    private func title(_ text: LocalizedStringKey) -> some View { Text(text).foregroundStyle(Color.subdued) }

    private func matches(_ name: String) -> Bool { search.isEmpty || name.localizedStandardContains(search) }

    private func loadedFilaments(_ filaments: [PinnedPresets.Filament]) -> some View {
        ForEach(filaments) { filament in
            Button { choose(filament.preset) } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(filament.preset).foregroundStyle(Color.primary)
                        ForEach(filament.places, id: \.name) { place in
                            HStack(spacing: 8) {
                                SpoolColor(color: place.color)
                                Text(place.name).font(.footnote).foregroundStyle(Color.subdued)
                            }
                        }
                    }
                    Spacer()
                    if filament.preset == current { Image(systemName: "checkmark").accessibilityHidden(true) }
                }
            }
            .accessibilityAddTraits(filament.preset == current ? .isSelected : [])
            .accessibilityIdentifier(AccessibilityID.Presets.loaded(filament.preset))
        }
    }

    private func connectedPrinters(_ printers: [PinnedPresets.Connected]) -> some View {
        ForEach(printers) { connected in
            Button { choose(connected.preset) } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(connected.printer.name).foregroundStyle(Color.primary)
                        Text(connected.preset).font(.footnote).foregroundStyle(Color.subdued)
                    }
                    Spacer()
                    if connected.preset == current { Image(systemName: "checkmark").accessibilityHidden(true) }
                }
            }
            .accessibilityAddTraits(connected.preset == current ? .isSelected : [])
            .accessibilityIdentifier(AccessibilityID.Presets.connected(connected.printer.name))
        }
    }

    private func rows(_ presets: [Preset]) -> some View {
        ForEach(presets) { preset in
            Button { choose(preset.name) } label: { row(preset.name, preset.system ? nil : preset.parent) }
                .accessibilityAddTraits(preset.name == current ? .isSelected : [])
                .accessibilityIdentifier(AccessibilityID.Presets.preset(preset.name))
                .swipeActions { if !preset.system { deleteButton(preset) } }
                .contextMenu {
                    compareButton(preset.name)
                    if !preset.system {
                        shareButton(preset)
                        deleteButton(preset)
                    }
                }
        }
    }

    @ViewBuilder private func compareButton(_ name: String) -> some View {
        if let current, name != current { Button("Compare with the Selected One", systemImage: "arrow.left.arrow.right") { comparing = name } }
    }

    private func shareButton(_ preset: Preset) -> some View {
        ShareLink(item: SharedPreset(preset.name, kind, workspace: workspace), preview: SharePreview(preset.name))
    }

    private func deleteButton(_ preset: Preset) -> some View {
        Button("Delete", systemImage: "trash", role: .destructive) { deleting = preset }
    }

    /// Names what goes with a printer.
    private func question(_ preset: Preset) -> String {
        let attached = (preset.attached?.filaments ?? []) + (preset.attached?.processes ?? [])
        return attached.isEmpty ? String(localized: "Delete “\(preset.name)” for good?")
            : String(localized: "Delete “\(preset.name)” for good, with the presets that were made for it: \(attached.formatted(.list(type: .and)))?")
    }

    /// With what comes back when one of them is chosen.
    private func myPrinters(_ printers: [Workspace.PrinterSetup]) -> some View {
        ForEach(printers) { printer in
            Button { choose(printer.id) } label: { row(printer.id, details(printer)) }
                .accessibilityAddTraits(printer.id == current ? .isSelected : [])
                .accessibilityIdentifier(AccessibilityID.Presets.myPrinter(printer.id))
                .deleteDisabled(printer.id == current)
                .contextMenu {
                    compareButton(printer.id)
                    if let own = workspace.presets[.printer]?.first(where: { $0.name == printer.id && !$0.system }) { shareButton(own); deleteButton(own) }
                }
        }
        .onDelete { for name in $0.map({ printers[$0].id }) { workspace.forgetPrinter(name) } }
    }

    private func details(_ printer: Workspace.PrinterSetup) -> String {
        var parts = [printer.selection.process] + printer.selection.filaments.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
        if printer.changeCount > 0 { parts.append(String(localized: "\(printer.changeCount) changes")) }
        return parts.joined(separator: " · ")
    }

    private func row(_ name: String, _ details: String? = nil) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(name).foregroundStyle(Color.primary)
                if let details { Text(details).font(.footnote).foregroundStyle(Color.subdued) }
            }
            Spacer()
            if name == current { Image(systemName: "checkmark").accessibilityHidden(true) }
        }
    }

    private func choose(_ preset: String) {
        guard preset != current else { return dismiss() }
        if workspace.settings.losesChanges(kind, slot: slot) {
            if let saveFirst { saveFirst(preset) } else { savingBefore = preset }
        } else {
            select(preset)
        }
    }

    private func select(_ preset: String, transferring: Bool = false) {
        Task {
            await workspace.select(kind, slot: slot, preset, transferring: transferring)
            if workspace.failure == nil { dismiss() }
        }
    }
}

/// Adds the printers of other manufacturers.
private struct VendorList: View {
    let workspace: Workspace
    @State private var installing: String?

    var body: some View {
        List(workspace.vendors) { vendor in
            HStack {
                Text(vendor.name)
                Spacer()
                if installing == vendor.id {
                    ProgressView()
                } else if vendor.installed && vendor.error == nil {
                    Text("Added").foregroundStyle(Color.subdued)
                } else {
                    Button(vendor.error == nil ? "Add" : "Repair") {
                        installing = vendor.id
                        Task {
                            await workspace.installVendor(vendor.id)
                            installing = nil
                        }
                    }
                    .disabled(installing != nil)
                    .accessibilityLabel(vendor.error == nil ? "Add \(vendor.name)" : "Repair \(vendor.name)")
                    .accessibilityIdentifier(AccessibilityID.Presets.install(vendor.id))
                }
            }
        }
        .navigationTitle("Manufacturers")
        .navigationBarTitleDisplayMode(.inline)
    }
}

extension View {
    /// Shows what went wrong outside of slicing.
    /// - Parameter isVisible: false when something else shows it. Two alerts for the same failure would get in each other's way.
    func failureAlert(_ workspace: Workspace, isVisible: Bool = true) -> some View {
        alert("That Did Not Work", isPresented: Binding(get: { workspace.failure != nil && isVisible }, set: { if !$0 { workspace.failure = nil } })) {
            Button("OK") {}
        } message: {
            Text(workspace.failure ?? "")
        }
    }
}
