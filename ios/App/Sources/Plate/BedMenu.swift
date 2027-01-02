import SlicerEngine
import SwiftUI

/// Which plate is shown, and a menu for the others. In a corner of the plate and of the preview.
struct BedMenu: View {
    let workspace: Workspace
    /// Only chooses: the preview shows what was sliced.
    var onlyChooses = false
    @State private var renaming: Int?
    @State private var name = ""
    @State private var removing: Int?
    @State private var showsSettings = false
    @State private var showsCalibrations = false

    var body: some View {
        let beds = workspace.beds, shown = beds[workspace.shown]
        Menu {
            Picker("Plates", selection: Binding(get: { shown.id }, set: { id in Task { await workspace.show(id) } })) {
                ForEach(beds) { bed in
                    // One text: a menu makes a line of its own of each.
                    Text("\(workspace.title(bed)) (\(workspace.modelCount(bed)))")
                }
            }
            .pickerStyle(.inline)
            if !onlyChooses {
                Button("Add Plate", systemImage: "plus") { Task { await workspace.addBed() } }
                    .accessibilityIdentifier(AccessibilityID.Beds.add)
                if let selected = workspace.selected {
                    Menu("Move Selected Model", systemImage: "arrow.right.square") {
                        ForEach(beds.filter { $0.id != shown.id && $0.calibration == nil }) { bed in
                            Button(workspace.title(bed)) { Task { await workspace.move(selected, toBed: bed.id) } }
                        }
                        Button("New Plate", systemImage: "plus") { Task { await workspace.move(selected, toBed: nil) } }
                    }
                }
                Button("Rename Plate", systemImage: "pencil") {
                    name = shown.name
                    renaming = shown.id
                }
                Button("Settings of the Plate", systemImage: "slider.horizontal.3") { showsSettings = true }
                Button("Calibration…", systemImage: "ruler") { showsCalibrations = true }
                if beds.count > 1 {
                    Button("Slice All Plates", systemImage: "square.3.layers.3d") { workspace.sliceAll { AppNavigation.shared.tab = .preview } }
                    Button("Remove Plate", systemImage: "trash", role: .destructive) { if workspace.models.isEmpty { remove(shown.id) } else { removing = shown.id } }
                }
            }
        } label: {
            HStack(spacing: 6) {
                Text(workspace.title(shown)).lineLimit(1)
                Image(systemName: "chevron.up.chevron.down").imageScale(.small)
            }
            .font(.subheadline.weight(.medium))
            .padding(.horizontal, 14)
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .menuOrder(.fixed)
        .tint(.primary)
        .background(Color(.systemBackground), in: .capsule)
        .disabled(!workspace.canChangeBeds)
        .accessibilityLabel("Plate: \(workspace.title(shown))")
        .accessibilityValue("\(workspace.shown + 1) of \(beds.count)")
        .accessibilityIdentifier(AccessibilityID.Beds.menu)
        .sheet(isPresented: $showsSettings) { BedSettingsSheet(workspace: workspace) }
        .sheet(isPresented: $showsCalibrations) { CalibrationSheet(workspace: workspace) }
        .alert("Rename Plate", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Rename") { if let id = renaming { Task { await workspace.renameBed(id, to: name) } } }
        }
        .confirmationDialog("Remove this plate with its \(workspace.models.count) models? Undo brings it back.", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible) {
            Button("Remove Plate", role: .destructive) { if let id = removing { remove(id) } }
        }
    }

    private func remove(_ id: Int) { Task { await workspace.removeBed(id) } }
}
