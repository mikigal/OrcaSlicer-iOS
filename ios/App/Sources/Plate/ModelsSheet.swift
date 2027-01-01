import SlicerEngine
import SwiftUI

/// The models on the plate, to check their size and remove them.
struct ModelsSheet: View {
    let workspace: Workspace
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(workspace.models) { model in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.object.name)
                        Text(Self.size(model.object)).font(.footnote).foregroundStyle(Color.subdued)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(.rect)
                    .onTapGesture {
                        workspace.selected = model.id
                        dismiss()
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.isButton)
                    .accessibilityHint("Selects the model to move, rotate or scale it")
                    .accessibilityIdentifier(AccessibilityID.Models.model(model.object.name))
                }
                .onDelete { offsets in
                    let ids = offsets.map { workspace.models[$0].id }
                    Task { for id in ids { await workspace.remove(id) } }
                }
            }
            .navigationTitle("Models")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { EditButton().accessibilityIdentifier(AccessibilityID.Models.edit) }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.accessibilityIdentifier(AccessibilityID.Models.done) }
            }
            .onChange(of: workspace.models.isEmpty) { if workspace.models.isEmpty { dismiss() } }
        }
        .presentationDetents([.medium, .large])
    }

    static func size(_ object: ModelObject) -> String {
        object.size.map { $0.formatted(.number.precision(.fractionLength(0...1))) }.joined(separator: " × ") + " mm"
    }
}
