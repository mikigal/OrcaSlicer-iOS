import XCTest

final class SettingsUITests: AppUITestCase {
    private func openPage(_ id: String, mode: String = "simple", textSize: TextSize = .standard, dark: Bool = false) {
        launch(screen: "settings", textSize: textSize, dark: dark, "-settings-page", id, "-settings-mode", mode)
        assertVisible(AccessibilityID.Settings.page(id))
    }

    /// A test print from the settings to the changed preset.
    func testCalibrating() throws {
        launch(screen: "settings")
        let open = element(AccessibilityID.Calibration.open)
        for _ in 0..<12 where !open.exists || !open.isHittable { app.swipeUp() }
        open.tap()
        let kind = element(AccessibilityID.Calibration.kind("temperature"))
        XCTAssertTrue(kind.waitForExistence(timeout: 10))
        capture("calibration-kinds")
        try auditAccessibility()
        kind.tap()
        let make = element(AccessibilityID.Calibration.make)
        XCTAssertTrue(make.waitForExistence(timeout: 5))
        capture("calibration-form")
        // The fields. The pictures show their numbers whole.
        try auditAccessibility(unclipped: [""])
        for _ in 0..<4 where !make.isHittable { app.swipeUp() }
        make.tap()
        assertVisible(AccessibilityID.Calibration.note)
        XCTAssertFalse(element(AccessibilityID.Plate.tools).exists)
        capture("calibration-plate")
        element(AccessibilityID.Plate.slice).tap()
        assertVisible(AccessibilityID.Preview.canvas, timeout: 30)
        tab("Settings").tap()
        for _ in 0..<12 where !open.exists || !open.isHittable { app.swipeUp() }
        open.tap()
        let made = element(AccessibilityID.Calibration.made("temperature"))
        XCTAssertTrue(made.waitForExistence(timeout: 10))
        made.tap()
        let field = element(AccessibilityID.Calibration.field("temperature"))
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("215")
        element(AccessibilityID.Settings.keyboardDone).tap()
        let use = element(AccessibilityID.Calibration.use)
        XCTAssertTrue(use.waitForExistence(timeout: 5))
        capture("calibration-result")
        // The fields. The pictures show their numbers whole.
        try auditAccessibility(unclipped: [""])
        for _ in 0..<4 where !use.isHittable { app.swipeUp() }
        use.tap()
        XCTAssertTrue(use.waitForNonExistence(timeout: 10))
        capture("calibration-used")
        XCTAssertTrue(element(AccessibilityID.SavePreset.open).waitForExistence(timeout: 5) || { app.swipeDown(); app.swipeDown(); return element(AccessibilityID.SavePreset.open).waitForExistence(timeout: 5) }())
    }

    /// The models of the desktop app, sliced by the core when it is linked.
    func testCalibratingWithTheEngineOfThisBuild() throws {
        launch(screen: "settings", realEngine: true, language: .polish)
        let open = element(AccessibilityID.Calibration.open)
        for (kind, name) in [("temperature", "temperature"), ("flowRatio", "flow")] {
            tab("Ustawienia").tap()
            XCTAssertTrue(element(AccessibilityID.Settings.list).waitForExistence(timeout: 60))
            for _ in 0..<14 where !open.exists || !open.isHittable { app.swipeUp() }
            open.tap()
            let row = element(AccessibilityID.Calibration.kind(kind))
            XCTAssertTrue(row.waitForExistence(timeout: 20))
            for _ in 0..<3 where !row.isHittable { app.swipeUp() }
            row.tap()
            let make = element(AccessibilityID.Calibration.make)
            XCTAssertTrue(make.waitForExistence(timeout: 5))
            capture("calibration-real-form-\(name)")
            for _ in 0..<4 where !make.isHittable { app.swipeUp() }
            make.tap()
            XCTAssertTrue(element(AccessibilityID.Calibration.note).waitForExistence(timeout: 60))
            capture("calibration-real-plate-\(name)")
            element(AccessibilityID.Plate.slice).tap()
            XCTAssertTrue(element(AccessibilityID.Preview.layer).waitForExistence(timeout: 240))
            capture("calibration-real-preview-\(name)")
        }
    }

    func testEditingASetting() throws {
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
        tapKeyboardDone()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        assertValue(field, "0.3")
        let name = element(AccessibilityID.Settings.name("layer_height"))
        assertValue(name, "Changed")

        // The page, the tab and the setting say that something is changed, and the arrow at the setting takes it back.
        let revert = element(AccessibilityID.Settings.revert("layer_height"))
        XCTAssertTrue(revert.exists)
        capture("settings-revert")
        try auditAccessibility(unclipped: [""])
        closePage()
        assertValue(element(AccessibilityID.Settings.link("process.quality")), "Changed")
        XCTAssertNotEqual(element(AccessibilityID.Settings.link("process.strength")).value as? String, "Changed")
        capture("settings-dots")
        element(AccessibilityID.Settings.link("process.quality")).tap()
        XCTAssertTrue(revert.waitForExistence(timeout: 5))
        revert.tap()
        assertValue(field, "0.2")
        XCTAssertTrue(revert.waitForNonExistence(timeout: 5))
        XCTAssertFalse(element(AccessibilityID.SavePreset.openOnPage).exists)
    }

