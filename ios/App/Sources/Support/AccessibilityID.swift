// Stable accessibility identifiers. UI tests find controls by these, and the file is compiled into the UI test
// target too, so both sides use the same strings. Never reuse a retired identifier for something else.
nonisolated enum AccessibilityID {
    enum Tab {
        static let plate = "tab.plate"
        static let preview = "tab.preview"
        static let settings = "tab.settings"
        static let printers = "tab.printers"
    }

    enum Plate {
        static let screen = "plate.screen"
        static let emptyState = "plate.emptyState"
        static let canvas = "plate.canvas"
        static let column = "plate.column"
        static let open = "plate.open"
        static let shareProject = "plate.shareProject"
        static let undo = "plate.undo"
        static let redo = "plate.redo"
        static let openFirst = "plate.openFirst"
        static let models = "plate.models"
        static let presets = "plate.presets"
        static let changes = "plate.changes"
        static let slice = "plate.slice"
        static let progress = "plate.progress"
        static let cancel = "plate.cancel"
        static let sliceFailure = "plate.sliceFailure"
        static let tools = "plate.tools"
        static let orientSelected = "plate.tools.orientSelected"
        static let orient = "plate.tools.orient"
        static let arrange = "plate.tools.arrange"
        static let measure = "plate.tools.measure"
        static let simplify = "plate.tools.simplify"
        static let shapes = "plate.shapes"
        static func shape(_ name: String) -> String { "plate.shapes.\(name)" }
        static let measured = "plate.measured"
        static let measureDone = "plate.measured.done"
        static let useSettings = "plate.useSettings"
        static let keepSettings = "plate.keepSettings"
    }

    enum Preview {
        static let screen = "preview.screen"
        static let emptyState = "preview.emptyState"
        static let canvas = "preview.canvas"
        static let column = "preview.column"
        static let layer = "preview.layer"
        static let steps = "preview.steps"
        static let step = "preview.step"
        static let stepDetails = "preview.step.details"
        static let time = "preview.time"
        static let filament = "preview.filament"
        static let share = "preview.share"
        static let sharePrinterFile = "preview.share.printerFile"
        static let shareGCode = "preview.share.gcode"
        static let outdated = "preview.outdated"
        static let print = "preview.print"
        static let printer = "preview.printer"
        static let printHere = "preview.printHere"
        static let legend = "preview.legend"
        static let hideControls = "preview.hideControls"
        static let showControls = "preview.showControls"
        static let legendDone = "preview.legend.done"
        static let coloring = "preview.legend.coloring"
        static let scale = "preview.legend.scale"
        /// `role` is a case of PreviewRole, for example "outerWall".
        static func role(_ role: String) -> String { "preview.legend.\(role)" }
    }

    enum Placement {
        static let tool = "placement.tool"
        static let duplicate = "placement.duplicate"
        static let remove = "placement.remove"
        static let done = "placement.done"
        static let outside = "placement.outside"
        static let x = "placement.x"
        static let y = "placement.y"
        static let center = "placement.center"
        static let angle = "placement.angle"
        static let layOnSide = "placement.layOnSide"
        static let layOnSideCancel = "placement.layOnSide.cancel"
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
        static let comparison = "presets.comparison"
        static let compareFirst = "presets.compare.first"
        static let compareSecond = "presets.compare.second"
        static let same = "presets.compare.same"
        static func difference(_ key: String) -> String { "presets.compare.\(key)" }
        static let done = "presets.done"
        static func filament(_ slot: Int) -> String { "presets.filament.\(slot)" }
        static func preset(_ name: String) -> String { "presets.preset.\(name)" }
        static func loaded(_ name: String) -> String { "presets.loaded.\(name)" }
        static func connected(_ name: String) -> String { "presets.connected.\(name)" }
        static func myPrinter(_ name: String) -> String { "presets.myPrinter.\(name)" }
        static func install(_ vendor: String) -> String { "presets.install.\(vendor)" }
    }

    enum Beds {
        static let menu = "beds.menu"
        static let add = "beds.add"
        static let settingsDone = "beds.settings.done"
        static let problem = "beds.settings.problem"
        static func setting(_ key: String) -> String { "beds.settings.\(key)" }
    }

    enum Cut {
        static let open = "cut.open"
        static let cancel = "cut.cancel"
        static let start = "cut.start"
        static let axis = "cut.axis"
        static let position = "cut.position"
        static let kept = "cut.kept"
        static let joint = "cut.joint"
        static let clear = "cut.clear"
        static let problem = "cut.problem"
        static let splitMenu = "cut.splitMenu"
        static let split = "cut.split"
        static let splitIntoParts = "cut.splitIntoParts"
    }

    enum Parts {
        static let add = "parts.add"
        static let cancel = "parts.cancel"
        static let done = "parts.done"
        static let remove = "parts.remove"
        static let tool = "parts.tool"
        static func field(_ axis: String) -> String { "parts.\(axis)" }
    }

    enum ObjectSettings {
        static let open = "objectSettings.open"
        static let filament = "objectSettings.filament"
        static let reset = "objectSettings.reset"
        static let done = "objectSettings.done"
        static func part(_ name: String) -> String { "objectSettings.part.\(name)" }
        static let partType = "objectSettings.partType"
        static let name = "objectSettings.name"
        static let place = "objectSettings.place"
        static let removePart = "objectSettings.removePart"
        static let problem = "objectSettings.problem"
        static let addRange = "objectSettings.addRange"
        static let removeRange = "objectSettings.removeRange"
        static let from = "objectSettings.range.from"
        static let to = "objectSettings.range.to"
        static let layerHeight = "objectSettings.range.layerHeight"
        static func range(_ index: Int) -> String { "objectSettings.range.\(index)" }
    }

    enum Paint {
        static let menu = "paint.menu"
        static let cancel = "paint.cancel"
        static let done = "paint.done"
        static let value = "paint.value"
        static let tool = "paint.tool"
        static let size = "paint.size"
        static let clear = "paint.clear"
        static let overhangs = "paint.overhangs"
        static let turnOn = "paint.turnOn"
        static func filament(_ value: Int) -> String { "paint.filament.\(value)" }
    }

    enum ImportPresets {
        static let open = "importPresets.open"
        static let start = "importPresets.start"
        static let cancel = "importPresets.cancel"
        static let gcode = "importPresets.gcode"
        static func preset(_ name: String) -> String { "importPresets.preset.\(name)" }
        static func replace(_ name: String) -> String { "importPresets.replace.\(name)" }
    }

    enum SavePreset {
        static let open = "savePreset.openAll"
        static let openOnPage = "savePreset.openOnPage"
        static let problem = "savePreset.problem"
        static let save = "savePreset.save"
        static let cancel = "savePreset.cancel"
        static let discard = "savePreset.discard"
        static let transfer = "savePreset.transfer"
        /// `kind` is process, filament or printer.
        static func name(_ kind: String) -> String { "savePreset.name.\(kind)" }
        static func change(_ key: String) -> String { "savePreset.change.\(key)" }
        static func revert(_ key: String) -> String { "savePreset.revert.\(key)" }
    }

    enum Printers {
        static let screen = "printers.screen"
        static let emptyState = "printers.emptyState"
        static let add = "printers.add"
        static let sync = "printers.sync"
        static let allowPrints = "printers.allowPrints"
        static let allowControl = "printers.allowControl"
        static let addFirst = "printers.addFirst"
        static let detail = "printers.detail"
        static let picture = "printers.picture"
        static let showPicture = "printers.picture.show"
        static let hidePicture = "printers.picture.hide"
        static let enlargePicture = "printers.picture.enlarge"
        static let closePicture = "printers.picture.close"
        static let pictureProblem = "printers.picture.problem"
        static let pictureLate = "printers.picture.late"
        static let status = "printers.status"
        static let pause = "printers.pause"
        static let resume = "printers.resume"
        static let stop = "printers.stop"
        static let edit = "printers.edit"
        static let remove = "printers.remove"
        static let cancel = "printers.form.cancel"
        static let name = "printers.form.name"
        static let address = "printers.form.address"
        static let serial = "printers.form.serial"
        static let user = "printers.form.user"
        static let secret = "printers.form.secret"
        static let removeSecret = "printers.form.removeSecret"
        static let connect = "printers.form.connect"
        static let problem = "printers.form.problem"
        static let saveAnyway = "printers.form.saveAnyway"
        static func printer(_ name: String) -> String { "printers.printer.\(name)" }
        static func found(_ name: String) -> String { "printers.found.\(name)" }
        /// A raw value of PrinterLink.
        static func link(_ link: String) -> String { "printers.link.\(link)" }
    }

    enum Control {
        static let light = "control.light"
        static let speed = "control.speed"
        static let motion = "control.motion"
        static let done = "control.done"
        static let distance = "control.distance"
        static let home = "control.home"
        static let homeConfirm = "control.home.confirm"
        static let problem = "control.problem"
        static let closeProblem = "control.problem.close"
        static let load = "control.load"
        static let unload = "control.unload"
        static let dry = "control.dry"
        static let drying = "control.drying"
        static let dryingTemperature = "control.drying.temperature"
        static let dryingHours = "control.drying.hours"
        static let startDrying = "control.drying.start"
        static let stopDrying = "control.drying.stop"
        static func spool(_ label: String) -> String { "control.spool.\(label)" }
        static let target = "control.target"
        static let set = "control.set"
        static let off = "control.off"
        /// nozzle, bed or chamber
        static func heater(_ kind: String) -> String { "control.heater.\(kind)" }
        static func fan(_ fan: String) -> String { "control.fan.\(fan)" }
        static func move(_ direction: String) -> String { "control.move.\(direction)" }
    }

    enum Print {
        static let close = "print.close"
        static let noPrinter = "print.noPrinter"
        static let printer = "print.printer"
        static let name = "print.name"
        static let start = "print.start"
        static let confirm = "print.confirm"
        static let send = "print.send"
        static let cancel = "print.cancel"
        static let progress = "print.progress"
        static let failure = "print.failure"
        static let warning = "print.warning"
        static let sent = "print.sent"
        static let obstacle = "print.obstacle"
        static func tray(_ slot: Int) -> String { "print.tray.\(slot)" }
        static func choice(_ slot: Int, _ tray: Int) -> String { "print.tray.\(slot).\(tray)" }
    }

    enum Calibration {
        static let open = "calibration.open"
        static let close = "calibration.close"
        static let make = "calibration.make"
        static let use = "calibration.use"
        static let problem = "calibration.problem"
        static let note = "calibration.note"
        static func kind(_ kind: String) -> String { "calibration.kind.\(kind)" }
        static func made(_ kind: String) -> String { "calibration.made.\(kind)" }
        static func field(_ key: String) -> String { "calibration.field.\(key)" }
        static func result(_ key: String) -> String { "calibration.result.\(key)" }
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
        static let hidden = "settings.hidden"
        static let reason = "settings.help.reason"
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
        static let resetAll = "settings.resetEverything"
        static func revert(_ key: String) -> String { "setting.\(key).revert" }
        static func problem(_ key: String) -> String { "setting.\(key).problem" }
    }

    /// Debug builds only
}
