import XCTest

final class AppShellUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testTabsSwitchScreens() {
        let app = XCUIApplication()
        app.launch()

        XCTAssertTrue(app.descendants(matching: .any)[AccessibilityID.Plate.emptyState].waitForExistence(timeout: 10))

        app.tabBars.buttons["Preview"].tap()
        XCTAssertTrue(app.descendants(matching: .any)[AccessibilityID.Preview.emptyState].waitForExistence(timeout: 5))

        app.tabBars.buttons["Settings"].tap()
        XCTAssertTrue(app.descendants(matching: .any)[AccessibilityID.Settings.emptyState].waitForExistence(timeout: 5))
    }
}
