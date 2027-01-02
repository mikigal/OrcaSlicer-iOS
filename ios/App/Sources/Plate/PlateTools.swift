import SlicerEngine
import SwiftUI

/// What the engine can do with the models by itself, in a corner of the plate.
struct PlateTools: View {
    let workspace: Workspace

    var body: some View {
        ZStack {
            menu.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing).padding(12)
            if workspace.picksSide { question }
            if let tool = workspace.runningTool {
                ProgressView(tool == .orient ? "Orienting" : "Arranging").padding().background(.regularMaterial, in: .rect(cornerRadius: 12))
            }
        }
    }

    private var question: some View {
        HStack(spacing: 12) {
            Text("Tap the side to lay on the plate").font(.subheadline).fixedSize(horizontal: false, vertical: true)
            Button { workspace.picksSide = false } label: { Text("Cancel").fontWeight(.semibold).frame(minHeight: 44).contentShape(.rect) }
                .font(.subheadline)
                .tint(.actionText)
                .accessibilityIdentifier(AccessibilityID.Placement.layOnSideCancel)
        }
        .padding(.horizontal, 16)
        .background(Color(.systemBackground), in: .rect(cornerRadius: 16))
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var menu: some View {
        Menu {
            if let selected = workspace.selected, workspace.models.count > 1 {
                Button("Orient Selected Model", systemImage: "cube") { run(.orient, on: selected) }
                    .accessibilityIdentifier(AccessibilityID.Plate.orientSelected)
            }
            Button(workspace.models.count > 1 ? "Orient All Models" : "Orient Model", systemImage: "rotate.3d") { run(.orient) }
                .accessibilityIdentifier(AccessibilityID.Plate.orient)
            Button(workspace.models.count > 1 ? "Arrange All Models" : "Arrange Model", systemImage: "square.grid.2x2") { run(.arrange) }
                .accessibilityIdentifier(AccessibilityID.Plate.arrange)
        } label: {
            Image(systemName: "wand.and.sparkles").frame(width: 48, height: 44).contentShape(.rect)
        }
        .menuOrder(.fixed)
        .tint(.primary)
        .background(Color(.systemBackground), in: .capsule)
        .disabled(workspace.isBusy || workspace.isSlicing)
        .accessibilityLabel("Plate Tools")
        .accessibilityIdentifier(AccessibilityID.Plate.tools)
    }

    private func run(_ tool: Workspace.PlateTool, on id: ObjectID? = nil) {
        Task { await workspace.run(tool, on: id) }
    }
}
