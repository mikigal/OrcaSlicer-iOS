import SwiftUI

struct PlateScreen: View {
    var body: some View {
        NavigationStack {
            ContentUnavailableView(
                "No Model on the Plate",
                systemImage: "cube.transparent",
                description: Text("Models you open will appear here.")
            )
            .accessibilityIdentifier(AccessibilityID.Plate.emptyState)
            .navigationTitle("Plate")
        }
        .accessibilityIdentifier(AccessibilityID.Plate.screen)
    }
}

#Preview {
    PlateScreen()
}
