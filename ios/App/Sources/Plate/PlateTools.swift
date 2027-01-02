import SlicerEngine
import SwiftUI

/// What the engine can do with the models by itself, in a corner of the plate.
struct PlateTools: View {
    let workspace: Workspace

    var body: some View {
        ZStack {
            menu.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing).padding(12)
            if let tool = workspace.runningTool {
                ProgressView(tool == .orient ? "Orienting" : "Arranging").padding().background(.regularMaterial, in: .rect(cornerRadius: 12))
            }
        }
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
