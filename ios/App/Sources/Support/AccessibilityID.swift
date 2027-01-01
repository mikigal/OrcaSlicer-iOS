// Stable accessibility identifiers. UI tests find controls by these, and the file is compiled into the UI test
// target too, so both sides use the same strings. Never reuse a retired identifier for something else.
nonisolated enum AccessibilityID {
    enum Tab {
        static let plate = "tab.plate"
        static let preview = "tab.preview"
        static let settings = "tab.settings"
    }

    enum Plate {
        static let screen = "plate.screen"
        static let emptyState = "plate.emptyState"
    }

    enum Preview {
        static let screen = "preview.screen"
        static let emptyState = "preview.emptyState"
    }

    enum Benchmark {
        static let status = "benchmark.status"
    }

    enum Settings {
        static let screen = "settings.screen"
        static let list = "settings.list"
        static let mode = "settings.mode"
        static let nothingInMode = "settings.nothingInMode"
        static let codeEditor = "settings.codeEditor"
        static let keyboardDone = "settings.keyboardDone"
        static let helpDone = "settings.help.done"
        static let reset = "settings.help.reset"

        /// `id` is a page of layout.json, for example "process.quality".
        static func link(_ id: String) -> String { "settings.link.\(id)" }
        static func page(_ id: String) -> String { "settings.page.\(id)" }
        /// `key` is the option's name in presets, for example "layer_height".
        static func name(_ key: String) -> String { "setting.\(key).name" }
        static func control(_ key: String) -> String { "setting.\(key)" }
        static func problem(_ key: String) -> String { "setting.\(key).problem" }
    }

    /// Debug builds only
    enum EngineCheck {
        static let open = "engineCheck.open"
        static let sample = "engineCheck.sample"
        static let slice = "engineCheck.slice"
        static let layers = "engineCheck.layers"
    }
}
