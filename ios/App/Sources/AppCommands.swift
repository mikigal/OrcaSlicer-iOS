import SwiftUI

/// What the menu bar and its shortcuts can do besides switching tabs.
enum MenuCommand: CaseIterable {
    case open, share, undo, redo, remove, slice, showEverything

    /// Commands that make no sense right now are disabled.
    func isEnabled(_ navigation: AppNavigation, _ workspace: Workspace?) -> Bool {
        guard let workspace else { return false }
        if navigation.isTyping {
            if self == .undo || self == .redo { return true }
            if self == .remove { return false }
        }
        guard navigation.dialogs.isEmpty else { return false }
        switch self {
        case .open: return !workspace.isBusy
        case .share: return workspace.canExport
        case .undo: return navigation.tab == .plate && workspace.canUndo
        case .redo: return navigation.tab == .plate && workspace.canRedo
        case .remove: return navigation.tab == .plate && workspace.selected != nil && !workspace.isSlicing && !workspace.isBusy
        case .slice: return !workspace.models.isEmpty && !workspace.isSlicing && !workspace.isBusy
        case .showEverything: return navigation.tab == .plate || (navigation.tab == .preview && workspace.output != nil)
        }
    }

    func perform(_ navigation: AppNavigation, _ workspace: Workspace?) {
        // The system's own dialogs, such as an alert or the file picker, are not in `dialogs`.
        guard let workspace, isEnabled(navigation, workspace), navigation.isTyping || !UIApplication.shared.showsDialog else { return }
        switch self {
        case .open:
            navigation.tab = .plate
            navigation.isImporting = true
        case .share:
            navigation.tab = .preview
            // A number that is still being typed makes the G-code outdated.
            navigation.finishTyping {
                Task {
                    await workspace.finishAllChanges()
                    guard workspace.canExport, let output = workspace.output else { return }
                    do { UIApplication.shared.share(try await output.printerFile()) } catch { workspace.show(error) }
                }
            }
        case .undo:
            // A number that was only just typed is a step too, and it may not be there yet.
            if navigation.isTyping { UIResponder.first?.undoManager?.undo() } else { navigation.finishTyping { Task { await workspace.undo() } } }
        case .redo:
            if navigation.isTyping { UIResponder.first?.undoManager?.redo() } else { navigation.finishTyping { Task { await workspace.redo() } } }
        case .remove:
            if let id = workspace.selected { Task { await workspace.remove(id) } }
        case .slice:
            // Both show the progress.
            if navigation.tab != .preview { navigation.tab = .plate }
            navigation.slice(workspace)
        case .showEverything:
            navigation.showEverything(in: navigation.tab)
        }
    }
}

/// The menu bar of the iPad. The shortcuts also work with a keyboard on an iPhone.
struct AppCommands: Commands {
    let session: EngineSession
    let navigation: AppNavigation

    var body: some Commands {
        // "Open…" comes from the system, see AppDelegate.
        CommandGroup(replacing: .newItem) {}
        CommandGroup(replacing: .saveItem) { button("Share G-Code", .share, KeyboardShortcut("e")) }
        CommandGroup(replacing: .undoRedo) {
            button("Undo", .undo, KeyboardShortcut("z"))
            button("Redo", .redo, KeyboardShortcut("z", modifiers: [.command, .shift]))
        }
        // Without its shortcut while somebody types: a disabled command would take the key away from the text.
        CommandGroup(after: .pasteboard) { button("Remove Model", .remove, navigation.isTyping ? nil : KeyboardShortcut(.delete, modifiers: [])) }
        CommandMenu("Plate") { button("Slice", .slice, KeyboardShortcut("r")) }
        CommandGroup(replacing: .toolbar) {
            tab("Plate", .plate, "1")
            tab("Preview", .preview, "2")
            if PrinterStore.shared != nil { tab("Printers", .printers, "3") }
            tab("Settings", .settings, PrinterStore.shared != nil ? "4" : "3")
            Divider()
            button("Show Everything", .showEverything, KeyboardShortcut("0"))
        }
    }

    private func button(_ title: LocalizedStringKey, _ command: MenuCommand, _ shortcut: KeyboardShortcut?) -> some View {
        Button(title) { command.perform(navigation, session.workspace) }
            .keyboardShortcut(shortcut)
            .disabled(!command.isEnabled(navigation, session.workspace))
    }

    private func tab(_ title: LocalizedStringKey, _ tab: AppTab, _ key: KeyEquivalent) -> some View {
        Button(title) { navigation.tab = tab }
            .keyboardShortcut(key)
            .disabled(!navigation.dialogs.isEmpty)
    }
}

// MARK: What SwiftUI does not offer

extension UIResponder {
    private weak static var found: UIResponder?

    /// Where the keyboard types into.
    static var first: UIResponder? {
        found = nil
        UIApplication.shared.sendAction(#selector(reportFirst), to: nil, from: nil, for: nil)
        return found
    }

    @objc private func reportFirst() { Self.found = self }
}

extension UIApplication {
    private var window: UIWindow? {
        connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
    }

    var showsDialog: Bool { window?.rootViewController?.presentedViewController != nil }

    /// The share sheet for a file, at the corner where the share button is.
    func share(_ file: URL) {
        guard let window, let root = window.rootViewController, root.presentedViewController == nil else { return }
        let sheet = UIActivityViewController(activityItems: [file], applicationActivities: nil)
        sheet.popoverPresentationController?.sourceView = window
        sheet.popoverPresentationController?.sourceRect = CGRect(x: window.bounds.maxX - 40, y: window.safeAreaInsets.top + 20, width: 1, height: 1)
        root.present(sheet, animated: true)
    }
}
