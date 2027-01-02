import AVFoundation
import Observation
import SlicerEngine
import SlicerPrinters
import SwiftUI

/// What one camera shows, for one view.
@Observable
final class CameraFeed {
    private(set) var hasPicture = false
    /// The picture is from before a break.
    private(set) var isOld = false
    /// Nothing came for a while. A printer that is busy with another viewer does not say so.
    private(set) var isLate = false
    /// Why there is none, or why the last one is old.
    private(set) var problem: String?
    /// Width by height.
    private(set) var shape: CGFloat = 16 / 9
    @ObservationIgnored fileprivate let view = CameraLayerView()

    /// Shows pictures until the task is cancelled. The camera hangs up then, when nobody else watches.
    func run(_ camera: any PrinterCamera) async {
        problem = nil
        isOld = hasPicture
        isLate = false
        let patience = Task {
            try? await Task.sleep(for: .seconds(8))
            if !Task.isCancelled { isLate = true }
        }
        defer { patience.cancel() }
        for await picture in await camera.pictures() {
            switch picture {
            case .connecting: break // the last picture stays
            case .unavailable(let error): problem = error.message.fromPrinter
            case .frame(let frame):
                view.show(frame)
                // Each change draws the screen again, so only real ones count.
                if !hasPicture { hasPicture = true }
                if isOld { isOld = false }
                if isLate { isLate = false }
                patience.cancel()
                if problem != nil { problem = nil }
                let new = CGFloat(frame.width) / CGFloat(max(frame.height, 1))
                if new != shape { shape = new }
            }
        }
    }
}

/// Shows decoded pictures without copying them.
final class CameraLayerView: UIView {
    override static var layerClass: AnyClass { AVSampleBufferDisplayLayer.self }
    private var display: AVSampleBufferDisplayLayer { layer as! AVSampleBufferDisplayLayer }

    fileprivate func show(_ frame: CameraFrame) {
        let renderer = display.sampleBufferRenderer
        if renderer.status == .failed { renderer.flush() }
        renderer.enqueue(frame.sampleBuffer)
    }

    fileprivate func clear() { display.sampleBufferRenderer.flush(removingDisplayedImage: true) }
}

private struct CameraLayer: UIViewRepresentable {
    let feed: CameraFeed
    func makeUIView(context: Context) -> CameraLayerView { feed.view }
    func updateUIView(_ view: CameraLayerView, context: Context) {}
}

/// The live picture of a printer, as long as this is on the screen. Show it only when a person wants it: printers have room for
/// one viewer, and that can be somebody else.
struct CameraView: View {
    let camera: any PrinterCamera
    /// nil leaves out the buttons.
    var hide: (() -> Void)?
    var enlarge: () -> Void = {}
    @State private var feed = CameraFeed()
    @Environment(\.scenePhase) private var phase

    var body: some View {
        ZStack {
            Color.black
            CameraLayer(feed: feed)
                .accessibilityElement()
                .accessibilityLabel("Live Picture")
                .accessibilityAddTraits(.isImage)
                .accessibilityIdentifier(AccessibilityID.Printers.picture)
                .accessibilityHidden(!feed.hasPicture)
            if let problem = feed.problem {
                Label(problem, systemImage: "video.slash")
                    .font(.footnote)
                    .foregroundStyle(.white)
                    .padding(8)
                    .background(.black.opacity(0.75), in: .rect(cornerRadius: 8))
                    .padding()
                    .accessibilityIdentifier(AccessibilityID.Printers.pictureProblem)
            } else if !feed.hasPicture || feed.isOld {
                VStack(spacing: 12) {
                    ProgressView().tint(.white)
                    if feed.isLate {
                        Text("Most printers show their picture to one device at a time. Close it on your other devices, and in Bambu Studio or Bambu Handy.")
                            .font(.footnote)
                            .foregroundStyle(.white)
                            .multilineTextAlignment(.center)
                            .accessibilityIdentifier(AccessibilityID.Printers.pictureLate)
                    }
                }
                .padding(12)
                .background(.black.opacity(0.6), in: .rect(cornerRadius: 12))
                .padding()
            }
            if let hide { controls(hide) }
        }
        .aspectRatio(feed.shape, contentMode: .fit)
        // Not when the app is only covered for a moment. The last picture stays until a new one comes.
        .task(id: phase == .background) { if phase != .background { await feed.run(camera) } }
    }

    private func controls(_ hide: @escaping () -> Void) -> some View {
        HStack {
            button("Hide Live Picture", "xmark", AccessibilityID.Printers.hidePicture, action: hide)
            Spacer()
            if feed.hasPicture { button("Full Screen", "arrow.up.left.and.arrow.down.right", AccessibilityID.Printers.enlargePicture, action: enlarge) }
        }
        .padding(4)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func button(_ title: LocalizedStringKey, _ symbol: String, _ identifier: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 32, height: 32)
                .background(.black.opacity(0.6), in: .circle)
                .frame(width: 44, height: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityIdentifier(identifier)
    }
}

/// The live picture on the whole screen.
struct LargeCameraView: View {
    let camera: any PrinterCamera
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            CameraView(camera: camera)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.black)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.accessibilityIdentifier(AccessibilityID.Printers.closePicture) } }
                .toolbarColorScheme(.dark, for: .navigationBar)
        }
        .blocksMenuBar()
    }
}

#if DEBUG
/// A camera that exists only in the app, like `MockPrinterService`.
actor MockCamera: PrinterCamera {
    func pictures() -> AsyncStream<CameraPicture> {
        let (stream, continuation) = AsyncStream.makeStream(of: CameraPicture.self, bufferingPolicy: .bufferingNewest(1))
        let drawing = Task {
            continuation.yield(.connecting)
            var step = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                if let frame = Self.frame(step) { continuation.yield(.frame(frame)) }
                step += 1
            }
        }
        continuation.onTermination = { _ in drawing.cancel() }
        return stream
    }

    /// A plate with a growing box, so that nobody takes it for a real one.
    private static func frame(_ step: Int) -> CameraFrame? {
        let size = CGSize(width: 640, height: 360)
        guard let context = CGContext(data: nil, width: 640, height: 360, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(CGColor(red: 0.16, green: 0.18, blue: 0.22, alpha: 1))
        context.fill(CGRect(origin: .zero, size: size))
        context.setFillColor(CGColor(red: 0.35, green: 0.37, blue: 0.4, alpha: 1))
        context.fill(CGRect(x: 120, y: 60, width: 400, height: 12))
        context.setFillColor(CGColor(red: 0.1, green: 0.62, blue: 0.52, alpha: 1))
        context.fill(CGRect(x: 250, y: 72, width: 140, height: 40 + step % 150))
        return context.makeImage().flatMap { CameraFrame($0) }
    }
}
#endif
