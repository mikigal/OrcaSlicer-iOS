import XCTest

final class AppShellUITests: AppUITestCase {
    private let screens: [(tab: String, screen: String, content: String)] = [
        ("plate", AccessibilityID.Tab.plate, AccessibilityID.Plate.emptyState),
        ("preview", AccessibilityID.Tab.preview, AccessibilityID.Preview.emptyState),
        ("settings", AccessibilityID.Tab.settings, AccessibilityID.Settings.emptyState),
    ]

    func testTabsSwitchScreens() {
        launch()
        for screen in screens {
            element(screen.screen).tap()
            assertVisible(screen.content)
        }
    }

    func testLaunchArgumentOpensEachScreen() {
        for screen in screens {
            launch(screen: screen.tab)
            assertVisible(screen.content)
        }
    }

    func testScreenshots() {
        for screen in screens {
            launch(screen: screen.tab)
            assertVisible(screen.content)
            capture("\(screen.tab)-light")

            launch(screen: screen.tab, dark: true)
            assertVisible(screen.content)
            capture("\(screen.tab)-dark", dark: true)

            launch(screen: screen.tab, textSize: .accessibility)
            assertVisible(screen.content)
            capture("\(screen.tab)-large-text")
        }
    }

    func testAccessibilityAudit() throws {
        for screen in screens {
            launch(screen: screen.tab)
            assertVisible(screen.content)
            try auditAccessibility()
        }
    }
}
