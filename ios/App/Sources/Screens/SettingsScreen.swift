import SlicerEngine
import SwiftUI

struct SettingsScreen: View {
    private enum Destination: Hashable {
        /// A page of one kind of preset.
        case page(String, PresetKind)
        case about
        /// What the search found. Only in a wide window; a narrow one shows it in place of the list.
        case results
    }

    let session: EngineSession
    @State private var shown: Destination?
    @Environment(\.horizontalSizeClass) private var sizeClass
    private var isWide: Bool { sizeClass == .regular }
    private var detail: Destination? { isWide && !query.isEmpty ? .results : shown }
    @State private var isResetting = false
    @State private var isSaving = false
    @State private var isImporting = false
    @State private var isCalibrating = false
    @State private var query = ""
    /// Made once, when the engine is ready.
    @State private var search: SettingsSearch?
    // Simple is upstream's default too.
    @AppStorage("settingsMode") private var mode: SettingDefinition.Mode = .simple

    var body: some View {
        Group {
            switch (session.state, SettingsLayout.bundled) {
            case (.ready(let workspace), .success(let layout)): pages(layout, workspace)
            case (.failed(let message), _): NavigationStack { failure(message) }
            case (_, .failure(let error)): NavigationStack { failure(error.localizedDescription) }
            case (.starting, _): NavigationStack { ProgressView("Loading Presets").navigationTitle("Settings") }
            }
        }
        .accessibilityIdentifier(AccessibilityID.Settings.screen)
        .task { await session.start() }
    }

    private func failure(_ message: String) -> some View {
        EmptyStateView(title: "Settings Cannot Be Loaded", systemImage: "exclamationmark.triangle", message: "\(message)")
            .navigationTitle("Settings")
    }

    private func pages(_ layout: SettingsLayout, _ workspace: Workspace) -> some View {
        let model = workspace.settings, engineVersion = workspace.engineVersion
        // One split view for every width: it keeps the open page when the window changes. In a narrow window, and on an
        // iPhone, it shows one column at a time.
        return NavigationSplitView(columnVisibility: .constant(.all)) {
            Group {
                if query.isEmpty || isWide {
                    list(layout, model, engineVersion)
                } else {
                    results(model)
                }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "All Settings")
            .navigationTitle("Settings")
            .toolbar(removing: .sidebarToggle)
            .toolbar {
                if !isWide {
                    ModeMenu(mode: $mode)
                    KeyboardDone()
                }
            }
        } detail: {
            NavigationStack {
                switch detail {
                case .results:
                    results(model)
                        .readableRows(isWide)
                        .navigationTitle("Settings")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ModeMenu(mode: $mode)
                            KeyboardDone()
                        }
                case .page(let id, let kind):
                    if let page = layout.page(id: id) { SettingsPageScreen(page: page, kind: kind, model: model, mode: $mode) { isSaving = true }.readableRows(isWide) }
                case .about: AboutScreen(engineVersion: engineVersion).readableRows(isWide)
                case nil: EmptyView()
                }
            }
            // A new stack for each page: an editor above the old one closes and hands over its text.
            .id(detail)
        }
        .fileImporter(isPresented: $isImporting, allowedContentTypes: PresetFile.types) { result in
            switch result {
            case .success(let file): Task { await workspace.open([file]) }
            case .failure(let error): workspace.show(error)
            }
        }
        .failureAlert(workspace, isVisible: AppNavigation.shared.tab == .settings && !workspace.isFirstRun && workspace.presetImport == nil)
        .sheet(isPresented: $isSaving) { SaveChangesSheet(workspace: workspace) }
        .sheet(isPresented: $isCalibrating) { CalibrationSheet(workspace: workspace) }
        .navigationSplitViewStyle(.balanced)
        // It keeps clear of the tabs itself. Without this an empty strip stays above the columns.
        .ignoresSafeArea(.container, edges: isWide ? .top : [])
        .background(Color(.systemGroupedBackground))
        .onChange(of: isWide, initial: true) {
            // Two columns with an empty one look broken.
            if isWide, shown == nil, let section = layout.presets.first, let page = section.pages.first { shown = .page(page.id, section.preset) }
            // The results are in the first column now, and the page would cover them.
            if !isWide, !query.isEmpty { shown = nil }
        }
        .onAppear {
            // Only the first time: this also runs when a page closes.
            guard search == nil else { return }
            search = SettingsSearch(layout: layout, definitions: model.definitions)
            let options = LaunchOptions.current
            if let mode = options.settingsMode { self.mode = mode }
            if let id = options.settingsPage,
               let section = layout.presets.first(where: { $0.pages.contains { $0.id == id } }) {
                shown = .page(id, section.preset)
            }
        }
    }

    private func results(_ model: SettingsModel) -> some View {
        SettingsSearchResults(groups: search?.groups(for: query) ?? [], query: query, model: model, mode: mode)
            .listStyle(.insetGrouped)
    }

    private func list(_ layout: SettingsLayout, _ model: SettingsModel, _ engineVersion: String) -> some View {
        // While a search goes on no page is selected, and choosing one ends the search.
        List(selection: Binding(get: { query.isEmpty ? shown : nil }, set: { page in
            if page != nil { query = "" }
            if page != nil || !isWide { shown = page }
        })) {
            Section {
                Text("Save changes as a preset, or they are lost when you choose another filament or process.")
                    .font(.footnote)
                if model.changeCount > 0 {
                    Button("Save \(model.changeCount) Changes…") { isSaving = true }
                        .foregroundStyle(Color.actionText)
                        .accessibilityIdentifier(AccessibilityID.SavePreset.open)
                    Button("Reset \(model.changeCount) Changes", role: .destructive) { isResetting = true }
                        .foregroundStyle(Color.warningText)
                        .accessibilityIdentifier(AccessibilityID.Settings.resetAll)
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
                        NavigationLink(value: Destination.page(page.id, section.preset)) { SettingsPageLabel(page: page, changed: Set(preset?.changed.keys.map { $0 } ?? [])) }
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
                Button("Calibration…") { isCalibrating = true }
                    .tint(.actionText)
                    .accessibilityIdentifier(AccessibilityID.Calibration.open)
                Button("Import Presets…") { isImporting = true }
                    .tint(.actionText)
                    .accessibilityIdentifier(AccessibilityID.ImportPresets.open)
            }
            Section {
                NavigationLink("About", value: Destination.about).accessibilityIdentifier(AccessibilityID.About.open)
            }
        }
        .tint(isWide ? .action : nil)
        .inSidebar(isWide)
        .accessibilityIdentifier(AccessibilityID.Settings.list)
        .confirmationDialog("Go back to the values of the presets?", isPresented: $isResetting, titleVisibility: .visible) {
            Button("Reset Changes", role: .destructive) { Task { for group in model.unsaved { await model.reset(nil, in: group.kind, slot: group.slot) } } }
        }
    }
}

#Preview {
    SettingsScreen(session: EngineSession(make: { try MockEngine() }))
}
