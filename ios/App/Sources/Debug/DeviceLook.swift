#if DEBUG
import SlicerEngine
import UIKit

/// Opens screens one after another on a real device and keeps a picture of each, for ios/scripts/app/look.sh. It never sends, starts,
/// heats or moves anything, and the report has no access data.
enum DeviceLook {
    static func run(_ steps: [String]) async {
        let folder = URL.temporaryDirectory.appending(path: "Look"), navigation = AppNavigation.shared
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        await EngineSession.shared.start()
        var report = ""
        for step in steps {
            switch step {
            case "plate": navigation.tab = .plate
            case "preview": navigation.tab = .preview
            case "settings": navigation.tab = .settings
            case "printers": navigation.tab = .printers
            case "printer":
                navigation.tab = .printers
                PrinterStore.shared?.wanted = PrinterStore.shared?.printers.first?.id
            case "slice":
                EngineSession.shared.workspace?.slice()
                await EngineSession.shared.workspace?.finishSlicing()
                navigation.tab = .preview
            case "printsheet": navigation.isPrinting = true
            case "close": navigation.isPrinting = false
            case "scroll":
                for view in scrollViews() { view.setContentOffset(CGPoint(x: view.contentOffset.x, y: max(0, min(view.contentOffset.y + view.bounds.height * 0.7, view.contentSize.height - view.bounds.height))), animated: false) }
            default: break
            }
            // Printers need a moment to answer.
            try? await Task.sleep(for: .seconds(["printers", "printer", "printsheet"].contains(step) ? 8 : 2))
            try? picture()?.write(to: folder.appending(path: "\(step).png"))
            report += "== \(step)\n" + state() + "\n"
        }
        try? report.write(to: folder.appending(path: "report.txt"), atomically: true, encoding: .utf8)
        try? "".write(to: folder.appending(path: "done"), atomically: true, encoding: .utf8)
    }

    private static var window: UIWindow? { UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first }

    private static func scrollViews() -> [UIScrollView] {
        func all(_ view: UIView) -> [UIScrollView] { (view as? UIScrollView).map { [$0] } ?? view.subviews.flatMap(all) }
        return window.map(all)?.filter { $0.window != nil && $0.contentSize.height > $0.bounds.height } ?? []
    }

    private static func picture() -> Data? {
        guard let window else { return nil }
        return UIGraphicsImageRenderer(bounds: window.bounds).pngData { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
    }

    private static func state() -> String {
        var lines: [String] = []
        if let store = PrinterStore.shared {
            lines.append("printers \(store.printers.count), shares \(store.syncs), cloud: \(KeychainCloud().status)")
            for printer in store.printers {
                let state = store.states[printer.id]
                lines.append("\(printer.link.rawValue) \(printer.model ?? "?"): \(state.map { "\($0.activity)" } ?? "no state"), starts \(store.canStartPrints(on: printer)), trays \(state?.trays.map { "\($0.id) \($0.label) \($0.material ?? "-") \($0.product ?? "-") \($0.color ?? "-")" } ?? [])")
            }
            lines.append("last: \(UserDefaults.standard.string(forKey: "lastSending") ?? "-")")
            if let sending = store.sending { lines.append("sending \(sending)") }
        }
        if let w = EngineSession.shared.workspace {
            lines.append("selected \(w.selection), models \(w.models.count), output \(w.output != nil), outdated \(w.isOutdated), failure \(w.failure ?? "-"), slicing \(w.slicing)")
        }
        return lines.joined(separator: "\n")
    }
}
#endif
