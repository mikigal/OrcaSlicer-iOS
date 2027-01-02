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
        Text(title).foregroundStyle(isInColumn ? AnyShapeStyle(Color.subdued) : AnyShapeStyle(.secondary))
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
                NavigationStack { PresetPicker(workspace: workspace, kind: kind, slot: slot).failureAlert(workspace) }
                    .frame(idealWidth: 400, idealHeight: 560)
                    // The models below would make the text hard to read.
                    .presentationBackground(Color(.systemGroupedBackground))
                    .blocksMenuBar()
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
    @State private var search = ""
    @State private var confirming: Preset?
    @Environment(\.dismiss) private var dismiss

    private var current: String? {
        switch kind {
        case .printer: workspace.selection.printer
        case .process: workspace.selection.process
        case .filament: workspace.selection.filaments.indices.contains(slot) ? workspace.selection.filaments[slot] : nil
        }
    }

    var body: some View {
        let presets = (workspace.presets[kind] ?? []).filter { $0.compatible && (search.isEmpty || $0.name.localizedStandardContains(search)) }
        List {
            ForEach(presets) { preset in
                Button { choose(preset) } label: {
                    HStack {
                        Text(preset.name).foregroundStyle(Color.primary)
                        Spacer()
                        if preset.name == current { Image(systemName: "checkmark").accessibilityHidden(true) }
                    }
                }
                .accessibilityAddTraits(preset.name == current ? .isSelected : [])
                .accessibilityIdentifier(AccessibilityID.Presets.preset(preset.name))
            }
            if kind == .printer {
                NavigationLink("More Manufacturers") { VendorList(workspace: workspace) }
                    .accessibilityIdentifier(AccessibilityID.Presets.vendors)
            }
        }
        .searchable(text: $search)
        .navigationTitle(kind == .printer ? "Printer" : kind == .filament ? "Filament" : "Process")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Your changed settings of the current presets will be lost.", isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
                            titleVisibility: .visible, presenting: confirming) { preset in
            Button("Change Preset", role: .destructive) { select(preset) }
        }
    }

    /// A new printer can replace the process and filaments too.
    private func choose(_ preset: Preset) {
        guard preset.name != current else { return dismiss() }
        if workspace.settings.losesChanges(kind, slot: slot) {
            confirming = preset
        } else {
            select(preset)
        }
    }

    private func select(_ preset: Preset) {
        Task {
            await workspace.select(kind, slot: slot, preset.name)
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
    func failureAlert(_ workspace: Workspace) -> some View {
        alert("That Did Not Work", isPresented: Binding(get: { workspace.failure != nil }, set: { if !$0 { workspace.failure = nil } })) {
            Button("OK") {}
        } message: {
            Text(workspace.failure ?? "")
        }
    }
}
