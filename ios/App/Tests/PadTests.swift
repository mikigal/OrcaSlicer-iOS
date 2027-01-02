import Foundation
import MetalKit
import simd
import SlicerEngine
import SlicerRenderer
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import SlicerApp

/// Wide and narrow windows, the menu bar, trackpad and mouse, and dropped files. What a UI test can see is in PadUITests
/// and ShortcutUITests.
@MainActor
struct PadTests {
    private func session(_ models: String...) async throws -> EngineSession {
        let session = EngineSession(make: { try MockEngine(behavior: .instant) })
        await session.start()
        let workspace = try #require(session.workspace)
        await workspace.open(try models.map { try #require(MockFixtures.modelURL($0)) })
        return session
    }

    private func wait(_ condition: () -> Bool) async throws {
        for _ in 0..<1000 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        #expect(condition())
    }

    private func views<V: UIView>(_ type: V.Type, in view: UIView) -> [V] {
        (view as? V).map { [$0] } ?? [] + view.subviews.flatMap { views(type, in: $0) }
    }

    // MARK: Windows

    @Test func theCameraAndAnUnfinishedNumberStayWhenTheWindowChanges() async throws {
        let session = try await session("cube-20mm.stl")
        let workspace = try #require(session.workspace)
        workspace.selected = workspace.models[0].id
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true }
        window.traitOverrides.horizontalSizeClass = .regular
        window.traitOverrides.verticalSizeClass = .regular // also when the simulator lies on its side
        window.rootViewController = UIHostingController(rootView: PlateScreen(session: session, navigation: AppNavigation()))
        window.makeKeyAndVisible()

        var canvas: MTKView? { views(MTKView.self, in: window).first }
        var camera: Camera? { (canvas?.delegate as? SceneCanvas.Coordinator)?.camera }
        var x: UITextField? { views(UITextField.self, in: window).first { $0.placeholder == "X" } }
        try await wait { camera != nil && x != nil }
        (canvas?.delegate as? SceneCanvas.Coordinator)?.perform(Selector(("pinch:")), with: Pinch(scale: 1.7))
        let before = (canvas: canvas, camera: camera, field: x)
        #expect(before.field?.becomeFirstResponder() == true)
        // Selected by the field itself, one moment later.
        try await Task.sleep(for: .milliseconds(100))
        before.field?.selectAll(nil)
        before.field?.insertText("60")

        for narrow in [true, false] {
            window.traitOverrides.horizontalSizeClass = narrow ? .compact : .regular
            // Only the wide window has the list with the presets.
            try await wait { views(UICollectionView.self, in: window).isEmpty == narrow }
            #expect(canvas === before.canvas)
            #expect(camera == before.camera)
            #expect(x === before.field && x?.isFirstResponder == true && x?.text == "60")
            #expect(workspace.models[0].object.placement.position.x == 128)
        }
        // Fails now and then together with the other tests. This tells why.
        let state = "key \(window.isKeyWindow) field \(String(describing: x?.text)) first \(String(describing: x?.isFirstResponder)) busy \(workspace.isBusy)"
        x?.resignFirstResponder()
        for _ in 0..<1000 where workspace.models[0].object.placement.position.x != 60 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(workspace.models[0].object.placement.position.x == 60, "\(state) after: field \(String(describing: x?.text)) busy \(workspace.isBusy) failure \(String(describing: workspace.failure)) selected \(String(describing: workspace.selected))")
    }

    // MARK: Menu bar

    private func enabled(_ navigation: AppNavigation, _ workspace: Workspace?) -> Set<MenuCommand> {
        Set(MenuCommand.allCases.filter { $0.isEnabled(navigation, workspace) })
    }

    @Test func commandsThatMakeNoSenseAreOff() async throws {
        let navigation = AppNavigation()
        #expect(enabled(navigation, nil) == [])
        let workspace = try #require(try await session().workspace)
        #expect(enabled(navigation, workspace) == [.open, .showEverything])
        await workspace.open([try #require(MockFixtures.modelURL("cube-20mm.stl"))])
        #expect(enabled(navigation, workspace) == [.open, .showEverything, .slice, .undo])
        workspace.selected = workspace.models[0].id
        #expect(enabled(navigation, workspace) == [.open, .showEverything, .slice, .undo, .remove])
        // What only the plate shows must not change while another screen is open.
        navigation.tab = .settings
        #expect(enabled(navigation, workspace) == [.open, .slice])
        navigation.tab = .plate

        let dialog = UUID()
        navigation.opened(dialog)
        #expect(enabled(navigation, workspace) == [])
        navigation.closed(dialog)

        // While somebody types, undo is for the text and the delete key too.
        NotificationCenter.default.post(name: UITextField.textDidBeginEditingNotification, object: nil)
        #expect(enabled(navigation, workspace) == [.open, .showEverything, .slice, .undo, .redo])
        NotificationCenter.default.post(name: UITextField.textDidEndEditingNotification, object: nil)

        workspace.slice()
        #expect(!enabled(navigation, workspace).contains(.slice))
        await workspace.finishSlicing()
        #expect(enabled(navigation, workspace).isSuperset(of: [.share, .slice]))
        await workspace.remove(workspace.models[0].id)
        #expect(enabled(navigation, workspace) == [.open, .showEverything, .undo])
    }

    @Test func removeTakesTheSelectedModel() async throws {
        let workspace = try #require(try await session("cube-20mm.stl", "cylinder-ascii.stl").workspace)
        workspace.selected = workspace.models[0].id
        // The app that hosts the tests asks for a printer, and no command works below a sheet.
        let window = UIWindow(windowScene: try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first))
        defer { window.isHidden = true }
        window.rootViewController = UIViewController()
        window.makeKeyAndVisible()
        MenuCommand.remove.perform(AppNavigation(), workspace)
        try await wait { workspace.models.map(\.object.name) == ["cylinder-ascii.stl"] }
    }

    // MARK: Trackpad and mouse

    /// Gestures without a hand: XCUITest cannot hold a second mouse button or the Shift key while it drags.
    private class Pan: UIPanGestureRecognizer {
        let by: CGPoint, buttons: UIEvent.ButtonMask, keys: UIKeyModifierFlags
        init(_ by: CGPoint, buttons: UIEvent.ButtonMask = .primary, keys: UIKeyModifierFlags = []) {
            (self.by, self.buttons, self.keys) = (by, buttons, keys)
            super.init(target: nil, action: nil)
        }
        override var state: State { get { .began } set {} }
        override var buttonMask: UIEvent.ButtonMask { buttons }
        override var modifierFlags: UIKeyModifierFlags { keys }
        override func translation(in view: UIView?) -> CGPoint { by }
        override func setTranslation(_ translation: CGPoint, in view: UIView?) {}
        override func location(in view: UIView?) -> CGPoint { CGPoint(x: 5, y: 5) }
    }

    private class Pinch: UIPinchGestureRecognizer {
        init(scale: CGFloat) {
            super.init(target: nil, action: nil)
            self.scale = scale
        }
    }

    @Test func aMouseTurnsMovesAndZooms() async throws {
        let graphics = try #require(Graphics.shared)
        func after(_ gesture: String, _ recognizer: UIGestureRecognizer) async throws -> (Camera, Camera) {
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let window = UIWindow(windowScene: scene)
            defer { window.isHidden = true }
            let canvas = SceneCanvas(graphics: graphics, content: SceneContent(), focus: .init(min: .zero, max: .init(repeating: 100)), label: "", value: "")
            window.rootViewController = UIHostingController(rootView: canvas)
            window.isHidden = false
            var coordinator: SceneCanvas.Coordinator? { views(MTKView.self, in: window).first?.delegate as? SceneCanvas.Coordinator }
            try await wait { coordinator?.camera != nil }
            let before = try #require(coordinator?.camera)
            _ = coordinator?.perform(Selector((gesture)), with: recognizer)
            return (before, try #require(coordinator?.camera))
        }
        for turn in [try await after("orbit:", Pan(CGPoint(x: 20, y: 0))), try await after("scroll:", Pan(CGPoint(x: 20, y: 0)))] {
            #expect(turn.0.yaw != turn.1.yaw && turn.0.target == turn.1.target && turn.0.distance == turn.1.distance)
        }
        for move in [try await after("orbit:", Pan(CGPoint(x: 20, y: 0), buttons: .secondary)), try await after("orbit:", Pan(CGPoint(x: 20, y: 0), keys: .shift))] {
            #expect(move.0.yaw == move.1.yaw && move.0.target != move.1.target && move.0.distance == move.1.distance)
        }
        let closer = try await after("wheel:", Pan(CGPoint(x: 0, y: 20))), farther = try await after("wheel:", Pan(CGPoint(x: 0, y: -20)))
        #expect(closer.1.distance < closer.0.distance && closer.0.yaw == closer.1.yaw)
        #expect(farther.1.distance > farther.0.distance)
    }

    // MARK: Dropped files

    @Test(arguments: ["cube-20mm.stl", "plate-40x30x4mm.obj"]) func aDroppedFileKeepsItsName(_ name: String) async throws {
        let file = try #require(MockFixtures.modelURL(name))
        let provider = try #require(NSItemProvider(contentsOf: file))
        provider.suggestedName = name // as Files does
        let dropped: DroppedModel = try await withCheckedThrowingContinuation { done in
            _ = provider.loadTransferable(type: DroppedModel.self) { done.resume(with: $0) }
        }
        #expect(dropped.file.lastPathComponent == name)
        #expect(try Data(contentsOf: dropped.file) == Data(contentsOf: file))
        let workspace = try #require(try await session().workspace)
        await workspace.open([dropped.file])
        #expect(workspace.models.map(\.object.name) == [name])
        #expect(workspace.failure == nil)
    }

    @Test func onlyModelsCanBeDropped() {
        let image = NSItemProvider(item: Data() as NSData, typeIdentifier: UTType.png.identifier)
        #expect(!image.canLoadTransferable(type: DroppedModel.self))
    }
}

private extension NSItemProvider {
    func canLoadTransferable<T: Transferable>(type: T.Type) -> Bool {
        T.importedContentTypes().contains { hasItemConformingToTypeIdentifier($0.identifier) }
    }
}
