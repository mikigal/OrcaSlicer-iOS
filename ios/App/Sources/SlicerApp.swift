import SwiftUI

@main
struct SlicerApp: App {
    var body: some Scene {
        WindowGroup {
            content.preferredColorScheme(LaunchOptions.current.colorScheme)
        }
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
