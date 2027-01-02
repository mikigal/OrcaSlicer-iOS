import Testing
@testable import SlicerEngine

/// What the contract promises about the rules for settings, for MockEngine and the real core. Needs an engine with the X1 Carbon and
/// its usual presets selected, without changes. MockEngine has only a few of the rules. All are tested in ios/Core/tests.
func checkSettingRuleRules(_ engine: any SlicerEngine) async throws {
    func rule(_ key: String, _ kind: PresetKind = .process) async throws -> SettingRule? {
        try await engine.settingRules(kind, slot: 0).first { $0.key == key }
    }
    func set(_ key: String, _ value: String) async throws { try await engine.changeSetting(key, to: .text(value), in: .process, slot: 0) }

    try await set("ironing_type", "no ironing")
    let ironing = try #require(try await rule("ironing_flow"))
    #expect(!ironing.isVisible && ironing.reason == "Enable ironing to use this setting.")
    try await set("ironing_type", "top")
    #expect(try await rule("ironing_flow") == nil)

    try await set("enable_support", "0")
    let support = try #require(try await rule("support_type"))
    #expect(!support.isEnabled && support.isVisible && support.reason == "Enable support or add raft layers to edit this setting.")
    try await set("enable_support", "1")
    try await set("support_type", "normal(auto)")
    let style = try #require(try await rule("support_style"))
    #expect(style.isEnabled && style.isVisible && style.reason == nil)
    #expect(style.values == ["default", "grid", "snug"] && style.valueLabels?.count == 3)
    try await set("support_type", "tree(auto)")
    #expect(try await rule("support_style")?.values == ["default", "tree_slim", "tree_strong", "tree_hybrid", "organic"])

    try await set("brim_type", "brim_ears")
    #expect(try await rule("brim_width")?.label == "Brim ear radius")
    try await set("brim_type", "outer_only")
    #expect(try await rule("brim_width")?.label == nil)

    let count = try await engine.settings(.filament, slot: 0).values["enable_pressure_advance"]!.texts.count
    try await engine.changeSetting("enable_pressure_advance", to: .list(Array(repeating: "0", count: count)), in: .filament, slot: 0)
    #expect(try await rule("pressure_advance", .filament)?.isEnabled == false)

    // Rules are only about settings and choices that exist, and there is one for each setting or value.
    let definitions = Dictionary(uniqueKeysWithValues: try await engine.settingDefinitions().map { ($0.key, $0) })
    for kind in PresetKind.allCases {
        let before = try await engine.settings(kind, slot: 0), rules = try await engine.settingRules(kind, slot: 0)
        #expect(Set(rules.map { "\($0.key) \($0.index ?? -1)" }).count == rules.count)
        for rule in rules {
            let definition = try #require(definitions[rule.key])
            #expect(definition.presets.contains(kind) && Set(rule.values ?? []).isSubset(of: definition.values), "\(rule.key)")
            let value = try #require(before.values[rule.key])
            if let index = rule.index { #expect(value.texts.indices.contains(index), "\(rule.key)") }
        }
        #expect(try await engine.settings(kind, slot: 0) == before)
    }
    await #expect { try await engine.settingRules(.filament, slot: 7) } throws: { ($0 as? EngineError)?.kind == .invalidArgument }

    for kind in PresetKind.allCases { try await engine.resetSetting(nil, in: kind, slot: 0) }
}
