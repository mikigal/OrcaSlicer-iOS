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
    @State private var query = ""
    /// Made once, when the engine is ready.
    @State private var search: SettingsSearch?
    // Simple is upstream's default too.
    @AppStorage("settingsMode") private var mode: SettingDefinition.Mode = .simple

    var body: some View {
        NavigationStack(path: $path) {
            switch (session.state, SettingsLayout.bundled) {
            case (.ready(let workspace), .success(let layout)): pages(layout, workspace.settings, workspace.engineVersion)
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

    private func pages(_ layout: SettingsLayout, _ model: SettingsModel, _ engineVersion: String) -> some View {
        Group {
            if query.isEmpty {
                list(layout, model, engineVersion)
            } else {
                SettingsSearchResults(groups: search?.groups(for: query) ?? [], query: query, model: model, mode: mode)
            }
        }
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "All Settings")
        .navigationTitle("Settings")
        .toolbar {
            ModeMenu(mode: $mode)
            KeyboardDone()
        }
        .navigationDestination(for: Destination.self) { destination in
            if let page = layout.page(id: destination.page) {
                SettingsPageScreen(page: page, kind: destination.kind, model: model, mode: $mode)
            }
        }
        .onAppear {
            // Only the first time: this also runs when a page closes.
            guard search == nil else { return }
            search = SettingsSearch(layout: layout, definitions: model.definitions)
            let options = LaunchOptions.current
            if let mode = options.settingsMode { self.mode = mode }
            if let id = options.settingsPage,
               let section = layout.presets.first(where: { $0.pages.contains { $0.id == id } }) {
                path = [Destination(page: id, kind: section.preset)]
            }
        }
    }

    private func list(_ layout: SettingsLayout, _ model: SettingsModel, _ engineVersion: String) -> some View {
        List {
            Section {
                Text("Changes are used for slicing. They are lost when you choose another preset or close the app.")
                    .font(.footnote)
                ForEach(layout.presets) { section in
                    if let count = model.presets[section.preset]?.changed.count, count > 0 {
                        Button(count == 1 ? "Reset 1 Change in \(section.title)" : "Reset \(count) Changes in \(section.title)", role: .destructive) { resetting = section }
                            .accessibilityIdentifier(AccessibilityID.Settings.resetAll(section.id))
                    }
                }
            }
            ForEach(layout.presets) { section in
                let preset = model.presets[section.preset]
                Section {
                    if section.preset == .filament, model.filaments.count > 1 {
                        Picker("Filament", selection: Binding(get: { model.filamentSlot }, set: { model.showFilament($0) })) {
                            ForEach(model.filaments.indices, id: \.self) { Text("\($0 + 1): \(model.filaments[$0].preset)").tag($0) }
                        }
                        .accessibilityIdentifier(AccessibilityID.Settings.filamentSlot)
                    }
                    ForEach(section.pages) { page in
                        NavigationLink(page.title, value: Destination(page: page.id, kind: section.preset))
                            .accessibilityIdentifier(AccessibilityID.Settings.link(page.id))
                    }
                } header: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(section.title)
                        if let name = preset?.preset { Text(name).font(.footnote) }
                    }
                    .foregroundStyle(Color.subdued)
                }
            }
            Section {
                NavigationLink("About") { AboutScreen(engineVersion: engineVersion) }.accessibilityIdentifier(AccessibilityID.About.open)
            }
        }
        .accessibilityIdentifier(AccessibilityID.Settings.list)
        .confirmationDialog("Go back to the values of the preset?", isPresented: Binding(get: { resetting != nil }, set: { if !$0 { resetting = nil } }),
                            titleVisibility: .visible, presenting: resetting) { section in
            Button("Reset \(section.title)", role: .destructive) { Task { await model.reset(nil, in: section.preset) } }
        }
    }
}

#Preview {
    SettingsScreen(session: EngineSession(make: { try MockEngine() }))
}
