import XCTest

/// Everything here runs on simulated printers.
final class PrinterUITests: AppUITestCase {
    private func type(_ text: String, into identifier: String) {
        let field = element(identifier)
        field.tap()
        field.typeText(text)
    }

    private func openPreview(_ models: String = "cube-20mm.stl", printers: String = "fast") {
        launch(screen: "plate", "-open", models, "-printers", printers)
        assertModels(models.split(separator: ",").map(String.init))
        element(AccessibilityID.Plate.slice).tap()
        assertVisible(AccessibilityID.Preview.canvas, timeout: 30)
    }

    func testAddingAPrinter() {
        launch(screen: "printers")
        assertVisible(AccessibilityID.Printers.emptyState)
        capture("printers-empty")
        element(AccessibilityID.Printers.addFirst).tap()
        capture("printers-kinds")
        element(AccessibilityID.Printers.link("bambu-lan")).tap()
        XCTAssertFalse(element(AccessibilityID.Printers.connect).isEnabled)
        capture("printers-form")
        type("Garage", into: AccessibilityID.Printers.name)
        type("192.168.0.21", into: AccessibilityID.Printers.address)
        type("00000000", into: AccessibilityID.Printers.secret)
        type("00M123\n", into: AccessibilityID.Printers.serial)
        for _ in 0..<4 where !element(AccessibilityID.Printers.connect).isHittable { app.swipeUp() }
        element(AccessibilityID.Printers.connect).tap()
        // An unknown certificate has to be confirmed, and only then the code is checked.
        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 10))
        capture("printers-trust")
        app.alerts.buttons["Trust This Printer"].tap()
        assertVisible(AccessibilityID.Printers.problem)
        XCTAssertTrue(element(AccessibilityID.Printers.problem).label.contains("access code"))
        capture("printers-wrong-code")
        for _ in 0..<4 where !element(AccessibilityID.Printers.secret).isHittable { app.swipeDown() }
        element(AccessibilityID.Printers.secret).tap()
        element(AccessibilityID.Printers.secret).typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 8) + "12345678\n")
        for _ in 0..<4 where !element(AccessibilityID.Printers.connect).isHittable { app.swipeUp() }
        element(AccessibilityID.Printers.connect).tap()
        XCTAssertTrue(element(AccessibilityID.Printers.printer("Garage")).waitForExistence(timeout: 10))
        element(AccessibilityID.Printers.printer("Garage")).tap()
        XCTAssertTrue(element(AccessibilityID.Printers.status).waitForExistence(timeout: 10))
        for _ in 0..<4 where !element(AccessibilityID.Printers.remove).isHittable { app.swipeUp() }
        element(AccessibilityID.Printers.remove).tap()
        app.buttons["Remove Printer"].firstMatch.tap()
        assertVisible(AccessibilityID.Printers.emptyState)
    }

    /// What a printer says about itself is in the form already. The rest is as for any other.
    func testAddingAPrinterFromTheNetwork() throws {
        launch(screen: "printers", "-printers", "demo")
        element(AccessibilityID.Printers.add).tap()
        let found = element(AccessibilityID.Printers.found("Garage"))
        XCTAssertTrue(found.waitForExistence(timeout: 10) && element(AccessibilityID.Printers.found("voron")).exists)
        capture("printers-found")
        try auditAccessibility()
        found.tap()
        assertValue(element(AccessibilityID.Printers.address), "192.168.0.21")
        capture("printers-found-form")
        type("12345678\n", into: AccessibilityID.Printers.secret)
        for _ in 0..<4 where !element(AccessibilityID.Printers.connect).isHittable { app.swipeUp() }
        element(AccessibilityID.Printers.connect).tap()
        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 10))
        app.alerts.buttons["Trust This Printer"].tap()
        XCTAssertTrue(element(AccessibilityID.Printers.printer("Garage")).waitForExistence(timeout: 10))
        element(AccessibilityID.Printers.add).tap()
        XCTAssertTrue(found.waitForExistence(timeout: 10))
        XCTAssertFalse(found.isEnabled)
        capture("printers-found-known")
    }

    /// The reason is at the top, wherever the page is, and it is not about filament.
    func testARefusedOrderSaysWhyAtTheTop() throws {
        launch(screen: "printers")
        element(AccessibilityID.Printers.addFirst).tap()
        element(AccessibilityID.Printers.link("bambu-lan")).tap()
        type("locked", into: AccessibilityID.Printers.address)
        type("12345678", into: AccessibilityID.Printers.secret)
        type("01P00A\n", into: AccessibilityID.Printers.serial)
        for _ in 0..<4 where !element(AccessibilityID.Printers.connect).isHittable { app.swipeUp() }
        element(AccessibilityID.Printers.connect).tap()
        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 10))
        app.alerts.buttons["Trust This Printer"].tap()
        element(AccessibilityID.Printers.printer("Bambu Lab")).tap()
        let fan = element(AccessibilityID.Control.fan("chamber"))
        XCTAssertTrue(element(AccessibilityID.Printers.status).waitForExistence(timeout: 10))
        for _ in 0..<5 where !fan.exists || !fan.isHittable { app.swipeUp() }
        fan.tap()
        element(AccessibilityID.Control.target).adjust(toNormalizedSliderPosition: 0.5)
        let set = element(AccessibilityID.Control.set)
        if set.exists { set.tap() }
        let problem = element(AccessibilityID.Control.problem)
        XCTAssertTrue(problem.waitForExistence(timeout: 10))
        XCTAssertTrue(problem.label.contains("Developer Mode"), problem.label)
        XCTAssertLessThan(problem.frame.maxY, app.frame.height * 0.4)
        sleep(1)
        capture("control-refused")
        element(AccessibilityID.Control.closeProblem).tap()
        XCTAssertTrue(problem.waitForNonExistence(timeout: 5))
    }

    /// What is in the printer comes first in the list of filaments, and the printers of the network in the list of printers.
    func testWhatIsAtHandComesFirst() throws {
        launch(screen: "plate", "-open", "cube-20mm.stl", "-printers", "demo")
        assertModels(["cube-20mm.stl"])
        openPresets()
        element(AccessibilityID.Presets.filament(0)).tap()
        let loaded = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'presets.loaded.'")).firstMatch
        XCTAssertTrue(loaded.waitForExistence(timeout: 10))
        capture("presets-loaded")
        try auditAccessibility()
        if !isPad { app.navigationBars.buttons["BackButton"].firstMatch.tap() } else { app.tap() }
        element(AccessibilityID.Presets.printer).tap()
        XCTAssertTrue(element(AccessibilityID.Presets.connected("Workshop")).waitForExistence(timeout: 10))
        capture("presets-connected")
    }

    func testLoadingAndDryingFilament() {
        launch(screen: "printers", "-printers", "demo")
        element(AccessibilityID.Printers.printer("Workshop")).tap()
        // No audit of the two sheets: now and then it finds texts of the page behind them, without a name or a place.
        let second = element(AccessibilityID.Control.spool("A2"))
        func scroll(to target: XCUIElement) { for _ in 0..<8 where !target.exists || !target.isHittable { app.swipeUp(velocity: .slow) } }
        XCTAssertTrue(element(AccessibilityID.Printers.status).waitForExistence(timeout: 10))
        scroll(to: element(AccessibilityID.Control.dry))
        capture("filament-offered")
        second.tap()
        XCTAssertTrue(element(AccessibilityID.Control.load).waitForExistence(timeout: 5))
        XCTAssertFalse(element(AccessibilityID.Control.unload).exists)
        capture("filament-load")
        element(AccessibilityID.Control.load).tap()
        // It is offered again when it is done, and then it can go out.
        let dry = element(AccessibilityID.Control.dry)
        sleep(5)
        scroll(to: dry)
        second.tap()
        XCTAssertTrue(element(AccessibilityID.Control.unload).waitForExistence(timeout: 5))
        app.buttons["Cancel"].firstMatch.tap()
        sleep(1)
        scroll(to: dry)
        dry.tap()
        let start = element(AccessibilityID.Control.startDrying)
        XCTAssertTrue(start.waitForExistence(timeout: 5))
        capture("filament-dry")
        start.tap()
        let stop = element(AccessibilityID.Control.stopDrying)
        sleep(2)
        scroll(to: stop)
        capture("filament-drying")
        stop.tap()
        app.buttons.matching(NSPredicate(format: "label == 'Stop Drying' AND identifier != %@", AccessibilityID.Control.stopDrying)).firstMatch.tap()
        XCTAssertTrue(dry.waitForExistence(timeout: 10))
    }

    func testAnOfflinePrinterCanBeSaved() {
        launch(screen: "printers")
        element(AccessibilityID.Printers.addFirst).tap()
        element(AccessibilityID.Printers.link("moonraker")).tap()
        type("offline\n", into: AccessibilityID.Printers.address)
        element(AccessibilityID.Printers.connect).tap()
        assertVisible(AccessibilityID.Printers.problem)
        element(AccessibilityID.Printers.saveAnyway).tap()
        XCTAssertTrue(element(AccessibilityID.Printers.printer("Klipper (Moonraker)")).waitForExistence(timeout: 5))
    }

    func testPrinting() {
        openPreview(printers: "demo")
        element(AccessibilityID.Preview.print).tap()
        let start = element(AccessibilityID.Print.start)
        XCTAssertTrue(start.waitForExistence(timeout: 10))
        // The state of the printer arrives a moment later.
        XCTAssertTrue(start.wait(for: \.isEnabled, toEqual: true, timeout: 10))
        capture("print-sheet")
        start.tap()
        app.buttons["Start Print"].firstMatch.tap()
        assertVisible(AccessibilityID.Print.progress)
        capture("print-sending")
        let pause = element(AccessibilityID.Printers.pause)
        XCTAssertTrue(pause.waitForExistence(timeout: 15))
        capture("printer-printing")
        pause.tap()
        XCTAssertTrue(element(AccessibilityID.Printers.resume).waitForExistence(timeout: 10))
        // A busy printer takes no second print.
        tab("Preview").tap()
        element(AccessibilityID.Preview.print).tap()
        XCTAssertTrue(start.waitForExistence(timeout: 10))
        XCTAssertFalse(start.isEnabled)
        element(AccessibilityID.Print.close).tap()
        tab("Printers").tap()
        element(AccessibilityID.Printers.stop).tap()
        app.buttons["Stop Print"].firstMatch.tap()
        XCTAssertTrue(element(AccessibilityID.Printers.stop).waitForNonExistence(timeout: 10))
        XCTAssertEqual(element(AccessibilityID.Printers.status).label, "Stopped")
    }

    /// The demo printer is an X1 Carbon. A plate for another printer must not be started on it.
    func testAPlateForAnotherPrinterCannotBeStarted() {
        launch(screen: "plate", "-open", "cube-20mm.stl", "-printers", "fast")
        openPresets()
        element(AccessibilityID.Presets.printer).tap()
        element(AccessibilityID.Presets.preset("Bambu Lab A1 mini 0.4 nozzle")).tap()
        closePresets()
        element(AccessibilityID.Plate.slice).tap()
        assertVisible(AccessibilityID.Preview.canvas, timeout: 30)
        element(AccessibilityID.Preview.print).tap()
        for _ in 0..<5 where !element(AccessibilityID.Print.warning).exists { app.swipeUp() }
        XCTAssertTrue(element(AccessibilityID.Print.warning).label.contains("A1 mini"))
        XCTAssertFalse(element(AccessibilityID.Print.start).isEnabled)
        capture("print-other-printer")
    }

    func testLargeText() {
        launch(screen: "printers", textSize: .accessibility, "-printers", "demo")
        XCTAssertTrue(element(AccessibilityID.Printers.printer("Workshop")).waitForExistence(timeout: 10))
        sleep(1)
        capture("printers-list-large-text")
        element(AccessibilityID.Printers.printer("Workshop")).tap()
        assertVisible(AccessibilityID.Printers.status)
        capture("printer-large-text")
    }

    /// The printer by hand, and from the preview.
    func testControllingThePrinter() throws {
        launch(screen: "plate", "-open", "cube-20mm.stl", "-printers", "demo")
        assertModels(["cube-20mm.stl"])
        tab("Printers").tap()
        let row = element(AccessibilityID.Printers.printer("Workshop"))
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        let nozzle = element(AccessibilityID.Control.heater("nozzle"))
        XCTAssertTrue(nozzle.waitForExistence(timeout: 10))
        // Scrolled, the bar covers half of a tile, and then the audit finds texts without an element.
        try auditAccessibility(unclipped: ["Ready", "Show Live Picture"])
        func scroll(to target: XCUIElement) { for _ in 0..<8 where !target.exists || !target.isHittable { app.swipeUp() } }
        scroll(to: nozzle)
        nozzle.tap()
        let set = element(AccessibilityID.Control.set)
        XCTAssertTrue(app.buttons["PLA 220 °C"].waitForExistence(timeout: 5))
        app.buttons["PLA 220 °C"].tap()
        set.tap()
        XCTAssertTrue(app.staticTexts["Now 220 °C, up to 300 °C"].waitForExistence(timeout: 20))
        capture("control-nozzle")
        element(AccessibilityID.Control.done).tap()
        let light = element(AccessibilityID.Control.light)
        XCTAssertTrue(light.waitForExistence(timeout: 5))
        scroll(to: light)
        light.switches.firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Off"].firstMatch.waitForExistence(timeout: 10))
        capture("control-cards")
        element(AccessibilityID.Control.motion).tap()
        let home = element(AccessibilityID.Control.home)
        XCTAssertTrue(home.waitForExistence(timeout: 5))
        home.tap()
        XCTAssertTrue(element(AccessibilityID.Control.homeConfirm).waitForExistence(timeout: 5))
        app.buttons.matching(NSPredicate(format: "label == 'Home'")).allElementsBoundByIndex.last?.tap()
        element(AccessibilityID.Control.move("X +")).tap()
        sleep(1)
        XCTAssertFalse(element(AccessibilityID.Control.problem).exists)
        capture("control-motion")
        element(AccessibilityID.Control.done).tap()
        app.swipeUp()
        sleep(1)
        capture("control-spools")

        // The same printer in the preview.
        tab("Plate").tap()
        element(AccessibilityID.Plate.slice).tap()
        assertVisible(AccessibilityID.Preview.canvas, timeout: 30)
        let bar = element(AccessibilityID.Preview.printer)
        XCTAssertTrue(bar.waitForExistence(timeout: 10))
        capture("preview-printer")
        try auditAccessibility()
        element(AccessibilityID.Preview.printHere).tap()
        let start = element(AccessibilityID.Print.start)
        XCTAssertTrue(start.wait(for: \.isEnabled, toEqual: true, timeout: 10))
        start.tap()
        capture("print-filaments")
        app.buttons["Start Print"].firstMatch.tap()
        // The app goes to the printer and its camera.
        XCTAssertTrue(element(AccessibilityID.Printers.picture).waitForExistence(timeout: 40))
        XCTAssertTrue(element(AccessibilityID.Printers.stop).waitForExistence(timeout: 10))
        capture("print-started")
        tab("Preview").tap()
        let stop = element(AccessibilityID.Printers.stop)
        XCTAssertTrue(stop.waitForExistence(timeout: 10))
        capture("preview-printing")
        stop.tap()
        app.buttons["Stop Print"].firstMatch.tap()
        XCTAssertTrue(stop.waitForNonExistence(timeout: 10))
        bar.tap()
        assertVisible(AccessibilityID.Printers.status)
    }

    func testAccessibilityAudit() throws {
        launch(screen: "printers", "-printers", "demo")
        XCTAssertTrue(element(AccessibilityID.Printers.printer("Workshop")).waitForExistence(timeout: 10))
        // Labels with a symbol are reported as clipped; printers-list-large-text shows them whole.
        let whole = ["Ready", "Show Live Picture"]
        try auditAccessibility(unclipped: whole)
        element(AccessibilityID.Printers.printer("Workshop")).tap()
        assertVisible(AccessibilityID.Printers.status)
        try auditAccessibility(unclipped: whole)
        element(AccessibilityID.Printers.showPicture).tap()
        XCTAssertTrue(element(AccessibilityID.Printers.enlargePicture).waitForExistence(timeout: 10))
        capture("printer-picture")
        try auditAccessibility(unclipped: whole)
        closePage()
        element(AccessibilityID.Printers.add).tap()
        element(AccessibilityID.Printers.link("bambu-lan")).tap()
        assertVisible(AccessibilityID.Printers.address)
        try auditAccessibility(unclipped: whole)
    }
}
