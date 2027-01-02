import SlicerEngine
import SwiftUI
import Testing
@testable import SlicerApp

@MainActor
struct SettingsTests {
    private let layout: SettingsLayout
    private let model: SettingsModel

    init() async throws {
        layout = try SettingsLayout.bundled.get()
        model = SettingsModel(engine: try MockEngine(behavior: .instant))
        try await model.load()
    }

    private func definition(_ key: String) throws -> SettingDefinition {
        try #require(model.definitions[key])
    }

    private func value(_ key: String, _ kind: PresetKind = .process) throws -> [String] {
        model.items(try definition(key), in: kind)
    }

    // MARK: Layout

    /// The coverage test of PLAN.md: an upgrade must not bring a setting that has no place on a page.
    @Test func everySettingOfTheEngineHasAPlace() {
        for section in layout.presets {
            let placed = Set(section.pages.flatMap(\.groups).flatMap(\.lines).flatMap(\.options).map(\.key))
            let known = Set(model.definitions.values.filter { $0.presets.contains(section.preset) }.map(\.key))
            #expect(known.subtracting(placed) == [], "\(section.title): not on a page")
            #expect(placed.subtracting(known) == [], "\(section.title): unknown to the engine")
        }
        #expect(model.definitions.count > 700)
    }

    @Test func modesAddSettingsUpToAllOfThem() throws {
        for page in layout.presets.flatMap(\.pages) {
            let counts = SettingDefinition.Mode.allCases.map { mode in
                page.groups.compactMap { $0.filtered(mode, model.definitions) }.flatMap(\.lines).flatMap(\.options).count
            }
            #expect(counts == counts.sorted(), "\(page.id)")
            #expect(counts.last == page.groups.flatMap(\.lines).flatMap(\.options).count, "\(page.id)")
        }
    }

    /// Lays out every page in a window, in developer mode, and compares the sections on screen with the data.
    @Test func everyPageCanBeShown() async throws {
        // On a busy Mac the test can be faster than the app.
        for _ in 0..<1000 where UIApplication.shared.connectedScenes.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        try showEveryPage()
    }

    /// Without a pause in which another test could open a window of its own and take the keyboard.
    private func showEveryPage() throws {
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        for section in layout.presets {
            for page in section.pages {
                window.rootViewController = UIHostingController(rootView: NavigationStack {
                    SettingsPageScreen(page: page, kind: section.preset, model: model, mode: .constant(.develop))
                })
                window.layoutIfNeeded()
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
                let list = try #require(window.firstSubview(UICollectionView.self), "\(page.id)")
                let content = SettingsPageScreen.content(page, section.preset, model, .develop)
                #expect(list.numberOfSections == content.groups.count + (content.hidden > 0 ? 1 : 0), "\(page.id)")
                #expect(!list.visibleCells.isEmpty, "\(page.id)")
            }
        }
    }

    // MARK: Rules

    @Test func rulesGreyOutAndHideSettings() async throws {
        func change(_ key: String, _ value: String) async { await model.change(model.field(key, in: .process), to: value) }
        await change("enable_support", "0")
        let type = try #require(model.rule("support_type", in: .process))
        #expect(!type.isEnabled && type.isVisible && type.reason != nil)
        await change("enable_support", "1")
        #expect(model.rule("support_type", in: .process)?.isEnabled != false)
        // Fewer choices for each kind of support, with their names.
        await change("support_type", "normal(auto)")
        let style = try #require(model.definitions["support_style"])
        let choices = style.choices(model.rule("support_style", in: .process))
        #expect(choices.map(\.value) == ["default", "grid", "snug"] && choices.allSatisfy { !$0.label.isEmpty })
        #expect(style.choices(nil).count == style.values.count)

        await change("ironing_type", "no ironing")
        #expect(model.hidden(in: .process).contains("ironing_flow"))
        let page = try #require(layout.presets.flatMap(\.pages).first { $0.groups.flatMap(\.lines).flatMap(\.options).contains { $0.key == "ironing_flow" } })
        func shown() -> (keys: Set<String>, hidden: Int) {
            let content = SettingsPageScreen.content(page, .process, model, .develop)
            return (Set(content.groups.flatMap(\.lines).flatMap(\.options).map(\.key)), content.hidden)
        }
        let off = shown()
        #expect(!off.keys.contains("ironing_flow") && off.hidden > 0)
        await change("ironing_type", "top")
        #expect(shown().keys.contains("ironing_flow") && shown().hidden < off.hidden)
    }

    // MARK: Search

