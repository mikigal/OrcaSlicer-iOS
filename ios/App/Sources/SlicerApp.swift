import SwiftUI

@main
struct SlicerApp: App {
    var body: some Scene {
        WindowGroup {
            RootView()
                .preferredColorScheme(LaunchOptions.current.colorScheme)
        }
    }
}
