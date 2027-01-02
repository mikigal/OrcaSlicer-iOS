import SwiftUI

enum AppTab: String, CaseIterable, Hashable {
    case plate
    case preview
    case printers
    case settings
}

struct RootView: View {
    private let session = EngineSession.shared
    @State private var navigation = AppNavigation.shared
    @Environment(\.scenePhase) private var phase

    var body: some View {
        TabView(selection: $navigation.tab) {
            Tab("Plate", systemImage: "square.grid.3x3.square", value: AppTab.plate) {
                PlateScreen(session: session, navigation: navigation)
            }
            .accessibilityIdentifier(AccessibilityID.Tab.plate)

            Tab("Preview", systemImage: "square.3.layers.3d", value: AppTab.preview) {
                PreviewScreen(session: session, navigation: navigation)
            }
            .accessibilityIdentifier(AccessibilityID.Tab.preview)

            if let printers = PrinterStore.shared {
                Tab("Printers", systemImage: "printer", value: AppTab.printers) { PrintersScreen(store: printers) }
                    .accessibilityIdentifier(AccessibilityID.Tab.printers)
            }

            Tab("Settings", systemImage: "slider.horizontal.3", value: AppTab.settings) {
                SettingsScreen(session: session)
            }
            .badge(session.workspace?.settings.changeCount ?? 0 > 0 ? Text(verbatim: " ") : nil)
            .accessibilityIdentifier(AccessibilityID.Tab.settings)
        }
        .sheet(isPresented: .constant(session.workspace?.isFirstRun == true)) {
            if let workspace = session.workspace { FirstRunScreen(workspace: workspace) }
        }
        .sheet(item: Binding(get: { session.workspace?.presetImport }, set: { if $0 == nil { session.workspace?.closePresetImport() } })) { file in
            if let workspace = session.workspace { ImportPresetsSheet(workspace: workspace, file: file) }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in session.workspace?.dropHiddenSlices() }
        #if DEBUG
        .task { if !LaunchOptions.current.look.isEmpty { await DeviceLook.run(LaunchOptions.current.look) } }
        #endif
        // Printers that were added on another device.
        .onChange(of: phase) { if phase == .active { PrinterStore.shared?.sync() } }
        // "Open with" in Files and other apps.
        .onOpenURL { url in
            navigation.tab = .plate
            Task {
                await session.start()
                await session.workspace?.open([url])
            }
        }
    }
}

#Preview {
    RootView()
}
