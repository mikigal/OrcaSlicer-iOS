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
        static let canvas = "plate.canvas"
        static let open = "plate.open"
        static let shareProject = "plate.shareProject"
        static let undo = "plate.undo"
        static let redo = "plate.redo"
        static let openFirst = "plate.openFirst"
        static let models = "plate.models"
        static let presets = "plate.presets"
        static let slice = "plate.slice"
        static let progress = "plate.progress"
        static let cancel = "plate.cancel"
        static let sliceFailure = "plate.sliceFailure"
    }

    enum Preview {
        static let screen = "preview.screen"
        static let emptyState = "preview.emptyState"
        static let canvas = "preview.canvas"
        static let layer = "preview.layer"
        static let time = "preview.time"
        static let filament = "preview.filament"
        static let share = "preview.share"
        static let outdated = "preview.outdated"
        static let legend = "preview.legend"
        static let legendDone = "preview.legend.done"
        static let coloring = "preview.legend.coloring"
        static let scale = "preview.legend.scale"
        /// `role` is a case of PreviewRole, for example "outerWall".
        static func role(_ role: String) -> String { "preview.legend.\(role)" }
    }

    enum Placement {
        static let tool = "placement.tool"
        static let remove = "placement.remove"
        static let done = "placement.done"
        static let outside = "placement.outside"
        static let x = "placement.x"
        static let y = "placement.y"
        static let center = "placement.center"
        static let angle = "placement.angle"
        static let percent = "placement.percent"
        static let proportions = "placement.proportions"
        static func turn(_ axis: String) -> String { "placement.turn.\(axis)" }
        static func size(_ axis: String) -> String { "placement.size.\(axis)" }
    }

    enum FirstRun {
        static let screen = "firstRun.screen"
        static let skip = "firstRun.skip"
        static func vendor(_ id: String) -> String { "firstRun.vendor.\(id)" }
        static func model(_ name: String) -> String { "firstRun.model.\(name)" }
        static func preset(_ name: String) -> String { "firstRun.preset.\(name)" }
    }

    enum Models {
        static let edit = "models.edit"
        static let done = "models.done"
        static func model(_ name: String) -> String { "models.\(name)" }
    }

    enum Presets {
        static let printer = "presets.printer"
        static let plateType = "presets.plateType"
        static let process = "presets.process"
        static let addFilament = "presets.addFilament"
        static let vendors = "presets.vendors"
        static let done = "presets.done"
        static func filament(_ slot: Int) -> String { "presets.filament.\(slot)" }
        static func preset(_ name: String) -> String { "presets.preset.\(name)" }
        static func install(_ vendor: String) -> String { "presets.install.\(vendor)" }
    }

    enum About {
        static let open = "about.open"
        static let screen = "about.screen"
        static let license = "about.license"
        static let licenseText = "about.license.text"
        static let thirdParty = "about.thirdParty"
        static let thirdPartyList = "about.thirdParty.list"
        static let source = "about.source"
    }

    enum Benchmark {
        static let status = "benchmark.status"
    }

    enum Settings {
        static let screen = "settings.screen"
        static let results = "settings.results"
        static let list = "settings.list"
        static let mode = "settings.mode"
        static let nothingInMode = "settings.nothingInMode"
        static let codeEditor = "settings.codeEditor"
        static let keyboardDone = "settings.keyboardDone"
        static let helpDone = "settings.help.done"
        static let reset = "settings.help.reset"
        static let addValue = "settings.list.add"
        static let filamentSlot = "settings.filamentSlot"

        /// `id` is a page of layout.json, for example "process.quality".
        static func link(_ id: String) -> String { "settings.link.\(id)" }
        static func page(_ id: String) -> String { "settings.page.\(id)" }
        /// `key` is the option's name in presets, for example "layer_height".
        static func name(_ key: String) -> String { "setting.\(key).name" }
        /// `index` is the item of a list with a value for each nozzle or extruder.
        static func control(_ key: String, index: Int = 0) -> String { index == 0 ? "setting.\(key)" : "setting.\(key).\(index)" }
        static func override(_ key: String) -> String { "setting.\(key).override" }
        /// `section` is process, filament or printer.
        static func resetAll(_ section: String) -> String { "settings.resetAll.\(section)" }
        static func problem(_ key: String) -> String { "setting.\(key).problem" }
    }

    /// Debug builds only
}
