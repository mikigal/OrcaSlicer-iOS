import SlicerEngine
import SwiftUI

extension View {
    /// Asks whether to use the settings of a 3MF project that was opened, and tells what became of them.
    /// - Parameter isCovered: something else is shown on top. SwiftUI would drop the question then, so it waits.
    func projectSettingsAlerts(_ workspace: Workspace, isCovered: Bool) -> some View {
        modifier(ProjectSettingsAlerts(workspace: workspace, isCovered: isCovered))
    }
}

private struct ProjectSettingsAlerts: ViewModifier {
    let workspace: Workspace
    let isCovered: Bool

    private var isFree: Bool { !isCovered && !workspace.isBusy && workspace.failure == nil }
    private var notice: String? { isFree ? workspace.projectNotice : nil }
    private var offer: Workspace.ProjectSettings? { isFree && workspace.projectNotice == nil ? workspace.offeredSettings.first : nil }

    func body(content: Content) -> some View {
        content
            .alert("Use the Settings of the Project?", isPresented: .constant(offer != nil), presenting: offer) { offer in
                Button("Use Settings") {
                    // At once, or the closing alert would open again.
                    workspace.declineSettings(of: offer)
                    Task { await workspace.useSettings(of: offer) }
                }
                    .accessibilityIdentifier(AccessibilityID.Plate.useSettings)
                Button("Only the Models", role: .cancel) { workspace.declineSettings(of: offer) }
                    .accessibilityIdentifier(AccessibilityID.Plate.keepSettings)
            } message: { offer in
                Text("“\(offer.name)” was saved for \(offer.saved.printer) with \(presets(of: offer)). This replaces your presets and all settings you changed.")
            }
            .alert("Settings of the Project", isPresented: Binding(get: { notice != nil }, set: { if !$0 { workspace.projectNotice = nil } })) {
                Button("OK") {}
            } message: {
                Text(notice ?? "")
            }
    }

    private func presets(of offer: Workspace.ProjectSettings) -> String {
        var names: [String] = []
        for name in [offer.saved.process] + offer.saved.filaments where !name.isEmpty && !names.contains(name) { names.append(name) }
        return names.formatted(.list(type: .and))
    }
}
