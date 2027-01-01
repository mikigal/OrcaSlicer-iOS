import XCTest

/// Base class for UI tests: launches the app in a known state, finds controls by identifier and takes screenshots.
@MainActor
class AppUITestCase: XCTestCase {
    enum TextSize: String {
        case standard = "UICTContentSizeCategoryL"
        case accessibility = "UICTContentSizeCategoryAccessibilityXL"
    }

    private(set) var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
    }

    /// Launches the app. `screen` is a raw value of AppTab.
    @discardableResult
    func launch(screen: String? = nil, textSize: TextSize = .standard, dark: Bool = false) -> XCUIApplication {
        app = XCUIApplication()
        // The app sets its own appearance: XCUIDevice.appearance has no effect in the iOS 27.3 simulator until it reboots.
        app.launchArguments = ["-UIPreferredContentSizeCategoryName", textSize.rawValue, "-appearance", dark ? "dark" : "light"]
        if let screen { app.launchArguments += ["-screen", screen] }
        app.launch()
        return app
    }

    func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    func assertVisible(_ identifier: String, timeout: TimeInterval = 10, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element(identifier).waitForExistence(timeout: timeout), "\(identifier) did not appear", file: file, line: line)
    }

    /// Apple's accessibility audit of the current screen: contrast, text scaling, labels, touch targets.
    func auditAccessibility() throws {
        try app.performAccessibilityAudit { issue in
            // The icon and title of the system's ContentUnavailableView are reported as "partially unsupported" for
            // Dynamic Type on a small iPhone. They do grow: compare the *-large-text screenshots.
            issue.auditType == .dynamicType && issue.element?.identifier.hasSuffix(".emptyState") == true
        }
    }

    /// Keeps a screenshot in the result bundle. ios/scripts/app/screenshots.sh exports them by this name.
    /// Fails when the screen is not as dark or light as the name promises.
    func capture(_ name: String, dark: Bool = false, file: StaticString = #filePath, line: UInt = #line) {
        let screenshot = XCUIScreen.main.screenshot()
        XCTAssertEqual(brightness(of: screenshot.image) < 0.5, dark, "\(name) has the wrong appearance", file: file, line: line)
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// Average brightness of an image, 0 to 1.
    private func brightness(of image: UIImage) -> Double {
        var pixel: UInt8 = 0
        let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 1,
                                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        guard let context, let source = image.cgImage else { return 0 }
        context.interpolationQuality = .medium
        context.draw(source, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return Double(pixel) / 255
    }
}
