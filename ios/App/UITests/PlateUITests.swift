import XCTest

/// From a model to G-code.
final class PlateUITests: AppUITestCase {
    /// Reported as clipped in the column of an iPad. Placement-Move-large-text and pad-landscape-plate-large-text show them
    /// whole.
    private var clippedOnPad: [String] { isPad ? ["Center", "Smooth Cool Plate"] : [] }

    private func slice(timeout: TimeInterval = 30) {
        element(AccessibilityID.Plate.slice).tap()
        assertVisible(AccessibilityID.Preview.canvas, timeout: timeout)
    }

    private func openPlate(_ models: String, textSize: TextSize = .standard, dark: Bool = false, realEngine: Bool = false) {
        launch(screen: "plate", textSize: textSize, dark: dark, realEngine: realEngine, "-open", models)
        assertModels(models.split(separator: ",").map(String.init), timeout: realEngine ? 60 : 10)
    }

    func testSliceAndPreview() {
        openPlate("cube-20mm.stl,cylinder-ascii.stl")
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
        XCTAssertTrue(element(AccessibilityID.Preview.shareGCode).waitForExistence(timeout: 5))
        capture("preview-share-choice")
        element(AccessibilityID.Preview.sharePrinterFile).tap()
        XCTAssertTrue(app.otherElements["ActivityListView"].waitForExistence(timeout: 15))
        capture("preview-share")
    }

    func testTheMovesOfALayer() throws {
        openPlate("cube-20mm.stl")
        slice()
        element(AccessibilityID.Preview.layer).adjust(toNormalizedSliderPosition: 0.5)
        element(AccessibilityID.Preview.steps).tap()
        assertVisible(AccessibilityID.Preview.step)
        element(AccessibilityID.Preview.step).adjust(toNormalizedSliderPosition: 0.4)
        XCTAssertTrue(element(AccessibilityID.Preview.stepDetails).label.contains("mm/s"))
        capture("preview-moves")
        try auditAccessibility()
        element(AccessibilityID.Preview.steps).tap()
        XCTAssertTrue(element(AccessibilityID.Preview.step).waitForNonExistence(timeout: 5))
    }

