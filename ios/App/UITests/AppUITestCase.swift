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
    let isPad = UIDevice.current.userInterfaceIdiom == .pad
    /// The app has a wide window, where columns take the place of sheets and of screens one after the other.
    private(set) var isWide = UIDevice.current.userInterfaceIdiom == .pad

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = isPad ? .landscapeLeft : .portrait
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
        // Otherwise it uses what a person has chosen in this simulator.
        if realEngine, !arguments.contains("-remembers") { app.launchArguments += ["-remembers", "new"] }
        if !arguments.contains("-first-run") { app.launchArguments += ["-first-run", "no"] }
        if let screen { app.launchArguments += ["-screen", screen] }
        app.launchArguments += arguments
        app.launch()
        // The system remembers the size that an earlier test gave the window.
        if isPad { fillScreen() }
        return app
    }

    // MARK: Windows, only on an iPad

    /// Drags the corner of the window until it is as narrow as an iPhone.
    func makeWindowNarrow() {
        let window = app.windows.firstMatch.frame
        dragCorner(to: CGPoint(x: window.minX + 300, y: window.maxY - 20))
        isWide = false
    }

    func fillScreen() {
        isWide = true
        // The home screen always reports the size of an upright iPad.
        let size = XCUIApplication(bundleIdentifier: "com.apple.springboard").frame.size
        let isLandscape = XCUIDevice.shared.orientation.isLandscape
        let full = CGPoint(x: isLandscape ? max(size.width, size.height) : min(size.width, size.height), y: isLandscape ? min(size.width, size.height) : max(size.width, size.height))
        let window = app.windows.firstMatch.frame
        if window.width < full.x || window.height < full.y { dragCorner(to: full) }
    }

    private func dragCorner(to point: CGPoint) {
        let window = app.windows.firstMatch.frame
        let zero = XCUIApplication(bundleIdentifier: "com.apple.springboard").coordinate(withNormalizedOffset: .zero)
        zero.withOffset(CGVector(dx: window.maxX - 8, dy: window.maxY - 8)).press(forDuration: 0.3, thenDragTo: zero.withOffset(CGVector(dx: point.x, dy: point.y)))
    }

    // MARK: What a wide window shows in columns

    func openModels() { if !isWide { element(AccessibilityID.Plate.models).tap() } }

    func selectModel(_ name: String) {
        openModels()
        let model = element(AccessibilityID.Models.model(name))
        // The keyboard on the screen leaves the column little room.
        if isWide {
            let top = element(AccessibilityID.Plate.column).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0))
            let upper = top.withOffset(CGVector(dx: 0, dy: 95)), lower = top.withOffset(CGVector(dx: 0, dy: 165))
            for _ in 0..<2 where !model.isHittable { lower.press(forDuration: 0.05, thenDragTo: upper, withVelocity: .slow, thenHoldForDuration: 0.3) }
            for _ in 0..<4 where !model.isHittable { upper.press(forDuration: 0.05, thenDragTo: lower, withVelocity: .slow, thenHoldForDuration: 0.3) }
        }
        model.tap()
    }

    /// Ends typing with the button above the keyboard. The number pad of an iPad is a popover, and a tap beside it only
    /// closes it.
    func tapKeyboardDone() {
        let done = element(AccessibilityID.Settings.keyboardDone)
        done.tap()
        if isPad, done.waitForExistence(timeout: 1), done.isHittable { done.tap() }
    }

    func openPresets() { if !isWide { element(AccessibilityID.Plate.presets).tap() } }
    func closePresets() { if !isWide { element(AccessibilityID.Presets.done).tap() } }
    func openLegend() { if !isWide { element(AccessibilityID.Preview.legend).tap() } }

    /// The selected presets and how many settings are changed.
    var presetSummary: String {
        guard isWide else { return element(AccessibilityID.Plate.presets).label }
        let changes = element(AccessibilityID.Plate.changes)
        return [AccessibilityID.Presets.printer, AccessibilityID.Presets.filament(0), AccessibilityID.Presets.process]
            .map { element($0).label }.joined(separator: " ") + (changes.exists ? " \(changes.label)" : "")
    }

    /// Waits until there are so many models, for copies with the same name.
    func assertModelCount(_ count: Int, _ name: String, all: Int? = nil, file: StaticString = #filePath, line: UInt = #line) {
        let reached = isWide
            ? XCTNSPredicateExpectation(predicate: NSPredicate(format: "count == %d", count), object: app.buttons.matching(identifier: AccessibilityID.Models.model(name)))
            : XCTNSPredicateExpectation(predicate: NSPredicate(format: "label BEGINSWITH %@", "\(all ?? count) "), object: element(AccessibilityID.Plate.models))
        XCTAssertEqual(XCTWaiter().wait(for: [reached], timeout: 20), .completed, "not \(count) models", file: file, line: line)
    }

    /// Waits until the models are on the plate.
    func assertModels(_ names: [String], timeout: TimeInterval = 10, file: StaticString = #filePath, line: UInt = #line) {
        guard isWide else {
            assertVisible(AccessibilityID.Plate.models, timeout: timeout, file: file, line: line)
            XCTAssertEqual(element(AccessibilityID.Plate.models).label, names.count == 1 ? "1 model" : "\(names.count) models", file: file, line: line)
            return
        }
        for name in names { assertVisible(AccessibilityID.Models.model(name), timeout: timeout, file: file, line: line) }
    }

    /// The system's back button. An iPad shows several bars at once.
    func goBack() {
        if isPad { app.navigationBars.buttons["BackButton"].firstMatch.tap() } else { app.navigationBars.buttons.element(boundBy: 0).tap() }
    }

    /// The list is beside an open page in a wide window.
    func closePage() { if !isWide { goBack() } }

    /// A point of the plate without a model, in parts of the 3D view.
    var besideTheModels: CGVector { isWide ? CGVector(dx: 0.05, dy: 0.3) : CGVector(dx: 0.05, dy: 0.05) }

    func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    /// A tab by its title. SwiftUI drops the identifiers of tabs when the app changes the tab itself.
    func tab(_ title: String) -> XCUIElement {
        // The tabs at the top of a wide window are no tab bar for XCUITest.
        isWide ? app.buttons.matching(NSPredicate(format: "label == %@", title)).firstMatch : app.tabBars.buttons[title]
    }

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
        let tabBar = app.tabBars.firstMatch.exists ? app.tabBars.firstMatch.frame : .zero, navigationBars = app.navigationBars.allElementsBoundByIndex.map(\.frame)
        let lower = app.frame.height * 0.4, keyboard = app.keyboards.firstMatch.exists ? app.keyboards.firstMatch.frame : .null
        let lists = isPad ? app.collectionViews.allElementsBoundByIndex.map(\.frame) : []
        func check(_ types: XCUIAccessibilityAuditType) throws {
            try app.performAccessibilityAudit(for: types) { issue in
                let element = issue.element
                let identifier = element?.identifier ?? "", frame = element?.frame ?? .zero
                // Content scrolls below the translucent tab bar; text there is meant to be covered.
                if !tabBar.isEmpty, frame.maxY > tabBar.minY, element?.elementType != .tab { return true }
                // The system's search field and keyboard are not ours to fix.
                if element?.elementType == .searchField { return true }
                if !keyboard.isNull, frame.minY >= keyboard.minY - 60 { return true }
                // Text without an element, now and then, and never the same: the glass of the keyboard and of an iPad's tabs
                // shows blurred what is below it.
                if issue.auditType == .elementDetection, element == nil, self.isPad || !keyboard.isNull { return true }
                if issue.auditType == .textClipped, element == nil || unclipped.contains(element?.label ?? "") { return true }
                // The system draws and scales the buttons of bars itself. Holding one shows it large.
                let isInBar = navigationBars.contains { $0.contains(frame) }
                if isInBar && [.contrast, .dynamicType].contains(issue.auditType) { return true }
                // A list on an iPad fades where it scrolls below such a bar.
                if self.isPad, issue.auditType == .contrast, navigationBars.contains(where: { $0.minX <= frame.minX && frame.maxX <= $0.maxX && frame.minY < $0.maxY }) { return true }
                // Black letters on white beside the picture of an iPad.
                if self.isPad, issue.auditType == .contrast, ["X", "Y", "Z"].contains(element?.label ?? "") { return true }
                // The lower edge of a sheet on an iPad cuts a row in two, and the next ones are outside.
                if issue.auditType == .contrast, lists.contains(where: { $0.minX <= frame.minX && frame.maxX <= $0.maxX && $0.minY < frame.minY && frame.minY < $0.maxY + 60 && frame.maxY > $0.maxY - 24 }) { return true }
                // Controls that cannot be used are pale on purpose.
                if issue.auditType == .contrast && element?.isEnabled == false { return true }
                if issue.auditType == .dynamicType {
                    // The tabs at the top of an iPad have no element. The system scales them, a little.
                    if self.isPad, element == nil { return true }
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
        let screenshot = XCUIScreen.main.screenshot(), image = screenshot.image
        XCTAssertEqual(brightness(of: image) < 0.5, dark, "\(name) has the wrong appearance", file: file, line: line)
        // Files of a turned iPad would lie on their side.
        let attachment = image.imageOrientation == .up ? XCTAttachment(screenshot: screenshot)
            : XCTAttachment(image: UIGraphicsImageRenderer(size: image.size).image { _ in image.draw(at: .zero) })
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
