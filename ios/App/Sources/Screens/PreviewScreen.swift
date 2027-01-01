import SwiftUI

struct PreviewScreen: View {
    var body: some View {
        NavigationStack {
            EmptyStateView(
                title: "Nothing Sliced Yet",
                systemImage: "square.3.layers.3d",
                message: "Slice the plate to see its toolpaths."
            )
            .accessibilityIdentifier(AccessibilityID.Preview.emptyState)
            .navigationTitle("Preview")
        }
        .accessibilityIdentifier(AccessibilityID.Preview.screen)
    }
}

#Preview {
    PreviewScreen()
}
