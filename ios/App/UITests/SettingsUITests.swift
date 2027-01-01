import XCTest

final class SettingsUITests: AppUITestCase {
    private func openPage(_ id: String, mode: String = "simple", textSize: TextSize = .standard, dark: Bool = false) {
        launch(screen: "settings", textSize: textSize, dark: dark, "-settings-page", id, "-settings-mode", mode)
        assertVisible(AccessibilityID.Settings.page(id))
    }

    func testEditingASetting() {
        launch(screen: "settings", "-settings-mode", "simple")
        element(AccessibilityID.Settings.link("process.quality")).tap()
        let field = element(AccessibilityID.Settings.control("layer_height"))
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertEqual(field.value as? String, "0.2")

        field.tap()
        // Typing replaces the old value. The comma is what the number pad offers in many regions.
        field.typeText("0,3")
        XCTAssertEqual(field.value as? String, "0,3")
        capture("settings-edited")
        element(AccessibilityID.Settings.keyboardDone).tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        assertValue(field, "0.3")
        let name = element(AccessibilityID.Settings.name("layer_height"))
        assertValue(name, "Changed")

        name.tap()
        element(AccessibilityID.Settings.reset).tap()
        assertValue(field, "0.2")
    }

    /// The start G-code of one printer must never end up in another one.
    func testAnOpenEditorClosesWithItsPrinter() {
        launch(screen: "settings", "-settings-page", "printer.machine-g-code", "-settings-mode", "advanced")
        element(AccessibilityID.Settings.control("machine_start_gcode")).tap()
        assertVisible(AccessibilityID.Settings.codeEditor)
        tab("Plate").tap()
        element(AccessibilityID.Plate.presets).tap()
        element(AccessibilityID.Presets.printer).tap()
        element(AccessibilityID.Presets.preset("Bambu Lab A1 mini 0.4 nozzle")).tap()
        element(AccessibilityID.Presets.done).tap()
        XCTAssertFalse(element(AccessibilityID.Plate.presets).label.contains("change"))
        tab("Settings").tap()
        XCTAssertTrue(element(AccessibilityID.Settings.codeEditor).waitForNonExistence(timeout: 5))
        tab("Plate").tap()
        XCTAssertFalse(element(AccessibilityID.Plate.presets).label.contains("change"), element(AccessibilityID.Plate.presets).label)
    }

    /// The X1 Carbon has two speeds for each setting and the A1 mini one, while the page stays open.
    func testAPageSurvivesAPrinterWithFewerValues() {
        launch(screen: "settings", "-settings-page", "process.speed", "-settings-mode", "advanced")
        assertVisible(AccessibilityID.Settings.page("process.speed"))
        tab("Plate").tap()
        element(AccessibilityID.Plate.presets).tap()
        element(AccessibilityID.Presets.printer).tap()
        element(AccessibilityID.Presets.preset("Bambu Lab A1 mini 0.4 nozzle")).tap()
        element(AccessibilityID.Presets.done).tap()
        tab("Settings").tap()
        assertVisible(AccessibilityID.Settings.page("process.speed"))
        XCTAssertTrue(element(AccessibilityID.Settings.control("initial_layer_speed")).exists)
    }

    func testAFilamentCanOverrideThePrinter() {
        openPage("filament.setting-overrides")
        let length = element(AccessibilityID.Settings.control("filament_retraction_length"))
        XCTAssertFalse(length.exists)
        element(AccessibilityID.Settings.override("filament_retraction_length")).switches.firstMatch.tap()
        XCTAssertTrue(length.waitForExistence(timeout: 5))
        capture("settings-override")
    }

    func testAllChangesCanBeReset() {
        openPage("process.quality")
        let precise = element(AccessibilityID.Settings.control("precise_outer_wall"))
        precise.switches.firstMatch.tap()
        app.navigationBars.buttons.element(boundBy: 0).tap()
        let reset = element(AccessibilityID.Settings.resetAll("process"))
        XCTAssertTrue(reset.waitForExistence(timeout: 5))
        capture("settings-changes")
        reset.tap()
        app.buttons["Reset Process"].tap()
        XCTAssertTrue(reset.waitForNonExistence(timeout: 5))
    }

    func testAWrongValueIsExplained() {
        openPage("process.quality")
        let field = element(AccessibilityID.Settings.control("layer_height"))
        field.tap()
        field.typeText("..")
        element(AccessibilityID.Settings.keyboardDone).tap()
        assertVisible(AccessibilityID.Settings.problem("layer_height"))
        capture("settings-problem")
    }

    func testAbout() throws {
        launch(screen: "settings")
        assertVisible(AccessibilityID.Settings.list)
        let about = element(AccessibilityID.About.open)
        for _ in 0..<8 where !about.exists || !about.isHittable { app.swipeUp() }
        about.tap()
        assertVisible(AccessibilityID.About.source)
        capture("about")
        try auditAccessibility()
        element(AccessibilityID.About.license).tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'GNU AFFERO GENERAL PUBLIC LICENSE'")).firstMatch.waitForExistence(timeout: 5))
        capture("about-license")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        element(AccessibilityID.About.thirdParty).tap()
        assertVisible(AccessibilityID.About.thirdPartyList)
        capture("about-third-party")
        try auditAccessibility()
    }

    func testSearch() {
        launch(screen: "settings", "-settings-mode", "simple")
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText("outer wall")
        // An advanced setting, found in simple mode and changed in the results.
        let speed = element(AccessibilityID.Settings.control("outer_wall_speed"))
        XCTAssertTrue(speed.waitForExistence(timeout: 5))
        capture("settings-search")
        field.typeText(" qqq")
        XCTAssertTrue(speed.waitForNonExistence(timeout: 5))
        capture("settings-search-nothing")
    }

    func testModeChangesWhatIsShown() {
        openPage("process.quality")
        let advanced = element(AccessibilityID.Settings.control("line_width"))
        XCTAssertFalse(advanced.exists)
        element(AccessibilityID.Settings.mode).tap()
        app.buttons["Advanced"].tap()
        XCTAssertTrue(advanced.waitForExistence(timeout: 5))
    }

    func testScreenshots() {
        openPage("process.quality")
        capture("settings-quality-light")
        openPage("process.quality", mode: "expert", dark: true)
        capture("settings-quality-expert-dark", dark: true)
        openPage("process.quality", textSize: .accessibility)
        capture("settings-quality-large-text")
        openPage("filament.filament", mode: "advanced")
        app.swipeUp()
        capture("settings-filament-temperatures")
        openPage("printer.machine-g-code", mode: "advanced")
        capture("settings-gcode")
        openPage("printer.motion-ability", mode: "advanced")
        capture("settings-motion")
        openPage("process.speed", mode: "advanced")
        capture("settings-speed-two-nozzles")
        openPage("process.quality")
        element(AccessibilityID.Settings.name("layer_height")).tap()
        assertVisible(AccessibilityID.Settings.helpDone)
        capture("settings-help")
    }

    func testAccessibilityAudit() throws {
        openPage("process.quality")
        try auditAccessibility()
        launch(screen: "settings")
        assertVisible(AccessibilityID.Settings.list)
        app.searchFields.firstMatch.tap()
        app.searchFields.firstMatch.typeText("wall speed")
        assertVisible(AccessibilityID.Settings.results)
        try auditAccessibility()
    }
}
