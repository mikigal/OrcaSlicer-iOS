import Foundation
import Metal
import simd
import SlicerEngine

/// What one picture shows.
public struct SceneContent {
    public var plate: PlateGeometry?
    public var meshes: [MeshGeometry] = []
    public var toolpaths: ToolpathScene?
    /// Layers of the toolpaths to show; nil shows all.
    public var layers: Range<Int>?
    /// Leaves out hidden lines of large prints. For pictures that move.
    public var isReduced = false
    public var isDark = false

    public init() {}

    /// Everything in the scene, for a camera that shows it all.
    public var bounds: (min: SIMD3<Float>, max: SIMD3<Float>)? {
        let boxes = [plate?.bounds].compactMap(\.self) + meshes.map(\.bounds)
        guard let first = boxes.first else { return nil }
        return boxes.dropFirst().reduce(first) { (simd_min($0.min, $1.min), simd_max($0.max, $1.max)) }
    }
}

/// Draws the plate, models and toolpaths into any render pass.
public final class SceneRenderer {
    public static let colorFormat = MTLPixelFormat.bgra8Unorm_srgb
    public static let depthFormat = MTLPixelFormat.depth32Float

    public let device: any MTLDevice
    private let toolpaths: any MTLRenderPipelineState
    private let flat: any MTLRenderPipelineState
    private let mesh: any MTLRenderPipelineState
    private let depthState: any MTLDepthStencilState
    private let palette: any MTLBuffer

    public init(device: any MTLDevice, sampleCount: Int = 1) throws {
        final class BundleToken {}
        self.device = device
        guard let source = Bundle(for: BundleToken.self).url(forResource: "Shaders.metal", withExtension: "txt") else {
            throw EngineError(.internalError, "The app's shaders are missing.")
        }
        let library = try device.makeLibrary(source: String(contentsOf: source, encoding: .utf8), options: nil)
        func pipeline(_ vertex: String, _ fragment: String) throws -> any MTLRenderPipelineState {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = library.makeFunction(name: vertex)
            d.fragmentFunction = library.makeFunction(name: fragment)
            d.colorAttachments[0].pixelFormat = Self.colorFormat
            d.depthAttachmentPixelFormat = Self.depthFormat
            d.rasterSampleCount = sampleCount
            return try device.makeRenderPipelineState(descriptor: d)
        }
        toolpaths = try pipeline("toolpath_vertex", "toolpath_fragment")
        flat = try pipeline("flat_vertex", "flat_fragment")
        mesh = try pipeline("mesh_vertex", "mesh_fragment")

        let depth = MTLDepthStencilDescriptor()
        depth.depthCompareFunction = .greater
        depth.isDepthWriteEnabled = true
        let colors = Self.roleColors
        guard let depthState = device.makeDepthStencilState(descriptor: depth),
              let palette = device.makeBuffer(bytes: colors, length: colors.count * MemoryLayout<SIMD4<Float16>>.stride, options: .storageModeShared)
        else { throw EngineError(.outOfMemory, "The 3D view cannot be prepared.") }
        self.depthState = depthState
        self.palette = palette
    }

    public static func background(isDark: Bool) -> MTLClearColor {
        isDark ? MTLClearColor(red: 0.012, green: 0.013, blue: 0.016, alpha: 1) : MTLClearColor(red: 0.80, green: 0.82, blue: 0.85, alpha: 1)
    }

