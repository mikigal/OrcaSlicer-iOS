import XCTest

/// The real client for Bambu Lab's printers against the pretended printer on the Mac. ios/scripts/app/test-printer.sh starts that
/// printer and passes its address; without it these tests are skipped.
final class RealConnectionUITests: AppUITestCase {
    private struct Printer {
        let port, filesPort, serial, code: String
    }

    private func printer() throws -> Printer {
        // xcodebuild hands variables with this prefix on to the tests, without the prefix.
        let environment = ProcessInfo.processInfo.environment
        guard let parts = environment["SLICER_MOCK_PRINTER"]?.split(separator: ",").map(String.init), parts.count == 4 else {
            throw XCTSkip("There is no pretended printer. Run ios/scripts/app/test-printer.sh.")
        }
        return Printer(port: parts[0], filesPort: parts[1], serial: parts[2], code: parts[3])
    }

    func testAddingAPrinterAndSendingAFile() throws {
        let printer = try printer()
        launch(screen: "printers", "-printers", "real", "-printer-files-port", printer.filesPort, "-open", "cube-20mm.stl")
        element(AccessibilityID.Printers.addFirst).tap()
        for (field, text) in [(AccessibilityID.Printers.address, "127.0.0.1:\(printer.port)"), (AccessibilityID.Printers.secret, printer.code), (AccessibilityID.Printers.serial, printer.serial + "\n")] {
            let box = element(field)
            XCTAssertTrue(box.waitForExistence(timeout: 10))
            for _ in 0..<5 where !box.isHittable { app.swipeUp() }
            box.tap()
            box.typeText(text)
        }
        let connect = element(AccessibilityID.Printers.connect)
        for _ in 0..<5 where !connect.exists || !connect.isHittable { app.swipeUp() }
        connect.tap()
        // A person confirms the certificate, always.
        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 20))
        capture("real-certificate")
        app.alerts.buttons["Trust This Printer"].firstMatch.tap()
        let row = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'printers.printer.'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        row.tap()
        let status = element(AccessibilityID.Printers.status)
        XCTAssertTrue(status.wait(for: \.label, toEqual: "Ready", timeout: 30), status.exists ? status.label : "no state")
        capture("real-printer")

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

    func testAWrongCode() throws {
        let printer = try printer()
        launch(screen: "printers", "-printers", "real", "-printer-files-port", printer.filesPort)
        element(AccessibilityID.Printers.addFirst).tap()
        for (field, text) in [(AccessibilityID.Printers.address, "127.0.0.1:\(printer.port)"), (AccessibilityID.Printers.secret, "99999999"), (AccessibilityID.Printers.serial, printer.serial + "\n")] {
            let box = element(field)
            XCTAssertTrue(box.waitForExistence(timeout: 10))
            for _ in 0..<5 where !box.isHittable { app.swipeUp() }
            box.tap()
            box.typeText(text)
        }
        let connect = element(AccessibilityID.Printers.connect)
        for _ in 0..<5 where !connect.exists || !connect.isHittable { app.swipeUp() }
        connect.tap()
        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 20))
        app.alerts.buttons["Trust This Printer"].firstMatch.tap()
        assertVisible(AccessibilityID.Printers.problem, timeout: 20)
        capture("real-wrong-code")
    }
}
