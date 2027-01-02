import XCTest

/// What only an iPad has: columns and split views in a wide window, and windows that change their size. The other tests run
/// on the iPad too.
final class PadUITests: AppUITestCase {
    private let cube = "cube-20mm.stl"

    override func setUp() async throws {
        try await super.setUp()
        try XCTSkipUnless(isPad, "Only for the iPad")
    }

    private func openPlate(_ models: String = "cube-20mm.stl", textSize: TextSize = .standard, dark: Bool = false) {
        launch(screen: "plate", textSize: textSize, dark: dark, "-open", models, "-printers", "demo")
        assertModels(models.split(separator: ",").map(String.init))
    }

    private func slice() {
        element(AccessibilityID.Plate.slice).tap()
        assertVisible(AccessibilityID.Preview.canvas, timeout: 30)
    }

    // MARK: Columns

    func testEverythingIsBesideThePlate() {
        openPlate("cube-20mm.stl,cylinder-ascii.stl")
        XCTAssertFalse(element(AccessibilityID.Plate.models).exists)
        XCTAssertFalse(element(AccessibilityID.Plate.presets).exists)
        selectModel(cube)
        for id in [AccessibilityID.Models.model("cylinder-ascii.stl"), AccessibilityID.Presets.printer, AccessibilityID.Placement.x, AccessibilityID.Plate.slice] {
            XCTAssertTrue(element(id).isHittable, id)
        }
        XCTAssertTrue(element(AccessibilityID.Models.model(cube)).isSelected)
        let canvas = element(AccessibilityID.Plate.canvas).frame, column = element(AccessibilityID.Plate.column).frame
        XCTAssertEqual(canvas.maxX, column.minX, accuracy: 1)
        XCTAssertGreaterThan(canvas.width, column.width)

        slice()
        XCTAssertFalse(element(AccessibilityID.Preview.legend).exists)
        element(AccessibilityID.Preview.coloring).tap()
        app.buttons["Speed"].tap()
        assertVisible(AccessibilityID.Preview.scale)
        XCTAssertTrue(element(AccessibilityID.Preview.layer).isHittable)
    }

    /// The preset list opens beside the column, and closes with the choice.
    func testChoosingAPreset() {
        openPlate()
        element(AccessibilityID.Presets.filament(0)).tap()
        let petg = element(AccessibilityID.Presets.preset("Bambu PETG HF @BBL X1C"))
        XCTAssertTrue(petg.waitForExistence(timeout: 5))
        XCTAssertLessThan(petg.frame.maxX, element(AccessibilityID.Plate.column).frame.minX + 30)
        petg.tap()
        XCTAssertTrue(petg.waitForNonExistence(timeout: 5))
        XCTAssertTrue(presetSummary.contains("PETG HF"))
    }

    // MARK: Split views

    func testSettingsBesideTheirPages() {
        launch(screen: "settings", "-settings-mode", "simple")
        // The first page is open from the start.
        assertVisible(AccessibilityID.Settings.page("process.quality"))
        let field = element(AccessibilityID.Settings.control("layer_height"))
        field.tap()
        field.typeText("0.3")
        // Typed, and then another page instead of return. The number pad of an iPad is a popover: the first tap beside it
        // only closes it.
        element(AccessibilityID.Settings.link("process.strength")).tap()
        element(AccessibilityID.Settings.link("process.strength")).tap()
        assertVisible(AccessibilityID.Settings.page("process.strength"))
        XCTAssertTrue(element(AccessibilityID.Settings.page("process.quality")).waitForNonExistence(timeout: 5))
        element(AccessibilityID.Settings.link("process.quality")).tap()
        assertValue(field, "0.3")
        XCTAssertTrue(element(AccessibilityID.Settings.resetAll("process")).waitForExistence(timeout: 5))
    }

