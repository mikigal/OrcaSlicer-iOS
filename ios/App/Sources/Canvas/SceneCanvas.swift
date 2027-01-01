import MetalKit
import SlicerRenderer
import SwiftUI

/// What every 3D view shares. nil where Metal is missing.
final class Graphics {
    static let shared: Graphics? = MTLCreateSystemDefaultDevice().flatMap { Graphics(device: $0) }

    static let sampleCount = 4
    let device: any MTLDevice
    let queue: any MTLCommandQueue
    let renderer: SceneRenderer

    private init?(device: any MTLDevice) {
        guard let queue = device.makeCommandQueue(), let renderer = try? SceneRenderer(device: device, sampleCount: Self.sampleCount) else { return nil }
        self.device = device
        self.queue = queue
        self.renderer = renderer
    }
}

/// A 3D view. One finger turns it, two move it, pinching zooms and a double tap shows everything again. Draws only when
/// something changes, which saves the battery.
struct SceneCanvas: UIViewRepresentable {
    let graphics: Graphics
    let content: SceneContent
    /// The box the camera shows at first. A different box moves the camera there.
    let focus: Focus
    let label: String
    let value: String
    var touches: Touches?

    /// What a view does with touches on its models. Without it one finger always turns the view.
    struct Touches {
        let tapped: (Ray) -> Void
        /// Whether a finger that starts here moves something instead of turning the view.
        let began: (Ray) -> Bool
        let moved: (Ray) -> Void
    }

    struct Focus: Equatable {
        var min: SIMD3<Float>
        var max: SIMD3<Float>
    }

    func makeCoordinator() -> Coordinator { Coordinator(graphics) }

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: graphics.device)
        view.colorPixelFormat = SceneRenderer.colorFormat
        view.depthStencilPixelFormat = SceneRenderer.depthFormat
        view.sampleCount = Graphics.sampleCount
        view.clearDepth = 0
        view.isPaused = true
        view.enableSetNeedsDisplay = true
        view.delegate = context.coordinator
        view.isAccessibilityElement = true
        view.accessibilityTraits = .allowsDirectInteraction
        context.coordinator.attach(to: view)
        return view
    }

    func updateUIView(_ view: MTKView, context: Context) {
        var content = content
        content.isDark = context.environment.colorScheme == .dark
        view.clearColor = SceneRenderer.background(isDark: content.isDark)
        view.accessibilityLabel = label
        view.accessibilityValue = value
        context.coordinator.touches = touches
        context.coordinator.show(content, focus: focus)
    }

    final class Coordinator: NSObject, MTKViewDelegate, UIGestureRecognizerDelegate {
        private let graphics: Graphics
        private weak var view: MTKView?
        private var content = SceneContent()
        private var focus: Focus?
        private var camera: Camera?
        private var settle: Task<Void, Never>?
        private var isMoving = false
        private var isDragging = false
        var touches: Touches?

        init(_ graphics: Graphics) { self.graphics = graphics }

        func attach(to view: MTKView) {
            self.view = view
            let orbit = UIPanGestureRecognizer(target: self, action: #selector(orbit(_:)))
            orbit.maximumNumberOfTouches = 1
            let pan = UIPanGestureRecognizer(target: self, action: #selector(pan(_:)))
            pan.minimumNumberOfTouches = 2
            pan.maximumNumberOfTouches = 2
            let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinch(_:)))
            let reset = UITapGestureRecognizer(target: self, action: #selector(reset(_:)))
            reset.numberOfTapsRequired = 2
            let tap = UITapGestureRecognizer(target: self, action: #selector(tap(_:)))
            tap.require(toFail: reset)
            for gesture in [orbit, pan, pinch, reset, tap] {
                gesture.delegate = self
                view.addGestureRecognizer(gesture)
            }
            view.accessibilityCustomActions = [UIAccessibilityCustomAction(name: String(localized: "Show Everything")) { [weak self] _ in
                self?.frame()
                return true
            }]
        }

        func show(_ content: SceneContent, focus: Focus) {
            self.content = content
            if focus != self.focus {
                self.focus = focus
                camera = nil
            }
            view?.setNeedsDisplay()
        }

        private func frame() {
            camera = nil
            view?.setNeedsDisplay()
        }

        // MARK: Drawing

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) { view.setNeedsDisplay() }

        func draw(in view: MTKView) {
            let size = view.drawableSize
            guard size.width > 0, size.height > 0, let focus, let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
                  let commands = graphics.queue.makeCommandBuffer(), let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
            let camera = camera ?? .fitting(min: focus.min, max: focus.max, aspect: Float(size.width / size.height))
            self.camera = camera
            var content = content
            content.isReduced = isMoving
            graphics.renderer.draw(content, camera: camera, width: Int(size.width), height: Int(size.height), into: encoder)
            encoder.endEncoding()
            commands.present(drawable)
            commands.commit()
        }

        // MARK: Gestures

        /// Draws the reduced picture now, and the complete one when the fingers rest.
        private func moved() {
            isMoving = true
            view?.setNeedsDisplay()
            settle?.cancel()
            settle = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(200))
                guard !Task.isCancelled, let self else { return }
                isMoving = false
                view?.setNeedsDisplay()
            }
        }

        private func ray(_ gesture: UIGestureRecognizer) -> Ray? {
            guard let view, let camera else { return nil }
            let p = gesture.location(in: view)
            return camera.ray(at: SIMD2(Float(p.x), Float(p.y)), width: Float(view.bounds.width), height: Float(view.bounds.height))
        }

        @objc private func tap(_ gesture: UITapGestureRecognizer) {
            if let ray = ray(gesture) { touches?.tapped(ray) }
        }

        @objc private func orbit(_ gesture: UIPanGestureRecognizer) {
            if gesture.state == .began, let view, let camera {
                // The gesture starts a few points after the finger. Look where the finger came down.
                let p = gesture.location(in: view), t = gesture.translation(in: view)
                isDragging = touches?.began(camera.ray(at: SIMD2(Float(p.x - t.x), Float(p.y - t.y)), width: Float(view.bounds.width), height: Float(view.bounds.height))) ?? false
            }
            if isDragging {
                if let ray = ray(gesture) { touches?.moved(ray) }
                return
            }
            let t = gesture.translation(in: view)
            gesture.setTranslation(.zero, in: view)
            camera?.orbit(by: SIMD2(Float(t.x), Float(t.y)))
            moved()
        }

        @objc private func pan(_ gesture: UIPanGestureRecognizer) {
            guard let view else { return }
            let t = gesture.translation(in: view)
            gesture.setTranslation(.zero, in: view)
            camera?.pan(by: SIMD2(Float(t.x), Float(t.y)), height: Float(view.bounds.height))
            moved()
        }

        @objc private func pinch(_ gesture: UIPinchGestureRecognizer) {
            camera?.zoom(by: Float(gesture.scale))
            gesture.scale = 1
            moved()
        }

        @objc private func reset(_ gesture: UITapGestureRecognizer) { frame() }

        func gestureRecognizer(_ a: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith b: UIGestureRecognizer) -> Bool {
            // Moving and zooming belong together.
            a.numberOfTouches != 1 && b.numberOfTouches != 1
        }
    }
}