    /// The start G-code of one printer must never end up in another one.
    func testAnOpenEditorClosesWithItsPrinter() {
        launch(screen: "settings", "-settings-page", "printer.machine-g-code", "-settings-mode", "advanced")
        element(AccessibilityID.Settings.control("machine_start_gcode")).tap()
        assertVisible(AccessibilityID.Settings.codeEditor)
        tab("Plate").tap()
        openPresets()
        element(AccessibilityID.Presets.printer).tap()
        element(AccessibilityID.Presets.preset("Bambu Lab A1 mini 0.4 nozzle")).tap()
        closePresets()
        XCTAssertFalse(presetSummary.contains("change"))
        tab("Settings").tap()
        XCTAssertTrue(element(AccessibilityID.Settings.codeEditor).waitForNonExistence(timeout: 5))
        tab("Plate").tap()
        XCTAssertFalse(presetSummary.contains("change"), presetSummary)
    }

    /// The X1 Carbon has two speeds for each setting and the A1 mini one, while the page stays open.
    func testAPageSurvivesAPrinterWithFewerValues() {
        launch(screen: "settings", "-settings-page", "process.speed", "-settings-mode", "advanced")
        assertVisible(AccessibilityID.Settings.page("process.speed"))
        tab("Plate").tap()
        openPresets()
        element(AccessibilityID.Presets.printer).tap()
        element(AccessibilityID.Presets.preset("Bambu Lab A1 mini 0.4 nozzle")).tap()
        closePresets()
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

    func testSavingAnOwnPreset() throws {
        launch(screen: "settings", "-settings-page", "process.strength", "-settings-mode", "simple")
        let loops = element(AccessibilityID.Settings.control("wall_loops"))
        XCTAssertTrue(loops.waitForExistence(timeout: 10))
        loops.tap()
        loops.typeText("6")
        tapKeyboardDone()
        assertValue(loops, "6")
        closePage()
        // Something in another preset too: one button saves everything.
        launchFilamentChange()
        element(AccessibilityID.SavePreset.open).tap()
        let name = element(AccessibilityID.SavePreset.name("process"))
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        XCTAssertEqual(name.value as? String, "0.20mm Standard @BBL X1C - Copy")
        XCTAssertTrue(element(AccessibilityID.SavePreset.change("wall_loops")).label.contains("2 → 6"), element(AccessibilityID.SavePreset.change("wall_loops")).label)
        capture("preset-save-list")
        // One of them goes back.
        let filament = element(AccessibilityID.SavePreset.revert("filament_diameter"))
        for _ in 0..<4 where !filament.isHittable { app.swipeUp() }
        XCTAssertTrue(element(AccessibilityID.SavePreset.name("filament")).exists)
        filament.tap()
        XCTAssertTrue(filament.waitForNonExistence(timeout: 5))
        for _ in 0..<4 where !name.isHittable { app.swipeDown() }
        name.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        name.typeText("?")
        assertVisible(AccessibilityID.SavePreset.problem)
        XCTAssertFalse(element(AccessibilityID.SavePreset.save).isEnabled)
        capture("preset-save-problem")
        name.typeText(XCUIKeyboardKey.delete.rawValue)
        XCTAssertTrue(element(AccessibilityID.SavePreset.problem).waitForNonExistence(timeout: 5))
        capture("preset-save")
        // A field with one line scrolls when the text is large.
        try auditAccessibility(unclipped: [""])
        element(AccessibilityID.SavePreset.save).tap()
        XCTAssertTrue(element(AccessibilityID.SavePreset.open).waitForNonExistence(timeout: 10))

        tab("Plate").tap()
        openPresets()
        element(AccessibilityID.Presets.process).tap()
        let own = element(AccessibilityID.Presets.preset("0.20mm Standard @BBL X1C - Copy"))
        XCTAssertTrue(own.waitForExistence(timeout: 5))
        capture("presets-own")
        own.press(forDuration: 1)
        app.buttons["Delete"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Delete Preset"].firstMatch.waitForExistence(timeout: 5))
        app.buttons["Delete Preset"].firstMatch.tap()
        XCTAssertTrue(own.waitForNonExistence(timeout: 5))
    }

    private func launchFilamentChange() {
        let page = element(AccessibilityID.Settings.link("filament.filament"))
        for _ in 0..<4 where !page.exists || !page.isHittable { element(AccessibilityID.Settings.list).swipeUp() }
        page.tap()
        let diameter = element(AccessibilityID.Settings.control("filament_diameter"))
        for _ in 0..<8 where !diameter.exists || !diameter.isHittable { app.swipeUp() }
        diameter.tap()
        diameter.typeText("1.8")
        tapKeyboardDone()
        closePage()
        for _ in 0..<4 where !element(AccessibilityID.SavePreset.open).isHittable { element(AccessibilityID.Settings.list).swipeDown() }
    }

    /// A file of the desktop app, with the real core when it is linked.
    func testImportingPresets() throws {
        launch(screen: "plate", realEngine: true, "-open", "workshop-printer.json")
        let start = element(AccessibilityID.ImportPresets.start)
        XCTAssertTrue(start.waitForExistence(timeout: 60))
        // It moves the printer, and it can come from anybody.
        assertVisible(AccessibilityID.ImportPresets.gcode)
        capture("presets-import")
        // The system draws the title, and the row grows with the text.
        try auditAccessibility(unclipped: ["Import Presets", element(AccessibilityID.ImportPresets.gcode).label])
        start.tap()
        XCTAssertTrue(app.alerts.buttons["OK"].firstMatch.waitForExistence(timeout: 20))
        app.alerts.buttons["OK"].firstMatch.tap()
        openPresets()
        element(AccessibilityID.Presets.printer).tap()
        let own = element(AccessibilityID.Presets.preset("Workshop X1C"))
        for _ in 0..<5 where !own.exists || !own.isHittable { app.swipeUp() }
        XCTAssertTrue(own.exists)
        capture("presets-imported")
        own.press(forDuration: 1)
        XCTAssertTrue(app.buttons["Share…"].firstMatch.waitForExistence(timeout: 5) || app.buttons["Share"].firstMatch.exists)
        capture("presets-menu")
    }

    /// The rules of the desktop app: without supports their settings are grey, and ironing is left out.
    func testSettingsWithoutEffect() throws {
        launch(screen: "settings", "-settings-page", "process.support", "-settings-mode", "simple")
        let type = element(AccessibilityID.Settings.control("support_type"))
        XCTAssertTrue(type.waitForExistence(timeout: 10))
        XCTAssertFalse(type.isEnabled)
        capture("settings-without-effect")
        try auditAccessibility()
        element(AccessibilityID.Settings.name("support_type")).tap()
        assertVisible(AccessibilityID.Settings.reason)
        capture("settings-reason")
        element(AccessibilityID.Settings.helpDone).tap()
        element(AccessibilityID.Settings.control("enable_support")).switches.firstMatch.tap()
        XCTAssertTrue(type.wait(for: \.isEnabled, toEqual: true, timeout: 5))

        launch(screen: "settings", "-settings-page", "process.quality", "-settings-mode", "advanced")
        let hidden = element(AccessibilityID.Settings.hidden)
        for _ in 0..<15 where !hidden.exists || !hidden.isHittable { element(AccessibilityID.Settings.page("process.quality")).swipeUp() }
        capture("settings-hidden")
        hidden.tap()
        XCTAssertTrue(hidden.label.contains("Hide") || !hidden.exists)
    }

    func testAllChangesCanBeReset() {
        openPage("process.quality")
        let precise = element(AccessibilityID.Settings.control("precise_outer_wall"))
        precise.switches.firstMatch.tap()
        closePage()
        let reset = element(AccessibilityID.Settings.resetAll)
        XCTAssertTrue(reset.waitForExistence(timeout: 5))
        capture("settings-changes")
        reset.tap()
        app.buttons["Reset Changes"].tap()
        XCTAssertTrue(reset.waitForNonExistence(timeout: 5))
    }

    func testAWrongValueIsExplained() {
        openPage("process.quality")
        let field = element(AccessibilityID.Settings.control("layer_height"))
        field.tap()
        field.typeText("..")
        tapKeyboardDone()
        assertVisible(AccessibilityID.Settings.problem("layer_height"))
        capture("settings-problem")
    }

    func testAbout() throws {
        launch(screen: "settings")
        assertVisible(AccessibilityID.Settings.list)
        let about = element(AccessibilityID.About.open)
        for _ in 0..<8 where !about.exists || !about.isHittable { element(AccessibilityID.Settings.list).swipeUp() }
        about.tap()
        assertVisible(AccessibilityID.About.source)
        capture("about")
        try auditAccessibility()
        element(AccessibilityID.About.license).tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'GNU AFFERO GENERAL PUBLIC LICENSE'")).firstMatch.waitForExistence(timeout: 5))
        capture("about-license")
        goBack()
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
