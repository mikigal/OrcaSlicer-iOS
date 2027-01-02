import SlicerEngine
import SwiftUI

/// The models on the plate, to check their size and remove them.
struct ModelsSheet: View {
    let workspace: Workspace
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List { ModelRows(workspace: workspace) { dismiss() } }
            .navigationTitle("Models")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { EditButton().accessibilityIdentifier(AccessibilityID.Models.edit) }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.accessibilityIdentifier(AccessibilityID.Models.done) }
            }
            .onChange(of: workspace.models.isEmpty) { if workspace.models.isEmpty { dismiss() } }
        }
        .presentationDetents([.medium, .large])
        .blocksMenuBar()
    }

    static func size(_ object: ModelObject) -> String {
        object.size.map { $0.formatted(.number.precision(.fractionLength(0...1))) }.joined(separator: " × ") + " mm"
    }
}

/// The rows of a list with all models, for the sheet and for the column of a wide window, which shows the selected one.
struct ModelRows: View {
    let workspace: Workspace
    var isInColumn = false
    var selected: () -> Void = {}

    private func details(_ model: Workspace.Model) -> String {
        var parts = [ModelsSheet.size(model.object)]
        if workspace.selection.filaments.count > 1 { parts.append(String(localized: "Filament \(model.object.filament + 1)")) }
        if !model.object.changed.isEmpty { parts.append(String(localized: "\(model.object.changed.count) changes")) }
        if !model.object.painted.isEmpty { parts.append(String(localized: "painted")) }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        ForEach(workspace.models) { model in
            let isSelected = isInColumn && model.id == workspace.selected
            VStack(alignment: .leading, spacing: 2) {
                Text(model.object.name)
                Text(details(model)).font(.footnote).foregroundStyle(Color.subdued)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
            .onTapGesture {
                workspace.selected = model.id
                selected()
            }
            .listRowBackground(isSelected ? Color.action.opacity(0.18).background(Color(.secondarySystemGroupedBackground)) : nil)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            .accessibilityHint("Selects the model to move, rotate or scale it")
            .accessibilityIdentifier(AccessibilityID.Models.model(model.object.name))
        }
        .onDelete { offsets in
            let ids = offsets.map { workspace.models[$0].id }
            Task { for id in ids { await workspace.remove(id) } }
        }
    }
}
