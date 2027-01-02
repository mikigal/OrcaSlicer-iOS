import XCTest

/// The main screens in Polish, mostly for their screenshots: Polish is longer than English, so look at them on the small
/// iPhone too.
final class PolishUITests: AppUITestCase {
    /// - Parameter list: what to scroll, where a wide window shows several lists.
    private func scroll(to identifier: String, in list: String? = nil) {
        for _ in 0..<10 where !element(identifier).exists || !element(identifier).isHittable { (list.map(element) ?? app).swipeUp() }
    }

    private func waitForTheCube() {
        assertVisible(isWide ? AccessibilityID.Models.model("cube-20mm.stl") : AccessibilityID.Plate.models)
    }

    func testPlate() {
        launch(screen: "plate", language: .polish)
        assertVisible(AccessibilityID.Plate.emptyState)
        XCTAssertTrue(isWide || app.navigationBars["Płyta"].exists)
        XCTAssertEqual(element(AccessibilityID.Plate.slice).label, "Potnij")
        capture("polish-plate-empty")
        for title in ["Podgląd", "Ustawienia", "Płyta"] { tab(title).tap() }

        launch(screen: "plate", language: .polish, "-open", "cube-20mm.stl,cylinder-ascii.stl")
        waitForTheCube()
        if !isWide { XCTAssertEqual(element(AccessibilityID.Plate.models).label, "2 modele") }
        capture("polish-plate-models")
        selectModel("cube-20mm.stl")
        assertVisible(AccessibilityID.Placement.x)
        for (tool, name) in [("Przesuń", "move"), ("Obróć", "rotate"), ("Skaluj", "scale")] {
            app.buttons[tool].tap()
            capture("polish-placement-\(name)")
        }
    }

    func testPlateTools() {
        launch(screen: "plate", language: .polish, "-open", "cube-20mm.stl,cylinder-ascii.stl")
        selectModel("cube-20mm.stl")
        element(AccessibilityID.Plate.tools).tap()
        XCTAssertTrue(app.buttons["Rozmieść wszystkie modele"].waitForExistence(timeout: 5))
        capture("polish-plate-tools")
    }

