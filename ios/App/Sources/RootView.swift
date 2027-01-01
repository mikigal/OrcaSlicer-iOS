import SwiftUI

enum AppTab: String, CaseIterable, Hashable {
    case plate
    case preview
    case settings
}

struct RootView: View {
    @State private var selection = LaunchOptions.current.tab

    var body: some View {
        TabView(selection: $selection) {
            Tab("Plate", systemImage: "square.grid.3x3.square", value: AppTab.plate) {
                PlateScreen(session: .shared) { selection = .preview }
            }
            .accessibilityIdentifier(AccessibilityID.Tab.plate)

            Tab("Preview", systemImage: "square.3.layers.3d", value: AppTab.preview) {
                PreviewScreen(session: .shared)
            }
            .accessibilityIdentifier(AccessibilityID.Tab.preview)

            Tab("Settings", systemImage: "slider.horizontal.3", value: AppTab.settings) {
                SettingsScreen(session: .shared)
            }
            .accessibilityIdentifier(AccessibilityID.Tab.settings)
        }
    }
}

#Preview {
    RootView()
}