    func testAnEditorClosesWithItsPage() {
        launch(screen: "settings", "-settings-page", "printer.machine-g-code", "-settings-mode", "advanced")
        element(AccessibilityID.Settings.control("machine_start_gcode")).tap()
        let editor = element(AccessibilityID.Settings.codeEditor)
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        // XCUITest's own point for a tap misses the text.
        editor.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.3)).tap()
        editor.typeText("M117 typed")
        element(AccessibilityID.Settings.link("process.quality")).tap()
        assertVisible(AccessibilityID.Settings.page("process.quality"))
        XCTAssertFalse(editor.exists)
        // Nothing is lost.
        XCTAssertTrue(element(AccessibilityID.Settings.resetAll("printer")).waitForExistence(timeout: 5))
    }

    func testSearchBesideTheList() {
        launch(screen: "settings", "-settings-mode", "simple")
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText("outer wall")
        let speed = element(AccessibilityID.Settings.control("outer_wall_speed"))
        XCTAssertTrue(speed.waitForExistence(timeout: 5))
        XCTAssertTrue(element(AccessibilityID.Settings.list).exists)
        capture("pad-settings-search")
        // A page ends the search.
        element(AccessibilityID.Settings.link("process.quality")).tap()
        assertVisible(AccessibilityID.Settings.page("process.quality"))
        XCTAssertFalse(element(AccessibilityID.Settings.results).exists)
    }

    func testPrintersBesideTheChosenOne() {
        launch(screen: "printers", "-printers", "fast")
        // The only printer is chosen from the start.
        assertVisible(AccessibilityID.Printers.status)
        element(AccessibilityID.Printers.add).tap()
        element(AccessibilityID.Printers.link("moonraker")).tap()
        element(AccessibilityID.Printers.address).tap()
        element(AccessibilityID.Printers.address).typeText("offline\n")
        element(AccessibilityID.Printers.connect).tap()
        assertVisible(AccessibilityID.Printers.saveAnyway)
        element(AccessibilityID.Printers.saveAnyway).tap()
        let added = element(AccessibilityID.Printers.printer("Klipper (Moonraker)"))
        XCTAssertTrue(added.waitForExistence(timeout: 5))
        added.tap()
        XCTAssertTrue(app.navigationBars["Klipper (Moonraker)"].waitForExistence(timeout: 5))
        XCTAssertTrue(element(AccessibilityID.Printers.printer("Workshop")).isHittable)
        // Without it the other one is shown again.
        element(AccessibilityID.Printers.remove).tap()
        app.buttons["Remove Printer"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Workshop"].waitForExistence(timeout: 5))
    }

    // MARK: Windows

    /// The camera and a number that is still being typed are in the unit tests: nothing here shows the camera, and the
    /// keyboard on the screen covers the corner of the window.
    func testAWindowKeepsItsStateWhenItGetsNarrow() {
        openPlate("cube-20mm.stl,cylinder-ascii.stl")
        selectModel(cube)
        app.buttons["Rotate"].tap()
        let angle = element(AccessibilityID.Placement.angle)
        angle.tap()
        angle.typeText("30\n")
        makeWindowNarrow()
        // Still the same model and still Rotate.
        assertVisible(AccessibilityID.Plate.models)
        XCTAssertFalse(element(AccessibilityID.Plate.column).exists)
        XCTAssertEqual(angle.value as? String, "30")
        capture("pad-narrow-plate")
        fillScreen()
        assertVisible(AccessibilityID.Plate.column)
        XCTAssertEqual(angle.value as? String, "30")

        tab("Settings").tap()
        element(AccessibilityID.Settings.link("process.speed")).tap()
        assertVisible(AccessibilityID.Settings.page("process.speed"))
        makeWindowNarrow()
        XCTAssertTrue(element(AccessibilityID.Settings.list).waitForNonExistence(timeout: 5))
        assertVisible(AccessibilityID.Settings.page("process.speed"))
        capture("pad-narrow-settings")
        // Like on an iPhone.
        goBack()
        element(AccessibilityID.Settings.link("process.support")).tap()
        assertVisible(AccessibilityID.Settings.page("process.support"))
        fillScreen()
        assertVisible(AccessibilityID.Settings.list)
        assertVisible(AccessibilityID.Settings.page("process.support"))
    }

    func testThePreviewInANarrowWindow() {
        openPlate()
        slice()
        element(AccessibilityID.Preview.layer).adjust(toNormalizedSliderPosition: 0.4)
        let layer = element(AccessibilityID.Preview.canvas).value as? String
        makeWindowNarrow()
        assertVisible(AccessibilityID.Preview.legend)
        XCTAssertEqual(element(AccessibilityID.Preview.canvas).value as? String, layer)
        openLegend()
        assertVisible(AccessibilityID.Preview.coloring)
        capture("pad-narrow-legend")
        // The sheet goes, and the legend is in the column.
        fillScreen()
        XCTAssertTrue(element(AccessibilityID.Preview.legendDone).waitForNonExistence(timeout: 5))
        assertVisible(AccessibilityID.Preview.coloring)
        XCTAssertEqual(element(AccessibilityID.Preview.canvas).value as? String, layer)
    }

    // MARK: Pictures

    func testScreenshots() {
        for (name, orientation) in [("landscape", UIDeviceOrientation.landscapeLeft), ("portrait", .portrait)] {
            XCUIDevice.shared.orientation = orientation
            for (style, textSize, dark) in [("", TextSize.standard, false), ("-dark", .standard, true), ("-large-text", .accessibility, false)] {
                openPlate("cube-20mm.stl,cylinder-ascii.stl", textSize: textSize, dark: dark)
                capture("pad-\(name)-plate\(style)", dark: dark)
                selectModel(cube)
                app.buttons["Scale"].tap()
                capture("pad-\(name)-selected\(style)", dark: dark)
                element(AccessibilityID.Placement.done).tap()
                slice()
                assertVisible(AccessibilityID.Preview.time)
                capture("pad-\(name)-preview\(style)", dark: dark)
                element(AccessibilityID.Preview.print).tap()
                assertVisible(AccessibilityID.Print.printer)
                capture("pad-\(name)-print\(style)", dark: dark)
                element(AccessibilityID.Print.close).tap()
                tab("Printers").tap()
                assertVisible(AccessibilityID.Printers.status)
                capture("pad-\(name)-printers\(style)", dark: dark)
                tab("Settings").tap()
                assertVisible(AccessibilityID.Settings.page("process.quality"))
                capture("pad-\(name)-settings\(style)", dark: dark)
            }
        }
    }

    func testAccessibilityAudit() throws {
        openPlate("cube-20mm.stl,cylinder-ascii.stl")
        selectModel(cube)
        // Reported as clipped. Placement-Move-large-text and pad-landscape-plate-large-text show them whole.
        let whole = ["Center", "Smooth Cool Plate"]
        try auditAccessibility(unclipped: whole)
        element(AccessibilityID.Presets.printer).tap()
        assertVisible(AccessibilityID.Presets.vendors)
        try auditAccessibility(unclipped: whole)
    }
}
