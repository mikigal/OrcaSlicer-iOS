import XCTest

/// From a model to G-code.
final class PlateUITests: AppUITestCase {
    private func slice(timeout: TimeInterval = 30) {
        element(AccessibilityID.Plate.slice).tap()
        assertVisible(AccessibilityID.Preview.canvas, timeout: timeout)
    }

    private func openPlate(_ models: String, dark: Bool = false, realEngine: Bool = false) {
        launch(screen: "plate", dark: dark, realEngine: realEngine, "-open", models)
        assertVisible(AccessibilityID.Plate.models, timeout: realEngine ? 60 : 10)
    }

    func testSliceAndPreview() {
        openPlate("cube-20mm.stl,cylinder-ascii.stl")
        XCTAssertEqual(element(AccessibilityID.Plate.models).label, "2 models")
        capture("plate-models")
        slice()
        let canvas = element(AccessibilityID.Preview.canvas)
        assertValue(canvas, "Layer 100 of 100")
        XCTAssertFalse(element(AccessibilityID.Preview.time).label.isEmpty)
        capture("preview-all")

        element(AccessibilityID.Preview.layer).adjust(toNormalizedSliderPosition: 0.4)
        XCTAssertNotEqual(canvas.value as? String, "Layer 100 of 100")
        capture("preview-cut")

        element(AccessibilityID.Preview.share).tap()
        XCTAssertTrue(app.otherElements["ActivityListView"].waitForExistence(timeout: 15))
        capture("preview-share")
    }

    /// The same with the engine of this build: the real core when it is linked.
    func testSliceWithTheEngineOfThisBuild() {
        openPlate("cube-20mm.stl", realEngine: true)
        slice(timeout: 120)
        assertValue(element(AccessibilityID.Preview.canvas), "Layer 100 of 100")
        capture("preview-engine-of-this-build")
    }

    func testAChangedPlateMustBeSlicedAgain() {
        openPlate("cube-20mm.stl")
        slice()
        tab("Plate").tap()
        XCTAssertEqual(element(AccessibilityID.Plate.slice).label, "Show Preview")
        element(AccessibilityID.Plate.models).tap()
        element(AccessibilityID.Models.model("cube-20mm.stl")).swipeLeft()
        app.buttons["Delete"].tap()
        assertVisible(AccessibilityID.Plate.emptyState)
        tab("Preview").tap()
        assertVisible(AccessibilityID.Preview.outdated)
        XCTAssertFalse(element(AccessibilityID.Preview.share).isEnabled)
    }

    func testPresetsAndPlateType() {
        openPlate("cube-20mm.stl", dark: true)
        element(AccessibilityID.Plate.presets).tap()
        element(AccessibilityID.Presets.filament(0)).tap()
        capture("presets-filaments", dark: true)
        element(AccessibilityID.Presets.preset("Bambu PETG HF @BBL X1C")).tap()
        assertVisible(AccessibilityID.Presets.plateType)
        capture("presets", dark: true)
        element(AccessibilityID.Presets.done).tap()

        // PETG does not fit the smooth cool plate.
        element(AccessibilityID.Plate.slice).tap()
        assertVisible(AccessibilityID.Plate.sliceFailure)
        capture("plate-slice-failure", dark: true)

        element(AccessibilityID.Plate.presets).tap()
        element(AccessibilityID.Presets.plateType).tap()
        app.buttons["Textured PEI Plate"].tap()
        element(AccessibilityID.Presets.done).tap()
        slice()
    }

    func testAnotherPrinter() {
        openPlate("cube-20mm.stl")
        element(AccessibilityID.Plate.presets).tap()
        element(AccessibilityID.Presets.printer).tap()
        element(AccessibilityID.Presets.vendors).tap()
        element(AccessibilityID.Presets.install("Prusa")).tap()
        XCTAssertTrue(element(AccessibilityID.Presets.install("Prusa")).waitForNonExistence(timeout: 10))
        capture("presets-manufacturers")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        element(AccessibilityID.Presets.preset("Prusa MK4 0.4 nozzle")).tap()
        element(AccessibilityID.Presets.done).tap()
        XCTAssertTrue(element(AccessibilityID.Plate.presets).label.contains("Prusa MK4"))
    }

    func testSlicingCanBeCanceled() {
        openPlate("cube-20mm.stl")
        element(AccessibilityID.Plate.slice).tap()
        element(AccessibilityID.Plate.cancel).tap()
        XCTAssertTrue(element(AccessibilityID.Plate.slice).waitForExistence(timeout: 5))
        XCTAssertEqual(element(AccessibilityID.Plate.slice).label, "Slice")
    }

    func testAccessibilityAudit() throws {
        openPlate("cube-20mm.stl")
        try auditAccessibility()
        slice()
        try auditAccessibility()
    }
}
