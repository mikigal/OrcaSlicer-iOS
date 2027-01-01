import SwiftUI

struct SettingsScreen: View {
    var body: some View {
        NavigationStack {
            ContentUnavailableView(
                "No Settings Yet",
                systemImage: "slider.horizontal.3",
                description: Text("Printer, filament and process settings will appear here.")
            )
            .accessibilityIdentifier(AccessibilityID.Settings.emptyState)
            .navigationTitle("Settings")
        }
        .accessibilityIdentifier(AccessibilityID.Settings.screen)
    }
}

#Preview {
    SettingsScreen()
}
