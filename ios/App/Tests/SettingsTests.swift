import SwiftUI
import Testing
@testable import SlicerApp

@MainActor
struct SettingsTests {
    private let catalog: SettingsCatalog

    init() throws {
        catalog = try SettingsCatalog.bundled.get()
    }

    private func option(_ key: String) throws -> OptionDefinition {
        try #require(catalog.definitions[key])
    }

    @Test func everyOptionOnAPageHasADefinition() {
        let keys = catalog.sections.flatMap(\.pages).flatMap(\.groups).flatMap(\.lines).flatMap(\.options).map(\.key)
        #expect(keys.count > 600)
        #expect(keys.filter { catalog.definitions[$0] == nil } == [])
        #expect(catalog.sections.map(\.kind) == [.process, .filament, .printer])
    }

    @Test func developerModeShowsEverySetting() {
        for page in catalog.sections.flatMap(\.pages) {
            let all = page.groups.flatMap(\.lines).flatMap(\.options).count
            let shown = page.groups.compactMap { $0.filtered(.develop, catalog.definitions) }.flatMap(\.lines).flatMap(\.options).count
            #expect(all == shown, "\(page.id)")
        }
    }

    /// Lays out every page in a window, in developer mode, and compares the sections on screen with the data.
    @Test func everyPageCanBeShown() throws {
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        for page in catalog.sections.flatMap(\.pages) {
            window.rootViewController = UIHostingController(rootView: NavigationStack {
                SettingsPageScreen(page: page, definitions: catalog.definitions, draft: SettingsDraft(), mode: .constant(.develop))
            })
            window.layoutIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
            let list = try #require(window.firstSubview(UICollectionView.self), "\(page.id)")
            #expect(list.numberOfSections == page.groups.count, "\(page.id)")
            #expect(!list.visibleCells.isEmpty, "\(page.id)")
        }
    }

    @Test func modesAddSettings() throws {
        let quality = try #require(catalog.page(id: "process.quality"))
        let counts = SettingsMode.allCases.map { mode in
            quality.groups.compactMap { $0.filtered(mode, catalog.definitions) }.flatMap(\.lines).count
        }
        #expect(counts == counts.sorted() && counts[0] > 0 && counts[0] < counts[2])
    }

    @Test func valuesAreChecked() throws {
        let height = try option("layer_height")
        #expect(height.problem(with: "0.2") == nil)
        #expect(height.problem(with: "abc") != nil)
        #expect(height.problem(with: "-1") != nil)
        let width = try option("line_width")
        #expect(width.problem(with: "105%") == nil && width.problem(with: "0.42") == nil && width.problem(with: "%") != nil)
        let speeds = try option("machine_max_speed_x")
        #expect(speeds.problem(with: "500,200") == nil && speeds.problem(with: "500,fast") != nil)
    }

    @Test func aDecimalCommaIsAccepted() throws {
        let height = try option("layer_height"), speeds = try option("machine_max_speed_x")
        #expect(height.normalized("0,3") == "0.3")
        #expect(speeds.normalized("500,200") == "500,200")
        #expect(try option("filament_type").normalized("a,b") == "a,b")
    }

    @Test func draftKnowsWhatChanged() throws {
        let draft = SettingsDraft(), height = try option("layer_height")
        #expect(draft.value(height) == "0.2" && !draft.isChanged(height))
        draft.set("0.3", for: height)
        #expect(draft.value(height) == "0.3" && draft.isChanged(height))
        draft.set("0.2", for: height)
        #expect(!draft.isChanged(height))
    }
}

private extension UIView {
    func firstSubview<T: UIView>(_ type: T.Type) -> T? {
        for view in subviews {
            if let match = view as? T ?? view.firstSubview(type) { return match }
        }
        return nil
    }
}