    func testProjectSettings() {
        launch(screen: "plate", language: .polish, "-open", "mock-project.3mf")
        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 10))
        capture("polish-project-settings")
        app.alerts.buttons["Użyj ustawień"].tap()
        XCTAssertTrue(app.alerts["Ustawienia z projektu"].waitForExistence(timeout: 10))
        capture("polish-project-notice")
    }

    func testPresets() {
        launch(screen: "plate", language: .polish, "-open", "cube-20mm.stl")
        openPresets()
        assertVisible(AccessibilityID.Presets.plateType)
        capture("polish-presets")
        element(AccessibilityID.Presets.addFilament).tap()
        XCTAssertTrue(element(AccessibilityID.Presets.filament(1)).waitForExistence(timeout: 5))
        element(AccessibilityID.Presets.printer).tap()
        element(AccessibilityID.Presets.vendors).tap()
        assertVisible(AccessibilityID.Presets.install("Prusa"))
        capture("polish-presets-manufacturers")
        if isWide { return }
        goBack()
        goBack()
        closePresets()
        XCTAssertTrue(element(AccessibilityID.Plate.presets).label.contains("2 filamenty"), element(AccessibilityID.Plate.presets).label)
    }

    func testPreviewAndLegend() {
        launch(screen: "preview", language: .polish)
        assertVisible(AccessibilityID.Preview.emptyState)
        capture("polish-preview-empty")
        launch(screen: "plate", language: .polish, "-open", "cube-20mm.stl")
        waitForTheCube()
        element(AccessibilityID.Plate.slice).tap()
        assertVisible(AccessibilityID.Preview.canvas, timeout: 30)
        assertValue(element(AccessibilityID.Preview.canvas), "Warstwa 100 z 100")
        capture("polish-preview")
        openLegend()
        assertVisible(AccessibilityID.Preview.coloring)
        capture("polish-legend")
        app.swipeUp()
        capture("polish-legend-more")
    }

    func testSettings() {
        launch(screen: "settings", language: .polish, "-settings-mode", "simple")
        assertVisible(AccessibilityID.Settings.list)
        capture("polish-settings")
        launch(screen: "settings", language: .polish, "-settings-page", "process.quality", "-settings-mode", "simple")
        assertVisible(AccessibilityID.Settings.page("process.quality"))
        XCTAssertTrue(app.navigationBars["Jakość"].exists)
        capture("polish-settings-quality")
        let name = element(AccessibilityID.Settings.name("layer_height"))
        XCTAssertEqual(name.label, "Wysokość warstwy")
        name.tap()
        assertVisible(AccessibilityID.Settings.helpDone)
        capture("polish-settings-help")
        element(AccessibilityID.Settings.helpDone).tap()
        element(AccessibilityID.Settings.control("precise_outer_wall")).switches.firstMatch.tap()
        closePage()
        let reset = element(AccessibilityID.Settings.resetAll)
        XCTAssertTrue(reset.waitForExistence(timeout: 5))
        XCTAssertEqual(reset.label, "Cofnij 1 zmianę")
        reset.tap()
        XCTAssertTrue(app.buttons["Cofnij zmiany"].waitForExistence(timeout: 5))
        capture("polish-settings-reset")
        launch(screen: "settings", language: .polish, "-settings-page", "process.quality", "-settings-mode", "advanced")
        scroll(to: AccessibilityID.Settings.control("precise_outer_wall"))
        element(AccessibilityID.Settings.control("precise_outer_wall")).switches.firstMatch.tap()
        XCTAssertTrue(element(AccessibilityID.Settings.revert("precise_outer_wall")).waitForExistence(timeout: 5))
        capture("polish-settings-revert")
        element(AccessibilityID.SavePreset.openOnPage).tap()
        XCTAssertTrue(element(AccessibilityID.SavePreset.save).waitForExistence(timeout: 5))
        sleep(1)
        capture("polish-settings-save")
        element(AccessibilityID.SavePreset.cancel).tap()

        for (page, mode) in [("process.speed", "advanced"), ("filament.setting-overrides", "advanced"), ("printer.machine-g-code", "expert"), ("printer.motion-ability", "advanced")] {
            launch(screen: "settings", language: .polish, "-settings-page", page, "-settings-mode", mode)
            assertVisible(AccessibilityID.Settings.page(page))
            capture("polish-settings-\(page.replacing(".", with: "-"))")
        }
    }

    func testSearchInBothLanguages() {
        launch(screen: "settings", language: .polish, "-settings-mode", "simple")
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        let speed = element(AccessibilityID.Settings.control("outer_wall_speed"))
        // Accents do not matter.
        let polish = "zewnetrzna sciana"
        field.typeText(polish)
        XCTAssertTrue(speed.waitForExistence(timeout: 5))
        capture("polish-search")
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: polish.count))
        XCTAssertTrue(speed.waitForNonExistence(timeout: 5))
        field.typeText("outer wall")
        XCTAssertTrue(speed.waitForExistence(timeout: 5))
        field.typeText(" qqq")
        XCTAssertTrue(speed.waitForNonExistence(timeout: 5))
        capture("polish-search-nothing")
    }

    func testFirstRun() {
        launch(screen: "plate", language: .polish, "-first-run", "yes")
        assertVisible(AccessibilityID.FirstRun.vendor("Prusa"))
        XCTAssertTrue(app.navigationBars["Twoja drukarka"].exists)
        capture("polish-first-run")
        element(AccessibilityID.FirstRun.vendor("BBL")).tap()
        assertVisible(AccessibilityID.FirstRun.preset("Bambu Lab A1 mini 0.4 nozzle"))
        capture("polish-first-run-models")
    }

    func testPrinters() {
        launch(screen: "printers", language: .polish)
        assertVisible(AccessibilityID.Printers.emptyState)
        capture("polish-printers-empty")
        element(AccessibilityID.Printers.addFirst).tap()
        assertVisible(AccessibilityID.Printers.link("bambu-lan"))
        capture("polish-printers-kinds")
        element(AccessibilityID.Printers.link("bambu-lan")).tap()
        assertVisible(AccessibilityID.Printers.address)
        capture("polish-printers-form")
        for (field, text) in [(AccessibilityID.Printers.address, "192.168.0.21"), (AccessibilityID.Printers.secret, "00000000"), (AccessibilityID.Printers.serial, "00M123\n")] {
            element(field).tap()
            element(field).typeText(text)
        }
        scroll(to: AccessibilityID.Printers.connect)
        element(AccessibilityID.Printers.connect).tap()
        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 10))
        capture("polish-printers-trust")
        app.alerts.buttons["Anuluj"].tap()

        launch(screen: "printers", language: .polish, "-printers", "demo")
        let printer = element(AccessibilityID.Printers.printer("Workshop"))
        XCTAssertTrue(printer.waitForExistence(timeout: 10))
        printer.tap()
        assertVisible(AccessibilityID.Printers.status)
        XCTAssertTrue(element(AccessibilityID.Printers.status).wait(for: \.label, toEqual: "Gotowa", timeout: 10))
        capture("polish-printer")
        scroll(to: AccessibilityID.Printers.remove)
        capture("polish-printer-end")
    }

    func testPrinting() {
        launch(screen: "plate", language: .polish, "-open", "cube-20mm.stl", "-printers", "demo")
        waitForTheCube()
        element(AccessibilityID.Plate.slice).tap()
        assertVisible(AccessibilityID.Preview.canvas, timeout: 30)
        element(AccessibilityID.Preview.print).tap()
        let start = element(AccessibilityID.Print.start)
        XCTAssertTrue(start.waitForExistence(timeout: 10))
        XCTAssertTrue(start.wait(for: \.isEnabled, toEqual: true, timeout: 10))
        capture("polish-print-sheet")
        start.tap()
        XCTAssertTrue(app.buttons["Rozpocznij drukowanie"].firstMatch.waitForExistence(timeout: 5))
        capture("polish-print-confirm")
        app.buttons["Rozpocznij drukowanie"].firstMatch.tap()
        assertVisible(AccessibilityID.Print.progress)
        capture("polish-print-sending")
        assertVisible(AccessibilityID.Print.sent, timeout: 40)
        capture("polish-print-sent")
        element(AccessibilityID.Print.close).tap()
        tab("Drukarki").tap()
        capture("polish-printers-list")
        element(AccessibilityID.Printers.printer("Workshop")).tap()
        XCTAssertTrue(element(AccessibilityID.Printers.pause).waitForExistence(timeout: 15))
        capture("polish-printer-printing")
    }

    func testLargeText() {
        launch(screen: "plate", textSize: .accessibility, language: .polish, "-open", "cube-20mm.stl")
        waitForTheCube()
        capture("polish-plate-large-text")
        selectModel("cube-20mm.stl")
        assertVisible(AccessibilityID.Placement.x)
        capture("polish-placement-move-large-text")
        app.buttons["Skaluj"].tap()
        capture("polish-placement-scale-large-text")
        element(AccessibilityID.Placement.done).tap()
        element(AccessibilityID.Plate.slice).tap()
        assertVisible(AccessibilityID.Preview.canvas, timeout: 30)
        capture("polish-preview-large-text")
        openLegend()
        assertVisible(AccessibilityID.Preview.coloring)
        capture("polish-legend-large-text")
        launch(screen: "settings", textSize: .accessibility, language: .polish, "-settings-page", "filament.setting-overrides", "-settings-mode", "advanced")
        assertVisible(AccessibilityID.Settings.page("filament.setting-overrides"))
        capture("polish-settings-large-text")
        launch(screen: "printers", textSize: .accessibility, language: .polish, "-printers", "demo")
        XCTAssertTrue(element(AccessibilityID.Printers.printer("Workshop")).waitForExistence(timeout: 10))
        capture("polish-printers-list-large-text")
    }

    func testCuttingAndParts() {
        for size in [TextSize.standard, .accessibility] {
            let end = size == .standard ? "" : "-large-text"
            launch(screen: "plate", textSize: size, language: .polish, "-open", "cube-20mm.stl")
            waitForTheCube()
            element(AccessibilityID.Plate.tools).tap()
            app.buttons[AccessibilityID.Cut.open].firstMatch.tap()
            assertVisible(AccessibilityID.Cut.joint)
            element(AccessibilityID.Cut.joint).tap()
            capture("polish-cut-joints" + end)
            app.buttons["Kołki"].firstMatch.tap()
            sleep(1)
            capture("polish-cut" + end)
            element(AccessibilityID.Cut.joint).tap()
            app.buttons["Części jednego modelu"].firstMatch.tap()
            XCTAssertTrue(element(AccessibilityID.Cut.start).wait(for: \.isEnabled, toEqual: true, timeout: 10))
            element(AccessibilityID.Cut.start).tap()
            XCTAssertTrue(element(AccessibilityID.Plate.undo).waitForExistence(timeout: 20))
            element(AccessibilityID.Plate.tools).tap()
            capture("polish-tools" + end)
            app.buttons[AccessibilityID.ObjectSettings.open].firstMatch.tap()
            XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'objectSettings.part.'")).firstMatch.waitForExistence(timeout: 10))
            capture("polish-parts" + end)
        }
    }

    func testPlatesAndHeightRanges() {
        for size in [TextSize.standard, .accessibility] {
            let end = size == .standard ? "" : "-large-text"
            launch(screen: "plate", textSize: size, language: .polish, "-open", "cube-20mm.stl")
            waitForTheCube()
            let menu = element(AccessibilityID.Beds.menu)
            menu.tap()
            app.buttons["Dodaj płytę"].firstMatch.tap()
            XCTAssertTrue(menu.wait(for: \.label, toEqual: "Płyta: Płyta 2", timeout: 10))
            capture("polish-beds-empty" + end)
            menu.tap()
            sleep(1)
            capture("polish-beds-menu" + end)
            let settings = app.buttons["Ustawienia płyty"].firstMatch
            for _ in 0..<4 where !settings.exists || !settings.isHittable { app.swipeUp() }
            settings.tap()
            XCTAssertTrue(element(AccessibilityID.Beds.setting("print_sequence")).waitForExistence(timeout: 10))
            capture("polish-beds-settings" + end)
            element(AccessibilityID.Beds.settingsDone).tap()
            menu.tap()
            app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Płyta 1'")).firstMatch.tap()
            XCTAssertTrue(menu.wait(for: \.label, toEqual: "Płyta: Płyta 1", timeout: 10))
            element(AccessibilityID.Plate.tools).tap()
            app.buttons["Dodaj do modelu"].firstMatch.tap()
            app.buttons["Blokada podpór"].firstMatch.tap()
            app.buttons["Kula"].firstMatch.tap()
            XCTAssertTrue(element(AccessibilityID.Parts.done).waitForExistence(timeout: 10))
            sleep(1)
            capture("polish-part" + end)
            element(AccessibilityID.Parts.done).tap()
            XCTAssertTrue(element(AccessibilityID.Plate.tools).waitForExistence(timeout: 10))
            element(AccessibilityID.Plate.tools).tap()
            app.buttons[AccessibilityID.ObjectSettings.open].firstMatch.tap()
            let add = element(AccessibilityID.ObjectSettings.addRange)
            XCTAssertTrue(element(AccessibilityID.ObjectSettings.done).waitForExistence(timeout: 10))
            for _ in 0..<6 where !add.exists || !add.isHittable { app.swipeUp() }
            add.tap()
            let range = element(AccessibilityID.ObjectSettings.range(0))
            XCTAssertTrue(range.waitForExistence(timeout: 10))
            capture("polish-ranges" + end)
            range.tap()
            XCTAssertTrue(element(AccessibilityID.ObjectSettings.to).waitForExistence(timeout: 10))
            capture("polish-range" + end)
        }
    }

    func testAbout() {
        launch(screen: "settings", language: .polish)
        assertVisible(AccessibilityID.Settings.list)
        scroll(to: AccessibilityID.About.open, in: AccessibilityID.Settings.list)
        element(AccessibilityID.About.open).tap()
        assertVisible(AccessibilityID.About.source)
        capture("polish-about")
        app.swipeUp()
        capture("polish-about-end")
        scroll(to: AccessibilityID.About.thirdParty)
        element(AccessibilityID.About.thirdParty).tap()
        assertVisible(AccessibilityID.About.thirdPartyList)
        capture("polish-about-third-party")
    }
}
