import SwiftUI

struct PlateScreen: View {
    var body: some View {
        NavigationStack {
            EmptyStateView(
                title: "No Model on the Plate",
                systemImage: "cube.transparent",
                message: "Models you open will appear here."
            )
            .accessibilityIdentifier(AccessibilityID.Plate.emptyState)
            .navigationTitle("Plate")
            .engineCheckButton()
        }
        .accessibilityIdentifier(AccessibilityID.Plate.screen)
    }
}

#Preview {
    PlateScreen()
}
