import Observation
import SwiftUI

/// What the menu bar and the screens share: which tab is open, what the menu bar asks of a screen, and what it has to wait
/// for.
@Observable
final class AppNavigation {
    static let shared = AppNavigation(tab: LaunchOptions.current.tab)

    var tab: AppTab
    /// The file picker of the plate.
    var isImporting = false
    /// The sheet that sends the sliced plate to a printer.
    var isPrinting = false
    /// Grows when the 3D view of a tab should show everything again.
    private(set) var framings: [AppTab: Int] = [:]
    /// Open sheets and popovers.
    private(set) var dialogs: Set<UUID> = []
    /// Somebody types. Undo and the delete key belong to the text then.
    private(set) var isTyping = false
    /// Fields whose text is handed over when editing ends.
    @ObservationIgnored private var unfinished: Set<UUID> = []

    init(tab: AppTab = .plate) {
        self.tab = tab
        let center = NotificationCenter.default
        for name in [UITextField.textDidBeginEditingNotification, UITextView.textDidBeginEditingNotification] {
            center.addObserver(self, selector: #selector(typingBegan), name: name, object: nil)
        }
        for name in [UITextField.textDidEndEditingNotification, UITextView.textDidEndEditingNotification] {
            center.addObserver(self, selector: #selector(typingEnded(_:)), name: name, object: nil)
        }
    }

    @objc private func typingBegan() { isTyping = true }
    @objc private func typingEnded(_ notification: Notification) {
        isTyping = false
        // A finished number is a step of the plate. Undo must not look for it in the field any more.
        (notification.object as? UITextField)?.undoManager?.removeAllActions()
    }

    func opened(_ dialog: UUID) { dialogs.insert(dialog) }
    func closed(_ dialog: UUID) { dialogs.remove(dialog) }

    func showEverything(in tab: AppTab) { framings[tab, default: 0] += 1 }

    // MARK: Unfinished text

    func beganEditing(_ field: UUID) { unfinished.insert(field) }
    /// Call it after the text was handed over.
    func endedEditing(_ field: UUID) { unfinished.remove(field) }

    /// Ends typing, so that a number counts that somebody has typed but not confirmed, and then goes on.
    func finishTyping(then action: @escaping () -> Void) {
        guard !unfinished.isEmpty else { return action() }
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        Task {
            // SwiftUI tells the field at its next update. A field that never answers must not block the button.
            for _ in 0..<50 where !unfinished.isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
            unfinished = []
            action()
        }
    }

    /// What the slice button does: shows the slice when it is up to date, and otherwise makes a new one first.
    func slice(_ workspace: Workspace) {
        finishTyping { [self] in
            if workspace.output != nil && !workspace.isOutdated { tab = .preview } else { workspace.slice { self.tab = .preview } }
        }
    }
}

extension View {
    /// For the content of sheets and popovers: the menu bar waits while it is open.
    func blocksMenuBar() -> some View { modifier(BlocksMenuBar()) }
}

private struct BlocksMenuBar: ViewModifier {
    @State private var id = UUID()

    func body(content: Content) -> some View {
        content
            .onAppear { AppNavigation.shared.opened(id) }
            .onDisappear { AppNavigation.shared.closed(id) }
    }
}
