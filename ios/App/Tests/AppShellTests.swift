import Testing
@testable import SlicerApp

struct AppShellTests {
    @Test func tabsAreStable() {
        // UI tests and launch arguments refer to tabs by these raw values.
        #expect(AppTab.allCases.map(\.rawValue) == ["plate", "preview", "settings"])
    }

    @Test func accessibilityIdentifiersAreUnique() {
        let ids = [
            AccessibilityID.Tab.plate, AccessibilityID.Tab.preview, AccessibilityID.Tab.settings,
            AccessibilityID.Plate.screen, AccessibilityID.Plate.emptyState,
            AccessibilityID.Preview.screen, AccessibilityID.Preview.emptyState,
            AccessibilityID.Settings.screen, AccessibilityID.Settings.emptyState,
        ]
        #expect(Set(ids).count == ids.count)
    }
}
