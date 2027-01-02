import Foundation

/// What a slice of MockEngine does at its layers. Follows the rules of sc_project_layer_actions_json().
struct MockLayerActions {
    /// Without what cannot happen. Ranges of layers and heights are those of `MockToolpaths`, whose layers start at 0.
    private(set) var byLayer: [Int: [LayerAction]] = [:]
    private(set) var warnings: [[String: Any]] = []

    init(_ actions: [LayerAction], boxes: [MockToolpaths.Box], layerHeight: Float, process: [String: SettingValue], printer: [String: SettingValue]) {
        var left = actions
        func isOn(_ key: PlateSetting, _ value: String) -> Bool { process[key.rawValue] == .text(value) }
        func takeOut(_ reason: String, setting: String? = nil, where unwanted: (LayerAction) -> Bool) {
            warn(reason, left.filter(unwanted), setting: setting)
            left.removeAll(where: unwanted)
        }
        if isOn(.printSequence, "by object") {
            takeOut("The plate is printed object by object, so this does not happen:", setting: PlateSetting.printSequence.rawValue) { _ in true }
        }
        if isOn(.spiralMode, "1") {
            takeOut("A spiral vase is printed with one filament, so this does not happen:", setting: PlateSetting.spiralMode.rawValue) { $0.type == .filament }
        }
        if Set(boxes.map(\.filament)).count > 1 {
            takeOut("The objects are printed with several filaments, so this does not happen:") { $0.type == .filament }
        }
        for (type, key) in [(LayerAction.ActionType.pause, "machine_pause_gcode"), (.template, "template_custom_gcode")] where printer[key]?.texts.allSatisfy(\.isEmpty) ?? true {
            warn("This printer has no G-code for it, so nothing happens here:", left.filter { $0.type == type }, setting: key)
        }

        let height = Double(layerHeight), count = MockToolpaths.layerCount(of: boxes, height: layerHeight)
        takeOut("There is no layer at this height, so this does not happen:") { $0.height > Double(count) * height + 1e-4 || $0.height <= 0.5 * height }
        for action in left {
            let layer = min(count, max(1, Int((action.height / height).rounded(.toNearestOrAwayFromZero)))) - 1
            if action.type != .filament, let other = byLayer[layer]?.firstIndex(where: { $0.type != .filament }) {
                warn("Only one thing can happen at a layer, so this does not:", [byLayer[layer]!.remove(at: other)], setting: nil)
            }
            byLayer[layer, default: []].append(action)
        }
    }

    private mutating func warn(_ reason: String, _ actions: [LayerAction], setting: String?) {
        guard !actions.isEmpty else { return }
        warnings.append(["text": "\(reason) \(actions.map(Self.describe).joined(separator: ", ")).", "setting": setting ?? NSNull(), "blocking": false])
    }

    static func describe(_ action: LayerAction) -> String {
        let name = switch action.type {
        case .pause: "pause"
        case .filament: "change to filament \((action.filament ?? 0) + 1)"
        case .gcode: "G-code"
        case .template: "template G-code"
        case .other: "something unknown"
        }
        return "\(name) at \(action.height.formatted(.number.locale(Locale(identifier: "en_US_POSIX")).grouping(.never))) mm"
    }
}
