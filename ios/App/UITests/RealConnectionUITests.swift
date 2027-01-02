import XCTest

/// The real clients for printers against the pretended ones on the Mac. ios/scripts/app/test-printer.sh starts them and passes
/// their addresses; without it these tests are skipped.
final class RealConnectionUITests: AppUITestCase {
    private struct Printer {
        let port, filesPort, serial, code, videoPort: String
    }

    private func printer() throws -> Printer {
        // xcodebuild hands variables with this prefix on to the tests, without the prefix.
        let environment = ProcessInfo.processInfo.environment
        guard let parts = environment["SLICER_MOCK_PRINTER"]?.split(separator: ",").map(String.init), parts.count == 5 else {
            throw XCTSkip("There is no pretended printer. Run ios/scripts/app/test-printer.sh.")
        }
        return Printer(port: parts[0], filesPort: parts[1], serial: parts[2], code: parts[3], videoPort: parts[4])
    }

    func testAddingAPrinterAndSendingAFile() throws {
        let printer = try printer()
        launch(screen: "printers", "-printers", "real", "-printer-files-port", printer.filesPort, "-printer-video-port", printer.videoPort, "-open", "cube-20mm.stl")
        add("bambu-lan", [(AccessibilityID.Printers.address, "127.0.0.1:\(printer.port)"), (AccessibilityID.Printers.secret, printer.code), (AccessibilityID.Printers.serial, printer.serial + "\n")])
        // A person confirms the certificate, always.
        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 20))
        capture("real-certificate")
        app.alerts.buttons["Trust This Printer"].firstMatch.tap()
        let row = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'printers.printer.'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        row.tap()
        let status = element(AccessibilityID.Printers.status)
        XCTAssertTrue(status.wait(for: \.label, toEqual: "Ready", timeout: 30), status.exists ? status.label : "no state")
        // The camera of an X1 in the network code, the decoder and the screen.
        element(AccessibilityID.Printers.showPicture).tap()
        XCTAssertTrue(element(AccessibilityID.Printers.picture).waitForExistence(timeout: 30))
        sleep(1)
        capture("real-printer")
        element(AccessibilityID.Printers.enlargePicture).tap()
        XCTAssertTrue(element(AccessibilityID.Printers.closePicture).waitForExistence(timeout: 10))
        sleep(1)
        capture("real-printer-large", dark: true)
        element(AccessibilityID.Printers.closePicture).tap()
        element(AccessibilityID.Printers.hidePicture).tap()
        XCTAssertTrue(element(AccessibilityID.Printers.showPicture).waitForExistence(timeout: 10))

        tab("Plate").tap()
        element(AccessibilityID.Plate.slice).tap()
        assertVisible(AccessibilityID.Preview.canvas, timeout: 30)
        element(AccessibilityID.Preview.print).tap()
        let send = element(AccessibilityID.Print.send)
        XCTAssertTrue(send.waitForExistence(timeout: 10))
        // No print starts before this was tried with a real printer and its owner.
        XCTAssertFalse(element(AccessibilityID.Print.start).exists)
        capture("real-send")
        send.tap()
        assertVisible(AccessibilityID.Print.sent, timeout: 60)
        capture("real-sent")
    }

    /// What a person has not allowed is not offered. Then the orders go to the pretended printer, and its answer is on the screen.
    func testControllingByHand() throws {
        let printer = try printer()
        launch(screen: "printers", "-printers", "real", "-printer-files-port", printer.filesPort)
        add("bambu-lan", [(AccessibilityID.Printers.address, "127.0.0.1:\(printer.port)"), (AccessibilityID.Printers.secret, printer.code), (AccessibilityID.Printers.serial, printer.serial + "\n")])
        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 20))
        app.alerts.buttons["Trust This Printer"].firstMatch.tap()
        let row = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'printers.printer.'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        row.tap()
        let status = element(AccessibilityID.Printers.status)
        XCTAssertTrue(status.wait(for: \.label, toEqual: "Ready", timeout: 30), status.exists ? status.label : "no state")
        let light = element(AccessibilityID.Control.light), allow = element(AccessibilityID.Printers.allowControl)
        XCTAssertFalse(light.exists)
        for _ in 0..<5 where !allow.exists || !allow.isHittable { app.swipeUp() }
        allow.switches.firstMatch.tap()
        app.buttons["Allow"].firstMatch.tap()
        for _ in 0..<5 where !light.exists || !light.isHittable { app.swipeDown() }
        capture("real-controls")
        let before = light.switches.firstMatch.value as? String
        light.switches.firstMatch.tap()
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value != %@", before ?? ""), object: light.switches.firstMatch)
        XCTAssertEqual(XCTWaiter().wait(for: [changed], timeout: 10), .completed)
        let bed = element(AccessibilityID.Control.heater("bed"))
        for _ in 0..<5 where !bed.isHittable { app.swipeUp() }
        bed.tap()
        capture("real-bed")
        element(AccessibilityID.Control.target).tap()
        element(AccessibilityID.Control.target).typeText("35\n")
        element(AccessibilityID.Control.set).tap()
        // It closes when the printer has confirmed.
        XCTAssertTrue(element(AccessibilityID.Control.set).waitForNonExistence(timeout: 20))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '/ 35 °C'")).firstMatch.waitForExistence(timeout: 10))
        capture("real-controls-after")
    }

    /// Both announce themselves on this Mac, as real ones do in a network.
    func testFindingPrinters() throws {
        let printer = try printer()
        launch(screen: "printers", "-printers", "real", "-printer-files-port", printer.filesPort)
        element(AccessibilityID.Printers.addFirst).tap()
        let bambu = element(AccessibilityID.Printers.found("Mock Garage"))
        XCTAssertTrue(bambu.waitForExistence(timeout: 30))
        XCTAssertTrue(element(AccessibilityID.Printers.found("Mock Workshop")).waitForExistence(timeout: 30))
        capture("real-found")
        bambu.tap()
        XCTAssertEqual(element(AccessibilityID.Printers.serial).value as? String, printer.serial)
        capture("real-found-form")
    }

    /// Chooses the kind of printer, fills in the form and connects.
    private func add(_ link: String, _ fields: [(String, String)]) {
        element(AccessibilityID.Printers.addFirst).tap()
        let kind = element(AccessibilityID.Printers.link(link))
        XCTAssertTrue(kind.waitForExistence(timeout: 10))
        XCTAssertFalse(element(AccessibilityID.Printers.link("ultimaker")).exists)
        if link != "bambu-lan" { capture("real-kinds") }
        for _ in 0..<5 where !kind.isHittable { app.swipeUp() }
        kind.tap()
        for (field, text) in fields {
            let box = element(field)
            XCTAssertTrue(box.waitForExistence(timeout: 10))
            for _ in 0..<5 where !box.isHittable { app.swipeUp() }
            box.tap()
            box.typeText(text)
        }
        let connect = element(AccessibilityID.Printers.connect)
        for _ in 0..<5 where !connect.exists || !connect.isHittable { app.swipeUp() }
        if link != "bambu-lan" { capture("real-form-\(link)") }
        connect.tap()
    }

    private func port(of host: String) throws -> String {
        let all = ProcessInfo.processInfo.environment["SLICER_MOCK_HOSTS"]?.split(separator: ",").map { $0.split(separator: "=").map(String.init) } ?? []
        guard let port = all.first(where: { $0.first == host })?.last else { throw XCTSkip("There is no pretended print host. Run ios/scripts/app/test-printer.sh.") }
        return port
    }

    func testSendingToOctoPrint() throws { try send(to: "octoprint", key: "abc") }
    func testSendingToMoonraker() throws { try send(to: "moonraker", key: "not needed") }

    private func send(to host: String, key: String?) throws {
        let port = try port(of: host)
        launch(screen: "printers", "-printers", "real", "-open", "cube-20mm.stl")
        add(host, [(AccessibilityID.Printers.address, "127.0.0.1:\(port)" + (key == nil ? "\n" : ""))] + (key.map { [(AccessibilityID.Printers.secret, $0 + "\n")] } ?? []))
        let row = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'printers.printer.'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        row.tap()
        if host == "moonraker" {
            let status = element(AccessibilityID.Printers.status)
            XCTAssertTrue(status.wait(for: \.label, toEqual: "Ready", timeout: 30), status.exists ? status.label : "no state")
            // It needs no key, so a person can take the saved one away again.
            for turn in 0..<2 {
                let edit = element(AccessibilityID.Printers.edit)
                for _ in 0..<5 where !edit.exists || !edit.isHittable { app.swipeUp() }
                edit.tap()
                assertVisible(AccessibilityID.Printers.connect)
                let remove = element(AccessibilityID.Printers.removeSecret)
                XCTAssertEqual(remove.exists, turn == 0)
                if turn == 1 { break }
                capture("real-edit-\(host)")
                remove.tap()
                XCTAssertTrue(remove.waitForNonExistence(timeout: 5))
                element(AccessibilityID.Printers.connect).tap()
                XCTAssertTrue(element(AccessibilityID.Printers.connect).waitForNonExistence(timeout: 20))
            }
            element(AccessibilityID.Printers.cancel).tap()
        }
        capture("real-printer-\(host)")
        if host == "octoprint" {
            // The presets of Bambu Lab ask for a 3MF, which OctoPrint does not take.
            sendFile()
            assertVisible(AccessibilityID.Print.failure, timeout: 30)
            capture("real-refused-\(host)")
            element(AccessibilityID.Print.close).tap()
            tab("Plate").tap()
            openPresets()
            element(AccessibilityID.Presets.printer).tap()
            element(AccessibilityID.Presets.vendors).tap()
            element(AccessibilityID.Presets.install("Prusa")).tap()
            XCTAssertTrue(element(AccessibilityID.Presets.install("Prusa")).waitForNonExistence(timeout: 10))
            goBack()
            element(AccessibilityID.Presets.preset("Prusa MK4 0.4 nozzle")).tap()
            closePresets()
        }
        sendFile()
        assertVisible(AccessibilityID.Print.sent, timeout: 60)
        capture("real-sent-\(host)")
    }

    private func sendFile() {
        tab("Plate").tap()
        element(AccessibilityID.Plate.slice).tap()
        assertVisible(AccessibilityID.Preview.canvas, timeout: 30)
        // A new slice, when there was one before.
        XCTAssertTrue(element(AccessibilityID.Preview.print).waitForExistence(timeout: 30))
        element(AccessibilityID.Preview.print).tap()
        let send = element(AccessibilityID.Print.send)
        XCTAssertTrue(send.waitForExistence(timeout: 10))
        // No print starts before this was tried with a real printer and its owner.
        XCTAssertFalse(element(AccessibilityID.Print.start).exists)
        send.tap()
    }

    func testAWrongCodeInPolish() throws {
        let printer = try printer()
        launch(screen: "printers", language: .polish, "-printers", "real", "-printer-files-port", printer.filesPort)
        add("bambu-lan", [(AccessibilityID.Printers.address, "127.0.0.1:\(printer.port)"), (AccessibilityID.Printers.secret, "99999999"), (AccessibilityID.Printers.serial, printer.serial + "\n")])
        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 20))
        app.alerts.buttons["Zaufaj tej drukarce"].firstMatch.tap()
        assertVisible(AccessibilityID.Printers.problem, timeout: 20)
        XCTAssertEqual(element(AccessibilityID.Printers.problem).label, "Kod dostępu jest zły. Drukarka pokazuje go w ustawieniach sieci.")
        capture("real-wrong-code")
    }
}
