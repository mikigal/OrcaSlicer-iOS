import Foundation
import simd

/// What MockEngine's objects consist of, and the settings and filaments of their own. Follows the rules of sc_project_setting_set() and
/// sc_project_filament_set().
struct MockPart: Sendable {
    var id: PartID
    var name: String
    var type: ModelPart.PartType
    /// In the coordinates of the object.
    var positions: [SIMD3<Double>]
    var indices: [UInt32]
    /// From the part's own coordinates to those of the object.
    var matrix = matrix_identity_double4x4
    /// The point of its file that is the origin of its own coordinates. Nil for a part that does not know its file.
    var origin: SIMD3<Double>?
    var own = MockOwnSettings()
    /// What is painted on it, by its own triangles, as long as it is not printed.
    var hiddenPaint: MockPaint = [:]
    /// Of a text or a drawing.
    var emboss: MockEmboss?

    var hasSettings: Bool { type == .part || type == .modifier }
}

struct MockOwnSettings: Codable, Sendable, Equatable {
    /// A slot, or nil to take that of the object. An object always has one.
    var filament: Int?
    var changes: [String: SettingValue] = [:]

    /// The settings that name a filament, by its number from 1. 0 is none.
    static let filamentKeys = ["support_filament", "support_interface_filament", "outer_wall_filament_id", "inner_wall_filament_id",
                               "sparse_infill_filament_id", "internal_solid_filament_id", "top_surface_filament_id", "bottom_surface_filament_id"]

    /// After a slot was removed.
    mutating func forgetFilament(_ slot: Int) {
        if let own = filament { filament = own == slot ? 0 : own > slot ? own - 1 : own }
        for key in Self.filamentKeys {
            guard case .text(let text)? = changes[key], let number = Int(text), number > slot else { continue }
            changes[key] = number == slot + 1 ? nil : .text(String(number - 1))
        }
    }
}

extension MockObject {
    /// What can have settings.
    func scope(of part: PartID?) -> MockScope {
        part == nil ? .object : layerRanges.contains { $0.id == part } ? .layers : .part
    }

    /// Of a part or a range of layers. Nil stands for the object itself.
    func own(_ part: PartID?) throws(EngineError) -> MockOwnSettings {
        guard let part else { return own }
        if let range = layerRanges.first(where: { $0.id == part }) { return range.own }
        return parts[try index(of: part)].own
    }

    mutating func change(_ part: PartID?, _ change: (inout MockOwnSettings) -> Void) throws(EngineError) {
        guard let part else { return change(&own) }
        if let range = layerRanges.firstIndex(where: { $0.id == part }) { return change(&layerRanges[range].own) }
        change(&parts[try index(of: part)].own)
    }

    private func index(of part: PartID) throws(EngineError) -> Int {
        guard let index = parts.firstIndex(where: { $0.id == part }) else {
            throw EngineError(.invalidArgument, "\"\(name)\" has no part with the ID \(part).")
        }
        guard parts[index].hasSettings else {
            throw EngineError(.invalidArgument, "Only parts and modifiers have settings and a filament.")
        }
        return index
    }

    mutating func selectFilament(_ slot: Int?, for part: PartID?) throws(EngineError) {
        if scope(of: part) == .layers { return try change(part) { $0.filament = slot } }
        if let part {
            let index = try index(of: part)
            guard parts.count == 1 else {
                parts[index].own.filament = slot
                return
            }
            if let slot { own.filament = slot } // the only part has that of its object
            return
        }
        guard let slot else { throw EngineError(.invalidArgument, "An object always has a filament.") }
        own.filament = slot
        for index in parts.indices where parts[index].type == .part { parts[index].own.filament = nil }
    }

    mutating func forgetFilament(_ slot: Int) {
        own.forgetFilament(slot)
        for index in parts.indices { parts[index].own.forgetFilament(slot) }
        for index in layerRanges.indices {
            let old = layerRanges[index].own.filament
            layerRanges[index].own.forgetFilament(slot)
            if old == slot { layerRanges[index].own.filament = nil }
        }
        // The value is the slot + 1.
        painted[.filaments] = painted[.filaments]?.filter { $0.value != slot + 1 }.mapValues { $0 > slot + 1 ? $0 - 1 : $0 }
        if painted[.filaments]?.isEmpty == true { painted[.filaments] = nil }
    }

    /// Takes over what the file says. Returns warnings in the form of the contract.
    mutating func takeOver(_ content: FileContent, filaments: Int, newID: () -> UInt64) -> [[String: Any]] {
        guard let source, source.parts.count == parts.count else { return [] }
        if content.contains(.painting), !source.painted.isEmpty { painted = source.painted }
        if content.contains(.places) { place(ObjectPlacement(position: source.position)) }
        if content.contains(.settings), source.hasSettings {
            own = source.own
            layerRanges = source.layerRanges.map { range in
                range.with(id: layerRanges.first { $0.limits == range.limits }?.id ?? newID())
            }
            for index in parts.indices { parts[index].own = source.parts[index].own }
        }
        let used = ([own] + parts.map(\.own) + layerRanges.map(\.own)).compactMap(\.filament), painted = painted[.filaments]?.values.max() ?? 0
        let last = max(used.max() ?? 0, painted - 1)
        guard last >= filaments else { return [] }
        self = fitting(filaments)
        return [["text": "\"\(name)\" uses filament \(last + 1) of its file, which is missing here.", "setting": NSNull()]]
    }

