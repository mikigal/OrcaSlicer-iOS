import Foundation

/// A few of the desktop app's rules for settings, one of each kind. The real core has all of them.
enum MockSettingRules {
    /// The document of `sc_setting_rules_json`, or of `sc_project_setting_rules_json`.
    static func rules(for kind: PresetKind, _ values: [String: SettingValue], definitions: [SettingDefinition], ofObject: Bool = false) -> [[String: Any]] {
        func has(_ key: String, _ text: String) -> Bool { values[key] == .text(text) }
        var rules: [[String: Any]] = []
        func disable(_ keys: [String], if condition: Bool, _ reason: String, index: Int? = nil) {
            guard condition else { return }
            rules += keys.map { ["key": $0, "enabled": false, "visible": true, "reason": reason, "index": index].compactMapValues { $0 } }
        }
        func hide(_ keys: [String], if condition: Bool, _ reason: String) {
            guard condition else { return }
            rules += keys.map { ["key": $0, "enabled": true, "visible": false, "reason": reason] }
        }

        switch kind {
        case .process:
            if !ofObject { hide(["flush_into_objects", "print_flow_ratio"], if: true, "") }
            hide(["ironing_pattern", "ironing_flow", "ironing_spacing", "ironing_speed"], if: has("ironing_type", "no ironing"),
                 "Enable ironing to use this setting.")
            hide(["sparse_infill_pattern"], if: has("sparse_infill_density", "0%"),
                 "This setting is hidden because sparse infill density is zero.")
            disable(["support_type", "support_threshold_angle", "support_on_build_plate_only"],
                    if: has("enable_support", "0") && has("raft_layers", "0"), "Enable support or add raft layers to edit this setting.")
            if has("brim_type", "brim_ears") {
                rules.append(["key": "brim_width", "enabled": true, "visible": true, "label": "Brim ear radius"])
            }
            if case .text(let type) = values["support_type"], let style = definitions.first(where: { $0.key == "support_style" }) {
                let fitting = type.hasPrefix("tree") ? ["default", "tree_slim", "tree_strong", "tree_hybrid", "organic"] : ["default", "grid", "snug"]
                let labels = Dictionary(uniqueKeysWithValues: zip(style.values, style.valueLabels))
                // One rule for a setting, so this one also says whether it is enabled.
                let enabled = !(has("enable_support", "0") && has("raft_layers", "0"))
                let reason = enabled ? nil : "Enable support or add raft layers to edit this setting."
                rules.append(["key": "support_style", "enabled": enabled, "visible": true, "values": fitting,
                              "valueLabels": fitting.map { labels[$0] ?? $0 }, "reason": reason].compactMapValues { $0 })
            }
        case .filament:
            disable(["pressure_advance"], if: values["enable_pressure_advance"]?.texts.first == "0",
                    "Enable pressure advance to use this setting.")
        case .printer:
            break
        }
        return rules.sorted { ($0["key"] as! String) < ($1["key"] as! String) }
    }
}
