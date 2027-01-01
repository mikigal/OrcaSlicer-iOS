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

    enum Settings {
        static let screen = "settings.screen"
        static let emptyState = "settings.emptyState"
    }

    /// Debug builds only
    enum EngineCheck {
        static let open = "engineCheck.open"
        static let sample = "engineCheck.sample"
        static let slice = "engineCheck.slice"
        static let layers = "engineCheck.layers"
    }
}
