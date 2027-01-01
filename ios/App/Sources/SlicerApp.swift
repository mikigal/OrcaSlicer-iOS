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
        if LaunchOptions.current.showsToolpathBenchmark {
            ToolpathBenchmarkScreen()
        } else {
            RootView()
        }
        #else
        RootView()
        #endif
    }
}
