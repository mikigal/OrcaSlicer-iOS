import SwiftUI

@main
struct SlicerApp: App {
    @UIApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        WindowGroup {
            content.preferredColorScheme(LaunchOptions.current.colorScheme)
        }
        .commands { AppCommands(session: .shared, navigation: .shared) }
    }

    @ViewBuilder private var content: some View {
        #if DEBUG
        switch LaunchOptions.current.benchmark {
        case "toolpaths": ToolpathBenchmarkScreen()
        case "slicing": SliceBenchmarkScreen()
        default: RootView()
        }
        #else
        RootView()
        #endif
    }
}

/// Answers the system's command "Open…". iPadOS adds it to the menu bar of every app that declares kinds of files, and
/// drops a command of ours with the same shortcut.
final class AppDelegate: UIResponder, UIApplicationDelegate {
    @objc func open(_ sender: Any?) { MenuCommand.open.perform(.shared, EngineSession.shared.workspace) }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(open(_:)) { return MenuCommand.open.isEnabled(.shared, EngineSession.shared.workspace) }
        return super.canPerformAction(action, withSender: sender)
    }
}