    @Test func searchFindsSettings() throws {
        let search = SettingsSearch(layout: layout, definitions: model.definitions)
        func keys(_ query: String) -> [String] { search.groups(for: query).flatMap(\.hits).map(\.id) }
        #expect(keys("Layer height").first == "layer_height")
        #expect(keys("LAYER  heíght").first == "layer_height")
        #expect(keys("height layer").contains("layer_height"))
        #expect(keys("outer_wall_speed") == ["outer_wall_speed"])
        // By its group, and by the name of its line.
        #expect(keys("seam").contains("seam_position"))
        #expect(keys("nozzle other layers").contains("nozzle_temperature"))
        #expect(keys("no such thing").isEmpty && keys("  ").isEmpty)
        let first = try #require(search.groups(for: "Layer height").first)
        #expect(first.path == "Process, Quality, Layer height" && first.kind == .process)
    }

    /// Every setting is found by its own name, also those that need a higher mode.
    @Test func everySettingCanBeFound() {
        let search = SettingsSearch(layout: layout, definitions: model.definitions)
        let missing = model.definitions.keys.filter { key in !search.groups(for: key).contains { $0.hits.contains { $0.id == key } } }
        #expect(missing == [])
    }

    // MARK: Changes

    @Test func aChangeReachesTheEngineAndCanBeReset() async throws {
        let height = try definition("layer_height")
        // The comma is what many keyboards offer.
        await model.change(.init(kind: .process, key: "layer_height", index: 0), to: "0,3")
        #expect(try value("layer_height") == ["0.3"])
        #expect(model.isChanged(height, in: .process))
        #expect(model.original(height, in: .process) == ["0.2"])
        await model.reset(height, in: .process)
        #expect(try value("layer_height") == ["0.2"])
        #expect(!model.isChanged(height, in: .process))
    }

    @Test func aRefusedValueIsExplainedAndNotUsed() async throws {
        let field = SettingsModel.Field(kind: .process, key: "layer_height", index: 0)
        await model.change(field, to: "thick")
        let refusal = try #require(model.refusals[field])
        #expect(refusal.text == "thick" && !refusal.message.isEmpty)
        #expect(try value("layer_height") == ["0.2"])
        await model.change(field, to: "0.24")
        #expect(model.refusals.isEmpty)
        #expect(try value("layer_height") == ["0.24"])
    }

    @Test func quickChangesOfOneListDoNotOverwriteEachOther() async throws {
        #expect(try value("outer_wall_speed").count == 2)
        async let first: Void = model.change(.init(kind: .process, key: "outer_wall_speed", index: 0), to: "111")
        async let second: Void = model.change(.init(kind: .process, key: "outer_wall_speed", index: 1), to: "122")
        _ = await (first, second)
        #expect(try value("outer_wall_speed") == ["111", "122"])
        #expect(model.itemName(try definition("outer_wall_speed"), in: .process, index: 1) == "High Flow")
        await model.reset(nil, in: .process)
        #expect(model.presets[.process]?.changed.isEmpty == true)
    }

    /// An editor that is still open for the old preset must not write into the new one.
    @Test func aLateChangeForAnotherPresetIsDropped() async throws {
        let engine = try MockEngine(behavior: .instant), model = SettingsModel(engine: engine)
        try await model.load()
        let field = model.field("machine_start_gcode", in: .printer)
        try await engine.selectPreset(.printer, slot: 0, name: "Bambu Lab A1 mini 0.4 nozzle")
        try await model.load()
        let before = model.value(model.field("machine_start_gcode", in: .printer))
        await model.change(field, to: "G28 ; for the other printer")
        #expect(model.value(model.field("machine_start_gcode", in: .printer)) == before)
        #expect(model.presets[.printer]?.changed.isEmpty == true)
    }

    @Test func gcodeKeepsPlainQuotes() async throws {
        let field = model.field("machine_start_gcode", in: .printer)
        await model.change(field, to: "{if filament_type[0]==\u{201C}PLA\u{201D}}\nM117 it\u{2019}s on \u{2014} go")
        #expect(model.value(field) == "{if filament_type[0]==\"PLA\"}\nM117 it's on -- go")
        #expect(try definition("printer_notes").normalized("\u{201E}Uwaga\u{201D}") == "\u{201E}Uwaga\u{201D}")
        await model.reset(nil, in: .printer)
    }

    @Test func aValueThatIsGoneIsNotRead() throws {
        #expect(model.value(.init(kind: .process, key: "outer_wall_speed", index: 7)) == nil)
    }

