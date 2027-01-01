import XCTest

final class EngineCheckUITests: AppUITestCase {
    /// Slices the sample cube with the engine of this build: the real core when it is linked, otherwise the mock.
    func testSlicesTheSampleCube() {
        launch(screen: "plate", realEngine: true)
        element(AccessibilityID.EngineCheck.open).tap()

        let sample = element(AccessibilityID.EngineCheck.sample)
        XCTAssertTrue(sample.waitForExistence(timeout: 10))
        // The first launch installs the printer's presets.
        XCTAssertTrue(sample.wait(for: \.isEnabled, toEqual: true, timeout: 30))
        sample.tap()

        let slice = element(AccessibilityID.EngineCheck.slice)
        XCTAssertTrue(slice.wait(for: \.isEnabled, toEqual: true, timeout: 10))
        slice.tap()

        assertVisible(AccessibilityID.EngineCheck.layers, timeout: 30)
        XCTAssertTrue(element(AccessibilityID.EngineCheck.layers).label.contains("100"))
        capture("engine-check-light")
    }
}
