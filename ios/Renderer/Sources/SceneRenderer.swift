import Foundation
import Metal
import simd
import SlicerEngine

/// A model where it stands now.
public struct PlacedMesh: Sendable {
    public var geometry: MeshGeometry
    public var transform: simd_float4x4
    public var isSelected: Bool

    public init(_ geometry: MeshGeometry, transform: simd_float4x4 = matrix_identity_float4x4, isSelected: Bool = false) {
        self.geometry = geometry
        self.transform = transform
        self.isSelected = isSelected
    }

    public var bounds: (min: SIMD3<Float>, max: SIMD3<Float>) { geometry.bounds(transform) }
}

/// What one picture shows.
public struct SceneContent {
    public var plate: PlateGeometry?
    public var meshes: [PlacedMesh] = []
    public var toolpaths: ToolpathScene?
    /// Layers of the toolpaths to show; nil shows all.
    public var layers: Range<Int>?
    public var style = ToolpathStyle()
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
public final class SceneRenderer: @unchecked Sendable { // nothing changes after init
    public static let colorFormat = MTLPixelFormat.bgra8Unorm_srgb
    public static let depthFormat = MTLPixelFormat.depth32Float

    public let device: any MTLDevice
    let sampleCount: Int
    private let toolpaths: any MTLRenderPipelineState
    private let flat: any MTLRenderPipelineState
    private let mesh: any MTLRenderPipelineState
    private let depthState: any MTLDepthStencilState
    private let palette: any MTLBuffer

    public init(device: any MTLDevice, sampleCount: Int = 1) throws {
        final class BundleToken {}
        self.device = device
        self.sampleCount = sampleCount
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
        let colors = ToolpathColors.table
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
        uniforms.coloring = content.style.coloring.rawValue
        uniforms.hidden = content.style.hiddenMask
        if let range = content.toolpaths?.statistics.range(of: content.style.coloring) {
            uniforms.low = range.lowerBound
            uniforms.high = range.upperBound
        }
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
            for mesh in content.meshes {
                var color: SIMD4<Float16> = mesh.isSelected ? [1.0, 0.45, 0.08, 1] : [0.10, 0.62, 0.52, 1]
                var transform = mesh.transform
                encoder.setFragmentBytes(&color, length: MemoryLayout<SIMD4<Float16>>.stride, index: 1)
                encoder.setVertexBytes(&transform, length: MemoryLayout<simd_float4x4>.stride, index: 1)
                encoder.setVertexBuffer(mesh.geometry.positions, offset: 0, index: 0)
                encoder.drawIndexedPrimitives(type: .triangle, indexCount: mesh.geometry.indexCount, indexType: .uint32,
                                              indexBuffer: mesh.geometry.indices, indexBufferOffset: 0)
            }
        }
        if let scene = content.toolpaths {
            let layers = (content.layers ?? 0..<scene.layerCount).clamped(to: 0..<scene.layerCount)
            guard !layers.isEmpty else { return }
            encoder.setRenderPipelineState(toolpaths)
            encoder.setVertexBuffer(scene.moves, offset: 0, index: 0)
            encoder.setVertexBuffer(palette, offset: 0, index: 3)
            // With hidden lines one can see inside, so all others are needed.
            if content.isReduced, content.style.hidden.isEmpty, let outside = scene.outside {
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
}
