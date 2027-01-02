import XCTest

/// The menu bar and its shortcuts.
///
/// Not tested: the delete key, which should remove the selected model, or a letter while somebody types. The simulator does
/// nothing when XCUITest sends it, and did nothing to text fields before the app had a menu bar either.
final class ShortcutUITests: AppUITestCase {
    private let cube = "cube-20mm.stl"

    override func setUp() async throws {
        try await super.setUp()
        try XCTSkipUnless(isPad, "Only for the iPad")
    }

    private func openPlate() {
        launch(screen: "plate", "-open", cube, "-printers", "demo")
        assertModels([cube])
        // The simulator loses undo when it is the first shortcut after the start. Any other one before it is enough.
        app.typeKey("1", modifierFlags: .command)
    }

    func testTabs() {
        openPlate()
        for (key, content) in [("2", AccessibilityID.Preview.emptyState), ("3", AccessibilityID.Printers.detail), ("4", AccessibilityID.Settings.list), ("1", AccessibilityID.Plate.canvas)] {
            app.typeKey(key, modifierFlags: .command)
            XCTAssertTrue(element(content).wait(for: \.isHittable, toEqual: true, timeout: 5), content)
        }
    }

    func testUndo() {
        openPlate()
        selectModel(cube)
        let x = element(AccessibilityID.Placement.x), canvas = element(AccessibilityID.Plate.canvas)
        x.tap()
        x.typeText("60\n")
        assertValue(x, "60")
        // While the field still has the keyboard, undo is about its text.
        let left = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hasKeyboardFocus == false"), object: x)
        XCTAssertEqual(XCTWaiter().wait(for: [left], timeout: 10), .completed)
        app.typeKey("z", modifierFlags: .command)
        assertValue(x, "128")
        app.typeKey("z", modifierFlags: [.command, .shift])
        assertValue(x, "60")
        element(AccessibilityID.Placement.remove).tap()
        assertVisible(AccessibilityID.Plate.emptyState)
        app.typeKey("z", modifierFlags: .command)
        assertValue(canvas, cube)
    }

    /// While somebody types, undo takes back the typing and not the last change of the plate.
    func testUndoWhileTyping() {
        openPlate()
        selectModel(cube)
        let x = element(AccessibilityID.Placement.x)
        x.tap()
        app.typeKey("7", modifierFlags: [])
        XCTAssertEqual(x.value as? String, "7")
        app.typeKey("z", modifierFlags: .command)
        XCTAssertEqual(x.value as? String, "128")
        XCTAssertTrue(element(AccessibilityID.Models.model(cube)).exists)
    }

    func testSliceAndShare() {
        openPlate()
        selectModel(cube)
        let x = element(AccessibilityID.Placement.x)
        x.tap()
        x.typeText("60")
        // The number counts although nobody has confirmed it.
        app.typeKey("r", modifierFlags: .command)
        assertVisible(AccessibilityID.Preview.time, timeout: 30)
        XCTAssertFalse(element(AccessibilityID.Preview.outdated).exists)
        app.typeKey("1", modifierFlags: .command)
        assertValue(x, "60")
        app.typeKey("e", modifierFlags: .command)
        XCTAssertTrue(app.otherElements["ActivityListView"].waitForExistence(timeout: 15))
        capture("pad-share-by-key")
    }

    func testOpen() {
        launch(screen: "settings")
        assertVisible(AccessibilityID.Settings.list)
        app.typeKey("o", modifierFlags: .command)
        XCTAssertTrue(app.navigationBars["FullDocumentManagerViewControllerNavigationBar"].waitForExistence(timeout: 15))
        capture("pad-open-by-key")
    }

    /// The camera has no value to look at, so this compares pictures.
    func testShowEverything() {
        openPlate()
        let canvas = element(AccessibilityID.Plate.canvas)
        func picture() -> Data { sleep(1); return canvas.screenshot().pngRepresentation }
        let start = picture()
        canvas.pinch(withScale: 2, velocity: 2)
        XCTAssertNotEqual(picture(), start)
        app.typeKey("0", modifierFlags: .command)
        XCTAssertEqual(picture(), start)
    }

    // MARK: Mouse

    func testScrolling() {
        openPlate()
        let canvas = element(AccessibilityID.Plate.canvas)
        func picture() -> Data { sleep(1); return canvas.screenshot().pngRepresentation }
        let start = picture()
        canvas.scroll(byDeltaX: 0, deltaY: 60)
        XCTAssertNotEqual(picture(), start)
        capture("pad-scrolled")
    }

    func testClickSelects() {
        openPlate()
        element(AccessibilityID.Plate.canvas).click()
        assertVisible(AccessibilityID.Placement.x)
    }
}