    /// The controls are beside the picture then, and no button is below the tabs.
    func testHoldingTheIPhoneSideways() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad, "An iPad has room in every direction.")
        XCUIDevice.shared.orientation = .landscapeLeft
        launch(screen: "plate", "-open", "cube-20mm.stl,cylinder-ascii.stl")
        let model = element(AccessibilityID.Models.model("cube-20mm.stl"))
        XCTAssertTrue(model.waitForExistence(timeout: 10))
        XCTAssertGreaterThan(element(AccessibilityID.Plate.canvas).frame.height, app.frame.height * 0.9)
        XCTAssertTrue(element(AccessibilityID.Plate.tools).isHittable && element(AccessibilityID.Plate.undo).isHittable)
        capture("sideways-plate")
        model.tap()
        assertVisible(AccessibilityID.Placement.x)
        capture("sideways-selected")
        element(AccessibilityID.Placement.done).tap()
        slice()
        XCTAssertTrue(element(AccessibilityID.Preview.layer).isHittable)
        capture("sideways-preview")
    }

    /// With a printer, and with the longer words of Polish.
    func testNothingOverlapsSideways() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad, "An iPad has room in every direction.")
        XCUIDevice.shared.orientation = .landscapeLeft
        launch(screen: "plate", language: .polish, "-open", "cube-20mm.stl,cylinder-ascii.stl", "-printers", "demo")
        XCTAssertTrue(element(AccessibilityID.Models.model("cube-20mm.stl")).waitForExistence(timeout: 10))
        let tabs = app.tabBars.firstMatch.frame, canvas = element(AccessibilityID.Plate.canvas).frame
        XCTAssertEqual(canvas.width, app.frame.width, accuracy: 1)
        capture("sideways-pl-plate")
        assertApart([AccessibilityID.Plate.column, AccessibilityID.Plate.slice, AccessibilityID.Plate.open, AccessibilityID.Plate.shareProject, AccessibilityID.Plate.undo, AccessibilityID.Plate.tools, AccessibilityID.Beds.menu], tabs)
        element(AccessibilityID.Models.model("cube-20mm.stl")).tap()
        assertVisible(AccessibilityID.Placement.x)
        capture("sideways-pl-selected")
        element(AccessibilityID.Placement.done).tap()
        slice()
        XCTAssertTrue(element(AccessibilityID.Preview.printHere).waitForExistence(timeout: 10))
        XCTAssertEqual(element(AccessibilityID.Preview.canvas).frame.width, app.frame.width, accuracy: 1)
        capture("sideways-pl-preview")
        assertApart([AccessibilityID.Preview.column, AccessibilityID.Preview.print, AccessibilityID.Preview.share], tabs)
        XCTAssertTrue(element(AccessibilityID.Preview.layer).isHittable && element(AccessibilityID.Preview.printHere).isHittable)
        element(AccessibilityID.Preview.hideControls).tap()
        XCTAssertTrue(element(AccessibilityID.Preview.column).waitForNonExistence(timeout: 5))
        let slider = element(AccessibilityID.Preview.layer)
        XCTAssertTrue(slider.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(slider.frame.height, slider.frame.width * 2)
        XCTAssertFalse(slider.frame.intersects(tabs) || element(AccessibilityID.Preview.print).exists)
        let before = slider.value as? String
        slider.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.06)).press(forDuration: 0.1, thenDragTo: slider.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6)))
        XCTAssertNotEqual(slider.value as? String, before)
        capture("sideways-pl-hidden")
        element(AccessibilityID.Preview.showControls).tap()
        assertVisible(AccessibilityID.Preview.column)
        element(AccessibilityID.Preview.steps).tap()
        assertVisible(AccessibilityID.Preview.step)
        capture("sideways-pl-moves")
        element(AccessibilityID.Preview.column).swipeUp()
        capture("sideways-pl-legend")
    }

    /// The tools have their own panels, and a touch on a model still finds it: the middle of the picture is left of the card.
    func testToolsSideways() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad, "An iPad has room in every direction.")
        XCUIDevice.shared.orientation = .landscapeLeft
        launch(screen: "plate", "-open", "cube-20mm.stl")
        XCTAssertTrue(element(AccessibilityID.Plate.slice).waitForExistence(timeout: 10))
        let canvas = element(AccessibilityID.Plate.canvas), card = element(AccessibilityID.Plate.column).frame, tabs = app.tabBars.firstMatch.frame
        let middle = CGVector(dx: card.minX / app.frame.width / 2, dy: 0.5)
        canvas.coordinate(withNormalizedOffset: middle).tap()
        let x = element(AccessibilityID.Placement.x)
        XCTAssertTrue(x.waitForExistence(timeout: 5), "The touch did not find the model.")
        x.tap()
        x.typeText("120")
        capture("sideways-typing")
        x.typeText("\n")
        assertValue(x, "120")
        element(AccessibilityID.Placement.done).tap()

        element(AccessibilityID.Plate.tools).tap()
        scrollMenu(to: app.buttons["Measure"])
        assertVisible(AccessibilityID.Plate.measured)
        XCTAssertFalse(element(AccessibilityID.Plate.open).exists)
        capture("sideways-measure")
        element(AccessibilityID.Plate.measureDone).tap()

        element(AccessibilityID.Plate.tools).tap()
        scrollMenu(to: app.buttons[AccessibilityID.Cut.open].firstMatch)
        assertVisible(AccessibilityID.Cut.start)
        capture("sideways-cut")
        XCTAssertFalse(element(AccessibilityID.Cut.cancel).frame.intersects(tabs))
        element(AccessibilityID.Cut.cancel).tap()

        element(AccessibilityID.Plate.tools).tap()
        element(AccessibilityID.Paint.menu).tap()
        app.buttons["Supports"].firstMatch.tap()
        assertVisible(AccessibilityID.Paint.done)
        capture("sideways-paint")
        element(AccessibilityID.Paint.cancel).tap()
        // The model is still selected.
        assertVisible(AccessibilityID.Placement.x)
    }

    /// The menu is higher than an iPhone that is held sideways.
    private func scrollMenu(to item: XCUIElement) {
        let first = app.buttons[AccessibilityID.Plate.orient].firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        // The first one goes away with the first move.
        let frame = first.frame, zero = app.coordinate(withNormalizedOffset: .zero)
        for _ in 0..<3 where !item.exists || !item.isHittable {
            let start = zero.withOffset(CGVector(dx: frame.midX, dy: app.frame.height * 0.7))
            start.press(forDuration: 0.01, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -180)), withVelocity: .fast, thenHoldForDuration: 0)
        }
        item.tap()
    }

    func testLargeTextSideways() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad, "An iPad has room in every direction.")
        XCUIDevice.shared.orientation = .landscapeLeft
        launch(screen: "plate", textSize: .accessibility, "-open", "cube-20mm.stl", "-printers", "demo")
        XCTAssertTrue(element(AccessibilityID.Plate.slice).waitForExistence(timeout: 10))
        capture("sideways-large-plate")
        assertApart([AccessibilityID.Plate.slice, AccessibilityID.Plate.open, AccessibilityID.Plate.undo, AccessibilityID.Plate.tools], app.tabBars.firstMatch.frame)
        slice()
        XCTAssertTrue(element(AccessibilityID.Preview.layer).waitForExistence(timeout: 10))
        capture("sideways-large-preview")
        assertApart([AccessibilityID.Preview.column, AccessibilityID.Preview.print, AccessibilityID.Preview.share], app.tabBars.firstMatch.frame)
    }

    /// None of them is below the tabs or below another one.
    private func assertApart(_ identifiers: [String], _ tabs: CGRect, line: UInt = #line) {
        let frames = [("tabs", tabs)] + identifiers.map { ($0, element($0).frame) }
        for (index, a) in frames.enumerated() {
            for b in frames[(index + 1)...] {
                XCTAssertFalse(a.1.insetBy(dx: 1, dy: 1).intersects(b.1), "\(a.0) and \(b.0) overlap: \(a.1), \(b.1)", line: line)
            }
        }
    }

    func testMovingAModel() {
        openPlate("cube-20mm.stl,plate-40x30x4mm.obj")
        // Selected in the list, moved by a finger: the selected model is in the picture's middle or right of it.
        selectModel("cube-20mm.stl")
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
            selectModel("cube-20mm.stl")
            assertVisible(AccessibilityID.Placement.x)
            for tool in ["Move", "Rotate", "Scale"] {
                app.buttons[tool].tap()
                capture("placement-\(tool)\(textSize == .standard ? "" : "-large-text")")
                if textSize == .standard { try auditAccessibility(unclipped: clippedOnPad) }
            }
        }
    }

    /// A number belongs to the model it was typed for, also when the next tap is somewhere else.
    func testAnUnfinishedNumberIsNotLostOrMixedUp() {
        openPlate("cube-20mm.stl,plate-40x30x4mm.obj")
        let x = element(AccessibilityID.Placement.x), canvas = element(AccessibilityID.Plate.canvas)
        selectModel("plate-40x30x4mm.obj")
        XCTAssertTrue(x.waitForExistence(timeout: 5))
        let other = x.value as? String
        selectModel("cube-20mm.stl")
        assertValue(x, "128")
        // Typed, and then a tap on Done instead of return.
        x.tap()
        x.typeText("60")
        element(AccessibilityID.Placement.done).tap()
        selectModel("cube-20mm.stl")
        assertValue(x, "60")
        // Typed, and then another model.
        x.tap()
        x.typeText("70")
        selectModel("plate-40x30x4mm.obj")
        assertValue(x, other ?? "")
        selectModel("cube-20mm.stl")
        assertValue(x, "70")
        // Only touched, and then undone.
        x.tap()
        element(AccessibilityID.Plate.undo).tap()
        canvas.coordinate(withNormalizedOffset: besideTheModels).tap()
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
        canvas.coordinate(withNormalizedOffset: besideTheModels).tap()
        XCTAssertTrue(x.waitForNonExistence(timeout: 5))
    }

    /// Also with the engine of this build: removed models are loaded again, so it matters how the engine orders objects.
    func testUndo() {
        for realEngine in [false, true] {
            openPlate("cube-20mm.stl,cylinder-ascii.stl", realEngine: realEngine)
            let canvas = element(AccessibilityID.Plate.canvas)
            selectModel("cube-20mm.stl")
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
            selectModel("cube-20mm.stl")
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

    func testHidingTheControls() throws {
        openPlate("cube-20mm.stl")
        slice()
        element(AccessibilityID.Preview.hideControls).tap()
        XCTAssertTrue(element(AccessibilityID.Preview.time).waitForNonExistence(timeout: 5))
        XCTAssertTrue(element(AccessibilityID.Preview.layer).isHittable)
        capture("preview-hidden")
        try auditAccessibility()
        element(AccessibilityID.Preview.showControls).tap()
        assertVisible(AccessibilityID.Preview.time)
    }

    func testLegend() {
        openPlate("cube-20mm.stl")
        slice()
        openLegend()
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
        openLegend()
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
        selectModel("plate-40x30x4mm.obj")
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
        assertModels(["cube-20mm.stl", "cylinder-ascii.stl"])
        // Leaving the app saves the plate.
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10) || app.state == .runningBackgroundSuspended)
        app.terminate()
        launch(screen: "plate", "-remembers", "yes")
        assertModels(["cube-20mm.stl", "cylinder-ascii.stl"])
        capture("plate-again")
    }

    /// Changed settings can be saved before another preset takes their place.
    func testSavingBeforeAnotherPreset() {
        launch(screen: "settings", "-settings-page", "process.strength", "-settings-mode", "simple")
        let loops = element(AccessibilityID.Settings.control("wall_loops"))
        XCTAssertTrue(loops.waitForExistence(timeout: 10))
        loops.tap()
        loops.typeText("6")
        tapKeyboardDone()
        assertValue(loops, "6")
        tab("Plate").tap()
        openPresets()
        let process = element(AccessibilityID.Presets.process)
        process.tap()
        element(AccessibilityID.Presets.preset("0.16mm Optimal @BBL X1C")).tap()
        XCTAssertTrue(element(AccessibilityID.SavePreset.save).waitForExistence(timeout: 5))
        XCTAssertTrue(element(AccessibilityID.SavePreset.discard).exists && element(AccessibilityID.SavePreset.change("wall_loops")).exists)
        capture("presets-save-first")
        XCTAssertTrue(element(AccessibilityID.SavePreset.save).wait(for: \.isEnabled, toEqual: true, timeout: 5))
        element(AccessibilityID.SavePreset.save).tap()
        let reached = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS '0.16mm Optimal'"), object: process)
        XCTAssertEqual(XCTWaiter().wait(for: [reached], timeout: 10), .completed, process.label)
        process.tap()
        XCTAssertTrue(element(AccessibilityID.Presets.preset("0.20mm Standard @BBL X1C - Copy")).waitForExistence(timeout: 5))
    }

    /// Changed settings can move to the next preset, as in the desktop app.
    func testTakingChangesAlong() {
        launch(screen: "settings", "-settings-page", "process.strength", "-settings-mode", "simple")
        let loops = element(AccessibilityID.Settings.control("wall_loops"))
        XCTAssertTrue(loops.waitForExistence(timeout: 10))
        loops.tap()
        loops.typeText("6")
        tapKeyboardDone()
        tab("Plate").tap()
        openPresets()
        let process = element(AccessibilityID.Presets.process)
        process.tap()
        element(AccessibilityID.Presets.preset("0.16mm Optimal @BBL X1C")).tap()
        XCTAssertTrue(element(AccessibilityID.SavePreset.transfer).waitForExistence(timeout: 5))
        element(AccessibilityID.SavePreset.transfer).tap()
        let reached = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS '0.16mm Optimal'"), object: process)
        XCTAssertEqual(XCTWaiter().wait(for: [reached], timeout: 10), .completed, process.label)
        closePresets()
        XCTAssertTrue(presetSummary.contains("1 change"), presetSummary)
        tab("Settings").tap()
        assertValue(loops, "6")
    }

    func testMyPrintersKeepTheirPresets() {
        openPlate("cube-20mm.stl")
        openPresets()
        let process = element(AccessibilityID.Presets.process)
        func wait(for name: String) {
            let reached = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", name), object: process)
            XCTAssertEqual(XCTWaiter().wait(for: [reached], timeout: 10), .completed, "\(name) is not selected")
        }
        process.tap()
        element(AccessibilityID.Presets.preset("0.16mm Optimal @BBL X1C")).tap()
        wait(for: "0.16mm Optimal")
        element(AccessibilityID.Presets.printer).tap()
        element(AccessibilityID.Presets.preset("Bambu Lab A1 mini 0.4 nozzle")).tap()
        wait(for: "A1M")
        element(AccessibilityID.Presets.printer).tap()
        let mine = element(AccessibilityID.Presets.myPrinter("Bambu Lab X1 Carbon 0.4 nozzle"))
        XCTAssertTrue(mine.waitForExistence(timeout: 5))
        capture("presets-my-printers")
        mine.tap()
        wait(for: "0.16mm Optimal")
    }

    func testAddingShapes() throws {
        launch(screen: "plate")
        assertVisible(AccessibilityID.Plate.shapes)
        capture("plate-empty")
        try auditAccessibility()
        element(AccessibilityID.Plate.shapes).tap()
        app.buttons["Sphere"].firstMatch.tap()
        assertModels(["Sphere.stl"])
        element(AccessibilityID.Plate.tools).tap()
        app.buttons["Add Shape"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Cone"].firstMatch.waitForExistence(timeout: 5))
        capture("plate-shapes")
        app.buttons["Cone"].firstMatch.tap()
        assertModelCount(1, "Cone.stl", all: 2)
        capture("plate-with-shapes")
    }

    /// With the real core when it is linked, which also finds circles.
    func testMeasuring() throws {
        openPlate("cylinder-ascii.stl", realEngine: true)
        element(AccessibilityID.Plate.tools).tap()
        app.buttons["Measure"].tap()
        let result = element(AccessibilityID.Plate.measured)
        XCTAssertTrue(result.waitForExistence(timeout: 10))
        let canvas = element(AccessibilityID.Plate.canvas)
        func wait(for text: String) {
            let reached = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", text), object: result)
            XCTAssertEqual(XCTWaiter().wait(for: [reached], timeout: 10), .completed, result.label)
        }
        // The top of the cylinder, in the middle of the picture, and its side.
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.42)).tap()
        wait(for: "Tap something else")
        capture("plate-measured-one")
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.62)).tap()
        sleep(2)
        capture("plate-measured")
        try auditAccessibility()
        element(AccessibilityID.Plate.measureDone).tap()
        XCTAssertTrue(result.waitForNonExistence(timeout: 5))
    }

    func testDuplicating() {
        openPlate("cube-20mm.stl")
        selectModel("cube-20mm.stl")
        for count in 2...4 {
            element(AccessibilityID.Placement.duplicate).tap()
            assertModelCount(count, "cube-20mm.stl")
        }
        capture("plate-duplicated")
    }

    func testLayingOnASide() throws {
        openPlate("plate-40x30x4mm.obj")
        selectModel("plate-40x30x4mm.obj")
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

    func testChoosingAPlateAndSimplifying() {
        launch(screen: "plate", "-open", "mock-parts.3mf")
        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 10))
        capture("plate-choice")
        app.alerts.buttons["1: Box and lid"].firstMatch.tap()
        XCTAssertTrue(app.alerts.buttons["Use Settings"].firstMatch.waitForExistence(timeout: 10))
        app.alerts.buttons["Use Settings"].firstMatch.tap()
        assertModels(["Box", "Lid"])
        sleep(2)
        if app.alerts.buttons["OK"].exists { app.alerts.buttons["OK"].firstMatch.tap() }
        capture("plate-of-a-project")

        launch(screen: "plate", "-open", "cylinder-ascii.stl")
        assertModels(["cylinder-ascii.stl"])
        element(AccessibilityID.Plate.tools).tap()
        capture("plate-tools-all")
        app.buttons["Simplify"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Low Detail"].firstMatch.waitForExistence(timeout: 5))
        capture("plate-simplify")
        app.buttons["Extra Low Detail"].firstMatch.tap()
        XCTAssertTrue(app.alerts.buttons["OK"].firstMatch.waitForExistence(timeout: 20))
        capture("plate-simplified")
        app.alerts.buttons["OK"].firstMatch.tap()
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
        XCTAssertTrue(presetSummary.contains("A1 mini"), presetSummary)
        XCTAssertFalse(app.alerts.firstMatch.waitForExistence(timeout: 2))
        capture("plate-project")

        // Two projects ask one after the other.
        launch(screen: "plate", "-open", "mock-project.3mf,mock-project.3mf")
        for _ in 0..<2 {
            XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 10))
            app.alerts.buttons["Only the Models"].firstMatch.tap()
            sleep(2) // the next one looks the same
        }
        XCTAssertFalse(app.alerts.firstMatch.waitForExistence(timeout: 2))
        XCTAssertTrue(presetSummary.contains("X1 Carbon"), presetSummary)
    }

    /// The same with the engine of this build: the real core when it is linked.
    func testSliceWithTheEngineOfThisBuild() {
        openPlate("cube-20mm.stl", realEngine: true)
        slice(timeout: 120)
        assertValue(element(AccessibilityID.Preview.canvas), "Layer 100 of 100")
        capture("preview-engine-of-this-build")
        element(AccessibilityID.Preview.share).tap()
        element(AccessibilityID.Preview.sharePrinterFile).tap()
        XCTAssertTrue(app.otherElements["ActivityListView"].waitForExistence(timeout: 30))
    }

    /// Colours whose numbers come from the engine, with the real core when it is linked.
    func testColorsWithTheEngineOfThisBuild() {
        openPlate("cylinder-ascii.stl", realEngine: true)
        slice(timeout: 120)
        openLegend()
        for (title, unit) in [("Actual Speed", "mm/s"), ("Layer Time", "sec"), ("Flow", "mm³/s")] {
            element(AccessibilityID.Preview.coloring).tap()
            app.buttons[title].firstMatch.tap()
            let scale = element(AccessibilityID.Preview.scale)
            let reached = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", unit), object: scale)
            XCTAssertEqual(XCTWaiter().wait(for: [reached], timeout: 20), .completed, scale.exists ? scale.label : "no scale")
            capture("preview-colors-\(title)")
        }
    }

    /// A model with its own number of walls, with the real core when it is linked.
    func testSettingsOfOneModel() throws {
        openPlate("cube-20mm.stl", realEngine: true)
        element(AccessibilityID.Plate.tools).tap()
        app.buttons["Settings of the Model"].firstMatch.tap()
        let page = element(AccessibilityID.Settings.link("process.strength"))
        XCTAssertTrue(page.waitForExistence(timeout: 10))
        capture("object-settings")
        try auditAccessibility(unclipped: ["", "Add Height Range"])
        page.tap()
        let loops = element(AccessibilityID.Settings.control("wall_loops"))
        XCTAssertTrue(loops.waitForExistence(timeout: 10))
        loops.tap()
        loops.typeText("6")
        tapKeyboardDone()
        assertValue(loops, "6")
        capture("object-settings-page")
        app.navigationBars.buttons["BackButton"].firstMatch.tap()
        assertVisible(AccessibilityID.ObjectSettings.reset)
        element(AccessibilityID.ObjectSettings.done).tap()
        XCTAssertTrue(element(AccessibilityID.Plate.undo).waitForExistence(timeout: 20))
        slice(timeout: 120)
        // Four more walls and less infill.
        openLegend()
        assertVisible(AccessibilityID.Preview.role("innerWall"))
        capture("object-settings-sliced")
    }

    /// One model in two parts, each with its own filament, with the real core when it is linked.
    func testPartsWithTheirOwnFilament() throws {
        openPlate("cube-20mm.stl", realEngine: true)
        openPresets()
        element(AccessibilityID.Presets.addFilament).tap()
        XCTAssertTrue(element(AccessibilityID.Presets.filament(1)).waitForExistence(timeout: 20))
        closePresets()
        element(AccessibilityID.Plate.tools).tap()
        app.buttons[AccessibilityID.Cut.open].firstMatch.tap()
        element(AccessibilityID.Cut.joint).tap()
        app.buttons["Parts of One Model"].firstMatch.tap()
        let start = element(AccessibilityID.Cut.start)
        XCTAssertTrue(start.wait(for: \.isEnabled, toEqual: true, timeout: 10))
        start.tap()
        XCTAssertTrue(element(AccessibilityID.Plate.undo).waitForExistence(timeout: 20))

        element(AccessibilityID.Plate.tools).tap()
        app.buttons["Settings of the Model"].firstMatch.tap()
        let part = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'objectSettings.part.'")).firstMatch
        XCTAssertTrue(part.waitForExistence(timeout: 10))
        capture("parts")
        // The system's pickers, which have a second line for a long name, and a label with a symbol.
        let names = ["1: Bambu PLA Basic @BBL X1C", "2: Bambu PLA Basic @BBL X1C", "Move, Turn and Scale", "Printed Part", "Add Height Range", ""]
        try auditAccessibility(unclipped: names)
        part.tap()
        let filament = element(AccessibilityID.ObjectSettings.filament)
        XCTAssertTrue(app.staticTexts["What you change here is for this part only. Everything else follows the model."].waitForExistence(timeout: 10))
        filament.tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH '2: '")).firstMatch.tap()
        sleep(1)
        capture("parts-part")
        try auditAccessibility(unclipped: names)
        app.navigationBars.buttons["BackButton"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Filament 2"].waitForExistence(timeout: 10) || part.label.contains("Filament 2"), part.label)
        element(AccessibilityID.ObjectSettings.done).tap()
        if element(AccessibilityID.Placement.done).exists { element(AccessibilityID.Placement.done).tap() }
        sleep(2)
        capture("parts-plate")
        slice(timeout: 120)
        capture("parts-sliced")
    }

    /// The parts of a project that are not printed are drawn like glass. Needs the real core: MockEngine reads no 3MF files.
    func testModifiersOfAProject() {
        launch(screen: "plate", realEngine: true, "-open", "modifiers.3mf")
        let use = app.buttons["Use Settings"].firstMatch
        XCTAssertTrue(use.waitForExistence(timeout: 60))
        use.tap()
        XCTAssertTrue(use.waitForNonExistence(timeout: 20))
        assertModels(["model", "painted cube"])
        sleep(1)
        capture("modifiers")
        selectModel("model")
        element(AccessibilityID.Plate.tools).tap()
        app.buttons["Settings of the Model"].firstMatch.tap()
        XCTAssertTrue(element(AccessibilityID.ObjectSettings.part("modifier_part")).waitForExistence(timeout: 10))
        capture("modifiers-parts")
    }

    /// Two plates, each with its slice, with the real core when it is linked.
    func testSeveralPlates() throws {
        openPlate("cube-20mm.stl,plate-40x30x4mm.obj", realEngine: true)
        selectModel("cube-20mm.stl")
        let menu = element(AccessibilityID.Beds.menu)
        XCTAssertEqual(menu.value as? String, "1 of 1")
        menu.tap()
        sleep(1)
        capture("beds-menu")
        app.buttons["Move Selected Model"].firstMatch.tap()
        app.buttons["New Plate"].firstMatch.tap()
        XCTAssertTrue(menu.wait(for: \.label, toEqual: "Plate: Plate 2", timeout: 20))
        assertModels(["cube-20mm.stl"])
        if element(AccessibilityID.Placement.done).exists { element(AccessibilityID.Placement.done).tap() }
        menu.tap()
        app.buttons["Rename Plate"].firstMatch.tap()
        let name = app.alerts.textFields.firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.typeText("Cubes")
        app.alerts.buttons["Rename"].tap()
        XCTAssertTrue(menu.wait(for: \.label, toEqual: "Plate: Cubes", timeout: 10))
        capture("beds-second")
        try auditAccessibility()
        slice(timeout: 120)
        XCTAssertTrue((element(AccessibilityID.Preview.canvas).value as? String ?? "").contains("of 100"))
        tab("Plate").tap()
        menu.tap()
        app.buttons["Settings of the Plate"].firstMatch.tap()
        let order = element(AccessibilityID.Beds.setting("print_sequence"))
        XCTAssertTrue(order.waitForExistence(timeout: 10))
        order.tap()
        app.buttons["By object"].firstMatch.tap()
        sleep(1)
        capture("beds-settings")
        // Values of the system's pickers, and a number in its field: see the screenshot.
        try auditAccessibility(unclipped: ["", "As Usual (Smooth Cool Plate)", "As Usual (Off)", "By object"])
        element(AccessibilityID.Beds.settingsDone).tap()
        XCTAssertTrue(element(AccessibilityID.Plate.undo).waitForExistence(timeout: 10))
        element(AccessibilityID.Plate.undo).tap()
        sleep(1)
        slice(timeout: 120)
        // The other plate has no slice yet.
        menu.tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Plate 1'")).firstMatch.tap()
        assertVisible(AccessibilityID.Preview.emptyState, timeout: 20)
        capture("beds-preview-empty")
        tab("Plate").tap()
        slice(timeout: 120)
        XCTAssertTrue((element(AccessibilityID.Preview.canvas).value as? String ?? "").contains("of 20"))
        menu.tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Cubes'")).firstMatch.tap()
        XCTAssertTrue(element(AccessibilityID.Preview.canvas).waitForExistence(timeout: 20))
        sleep(1)
        XCTAssertTrue((element(AccessibilityID.Preview.canvas).value as? String ?? "").contains("of 100"), "its slice is still there")
        XCTAssertFalse(element(AccessibilityID.Preview.outdated).exists)
        capture("beds-preview")
        tab("Plate").tap()
        menu.tap()
        app.buttons["Remove Plate"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Remove Plate"].firstMatch.waitForExistence(timeout: 5))
        capture("beds-remove")
        app.buttons["Remove Plate"].firstMatch.tap()
        XCTAssertTrue(menu.wait(for: \.label, toEqual: "Plate: Plate 1", timeout: 20))
        element(AccessibilityID.Plate.undo).tap()
        XCTAssertTrue(menu.wait(for: \.label, toEqual: "Plate: Cubes", timeout: 20))
    }

    /// A modifier and a height range for a cube, with the real core when it is linked.
    func testModifiersAndHeightRanges() throws {
        openPlate("cube-20mm.stl", realEngine: true)
        element(AccessibilityID.Plate.tools).tap()
        app.buttons["Add to Model"].firstMatch.tap()
        capture("parts-kinds")
        app.buttons["Modifier"].firstMatch.tap()
        app.buttons["Cylinder"].firstMatch.tap()
        XCTAssertTrue(element(AccessibilityID.Parts.done).waitForExistence(timeout: 20))
        func type(_ text: String, into identifier: String) {
            let field = element(identifier)
            field.tap()
            field.typeText(text + "\n")
        }
        type("128", into: AccessibilityID.Parts.field("X"))
        type("128", into: AccessibilityID.Parts.field("Y"))
        type("12", into: AccessibilityID.Parts.field("Z"))
        sleep(1)
        capture("parts-move")
        // The numbers in their fields are not clipped: see the screenshot.
        try auditAccessibility(unclipped: [""])
        let canvas = element(AccessibilityID.Plate.canvas), x = element(AccessibilityID.Parts.field("X")).value as? String
        let middle = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        middle.press(forDuration: 0.1, thenDragTo: middle.withOffset(CGVector(dx: 30, dy: 0)))
        sleep(1)
        XCTAssertNotEqual(element(AccessibilityID.Parts.field("X")).value as? String, x, "a finger moves it")
        element(AccessibilityID.Parts.tool).buttons["Scale"].tap()
        // Not confirmed: it counts all the same.
        element(AccessibilityID.Parts.field("Z")).tap()
        element(AccessibilityID.Parts.field("Z")).typeText("10")
        sleep(1)
        capture("parts-scale")
        element(AccessibilityID.Parts.done).tap()
        XCTAssertTrue(element(AccessibilityID.Plate.undo).waitForExistence(timeout: 20))

        element(AccessibilityID.Plate.tools).tap()
        app.buttons["Settings of the Model"].firstMatch.tap()
        let cylinder = element(AccessibilityID.ObjectSettings.part("Generic-Cylinder"))
        XCTAssertTrue(cylinder.waitForExistence(timeout: 10))
        cylinder.tap()
        XCTAssertTrue(element(AccessibilityID.ObjectSettings.place).waitForExistence(timeout: 10))
        element(AccessibilityID.ObjectSettings.place).tap()
        XCTAssertTrue(element(AccessibilityID.Parts.tool).waitForExistence(timeout: 20))
        element(AccessibilityID.Parts.tool).buttons["Scale"].tap()
        assertValue(element(AccessibilityID.Parts.field("Z")), "10")
        element(AccessibilityID.Parts.cancel).tap()
        XCTAssertTrue(element(AccessibilityID.Plate.tools).waitForExistence(timeout: 20))
        element(AccessibilityID.Plate.tools).tap()
        app.buttons["Settings of the Model"].firstMatch.tap()
        let add = element(AccessibilityID.ObjectSettings.addRange)
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        for _ in 0..<4 where !add.isHittable { app.swipeUp() }
        add.tap()
        let range = element(AccessibilityID.ObjectSettings.range(0))
        XCTAssertTrue(range.waitForExistence(timeout: 10))
        capture("ranges")
        try auditAccessibility(unclipped: ["", "Add Height Range"])
        range.tap()
        XCTAssertTrue(element(AccessibilityID.ObjectSettings.layerHeight).waitForExistence(timeout: 10))
        type("10", into: AccessibilityID.ObjectSettings.to)
        type("0.08", into: AccessibilityID.ObjectSettings.layerHeight)
        sleep(1)
        XCTAssertFalse(element(AccessibilityID.ObjectSettings.problem).exists)
        capture("ranges-range")
        try auditAccessibility(unclipped: [""])
        app.navigationBars.buttons["BackButton"].firstMatch.tap()
        // A name that is still being typed when the sheet closes.
        let name = element(AccessibilityID.ObjectSettings.name)
        for _ in 0..<4 where !name.isHittable { app.swipeDown() }
        name.tap()
        name.typeText(" two")
        element(AccessibilityID.ObjectSettings.done).tap()
        if element(AccessibilityID.Placement.done).waitForExistence(timeout: 5) { element(AccessibilityID.Placement.done).tap() }
        slice(timeout: 120)
        // 10 mm with 0.08, and 10 mm with 0.2.
        XCTAssertTrue((element(AccessibilityID.Preview.canvas).value as? String ?? "").contains("of 17"), "\(element(AccessibilityID.Preview.canvas).value ?? "")")
        capture("ranges-sliced")
        tab("Plate").tap()
        openModels()
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'models.' AND identifier CONTAINS 'two'")).firstMatch.waitForExistence(timeout: 10))
    }

    /// Painting with a finger, with the real core when it is linked.
    func testPaintingWithTheEngineOfThisBuild() throws {
        launch(screen: "plate", realEngine: true)
        XCTAssertTrue(element(AccessibilityID.Plate.shapes).waitForExistence(timeout: 60))
        element(AccessibilityID.Plate.shapes).tap()
        app.buttons["Sphere"].firstMatch.tap()
        assertModels(["Sphere.stl"])
        element(AccessibilityID.Plate.tools).tap()
        app.buttons["Paint"].firstMatch.tap()
        app.buttons["Supports"].firstMatch.tap()
        assertVisible(AccessibilityID.Paint.done)
        let canvas = element(AccessibilityID.Plate.canvas)
        func point(_ x: Double, _ y: Double) -> XCUICoordinate { canvas.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)) }
        point(0.45, 0.45).press(forDuration: 0.1, thenDragTo: point(0.56, 0.5))
        element(AccessibilityID.Paint.value).buttons["Block"].tap()
        point(0.5, 0.58).press(forDuration: 0.1, thenDragTo: point(0.56, 0.55))
        sleep(1)
        capture("paint-supports")
        try auditAccessibility()
        element(AccessibilityID.Paint.turnOn).tap()
        XCTAssertTrue(element(AccessibilityID.Paint.turnOn).waitForNonExistence(timeout: 10))
        element(AccessibilityID.Paint.done).tap()
        XCTAssertTrue(element(AccessibilityID.Plate.undo).waitForExistence(timeout: 20))
        element(AccessibilityID.Placement.done).tap()
        slice(timeout: 120)
        capture("paint-sliced")

        // The paint is still there after undo and redo, and after iOS has ended the app.
        tab("Plate").tap()
        element(AccessibilityID.Plate.undo).tap()
        element(AccessibilityID.Plate.redo).tap()
        sleep(2)
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10) || app.state == .runningBackgroundSuspended)
        app.terminate()
        launch(screen: "plate", realEngine: true, "-remembers", "yes")
        XCTAssertTrue(element(isWide ? AccessibilityID.Models.model("Sphere.stl") : AccessibilityID.Plate.models).waitForExistence(timeout: 60))
        openModels()
        let model = element(AccessibilityID.Models.model("Sphere.stl"))
        XCTAssertTrue(model.waitForExistence(timeout: 10))
        XCTAssertTrue(model.label.contains("painted"), model.label)
    }

    /// Cutting a model with connectors, and splitting one in a single piece, with the real core when it is linked.
    func testCuttingWithTheEngineOfThisBuild() throws {
        openPlate("cube-20mm.stl", realEngine: true)
        selectModel("cube-20mm.stl")
        element(AccessibilityID.Plate.tools).tap()
        app.buttons["Split"].firstMatch.tap()
        app.buttons["Into Models"].firstMatch.tap()
        XCTAssertTrue(app.alerts["Nothing to Split"].waitForExistence(timeout: 20))
        app.alerts.buttons.firstMatch.tap()

        element(AccessibilityID.Plate.tools).tap()
        app.buttons[AccessibilityID.Cut.open].firstMatch.tap()
        assertVisible(AccessibilityID.Cut.start)
        capture("cut")
        element(AccessibilityID.Cut.axis).buttons["X"].tap()
        element(AccessibilityID.Cut.position).adjust(toNormalizedSliderPosition: 0.3)
        sleep(1)
        capture("cut-across")
        element(AccessibilityID.Cut.axis).buttons["Z"].tap()
        element(AccessibilityID.Cut.joint).tap()
        app.buttons["Plugs"].firstMatch.tap()
        let canvas = element(AccessibilityID.Plate.canvas)
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(element(AccessibilityID.Cut.clear).waitForExistence(timeout: 10))
        sleep(1)
        capture("cut-connectors")
        // The number in its field, which is not clipped: see the screenshot.
        try auditAccessibility(unclipped: [""])
        XCTAssertTrue(element(AccessibilityID.Cut.start).isEnabled)
        element(AccessibilityID.Cut.start).tap()
        XCTAssertTrue(element(AccessibilityID.Cut.start).waitForNonExistence(timeout: 10))
        XCTAssertTrue(element(AccessibilityID.Plate.undo).waitForExistence(timeout: 20))
        sleep(2)
        capture("cut-halves")
        slice(timeout: 120)
        capture("cut-sliced")
    }

    /// Orienting, arranging and duplicating with the real core when it is linked.
    func testPlateToolsWithTheEngineOfThisBuild() {
        openPlate("plate-40x30x4mm.obj,cube-20mm.stl", realEngine: true)
        selectModel("plate-40x30x4mm.obj")
        app.buttons["Rotate"].tap()
        element(AccessibilityID.Placement.turn("X")).tap()
        element(AccessibilityID.Plate.tools).tap()
        app.buttons["Orient Selected Model"].tap()
        app.buttons["Scale"].tap()
        XCTAssertTrue(app.staticTexts["40 × 30 × 4 mm"].waitForExistence(timeout: 20) || element(AccessibilityID.Placement.size("Z")).value as? String == "4")
        element(AccessibilityID.Placement.duplicate).tap()
        assertModelCount(2, "plate-40x30x4mm.obj", all: 3)
        element(AccessibilityID.Plate.tools).tap()
        app.buttons["Arrange All Models"].tap()
        XCTAssertTrue(app.buttons["Arrange All Models"].waitForNonExistence(timeout: 5))
        capture("plate-tools-engine-of-this-build")
        XCTAssertFalse(app.alerts.firstMatch.waitForExistence(timeout: 2))
        element(AccessibilityID.Placement.done).tap()
        slice(timeout: 120)
    }

    func testAChangedPlateMustBeSlicedAgain() {
        openPlate("cube-20mm.stl")
        slice()
        tab("Plate").tap()
        XCTAssertEqual(element(AccessibilityID.Plate.slice).label, "Show Preview")
        openModels()
        element(AccessibilityID.Models.model("cube-20mm.stl")).swipeLeft()
        app.buttons["Delete"].tap()
        assertVisible(AccessibilityID.Plate.emptyState)
        tab("Preview").tap()
        assertVisible(AccessibilityID.Preview.outdated)
        XCTAssertFalse(element(AccessibilityID.Preview.share).isEnabled)
    }

    func testPresetsAndPlateType() {
        openPlate("cube-20mm.stl", dark: true)
        openPresets()
        element(AccessibilityID.Presets.filament(0)).tap()
        capture("presets-filaments", dark: true)
        element(AccessibilityID.Presets.preset("Bambu PETG HF @BBL X1C")).tap()
        assertVisible(AccessibilityID.Presets.plateType)
        capture("presets", dark: true)
        closePresets()

        // PETG does not fit the smooth cool plate.
        element(AccessibilityID.Plate.slice).tap()
        assertVisible(AccessibilityID.Plate.sliceFailure)
        capture("plate-slice-failure", dark: true)

        openPresets()
        element(AccessibilityID.Presets.plateType).tap()
        app.buttons["Textured PEI Plate"].tap()
        closePresets()
        slice()
    }

    func testComparingPresets() throws {
        openPlate("cube-20mm.stl", realEngine: true)
        openPresets()
        element(AccessibilityID.Presets.process).tap()
        let other = element(AccessibilityID.Presets.preset("0.16mm Optimal @BBL X1C"))
        XCTAssertTrue(other.waitForExistence(timeout: 10))
        for _ in 0..<4 where !other.isHittable { app.swipeUp() }
        other.press(forDuration: 1)
        app.buttons["Compare with the Selected One"].firstMatch.tap()
        XCTAssertTrue(element(AccessibilityID.Presets.difference("layer_height")).waitForExistence(timeout: 20))
        XCTAssertFalse(element(AccessibilityID.Presets.difference("wall_loops")).exists)
        capture("presets-compare")
        // Another one, and back.
        for (name, result) in [("0.20mm Standard @BBL X1C", AccessibilityID.Presets.same), ("0.16mm Optimal @BBL X1C", AccessibilityID.Presets.difference("layer_height"))] {
            element(AccessibilityID.Presets.compareSecond).tap()
            let preset = element(AccessibilityID.Presets.preset(name))
            XCTAssertTrue(preset.waitForExistence(timeout: 10))
            for _ in 0..<4 where !preset.isHittable { app.swipeUp() }
            preset.tap()
            XCTAssertTrue(element(result).waitForExistence(timeout: 10))
        }
        // Last, because other text sizes close a popover.
        try auditAccessibility()
    }

    func testAnotherPrinter() {
        openPlate("cube-20mm.stl")
        openPresets()
        element(AccessibilityID.Presets.printer).tap()
        element(AccessibilityID.Presets.vendors).tap()
        element(AccessibilityID.Presets.install("Prusa")).tap()
        XCTAssertTrue(element(AccessibilityID.Presets.install("Prusa")).waitForNonExistence(timeout: 10))
        capture("presets-manufacturers")
        goBack()
        element(AccessibilityID.Presets.preset("Prusa MK4 0.4 nozzle")).tap()
        closePresets()
        XCTAssertTrue(presetSummary.contains("Prusa MK4"))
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
        XCTAssertTrue(presetSummary.contains("Prusa MK4"))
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
            XCTAssertTrue(presetSummary.contains("A1 mini"))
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
        try auditAccessibility(unclipped: clippedOnPad)
        slice()
        try auditAccessibility()
        openLegend()
        assertVisible(AccessibilityID.Preview.coloring)
        // With large text the picker puts its value below the label, see preview-legend-large-text.
        try auditAccessibility(unclipped: ["Color By"])
    }
}
