import CoreGraphics
import Foundation
import Metal
import simd

/// A small picture of the models without the plate, as printers show it next to a file.
public struct Picture: Sendable {
    public let width: Int
    public let height: Int
    /// Red, green, blue and alpha for each pixel, from the top left. sRGB, and the colours are not multiplied by alpha.
    public let rgba: [UInt8]

    public var cgImage: CGImage? {
        guard let data = CGDataProvider(data: Data(rgba) as CFData), let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue), provider: data, decode: nil,
                       shouldInterpolate: true, intent: .defaultIntent)
    }
}

extension SceneRenderer {
    private static let pictureSamples = 4

    /// Draws the models on a transparent background, seen from the front, left and above. nil without models, and when
    /// the GPU is not available: iOS takes it away from apps in the background.
    ///
    /// Can be called on any thread. Waits for the GPU, which takes a few milliseconds. Needs a renderer with 4 samples.
    public func picture(of meshes: [PlacedMesh], width: Int, height: Int, queue: any MTLCommandQueue) -> Picture? {
        guard width > 0, height > 0, width <= 4096, height <= 4096, sampleCount == Self.pictureSamples else { return nil }
        var content = SceneContent()
        content.meshes = meshes.map { PlacedMesh($0.geometry, transform: $0.transform) } // nothing is selected here
        guard let bounds = content.bounds else { return nil }

        func texture(_ format: MTLPixelFormat, samples: Int) -> (any MTLTexture)? {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
            d.usage = .renderTarget
            d.storageMode = samples > 1 ? .private : .shared
            d.textureType = samples > 1 ? .type2DMultisample : .type2D
            d.sampleCount = samples
            return device.makeTexture(descriptor: d)
        }
        guard let drawn = texture(Self.colorFormat, samples: Self.pictureSamples), let depth = texture(Self.depthFormat, samples: Self.pictureSamples),
              let finished = texture(Self.colorFormat, samples: 1), let commands = queue.makeCommandBuffer() else { return nil }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawn
        pass.colorAttachments[0].resolveTexture = finished
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .multisampleResolve
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.depthAttachment.texture = depth
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 0
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        let camera = Camera.fitting(min: bounds.min, max: bounds.max, aspect: Float(width) / Float(height))
        draw(content, camera: camera, width: width, height: height, into: encoder)
        encoder.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        guard commands.status == .completed else { return nil }

        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        finished.getBytes(&pixels, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        for i in stride(from: 0, to: pixels.count, by: 4) {
            pixels.swapAt(i, i + 2) // from blue first to red first
            let alpha = Float(pixels[i + 3]) / 255
            guard alpha > 0, alpha < 1 else { continue }
            // At the edges the GPU has mixed the colour with the empty background.
            for c in i..<i + 3 { pixels[c] = Self.encode(min(1, Self.decode(pixels[c]) / alpha)) }
        }
        return Picture(width: width, height: height, rgba: pixels)
    }

    private static func decode(_ value: UInt8) -> Float {
        let v = Float(value) / 255
        return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
    }

    private static func encode(_ value: Float) -> UInt8 {
        UInt8(((value <= 0.0031308 ? value * 12.92 : 1.055 * pow(value, 1 / 2.4) - 0.055) * 255).rounded())
    }
}
