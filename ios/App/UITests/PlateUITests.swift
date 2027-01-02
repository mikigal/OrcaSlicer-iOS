import XCTest

/// From a model to G-code.
final class PlateUITests: AppUITestCase {
    private func slice(timeout: TimeInterval = 30) {
        element(AccessibilityID.Plate.slice).tap()
        assertVisible(AccessibilityID.Preview.canvas, timeout: timeout)
    }

    private func openPlate(_ models: String, textSize: TextSize = .standard, dark: Bool = false, realEngine: Bool = false) {
        launch(screen: "plate", textSize: textSize, dark: dark, realEngine: realEngine, "-open", models)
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

    func testMovingAModel() {
        openPlate("cube-20mm.stl,plate-40x30x4mm.obj")
        // Selected in the list, moved by a finger: the selected model is in the picture's middle or right of it.
        element(AccessibilityID.Plate.models).tap()
        element(AccessibilityID.Models.model("cube-20mm.stl")).tap()
        let x = element(AccessibilityID.Placement.x)
        XCTAssertTrue(x.waitForExistence(timeout: 5))
        capture("plate-selected")

        x.tap()
        x.typeText("60,5\n")
        assertValue(x, "60.5")
        element(AccessibilityID.Placement.center).tap()
        assertValue(x, "128")

        app.buttons["Rotate"].tap()
        element(AccessibilityID.Placement.angle).tap()
        element(AccessibilityID.Placement.angle).typeText("30\n")
        assertValue(element(AccessibilityID.Placement.angle), "30")
        capture("plate-rotate")
        element(AccessibilityID.Placement.angle).tap()
        element(AccessibilityID.Placement.angle).typeText("0\n")
        app.buttons["Scale"].tap()
        let width = element(AccessibilityID.Placement.size("X"))
        XCTAssertTrue(width.waitForExistence(timeout: 5))
        width.tap()
        width.typeText("40\n")
        assertValue(element(AccessibilityID.Placement.size("Z")), "40")
        assertValue(element(AccessibilityID.Placement.percent), "200")
        capture("plate-scale")
        element(AccessibilityID.Placement.done).tap()
        assertVisible(AccessibilityID.Plate.slice)
    }

    func testPlacementIsReadable() throws {
        for textSize in [TextSize.standard, .accessibility] {
            openPlate("cube-20mm.stl", textSize: textSize)
            element(AccessibilityID.Plate.models).tap()
            element(AccessibilityID.Models.model("cube-20mm.stl")).tap()
            assertVisible(AccessibilityID.Placement.x)
            for tool in ["Move", "Rotate", "Scale"] {
                app.buttons[tool].tap()
                capture("placement-\(tool)\(textSize == .standard ? "" : "-large-text")")
                if textSize == .standard { try auditAccessibility() }
            }
        }
    }

    /// A number belongs to the model it was typed for, also when the next tap is somewhere else.
    func testAnUnfinishedNumberIsNotLostOrMixedUp() {
        openPlate("cube-20mm.stl,plate-40x30x4mm.obj")
        func select(_ name: String) {
            element(AccessibilityID.Plate.models).tap()
            element(AccessibilityID.Models.model(name)).tap()
        }
        let x = element(AccessibilityID.Placement.x), canvas = element(AccessibilityID.Plate.canvas)
        select("plate-40x30x4mm.obj")
        XCTAssertTrue(x.waitForExistence(timeout: 5))
        let other = x.value as? String
        select("cube-20mm.stl")
        assertValue(x, "128")
        // Typed, and then a tap on Done instead of return.
        x.tap()
        x.typeText("60")
        element(AccessibilityID.Placement.done).tap()
        select("cube-20mm.stl")
        assertValue(x, "60")
        // Typed, and then another model.
        x.tap()
        x.typeText("70")
        select("plate-40x30x4mm.obj")
        assertValue(x, other ?? "")
        select("cube-20mm.stl")
        assertValue(x, "70")
        // Only touched, and then undone.
        x.tap()
        element(AccessibilityID.Plate.undo).tap()
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.05)).tap()
        XCTAssertTrue(element(AccessibilityID.Plate.redo).isEnabled)
    }

    func testDraggingAModel() {
        openPlate("cube-20mm.stl")
        let canvas = element(AccessibilityID.Plate.canvas)
        // The only model stands in the middle of the picture.
        let middle = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        middle.tap()
        let x = element(AccessibilityID.Placement.x)
        XCTAssertTrue(x.waitForExistence(timeout: 5))
        assertValue(x, "128")
        middle.press(forDuration: 0.1, thenDragTo: canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5)))
        XCTAssertNotEqual(x.value as? String, "128")
        capture("plate-dragged")
        // Beside the model the same gesture turns the view, and a tap ends the selection.
        let moved = x.value as? String
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.15))
            .press(forDuration: 0.1, thenDragTo: canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.15)))
        XCTAssertEqual(x.value as? String, moved)
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.05)).tap()
        XCTAssertTrue(x.waitForNonExistence(timeout: 5))
    }

    /// Also with the engine of this build: removed models are loaded again, so it matters how the engine orders objects.
    func testUndo() {
        for realEngine in [false, true] {
            openPlate("cube-20mm.stl,cylinder-ascii.stl", realEngine: realEngine)
            let canvas = element(AccessibilityID.Plate.canvas)
            element(AccessibilityID.Plate.models).tap()
            element(AccessibilityID.Models.model("cube-20mm.stl")).tap()
            let x = element(AccessibilityID.Placement.x)
            XCTAssertTrue(x.waitForExistence(timeout: 5))
            x.tap()
            x.typeText("70\n")
            assertValue(x, "70")
            element(AccessibilityID.Placement.remove).tap()
            assertValue(canvas, "cylinder-ascii.stl")
            if !realEngine { capture("plate-undo") }
            element(AccessibilityID.Plate.undo).tap()
            assertValue(canvas, "cube-20mm.stl, cylinder-ascii.stl")
            // It is back where it was.
            element(AccessibilityID.Plate.models).tap()
            element(AccessibilityID.Models.model("cube-20mm.stl")).tap()
            assertValue(x, "70")
            element(AccessibilityID.Placement.done).tap()
            element(AccessibilityID.Plate.redo).tap()
            assertValue(canvas, "cylinder-ascii.stl")
            // Removing, moving, and opening both files, which was one step.
            for _ in 0..<3 {
                element(AccessibilityID.Plate.undo).tap()
                usleep(300_000)
            }
            assertVisible(AccessibilityID.Plate.emptyState)
        }
    }

    func testSharingTheProject() {
        openPlate("cube-20mm.stl")
        element(AccessibilityID.Plate.shareProject).tap()
        XCTAssertTrue(app.otherElements["ActivityListView"].waitForExistence(timeout: 15))
        capture("plate-share-project")
    }

    func testLegend() {
        openPlate("cube-20mm.stl")
        slice()
        element(AccessibilityID.Preview.legend).tap()
        let walls = element(AccessibilityID.Preview.role("outerWall"))
        XCTAssertTrue(walls.waitForExistence(timeout: 5))
        XCTAssertFalse(element(AccessibilityID.Preview.scale).exists)
        capture("preview-legend")
        walls.switches.firstMatch.tap()
        element(AccessibilityID.Preview.coloring).tap()
        app.buttons["Speed"].tap()
        assertVisible(AccessibilityID.Preview.scale)
        XCTAssertEqual(element(AccessibilityID.Preview.scale).label, "From 50 mm/s to 300 mm/s")
        capture("preview-legend-speed")
    }

    func testLegendWithLargeText() {
        openPlate("cube-20mm.stl", textSize: .accessibility)
        slice()
        capture("preview-slice-large-text")
        element(AccessibilityID.Preview.legend).tap()
        assertVisible(AccessibilityID.Preview.coloring)
        capture("preview-legend-large-text")
    }

    /// What "Open with" in another app does.
    func testAFileFromAnotherApp() throws {
        launch(screen: "settings")
        let file = FileManager.default.temporaryDirectory.appending(path: "pyramid.obj")
        try "v 0 0 0\nv 20 0 0\nv 20 20 0\nv 0 20 0\nv 10 10 15\nf 1 4 3 2\nf 1 2 5\nf 2 3 5\nf 3 4 5\nf 4 1 5\n".write(to: file, atomically: true, encoding: .utf8)
        app.open(file)
        assertValue(element(AccessibilityID.Plate.canvas), "pyramid.obj")
        capture("plate-from-another-app")
    }

    func testPlateTools() throws {
        openPlate("plate-40x30x4mm.obj,cube-20mm.stl")
        try auditAccessibility()
        element(AccessibilityID.Plate.models).tap()
        element(AccessibilityID.Models.model("plate-40x30x4mm.obj")).tap()
        app.buttons["Rotate"].tap()
        element(AccessibilityID.Placement.turn("X")).tap()
        element(AccessibilityID.Plate.tools).tap()
        XCTAssertTrue(app.buttons["Arrange All Models"].waitForExistence(timeout: 5))
        capture("plate-tools")
        app.buttons["Orient Selected Model"].tap()
        XCTAssertTrue(app.buttons["Arrange All Models"].waitForNonExistence(timeout: 5))
        app.buttons["Scale"].tap()
        // It lies flat again.
        XCTAssertTrue(app.staticTexts["40 × 30 × 4 mm"].waitForExistence(timeout: 5) || element(AccessibilityID.Placement.size("Z")).value as? String == "4")
        element(AccessibilityID.Plate.tools).tap()
        app.buttons["Arrange All Models"].tap()
        XCTAssertTrue(app.buttons["Arrange All Models"].waitForNonExistence(timeout: 5))
        capture("plate-arranged")
        element(AccessibilityID.Plate.undo).tap()
        XCTAssertFalse(app.alerts.firstMatch.exists)
    }

    func testThePlateIsStillThereAfterTheAppWasEnded() {
        launch(screen: "plate", "-remembers", "new", "-open", "cube-20mm.stl,cylinder-ascii.stl")
        assertVisible(AccessibilityID.Plate.models)
        // Leaving the app saves the plate.
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10) || app.state == .runningBackgroundSuspended)
        app.terminate()
        launch(screen: "plate", "-remembers", "yes")
        assertVisible(AccessibilityID.Plate.models)
        XCTAssertEqual(element(AccessibilityID.Plate.models).label, "2 models")
        capture("plate-again")
    }

    func testMeasuring() throws {
        openPlate("cube-20mm.stl")
        element(AccessibilityID.Plate.tools).tap()
        app.buttons["Measure"].tap()
        assertVisible(AccessibilityID.Plate.measured)
        let canvas = element(AccessibilityID.Plate.canvas)
        // Two places on the cube, which is in the middle.
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.45)).tap()
        XCTAssertTrue(app.staticTexts["Tap the second point"].waitForExistence(timeout: 5))
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.55, dy: 0.5)).tap()
        let result = element(AccessibilityID.Plate.measured)
        let reached = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS 'mm'"), object: result)
        XCTAssertEqual(XCTWaiter().wait(for: [reached], timeout: 5), .completed, result.label)
        capture("plate-measured")
        try auditAccessibility()
        element(AccessibilityID.Plate.measureDone).tap()
        XCTAssertTrue(result.waitForNonExistence(timeout: 5))
    }

    func testDuplicating() {
        openPlate("cube-20mm.stl")
        element(AccessibilityID.Plate.models).tap()
        element(AccessibilityID.Models.model("cube-20mm.stl")).tap()
        for count in 2...4 {
            element(AccessibilityID.Placement.duplicate).tap()
            let button = element(AccessibilityID.Plate.models)
            let reached = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "\(count) models"), object: button)
            XCTAssertEqual(XCTWaiter().wait(for: [reached], timeout: 5), .completed, button.label)
        }
        capture("plate-duplicated")
    }

    func testLayingOnASide() throws {
        openPlate("plate-40x30x4mm.obj")
        element(AccessibilityID.Plate.models).tap()
        element(AccessibilityID.Models.model("plate-40x30x4mm.obj")).tap()
        app.buttons["Rotate"].tap()
        element(AccessibilityID.Placement.turn("X")).tap()
        element(AccessibilityID.Placement.layOnSide).tap()
        assertVisible(AccessibilityID.Placement.layOnSideCancel)
        capture("placement-side")
        try auditAccessibility()
        element(AccessibilityID.Plate.canvas).tap()
        XCTAssertTrue(element(AccessibilityID.Placement.layOnSideCancel).waitForNonExistence(timeout: 5))
        capture("placement-side-down")
        app.buttons["Scale"].tap()
        XCTAssertTrue(app.staticTexts["40 × 30 × 4 mm"].waitForExistence(timeout: 3) || element(AccessibilityID.Placement.size("Z")).value as? String == "4")
    }

    func testAProjectBringsItsSettings() {
        launch(screen: "plate", "-open", "mock-project.3mf")
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 10))
        XCTAssertTrue(alert.label.contains("Use the Settings"), alert.label)
        capture("plate-project-settings")
        alert.buttons["Use Settings"].tap()
        let notice = app.alerts["Settings of the Project"]
        XCTAssertTrue(notice.waitForExistence(timeout: 10))
        capture("plate-project-notice")
        notice.buttons["OK"].tap()
        XCTAssertTrue(element(AccessibilityID.Plate.presets).label.contains("A1 mini"), element(AccessibilityID.Plate.presets).label)
        XCTAssertFalse(app.alerts.firstMatch.waitForExistence(timeout: 2))
        capture("plate-project")

        launch(screen: "plate", "-open", "mock-project.3mf")
        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 10))
        app.alerts.buttons["Only the Models"].tap()
        XCTAssertFalse(app.alerts.firstMatch.waitForExistence(timeout: 2))
        XCTAssertTrue(element(AccessibilityID.Plate.presets).label.contains("X1 Carbon"), element(AccessibilityID.Plate.presets).label)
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

    func testFirstRun() {
        launch(screen: "plate", "-first-run", "yes")
        let prusa = element(AccessibilityID.FirstRun.vendor("Prusa"))
        XCTAssertTrue(prusa.waitForExistence(timeout: 10))
        capture("first-run")
        prusa.tap()
        let printer = element(AccessibilityID.FirstRun.preset("Prusa MK4 0.4 nozzle"))
        XCTAssertTrue(printer.waitForExistence(timeout: 10))
        capture("first-run-models")
        printer.tap()
        XCTAssertTrue(printer.waitForNonExistence(timeout: 10))
        XCTAssertTrue(element(AccessibilityID.Plate.presets).label.contains("Prusa MK4"))
    }

    /// The presets of Bambu Lab are there from the start, so nothing has to be installed before the models appear.
    func testFirstRunWithAnInstalledManufacturer() {
        for searches in [false, true] {
            launch(screen: "plate", "-first-run", "yes")
            let vendor = element(AccessibilityID.FirstRun.vendor("BBL"))
            XCTAssertTrue(vendor.waitForExistence(timeout: 10))
            if searches {
                app.searchFields.firstMatch.tap()
                app.searchFields.firstMatch.typeText("bam")
            }
            vendor.tap()
            let printer = element(AccessibilityID.FirstRun.preset("Bambu Lab A1 mini 0.4 nozzle"))
            XCTAssertTrue(printer.waitForExistence(timeout: 10), "searches: \(searches)")
            printer.tap()
            XCTAssertTrue(printer.waitForNonExistence(timeout: 10))
            XCTAssertTrue(element(AccessibilityID.Plate.presets).label.contains("A1 mini"))
        }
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
        element(AccessibilityID.Preview.legend).tap()
        assertVisible(AccessibilityID.Preview.coloring)
        // With large text the picker puts its value below the label, see preview-legend-large-text.
        try auditAccessibility(unclipped: ["Color By"])
    }
}
