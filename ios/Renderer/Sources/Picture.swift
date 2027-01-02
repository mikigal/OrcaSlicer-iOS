import CoreGraphics
import Foundation
import Metal
import simd
import SlicerEngine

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
        let meshes = meshes.map { PlacedMesh($0.geometry, transform: $0.transform) } // nothing is selected here
        return picture(of: meshes, from: nil, width: width, height: height, isExact: false, queue: queue)
    }

    /// One of the pictures in the file for a printer.
    /// - Parameter meshes: for each object its mesh, and the matrix the object had when the mesh was read.
    public func picture(_ wanted: PlatePicture, of meshes: [ObjectID: (geometry: MeshGeometry, matrix: simd_double4x4)], queue: any MTLCommandQueue) -> Picture? {
        let placed = wanted.objects.compactMap { object -> PlacedMesh? in
            guard let mesh = meshes[object.id] else { return nil }
            let m = object.matrix * mesh.matrix.inverse
            var placed = PlacedMesh(mesh.geometry, transform: simd_float4x4(columns: (SIMD4<Float>(m[0]), SIMD4<Float>(m[1]), SIMD4<Float>(m[2]), SIMD4<Float>(m[3]))))
            placed.color = object.color
            return placed
        }
        // A picture that lacks an object is worse than none: a person chooses objects in it.
        guard placed.count == wanted.objects.count else { return nil }
        let isFromAbove = wanted.view == .top || wanted.view == .topFlat
        let top = placed.map(\.bounds.max.z).max() ?? 0
        return picture(of: placed, from: isFromAbove ? Self.fromAbove(wanted.area.min, wanted.area.max, top: top) : nil, width: wanted.width, height: wanted.height,
                       isExact: wanted.view == .frontFlat || wanted.view == .topFlat, queue: queue)
    }

    /// Straight down without perspective: the area from edge to edge.
    private static func fromAbove(_ lo: PlatePoint, _ hi: PlatePoint, top: Float) -> Uniforms {
        let size = SIMD2(Float(hi.x - lo.x), Float(hi.y - lo.y)), middle = SIMD2(Float(hi.x + lo.x), Float(hi.y + lo.y)) / 2
        // What is higher is nearer, which is the greater depth here. Models can be sunk into the plate.
        let low: Float = -1000, depth = top + 1 - low
        let matrix = simd_float4x4(SIMD4(2 / size.x, 0, 0, 0), SIMD4(0, 2 / size.y, 0, 0), SIMD4(0, 0, 1 / depth, 0),
                                   SIMD4(-2 * middle.x / size.x, -2 * middle.y / size.y, -low / depth, 1))
        return Uniforms(viewProjection: matrix, cameraPosition: SIMD4(middle.x, middle.y, top + 1e5, 1), lightDirection: SIMD4(simd_normalize(SIMD3(-0.35, -0.45, 1)), 0), pixelSize: 0)
    }

    /// - Parameter other: replaces the view from the front that shows all meshes.
    private func picture(of meshes: [PlacedMesh], from other: Uniforms?, width: Int, height: Int, isExact: Bool, queue: any MTLCommandQueue) -> Picture? {
        guard width > 0, height > 0, width <= 4096, height <= 4096, sampleCount == Self.pictureSamples else { return nil }
        var content = SceneContent()
        content.meshes = meshes
        guard let bounds = content.bounds else { return nil }

        func texture(_ format: MTLPixelFormat, samples: Int) -> (any MTLTexture)? {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
            d.usage = .renderTarget
            // What is read afterwards has to be in shared memory.
            d.storageMode = samples > 1 || format == Self.depthFormat ? .private : .shared
            d.textureType = samples > 1 ? .type2DMultisample : .type2D
            d.sampleCount = samples
            return device.makeTexture(descriptor: d)
        }
        let samples = isExact ? 1 : Self.pictureSamples
        guard let depth = texture(Self.depthFormat, samples: samples), let finished = texture(isExact ? Self.exactFormat : Self.colorFormat, samples: 1),
              let drawn = isExact ? finished : texture(Self.colorFormat, samples: samples), let commands = queue.makeCommandBuffer() else { return nil }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawn
        if !isExact { pass.colorAttachments[0].resolveTexture = finished }
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = isExact ? .store : .multisampleResolve
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.depthAttachment.texture = depth
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 0
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        let camera = Camera.fitting(min: bounds.min, max: bounds.max, aspect: Float(width) / Float(height))
        if isExact {
            var uniforms = other ?? camera.uniforms(width: width, height: height)
            encoder.setRenderPipelineState(exact)
            encoder.setDepthStencilState(depthState)
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 2)
            for mesh in meshes {
                let color = SIMD4<Float>(mesh.color ?? [0, 0, 0, 255]) / 255
                draw(mesh, SIMD4<Float16>(color), encoder)
            }
        } else {
            draw(content, camera: camera, other: other, width: width, height: height, into: encoder)
        }
        encoder.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        guard commands.status == .completed else { return nil }

        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        finished.getBytes(&pixels, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        for i in stride(from: 0, to: pixels.count, by: 4) {
            pixels.swapAt(i, i + 2) // from blue first to red first
            let alpha = Float(pixels[i + 3]) / 255
            guard !isExact, alpha > 0, alpha < 1 else { continue }
            // At the edges the GPU has mixed the colour with the empty background.
            for c in i..<i + 3 { pixels[c] = Self.encode(min(1, Self.decode(pixels[c]) / alpha)) }
        }
        return Picture(width: width, height: height, rgba: pixels)
    }

    static func decode(_ value: UInt8) -> Float {
        let v = Float(value) / 255
        return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
    }

    private static func encode(_ value: Float) -> UInt8 {
        UInt8(((value <= 0.0031308 ? value * 12.92 : 1.055 * pow(value, 1 / 2.4) - 0.055) * 255).rounded())
    }
}
