import SwiftUI

struct SettingsScreen: View {
    @State private var draft = SettingsDraft()
    @State private var path: [SettingsPage] = []
    // Simple is upstream's default too.
    @AppStorage("settingsMode") private var mode: SettingsMode = .simple

    var body: some View {
        NavigationStack(path: $path) {
            switch SettingsCatalog.bundled {
            case .success(let catalog): pages(catalog)
            case .failure(let error):
                EmptyStateView(title: "Settings Cannot Be Loaded", systemImage: "exclamationmark.triangle",
                               message: "\(error.localizedDescription)")
            }
        }
        .accessibilityIdentifier(AccessibilityID.Settings.screen)
    }

    private func pages(_ catalog: SettingsCatalog) -> some View {
        List {
            Section {
                Text("These are OrcaSlicer's default values. Changes are not saved yet.")
                    .font(.footnote)
            }
            ForEach(catalog.sections) { section in
                Section {
                    ForEach(section.pages) { page in
                        NavigationLink(page.title, value: page)
                            .accessibilityIdentifier(AccessibilityID.Settings.link(page.id))
                    }
                } header: {
                    Text(section.kind.title).foregroundStyle(Color.subdued)
                }
            }
        }
        .accessibilityIdentifier(AccessibilityID.Settings.list)
        .navigationTitle("Settings")
        .toolbar { ModeMenu(mode: $mode) }
        .navigationDestination(for: SettingsPage.self) { page in
            SettingsPageScreen(page: page, definitions: catalog.definitions, draft: draft, mode: $mode)
        }
        .onAppear {
            let options = LaunchOptions.current
            if let mode = options.settingsMode { self.mode = mode }
            if path.isEmpty, let id = options.settingsPage, let page = catalog.page(id: id) { path = [page] }
        }
    }
}

#Preview {
    SettingsScreen()
}
