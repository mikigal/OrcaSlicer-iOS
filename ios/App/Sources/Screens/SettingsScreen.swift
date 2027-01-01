import SlicerEngine
import SwiftUI

struct SettingsScreen: View {
    /// A page of one kind of preset.
    private struct Destination: Hashable {
        let page: String
        let kind: PresetKind
    }

    let session: EngineSession
    @State private var path: [Destination] = []
    @State private var resetting: SettingsSection?
    // Simple is upstream's default too.
    @AppStorage("settingsMode") private var mode: SettingDefinition.Mode = .simple

    var body: some View {
        NavigationStack(path: $path) {
            switch (session.state, SettingsLayout.bundled) {
            case (.ready(let workspace), .success(let layout)): pages(layout, workspace.settings)
            case (.failed(let message), _): failure(message)
            case (_, .failure(let error)): failure(error.localizedDescription)
            case (.starting, _): ProgressView("Loading Presets").navigationTitle("Settings")
            }
        }
        .accessibilityIdentifier(AccessibilityID.Settings.screen)
        .task { await session.start() }
    }

    private func failure(_ message: String) -> some View {
        EmptyStateView(title: "Settings Cannot Be Loaded", systemImage: "exclamationmark.triangle", message: "\(message)")
            .navigationTitle("Settings")
    }

    private func pages(_ layout: SettingsLayout, _ model: SettingsModel) -> some View {
        List {
            Section {
                Text("Changes are used for slicing. They are lost when you choose another preset or close the app.")
                    .font(.footnote)
            }
            ForEach(layout.presets) { section in
                let preset = model.presets[section.preset]
                Section {
                    ForEach(section.pages) { page in
                        NavigationLink(page.title, value: Destination(page: page.id, kind: section.preset))
                            .accessibilityIdentifier(AccessibilityID.Settings.link(page.id))
                    }
                    if let count = preset?.changed.count, count > 0 {
                        Button(count == 1 ? "Reset 1 Change" : "Reset \(count) Changes", role: .destructive) { resetting = section }
                            .accessibilityIdentifier(AccessibilityID.Settings.resetAll(section.id))
                    }
                } header: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(section.title)
                        if let name = preset?.preset { Text(name).font(.footnote) }
                    }
                    .foregroundStyle(Color.subdued)
                }
            }
        }
        .accessibilityIdentifier(AccessibilityID.Settings.list)
        .navigationTitle("Settings")
        .toolbar { ModeMenu(mode: $mode) }
        .confirmationDialog("Go back to the values of the preset?", isPresented: Binding(get: { resetting != nil }, set: { if !$0 { resetting = nil } }),
                            titleVisibility: .visible, presenting: resetting) { section in
            Button("Reset \(section.title)", role: .destructive) { Task { await model.reset(nil, in: section.preset) } }
        }
        .navigationDestination(for: Destination.self) { destination in
            if let page = layout.page(id: destination.page) {
                SettingsPageScreen(page: page, kind: destination.kind, model: model, mode: $mode)
            }
        }
        .onAppear {
            let options = LaunchOptions.current
            if let mode = options.settingsMode { self.mode = mode }
            if path.isEmpty, let id = options.settingsPage,
               let section = layout.presets.first(where: { $0.pages.contains { $0.id == id } }) {
                path = [Destination(page: id, kind: section.preset)]
            }
        }
    }
}

#Preview {
    SettingsScreen(session: EngineSession(make: { try MockEngine() }))
}
