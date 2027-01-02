import SlicerEngine
import SwiftUI

/// Launch arguments that open the app in a known state, for UI tests and screenshots. Debug builds only: release
/// builds ignore them.
///
///     -screen plate|preview|settings
///     -appearance light|dark
///     -settings-page ID         a page of layout.json, for example process.quality; use with -screen settings
///     -settings-mode simple|advanced|expert|develop
///     -open NAME,NAME           sample models to put on the plate, for example cube-20mm.stl
///     -first-run yes|no         asks for the printer, or does not; without it only when none was chosen yet
///     -remembers new|yes        keeps presets and plate in a place for tests; new starts with an empty one
///                               and deletes own presets. Without it MockEngine
///                               forgets everything, and the plate is forgotten with -open
///     -printers demo            adds a simulated printer
///     -printers real            real connections, also with MockEngine: for the pretended printer in ios/Printers/mock
///     -printer-files-port N    where that printer takes files
///     -printer-video-port N    where its camera is
///     -printers fast            the same, and everything it does takes a tenth of the time
///     -look NAME,NAME           keeps pictures of these screens, see ios/scripts/app/look.sh
///     -engine mock              MockEngine, also when the real core is linked
///     -benchmark toolpaths      measures the toolpath renderer instead of showing the app
///     -benchmark slicing        measures loading and slicing with the engine of this build
struct LaunchOptions {
    var tab: AppTab = .plate
    /// nil follows the system.
    var colorScheme: ColorScheme?
    var settingsPage: String?
    var settingsMode: SettingDefinition.Mode?
    var usesMockEngine = false
    var hasDemoPrinter = false
    var usesFastPrinters = false
    var usesRealPrinters = false
    var printerFilesPort: UInt16?
    var printerVideoPort: UInt16?
    var firstRun: Bool?
    /// Screens for `DeviceLook`.
    var look: [String] = []
    private var remembersForTests = false
    var models: [URL] = []
    var benchmark: String?

    static let current = LaunchOptions(arguments: ProcessInfo.processInfo.arguments)

    init(arguments: [String] = []) {
        #if DEBUG
        if let screen = Self.value(of: "-screen", in: arguments) {
            guard let tab = AppTab(rawValue: screen) else {
                // A typo in a test should fail loudly, not test the wrong screen.
                fatalError("Unknown screen: \(screen)")
            }
            self.tab = tab
        }
        settingsPage = Self.value(of: "-settings-page", in: arguments)
        if let mode = Self.value(of: "-settings-mode", in: arguments) {
            guard let mode = SettingDefinition.Mode(rawValue: mode) else { fatalError("Unknown settings mode: \(mode)") }
            settingsMode = mode
        }
        models = (Self.value(of: "-open", in: arguments) ?? "").split(separator: ",").map { name in
            guard let url = MockFixtures.modelURL(String(name)) else { fatalError("Unknown sample model: \(name)") }
            return url
        }
        firstRun = Self.value(of: "-first-run", in: arguments).map { $0 == "yes" }
        if let remembers = Self.value(of: "-remembers", in: arguments) {
            guard ["new", "yes"].contains(remembers) else { fatalError("Unknown value of -remembers: \(remembers)") }
            remembersForTests = true
            if remembers == "new" {
                Self.testPlates.clear()
                UserDefaults.standard.removePersistentDomain(forName: Self.testSuite)
                // The real engine keeps own presets in files.
                try? FileManager.default.removeItem(at: .applicationSupportDirectory.appending(path: "Engine/user"))
            }
        }
        let printers = Self.value(of: "-printers", in: arguments)
        usesRealPrinters = printers == "real"
        hasDemoPrinter = printers != nil && !usesRealPrinters
        printerFilesPort = Self.value(of: "-printer-files-port", in: arguments).flatMap(UInt16.init)
        printerVideoPort = Self.value(of: "-printer-video-port", in: arguments).flatMap(UInt16.init)
        usesFastPrinters = printers == "fast"
        look = (Self.value(of: "-look", in: arguments) ?? "").split(separator: ",").map(String.init)
        usesMockEngine = Self.value(of: "-engine", in: arguments) == "mock"
        benchmark = Self.value(of: "-benchmark", in: arguments)
        switch Self.value(of: "-appearance", in: arguments) {
        case nil: break
        case "light": colorScheme = .light
        case "dark": colorScheme = .dark
        case let other?: fatalError("Unknown appearance: \(other)")
        }
        #endif
    }

    private static let testSuite = "remembers-for-tests"
    private static var testPlates: PlateStore { PlateStore(folder: .applicationSupportDirectory.appending(path: "TestPlate")) }

    var selectionStore: SelectionStore? {
        if remembersForTests { return SelectionStore(defaults: UserDefaults(suiteName: Self.testSuite) ?? .standard) }
        return usesMockEngine ? nil : SelectionStore()
    }

    var plateStore: PlateStore? {
        if remembersForTests { return Self.testPlates }
        return usesMockEngine || !models.isEmpty ? nil : .standard
    }

    private static func value(of name: String, in arguments: [String]) -> String? {
        guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }
}
