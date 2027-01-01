import XCTest

/// Base class for UI tests: launches the app in a known state, finds controls by identifier and takes screenshots.
@MainActor
class AppUITestCase: XCTestCase {
    enum TextSize: String {
        case standard = "UICTContentSizeCategoryL"
        case accessibility = "UICTContentSizeCategoryAccessibilityXL"
    }

    /// Of the app, with the region whose formats it uses.
    enum Language: String {
        case english = "en_US"
        case polish = "pl_PL"
    }

    private(set) var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
    }

    /// Launches the app in English with MockEngine, unless `realEngine` asks for the engine of this build. `screen` is a raw
    /// value of AppTab.
    @discardableResult
    func launch(screen: String? = nil, textSize: TextSize = .standard, dark: Bool = false, realEngine: Bool = false, language: Language = .english, _ arguments: String...) -> XCUIApplication {
        app = XCUIApplication()
        // The app sets its own appearance: XCUIDevice.appearance has no effect in the iOS 27.3 simulator until it reboots.
        app.launchArguments = ["-UIPreferredContentSizeCategoryName", textSize.rawValue, "-appearance", dark ? "dark" : "light",
                               "-AppleLanguages", "(\(language.rawValue.prefix(2)))", "-AppleLocale", language.rawValue]
        if !realEngine { app.launchArguments += ["-engine", "mock"] }
        if !arguments.contains("-first-run") { app.launchArguments += ["-first-run", "no"] }
        if let screen { app.launchArguments += ["-screen", screen] }
        app.launchArguments += arguments
        app.launch()
        return app
    }

    func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    /// A tab by its title. SwiftUI drops the identifiers of tabs when the app changes the tab itself.
    func tab(_ title: String) -> XCUIElement { app.tabBars.buttons[title] }

    func assertVisible(_ identifier: String, timeout: TimeInterval = 10, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element(identifier).waitForExistence(timeout: timeout), "\(identifier) did not appear", file: file, line: line)
    }

    /// Waits until a control has this value; changes go through the engine first.
    func assertValue(_ element: XCUIElement, _ value: String, file: StaticString = #filePath, line: UInt = #line) {
        let reached = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", value), object: element)
        XCTAssertEqual(XCTWaiter().wait(for: [reached], timeout: 5), .completed, "value is \(element.value ?? "nil")", file: file, line: line)
    }

    /// Apple's accessibility audit of the current screen: contrast, text scaling, labels, touch targets. Reports all
    /// findings at once. `unclipped` are labels reported as clipped although a screenshot with large text shows them whole.
    func auditAccessibility(unclipped: [String] = [], file: StaticString = #filePath, line: UInt = #line) throws {
        var findings: [String] = []
        let tabBar = app.tabBars.firstMatch.frame, navigationBars = app.navigationBars.allElementsBoundByIndex.map(\.frame)
        let lower = app.frame.height * 0.4, keyboard = app.keyboards.firstMatch.exists ? app.keyboards.firstMatch.frame : .null
        func check(_ types: XCUIAccessibilityAuditType) throws {
            try app.performAccessibilityAudit(for: types) { issue in
                let element = issue.element
                let identifier = element?.identifier ?? "", frame = element?.frame ?? .zero
                // Content scrolls below the translucent tab bar; text there is meant to be covered.
                if !tabBar.isEmpty, frame.maxY > tabBar.minY, element?.elementType != .tab { return true }
                // The system's search field and keyboard are not ours to fix.
                if element?.elementType == .searchField { return true }
                if !keyboard.isNull, frame.minY >= keyboard.minY - 60 { return true }
                if issue.auditType == .textClipped, element == nil || unclipped.contains(element?.label ?? "") { return true }
                // The system draws and scales the buttons of bars itself. Holding one shows it large.
                let isInBar = navigationBars.contains { $0.contains(frame) }
                if isInBar && [.contrast, .dynamicType].contains(issue.auditType) { return true }
                // Controls that cannot be used are pale on purpose.
                if issue.auditType == .contrast && element?.isEnabled == false { return true }
                if issue.auditType == .dynamicType {
                    // The icon and title of the system's ContentUnavailableView are reported on a small iPhone. They
                    // do grow: compare the *-large-text screenshots.
                    if identifier.hasSuffix(".emptyState") { return true }
                    // Larger text above pushes what is further down off the screen, where it cannot be measured.
                    if frame.maxY > lower { return true }
                }
                findings.append("\(issue.compactDescription): \(element?.elementType.rawValue ?? 0) '\(identifier)' '\(element?.label ?? "")' \(frame)")
                return true
            }
        }
        // Contrast on its own: the other checks change the text size, and then it measures the wrong places.
        try check(.contrast)
        try check(XCUIAccessibilityAuditType.all.subtracting(.contrast))
        XCTAssertEqual(findings, [], file: file, line: line)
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