    /// Width and height are in pixels.
    public func draw(_ content: SceneContent, camera: Camera, width: Int, height: Int, into encoder: any MTLRenderCommandEncoder) {
        var uniforms = camera.uniforms(width: width, height: height)
        let size = MemoryLayout<Uniforms>.stride
        encoder.setDepthStencilState(depthState)
        encoder.setVertexBytes(&uniforms, length: size, index: 2)
        encoder.setFragmentBytes(&uniforms, length: size, index: 0)

        if let plate = content.plate {
            let dark = content.isDark
            encoder.setRenderPipelineState(flat)
            draw(plate.surface, plate.surfaceCount, .triangle, dark ? [0.035, 0.038, 0.045] : [0.60, 0.62, 0.65], encoder)
            if let excluded = plate.excluded {
                draw(excluded, plate.excludedCount, .triangle, dark ? [0.16, 0.05, 0.04] : [0.78, 0.48, 0.44], encoder)
            }
            draw(plate.grid, plate.gridCount, .line, dark ? [0.10, 0.11, 0.13] : [0.44, 0.46, 0.50], encoder)
        }
        if !content.meshes.isEmpty {
            encoder.setRenderPipelineState(mesh)
            var color = SIMD4<Float16>(0.10, 0.62, 0.52, 1)
            encoder.setFragmentBytes(&color, length: MemoryLayout<SIMD4<Float16>>.stride, index: 1)
            for m in content.meshes {
                encoder.setVertexBuffer(m.positions, offset: 0, index: 0)
                encoder.drawIndexedPrimitives(type: .triangle, indexCount: m.indexCount, indexType: .uint32, indexBuffer: m.indices, indexBufferOffset: 0)
            }
        }
        if let scene = content.toolpaths {
            let layers = (content.layers ?? 0..<scene.layerCount).clamped(to: 0..<scene.layerCount)
            guard !layers.isEmpty else { return }
            encoder.setRenderPipelineState(toolpaths)
            encoder.setVertexBuffer(scene.moves, offset: 0, index: 0)
            encoder.setVertexBuffer(palette, offset: 0, index: 3)
            if content.isReduced, let outside = scene.outside {
                let detailed = scene.firstDetailedLayer(of: layers)
                draw(outside, layers.lowerBound..<detailed, encoder)
                draw(scene.all, detailed..<layers.upperBound, encoder)
            } else {
                draw(scene.all, layers, encoder)
            }
        }
    }

    private func draw(_ points: any MTLBuffer, _ count: Int, _ type: MTLPrimitiveType, _ color: SIMD3<Float>, _ encoder: any MTLRenderCommandEncoder) {
        var color = SIMD4<Float16>(Float16(color.x), Float16(color.y), Float16(color.z), 1)
        encoder.setFragmentBytes(&color, length: MemoryLayout<SIMD4<Float16>>.stride, index: 1)
        encoder.setVertexBuffer(points, offset: 0, index: 0)
        encoder.drawPrimitives(type: type, vertexStart: 0, vertexCount: count)
    }

    private func draw(_ lines: ToolpathScene.Lines, _ layers: Range<Int>, _ encoder: any MTLRenderCommandEncoder) {
        let range = lines.range(of: layers)
        guard !range.isEmpty else { return }
        encoder.setVertexBuffer(lines.indices, offset: range.lowerBound * 4, index: 1)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: range.count)
    }

    /// The colour of a role as shown in legends, in sRGB from 0 to 1.
    public static func color(of role: PreviewRole) -> SIMD3<Double> {
        let linear = roleColors[Int(role.rawValue)]
        func encode(_ c: Float16) -> Double { c <= 0.0031308 ? Double(c) * 12.92 : 1.055 * pow(Double(c), 1 / 2.4) - 0.055 }
        return SIMD3(encode(linear.x), encode(linear.y), encode(linear.z))
    }

    /// Linear colours by `PreviewRole`, filled up to 32.
    private static let roleColors: [SIMD4<Float16>] = {
        var colors = [SIMD4<Float16>](repeating: SIMD4(0.5, 0.5, 0.5, 1), count: 32)
        let named: [(PreviewRole, SIMD3<Float>)] = [
            (.innerWall, [0.95, 0.80, 0.20]), (.outerWall, [0.95, 0.42, 0.13]), (.overhangWall, [0.16, 0.30, 0.90]),
            (.sparseInfill, [0.62, 0.14, 0.16]), (.solidInfill, [0.55, 0.30, 0.75]), (.topSurface, [0.90, 0.20, 0.22]),
            (.bottomSurface, [0.35, 0.33, 0.80]), (.ironing, [0.95, 0.52, 0.45]), (.bridge, [0.28, 0.50, 0.72]),
            (.internalBridge, [0.25, 0.60, 0.68]), (.gapInfill, [0.95, 0.95, 0.95]), (.skirt, [0.08, 0.45, 0.35]),
            (.brim, [0.10, 0.42, 0.38]), (.support, [0.12, 0.70, 0.20]), (.supportInterface, [0.05, 0.42, 0.10]),
            (.supportTransition, [0.08, 0.35, 0.08]), (.primeTower, [0.65, 0.85, 0.68]), (.custom, [0.35, 0.80, 0.55]),
        ]
        for (role, c) in named { colors[Int(role.rawValue)] = SIMD4(Float16(c.x), Float16(c.y), Float16(c.z), 1) }
        return colors
    }()
}