    @Test func everyFilamentSlotHasItsSettings() async throws {
        let engine = try MockEngine(behavior: .instant), model = SettingsModel(engine: engine)
        try await engine.selectPreset(.filament, slot: 1, name: "Bambu PETG HF @BBL X1C")
        try await engine.selectPreset(.filament, slot: 2, name: "Bambu PLA Basic @BBL X1C")
        try await model.load()
        #expect(model.filaments.map(\.preset) == ["Bambu PLA Basic @BBL X1C", "Bambu PETG HF @BBL X1C", "Bambu PLA Basic @BBL X1C"])
        model.showFilament(1)
        await model.change(model.field("filament_cost", in: .filament), to: "33")
        #expect(model.filaments.map(\.changed.count) == [0, 1, 0])
        #expect(model.changeCount == 1 && model.losesChanges(.filament, slot: 1))
        // Both PLA slots share a change, so it is not lost when one of them goes.
        model.showFilament(0)
        await model.change(model.field("filament_cost", in: .filament), to: "22")
        #expect(model.filaments.map(\.changed.count) == [1, 1, 1] && model.changeCount == 2)
        #expect(!model.losesChanges(.filament, slot: 0) && !model.losesChanges(.printer, slot: 0) && !model.losesChanges(.process, slot: 0))
    }

    @Test func aFilamentShowsWhatItInherits() throws {
        let field = SettingsModel.Field(kind: .filament, key: "filament_retraction_length", index: 0)
        #expect(model.inherited(field) == (try value("retraction_length", .printer)).first)
        #expect(model.inherited(.init(kind: .process, key: "layer_height", index: 0)) == nil)
    }

    @Test func namesLoseOnlyWhatTheyShare() {
        #expect(SettingsModel.distinctNames(["Direct Drive Standard", "Direct Drive High Flow"]) == ["Standard", "High Flow"])
        #expect(SettingsModel.distinctNames(["Direct Drive Standard", "Bowden Standard"]) == ["Direct Drive Standard", "Bowden Standard"])
        #expect(SettingsModel.distinctNames(["Same", "Same"]) == ["Same", "Same"])
        #expect(SettingsModel.distinctNames(["Only One"]) == ["Only One"])
    }

    @Test func valuesReadWell() throws {
        #expect(try definition("layer_height").display("0.2") == "0.2 mm")
        #expect(try definition("sparse_infill_density").display("15%") == "15%")
        #expect(try definition("enable_support").display("1") == "On")
        #expect(try definition("seam_position").display("aligned_back") == "Aligned back")
    }
}

@MainActor
struct EngineSessionTests {
    @Test func startsOnceAndSelectsAPrinter() async throws {
        var made = 0
        let session = EngineSession(make: { made += 1; return try MockEngine(behavior: .instant) })
        async let first: Void = session.start()
        async let second: Void = session.start()
        _ = await (first, second)
        #expect(made == 1)
        #expect(session.workspace?.selection.printer == "Bambu Lab X1 Carbon 0.4 nozzle")
    }

    @Test func aFailureIsShownAndCanBeRetried() async {
        var works = false
        let session = EngineSession(make: {
            guard works else { throw EngineError(.fileError, "No resources") }
            return try MockEngine(behavior: .instant)
        })
        await session.start()
        guard case .failed("No resources") = session.state else { Issue.record("\(session.state)"); return }
        works = true
        await session.start()
        #expect(session.workspace != nil)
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

@MainActor
struct ComparePresetsTests {
    @Test func presetsAreComparedByTheirPages() async throws {
        let w = try await Workspace(engine: try MockEngine(behavior: .instant), store: nil, firstRun: false)
        let names = (w.presets[.process] ?? []).filter(\.compatible).map(\.name)
        let a = try await w.storedSettings(.process, names[0]), b = try await w.storedSettings(.process, names[1]), definitions = w.settings.definitions
        #expect(ComparePresets.pages(a, a, .process, definitions).isEmpty)
        let pages = ComparePresets.pages(a, b, .process, definitions), all = pages.flatMap(\.differences)
        #expect(!all.isEmpty && Set(all.map(\.id)).count == all.count)
        for difference in all { #expect(difference.values[0] != difference.values[1], "\(difference.id)") }
        let expected = a.values.keys.filter { a.values[$0]?.texts != b.values[$0]?.texts && definitions[$0] != nil }
        #expect(Set(all.map(\.id)).isSuperset(of: expected))
    }

    @Test func aValueForEveryNozzleIsSaidOnce() async throws {
        let w = try await Workspace(engine: try MockEngine(behavior: .instant), store: nil, firstRun: false)
        let speed = try #require(w.settings.definitions["outer_wall_speed"]), code = try #require(w.settings.definitions["machine_end_gcode"])
        #expect(ComparePresets.text(["200", "200"], speed) == speed.display("200"))
        #expect(ComparePresets.text(["200", "350"], speed) == speed.display("200") + ", " + speed.display("350"))
        #expect(ComparePresets.text([""], code) == "Empty")
    }
}
