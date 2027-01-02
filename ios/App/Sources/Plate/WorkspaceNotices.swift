import SlicerEngine
import SwiftUI

extension View {
    /// Asks whether to use the settings of a 3MF project that was opened, and tells what a person should know.
    /// - Parameter isCovered: something else is shown on top. SwiftUI would drop the question then, so it waits.
    func workspaceNotices(_ workspace: Workspace, isCovered: Bool) -> some View {
        modifier(WorkspaceNotices(workspace: workspace, isCovered: isCovered))
    }
}

private struct WorkspaceNotices: ViewModifier {
    let workspace: Workspace
    let isCovered: Bool
    /// SwiftUI drops an alert that comes while something else is open or still closing, so it waits a moment after that.
    @State private var isReady = false
    /// Its settings replace changes that are not saved, so a person decides about these first.
    @State private var waiting: Workspace.ProjectSettings?
    /// Grows with every alert that closes.
    @State private var closed = 0

    private var isBlocked: Bool { isCovered || waiting != nil || !AppNavigation.shared.dialogs.isEmpty || workspace.failure != nil }
    private var isFree: Bool { isReady && !isBlocked && !workspace.isBusy }
    private var notice: Workspace.Notice? { isFree ? workspace.notice : nil }
    private var choice: Workspace.PlateChoice? { isFree && workspace.notice == nil ? workspace.offeredPlates.first : nil }
    private var offer: Workspace.ProjectSettings? { isFree && workspace.notice == nil && choice == nil ? workspace.offeredSettings.first : nil }

    func body(content: Content) -> some View {
        content
            .alert("Which Plate?", isPresented: .constant(choice != nil), presenting: choice) { choice in
                ForEach(choice.plates) { plate in Button(plate.name.isEmpty ? String(localized: "Plate \(plate.number)") : "\(plate.number): \(plate.name)") { open(choice, .some(plate.number)) } }
                Button("All Plates") {
                    close()
                    Task { await workspace.openAll(choice) }
                }
                Button("All Plates on One") { open(choice, .some(nil)) }
                Button("Cancel", role: .cancel) { open(choice, nil) }
            } message: { choice in
                Text("“\(choice.name)” has \(choice.plates.count) plates.")
            }
            .alert("Use the Settings of the Project?", isPresented: .constant(offer != nil), presenting: offer) { offer in
                Button("Use Settings") {
                    // At once, or the closing alert would open again.
                    workspace.declineSettings(of: offer)
                    close()
                    // As in the desktop app: changes that nobody has saved are not thrown away without asking.
                    if workspace.settings.changeCount > 0 { waiting = offer } else { Task { await workspace.useSettings(of: offer) } }
                }
                    .accessibilityIdentifier(AccessibilityID.Plate.useSettings)
                Button("Only the Models", role: .cancel) {
                    workspace.declineSettings(of: offer)
                    close()
                }
                    .accessibilityIdentifier(AccessibilityID.Plate.keepSettings)
            } message: { offer in
                Text("“\(offer.name)” was saved for \(offer.saved.printer) with \(presets(of: offer)). This replaces your presets and all settings you changed.")
            }
            .sheet(item: $waiting) { offer in SaveChangesSheet(workspace: workspace) { _ in Task { await workspace.useSettings(of: offer) } } }
            .task(id: [isBlocked ? 1 : 0, closed]) {
                isReady = false
                guard !isBlocked else { return }
                try? await Task.sleep(for: .milliseconds(600))
                isReady = !Task.isCancelled
            }
            .alert(notice?.title ?? "", isPresented: Binding(get: { notice != nil }, set: { if !$0, notice != nil { workspace.closeNotice(); close() } })) {
                Button("OK") {}
            } message: {
                Text(notice?.text ?? "")
            }
    }

    private func open(_ choice: Workspace.PlateChoice, _ plate: Int??) {
        close()
        Task { await workspace.open(choice, plate: plate) }
    }

    private func close() {
        isReady = false
        closed += 1
    }

    private func presets(of offer: Workspace.ProjectSettings) -> String {
        var names: [String] = []
        for name in [offer.saved.process] + offer.saved.filaments where !name.isEmpty && !names.contains(name) { names.append(name) }
        return names.formatted(.list(type: .and))
    }
}
