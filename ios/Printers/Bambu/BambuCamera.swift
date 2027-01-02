import Foundation
import SlicerEngine

/// The camera of one printer. Connected only while somebody watches, once for all of them.
actor BambuCamera: PrinterCamera {
    private let target: BambuTarget
    private let connection: BambuConnection

    private var shown = CameraPicture.connecting
    private var listeners: [UUID: AsyncStream<CameraPicture>.Continuation] = [:]
    private var watching: Task<Void, Never>?
    private var stream: (any CameraStream)?
    /// The end of the last connection. The next one waits for it, because printers have room for one viewer only.
    private var ending: Task<Void, Never>?

    /// - Parameter connection: to ask the printer which camera it has.
    init(_ target: BambuTarget, _ connection: BambuConnection) {
        self.target = target
        self.connection = connection
    }

    func pictures() -> AsyncStream<CameraPicture> {
        let id = UUID()
        // Pictures do not pile up when the listener is slow.
        let (stream, continuation) = AsyncStream.makeStream(of: CameraPicture.self, bufferingPolicy: .bufferingNewest(1))
        continuation.onTermination = { [weak self] _ in Task { await self?.forget(id) } }
        listeners[id] = continuation
        continuation.yield(shown)
        // Holds on to this camera until nobody listens any more.
        if watching == nil {
            watching = Task { [ending] in
                await ending?.value
                await watch()
            }
        }
        return stream
    }

    private func forget(_ id: UUID) {
        listeners[id] = nil
        guard listeners.isEmpty, let watching else { return }
        self.watching = nil
        shown = .connecting
        let stream = stream
        self.stream = nil
        // First the goodbye: cancelling a task that reads breaks its connection.
        ending = Task {
            await stream?.close()
            watching.cancel()
            await watching.value
        }
    }

    private func show(_ new: CameraPicture) {
        guard !Task.isCancelled else { return }
        shown = new
        for listener in listeners.values { listener.yield(new) }
    }

    private func watch() async {
        var pause = target.limits.firstPause
        while !Task.isCancelled {
            var hasPicture = false
            do throws(PrinterError) {
                try await show(from: try await source()) {
                    hasPicture = true
                    pause = target.limits.firstPause
                }
            } catch {
                // A short break is not worth a message. If the next try fails too, its reason is shown until one succeeds.
                show(hasPicture ? .connecting : .unavailable(error))
                switch error.kind {
                // These do not get better by themselves.
                case .wrongCredentials, .untrustedCertificate: pause = target.limits.longestPause
                default: break
                }
            }
            try? await Task.sleep(for: pause)
            pause = min(pause * 2, target.limits.longestPause)
        }
    }

    /// Asks the printer how it sends its pictures, and waits as long as it does not.
    private func source() async throws(PrinterError) -> BambuCameraSource {
        while true {
            let source = try await connection.camera()
            guard let reason = source.problem else { return source }
            show(.unavailable(reason))
            await connection.waitForCamera(otherThan: source, limit: target.limits.longestPause)
            // Printers need a moment too.
            try? await Task.sleep(for: target.limits.firstPause)
            if Task.isCancelled { throw .canceled }
        }
    }

    /// Shows pictures until something goes wrong.
    private func show(from source: BambuCameraSource, whenShown: () -> Void) async throws(PrinterError) {
        do throws(PrinterError) {
            let stream: any CameraStream = source == .pictures ? try await JPEGStream.open(target) : try await RTSPStream.open(target)
            self.stream = stream
            do throws(PrinterError) {
                while true {
                    show(.frame(try await within(target.limits.picture, orThrow: .silent) { () async throws(PrinterError) in try await stream.next() }))
                    whenShown()
                }
            } catch {
                self.stream = nil
                await stream.close()
                throw error
            }
        } catch {
            // The printer has just answered at this address and accepted this access code.
            switch error.kind {
            case .unreachable where error == .unreachable: throw .noPicture
            case .wrongCredentials: throw .pictureRefused
            default: throw error
            }
        }
    }
}

private extension BambuCameraSource {
    /// Why there is no picture.
    var problem: PrinterError? {
        switch self {
        case .pictures, .video: nil
        case .off: .cameraOff
        case .missing: .noCamera
        case .unencrypted: .unencryptedCamera
        case .unknown: .unknownCamera
        }
    }
}
