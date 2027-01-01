import Testing
@testable import SlicerApp

struct AppShellTests {
    @Test func tabsAreStable() {
        // UI tests and launch arguments refer to tabs by these raw values.
        #expect(AppTab.allCases.map(\.rawValue) == ["plate", "preview", "settings"])
    }

    @MainActor @Test func launchArgumentsChooseTheScreen() {
        #expect(LaunchOptions(arguments: ["SlicerApp"]).tab == .plate)
        #expect(LaunchOptions(arguments: ["SlicerApp", "-screen", "settings"]).tab == .settings)
        #expect(LaunchOptions(arguments: ["SlicerApp", "-screen"]).tab == .plate)
        #expect(LaunchOptions(arguments: ["SlicerApp"]).colorScheme == nil)
        #expect(LaunchOptions(arguments: ["SlicerApp", "-appearance", "dark"]).colorScheme == .dark)
    }

    @Test func accessibilityIdentifiersAreUnique() {
        let ids = [
            AccessibilityID.Tab.plate, AccessibilityID.Tab.preview, AccessibilityID.Tab.settings,
            AccessibilityID.Plate.screen, AccessibilityID.Plate.emptyState, AccessibilityID.Plate.slice,
            AccessibilityID.Preview.screen, AccessibilityID.Preview.emptyState,
            AccessibilityID.Settings.screen, AccessibilityID.Settings.list,
        ]
        #expect(Set(ids).count == ids.count)
    }
}