    /// Without the filaments that are missing.
    func fitting(_ filaments: Int) -> MockObject {
        func fits(_ own: MockOwnSettings) -> Bool { own.filament ?? 0 < filaments }
        var object = self
        if !fits(own) { object.own.filament = 0 }
        for index in parts.indices where !fits(parts[index].own) { object.parts[index].own.filament = nil }
        for index in layerRanges.indices where !fits(layerRanges[index].own) { object.layerRanges[index].own.filament = nil }
        object.painted[.filaments] = painted[.filaments]?.filter { $0.value <= filaments }
        if object.painted[.filaments]?.isEmpty == true { object.painted[.filaments] = nil }
        return object
    }

    /// What `sc_project_objects_json` says about parts and settings.
    var description: [String: Any] {
        ["filament": own.filament ?? 0, "changed": own.changes.keys.sorted(),
         "parts": parts.map { part in
             let shown = part.hasSettings ? part.own : MockOwnSettings()
             return ["id": part.id, "name": part.name, "type": part.type.rawValue, "triangles": part.indices.count / 3,
                     "filament": shown.filament ?? NSNull(), "changed": shown.changes.keys.sorted(),
                     "emboss": part.emboss.map { $0.text == nil ? "drawing" : "text" } ?? NSNull()].merging(describePlace(of: part)) { $1 } as [String: Any]
         },
         "layerRanges": layerRanges.map {
             ["id": $0.id, "from": $0.from, "to": $0.to, "filament": $0.own.filament ?? NSNull(), "changed": $0.own.changes.keys.sorted()] as [String: Any]
         },
         "painted": painted.named.keys.sorted(),
         "file": source.map { ($0.hasSettings ? ["settings"] : []) + ($0.painted.isEmpty ? [] : ["painting"]) + ["places"] } ?? []]
    }
}

extension MockSettings {
    /// The settings of an object, part or range over those below it: the process's, or its object's.
    func own(_ own: MockOwnSettings, over below: [String: SettingValue], of scope: MockScope, variants: [PresetSettings.Variant]) -> ObjectSettings {
        let keys = objectKeys.keys(of: scope)
        let values = below.filter { keys.contains($0.key) }
        return ObjectSettings(values: values.merging(own.changes) { below, own in
            guard case .list(let items) = own else { return own }
            return .list(zip(items, below.texts).map { $0 == "nil" ? $1 : $0 })
        }, changed: values.filter { own.changes[$0.key] != nil }, variants: variants)
    }

    /// The value to store, or nil when the setting follows what is below it.
    func ownValue(_ key: String, _ value: SettingValue, of scope: MockScope, now: SettingValue?) throws(EngineError) -> SettingValue? {
        try checkOwn(key, of: scope)
        let new = try read(key, value, .process, count: now?.texts.count ?? 0, allowsNil: true)
        return new.texts.allSatisfy { $0 == "nil" } && new != .text("nil") ? nil : new
    }

    func checkOwn(_ key: String, of scope: MockScope) throws(EngineError) {
        guard objectKeys.keys(of: scope).contains(key) else {
            throw EngineError(.invalidArgument, "\(scope.rawValue) have no setting \(key).", settingKey: key)
        }
    }
}

/// What can have settings of its own.
enum MockScope: String { case object = "Objects", part = "Parts", layers = "Ranges of layers" }

extension MockRecording.ObjectKeys {
    func keys(of scope: MockScope) -> Set<String> {
        switch scope {
        case .object: object
        case .part: part
        case .layers: part.union([MockLayerRange.height])
        }
    }
}

/// What a MockProjectFile says about an object.
struct MockFileObject: Sendable {
    let own: MockOwnSettings
    let parts: [(type: ModelPart.PartType, own: MockOwnSettings)]
    let layerRanges: [MockLayerRange]
    let painted: MockPaint
    /// On this plate.
    let position: SIMD3<Double>

    var hasSettings: Bool {
        !layerRanges.isEmpty || ([own] + parts.map(\.own)).contains { !$0.changes.isEmpty || $0.filament ?? 0 != 0 }
    }
}

struct MockLayerRange: Codable, Sendable {
    /// The setting that each range has.
    static let height = "layer_height"

    private enum CodingKeys: CodingKey { case from, to, own }

    /// Not in a file.
    var id: PartID = 0
    var from: Double
    var to: Double
    var own: MockOwnSettings

    var limits: SIMD2<Double> { [from, to] }

    func with(id: PartID) -> MockLayerRange {
        var range = self
        range.id = id
        return range
    }
}
