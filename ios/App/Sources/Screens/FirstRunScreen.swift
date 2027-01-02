import SlicerEngine
import SwiftUI

/// Asks for the printer when the app starts for the first time: manufacturer, model, nozzle.
struct FirstRunScreen: View {
    let workspace: Workspace
    @State private var search = ""
    @State private var opening: String?
    @State private var path: [Vendor.ID] = []

    var body: some View {
        NavigationStack(path: $path) {
            List(vendors) { vendor in
                Button { open(vendor) } label: {
                    HStack {
                        Text(vendor.name).foregroundStyle(Color.primary)
                        Spacer()
                        if opening == vendor.id {
                            ProgressView()
                        } else {
                            Image(systemName: "chevron.right").foregroundStyle(Color.subdued).accessibilityHidden(true)
                        }
                    }
                    .contentShape(.rect)
                }
                .disabled(opening != nil)
                .accessibilityIdentifier(AccessibilityID.FirstRun.vendor(vendor.id))
            }
            .overlay { if vendors.isEmpty { ContentUnavailableView.search(text: search) } }
            .searchable(text: $search, prompt: "Manufacturer")
            .navigationTitle("Your Printer")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Skip") { Task { await workspace.finishFirstRun(printer: nil) } }
                        .accessibilityIdentifier(AccessibilityID.FirstRun.skip)
                }
            }
            .navigationDestination(for: Vendor.ID.self) { id in
                ModelList(workspace: workspace, vendor: id)
            }
            .failureAlert(workspace)
        }
        .interactiveDismissDisabled()
        .blocksMenuBar()
        .accessibilityIdentifier(AccessibilityID.FirstRun.screen)
    }

    private var vendors: [Vendor] {
        workspace.vendors.filter { search.isEmpty || $0.name.localizedStandardContains(search) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// The models are known only after the manufacturer's presets are installed.
    private func open(_ vendor: Vendor) {
        opening = vendor.id
        Task {
            if !vendor.installed || vendor.error != nil { await workspace.installVendor(vendor.id) }
            opening = nil
            if workspace.failure == nil { path = [vendor.id] }
        }
    }

    private struct ModelList: View {
        let workspace: Workspace
        let vendor: Vendor.ID
        @State private var search = ""

        var body: some View {
            List(models, id: \.name) { model in
                if model.presets.count == 1 {
                    PresetButton(workspace: workspace, preset: model.presets[0], title: model.name)
                } else {
                    NavigationLink(model.name) {
                        List(model.presets) { PresetButton(workspace: workspace, preset: $0, title: $0.nozzle.map { "\($0) mm" } ?? $0.name) }
                            .navigationTitle("Nozzle")
                            .navigationBarTitleDisplayMode(.inline)
                    }
                    .accessibilityIdentifier(AccessibilityID.FirstRun.model(model.name))
                }
            }
            .searchable(text: $search, prompt: "Model")
            .navigationTitle(workspace.vendors.first { $0.id == vendor }?.name ?? String(localized: "Model"))
            .navigationBarTitleDisplayMode(.inline)
        }

        private var models: [(name: String, presets: [Preset])] {
            let presets = (workspace.presets[.printer] ?? []).filter { $0.vendor == vendor }
            return Dictionary(grouping: presets) { $0.model ?? $0.name }
                .filter { search.isEmpty || $0.key.localizedStandardContains(search) }
                .map { (name: $0.key, presets: $0.value.sorted { ($0.nozzle ?? "").localizedStandardCompare($1.nozzle ?? "") == .orderedAscending }) }
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
    }

    private struct PresetButton: View {
        let workspace: Workspace
        let preset: Preset
        let title: String
        @State private var isChoosing = false

        var body: some View {
            Button {
                isChoosing = true
                Task {
                    await workspace.finishFirstRun(printer: preset.name)
                    isChoosing = false
                }
            } label: {
                HStack {
                    Text(title).foregroundStyle(Color.primary)
                    Spacer()
                    if isChoosing { ProgressView() }
                }
                .contentShape(.rect)
            }
            .disabled(isChoosing)
            .accessibilityIdentifier(AccessibilityID.FirstRun.preset(preset.name))
        }
    }
}
