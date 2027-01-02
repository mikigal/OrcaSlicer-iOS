import CoreGraphics
import CoreMedia
import SlicerEngine
import VideoToolbox

/// The live picture of one printer. Nothing in this file is special to Bambu Lab.
public protocol PrinterCamera: Actor {
    /// What the camera shows, until the caller stops listening. Connects when the first one listens, reconnects by itself and
    /// hangs up when nobody listens any more. Who is slow misses pictures and always gets the newest one.
    ///
    /// Stop listening when the picture is not on the screen or the app goes to the background: printers have room for one
    /// viewer only, and iOS does not decode videos there.
    func pictures() -> AsyncStream<CameraPicture>
}

public enum CameraPicture: Sendable {
    /// Nothing to show yet, or the connection broke a moment ago.
    case connecting
    case frame(CameraFrame)
    /// No picture, with the reason. It is still trying, and `.frame` follows when it works.
    case unavailable(PrinterError)
}

/// One complete picture, decoded. It needs no others, so it can be skipped or kept.
public struct CameraFrame: @unchecked Sendable {
    // Unchecked, because Core Media does not say it: nobody writes into the picture after this was made.

    /// For `AVSampleBufferDisplayLayer`, which shows it at once and without copying it.
    public let sampleBuffer: CMSampleBuffer
    /// In pixels.
    public let width: Int
    public let height: Int
    private let pixels: CVPixelBuffer

    init?(_ pixels: CVPixelBuffer) {
        guard let format = try? CMVideoFormatDescription(imageBuffer: pixels),
              let sample = try? CMSampleBuffer(imageBuffer: pixels, formatDescription: format, sampleTiming: .init(duration: .invalid, presentationTimeStamp: .zero, decodeTimeStamp: .invalid))
        else { return nil }
        sample.sampleAttachments[0][.displayImmediately] = true
        sampleBuffer = sample
        self.pixels = pixels
        width = CVPixelBufferGetWidth(pixels)
        height = CVPixelBufferGetHeight(pixels)
    }

    /// Copies an image, for example a JPEG or one for previews of the interface.
    public init?(_ image: CGImage) {
        var pixels: CVPixelBuffer?
        // With an empty dictionary the picture is in memory that the screen can read too.
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
        guard CVPixelBufferCreate(nil, image.width, image.height, kCVPixelFormatType_32BGRA, attributes, &pixels) == kCVReturnSuccess, let pixels else { return nil }
        CVPixelBufferLockBaseAddress(pixels, [])
        defer { CVPixelBufferUnlockBaseAddress(pixels, []) }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: CVPixelBufferGetBaseAddress(pixels), width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pixels),
                                      space: space, bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        CVBufferSetAttachment(pixels, kCVImageBufferCGColorSpaceKey, space, .shouldPropagate)
        self.init(pixels)
    }

    /// For a still picture, for example to share it. Costs more than `sampleBuffer`.
    public var image: CGImage? {
        var image: CGImage?
        VTCreateCGImageFromCVPixelBuffer(pixels, options: nil, imageOut: &image)
        return image
    }
}
