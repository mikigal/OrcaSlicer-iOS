import Foundation
import Metal
import simd
import SlicerEngine

/// A model where it stands now.
public struct PlacedMesh: Sendable {
    public var geometry: MeshGeometry
    public var transform: simd_float4x4
    public var isSelected: Bool
    /// Red, green, blue and alpha, sRGB. nil is the colour of the app.
    public var color: SIMD4<UInt8>?
    /// Lies exactly on another mesh and has to be seen.
    public var isOnSurface = false
    /// Like glass, and seen through the models around it: something that is not printed itself. Drawn after the others.
    public var isGlass = false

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
    /// The last move to show, as an index into all moves. nil shows all moves of the layers.
    public var lastMove: Int?
    public var style = ToolpathStyle()
    /// For a colouring that needs them. Until they are there, the lines have the colours of their types.
    public var values: ToolpathValues?
    /// Leaves out hidden lines of large prints. For pictures that move.
    public var isReduced = false
    public var isDark = false
    /// Points that are marked and joined by a line, on top of everything.
    public var marks: [SIMD3<Float>] = []
    /// Lines on top of everything, without marks.
    public var outlines: [[SIMD3<Float>]] = []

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
    static let exactFormat = MTLPixelFormat.bgra8Unorm

    public let device: any MTLDevice
    let sampleCount: Int
    private let toolpaths: any MTLRenderPipelineState
    private let flat: any MTLRenderPipelineState
    private let mesh: any MTLRenderPipelineState
    private let glass: any MTLRenderPipelineState
    /// Writes the numbers of a colour as they are: no light, no smooth edges, no conversion.
    let exact: any MTLRenderPipelineState
    let depthState: any MTLDepthStencilState
    private let onTop: any MTLDepthStencilState
    /// For glass, which hides nothing behind it.
    private let onlyNearer: any MTLDepthStencilState
    private let palette: any MTLBuffer

    public init(device: any MTLDevice, sampleCount: Int = 1) throws {
        final class BundleToken {}
        self.device = device
        self.sampleCount = sampleCount
        guard let source = Bundle(for: BundleToken.self).url(forResource: "Shaders.metal", withExtension: "txt") else {
            throw EngineError(.internalError, "The app's shaders are missing.")
        }
        let library = try device.makeLibrary(source: String(contentsOf: source, encoding: .utf8), options: nil)
        func pipeline(_ vertex: String, _ fragment: String, _ format: MTLPixelFormat = SceneRenderer.colorFormat, samples: Int = sampleCount, blends: Bool = false) throws -> any MTLRenderPipelineState {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = library.makeFunction(name: vertex)
            d.fragmentFunction = library.makeFunction(name: fragment)
            d.colorAttachments[0].pixelFormat = format
            if blends {
                let color = d.colorAttachments[0]!
                color.isBlendingEnabled = true
                color.sourceRGBBlendFactor = .sourceAlpha
                color.destinationRGBBlendFactor = .oneMinusSourceAlpha
                color.sourceAlphaBlendFactor = .one
                color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            }
            d.depthAttachmentPixelFormat = Self.depthFormat
            d.rasterSampleCount = samples
            return try device.makeRenderPipelineState(descriptor: d)
        }
        toolpaths = try pipeline("toolpath_vertex", "toolpath_fragment")
        flat = try pipeline("flat_vertex", "flat_fragment")
        mesh = try pipeline("mesh_vertex", "mesh_fragment")
        glass = try pipeline("mesh_vertex", "mesh_fragment", blends: true)
        exact = try pipeline("mesh_vertex", "flat_fragment", Self.exactFormat, samples: 1)

        let depth = MTLDepthStencilDescriptor()
        depth.depthCompareFunction = .greater
        depth.isDepthWriteEnabled = true
        let nearer = MTLDepthStencilDescriptor()
        nearer.depthCompareFunction = .greater
        let colors = ToolpathColors.table, always = MTLDepthStencilDescriptor()
        guard let depthState = device.makeDepthStencilState(descriptor: depth), let onTop = device.makeDepthStencilState(descriptor: always),
              let onlyNearer = device.makeDepthStencilState(descriptor: nearer),
              let palette = device.makeBuffer(bytes: colors, length: colors.count * MemoryLayout<SIMD4<Float16>>.stride, options: .storageModeShared)
        else { throw EngineError(.outOfMemory, "The 3D view cannot be prepared.") }
        self.depthState = depthState
        self.onTop = onTop
        self.onlyNearer = onlyNearer
        self.palette = palette
    }

    public static func background(isDark: Bool) -> MTLClearColor {
        isDark ? MTLClearColor(red: 0.012, green: 0.013, blue: 0.016, alpha: 1) : MTLClearColor(red: 0.80, green: 0.82, blue: 0.85, alpha: 1)
    }

    /// Width and height are in pixels.
    public func draw(_ content: SceneContent, camera: Camera, width: Int, height: Int, into encoder: any MTLRenderCommandEncoder) {
        draw(content, camera: camera, other: nil, width: width, height: height, into: encoder)
    }

    /// - Parameter other: replaces what the camera sees.
    func draw(_ content: SceneContent, camera: Camera, other: Uniforms?, width: Int, height: Int, into encoder: any MTLRenderCommandEncoder) {
        var uniforms = other ?? camera.uniforms(width: width, height: height)
        let coloring = content.style.coloring, values = content.values?.coloring == coloring ? content.values : nil
        uniforms.coloring = coloring.needsValues && values == nil ? 0 : coloring.rawValue
        uniforms.hidden = content.style.hiddenMask
        if let range = values?.range ?? content.toolpaths?.statistics.range(of: coloring) {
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
            for mesh in content.meshes where !mesh.isGlass {
                // Nearer is more here.
                encoder.setDepthBias(mesh.isOnSurface ? 64 : 0, slopeScale: mesh.isOnSurface ? 1 : 0, clamp: 0)
                let own = mesh.color.map { SIMD4(Float16(Self.decode($0.x)), Float16(Self.decode($0.y)), Float16(Self.decode($0.z)), 1) }
                draw(mesh, own ?? (mesh.isSelected ? [1.0, 0.45, 0.08, 1] : [0.10, 0.62, 0.52, 1]), encoder)
            }
            encoder.setDepthBias(0, slopeScale: 0, clamp: 0)
            let glasses = content.meshes.filter(\.isGlass)
            if !glasses.isEmpty {
                encoder.setRenderPipelineState(glass)
                // First a little through everything, because most of them are inside a model, and then what is really in sight.
                for (depth, alpha) in [(onTop, Float16(0.2)), (onlyNearer, 0.3)] {
                    encoder.setDepthStencilState(depth)
                    for mesh in glasses {
                        let c = mesh.color ?? [255, 255, 255, 255]
                        draw(mesh, SIMD4(Float16(Self.decode(c.x)), Float16(Self.decode(c.y)), Float16(Self.decode(c.z)), alpha), encoder)
                    }
                }
                encoder.setDepthStencilState(depthState)
            }
        }
        if let scene = content.toolpaths, case let layers = (content.layers ?? 0..<scene.layerCount).clamped(to: 0..<scene.layerCount), !layers.isEmpty {
            encoder.setRenderPipelineState(toolpaths)
            encoder.setVertexBuffer(scene.moves, offset: 0, index: 0)
            encoder.setVertexBuffer(palette, offset: 0, index: 3)
            // The shader does not read it without values, but something has to be there.
            encoder.setVertexBuffer(values?.buffer ?? scene.moves, offset: 0, index: 4)
            // With hidden lines one can see inside, so all others are needed.
            if content.isReduced, content.style.hidden.isEmpty, let outside = scene.outside {
                let detailed = scene.firstDetailedLayer(of: layers)
                draw(outside, layers.lowerBound..<detailed, encoder)
                draw(scene.all, detailed..<layers.upperBound, encoder, upTo: content.lastMove)
            } else {
                draw(scene.all, layers, encoder, upTo: content.lastMove)
            }
        }
        if !content.marks.isEmpty || !content.outlines.isEmpty {
            encoder.setRenderPipelineState(flat)
            encoder.setDepthStencilState(onTop)
            // A light edge around dark marks is visible on every colour.
            for (width, color) in [(Float(1.6), SIMD3<Float>(1, 1, 1)), (1, [0.02, 0.06, 0.25])] {
                for line in content.outlines { draw(line, width, color, camera, encoder, hasDiscs: false) }
                draw(content.marks, width, color, camera, encoder)
            }
        }
    }

    /// With the pipeline that is set.
    func draw(_ mesh: PlacedMesh, _ color: SIMD4<Float16>, _ encoder: any MTLRenderCommandEncoder) {
        var color = color, transform = mesh.transform
        encoder.setFragmentBytes(&color, length: MemoryLayout<SIMD4<Float16>>.stride, index: 1)
        encoder.setVertexBytes(&transform, length: MemoryLayout<simd_float4x4>.stride, index: 1)
        encoder.setVertexBuffer(mesh.geometry.positions, offset: 0, index: 0)
        encoder.drawIndexedPrimitives(type: .triangle, indexCount: mesh.geometry.indexCount, indexType: .uint32,
                                      indexBuffer: mesh.geometry.indices, indexBufferOffset: 0)
    }

    /// Discs, and strips between them, that always face the camera and keep their size in the picture.
    private func draw(_ marks: [SIMD3<Float>], _ width: Float, _ color: SIMD3<Float>, _ camera: Camera, _ encoder: any MTLRenderCommandEncoder, hasDiscs: Bool = true) {
        var points: [Float] = []
        func add(_ corners: SIMD3<Float>...) { for p in corners { points += [p.x, p.y, p.z] } }
        func size(_ p: SIMD3<Float>) -> Float { simd_distance(camera.position, p) * 0.003 * width }
        for (a, b) in zip(marks, marks.dropFirst()) where a != b {
            func side(_ p: SIMD3<Float>) -> SIMD3<Float> {
                let across = simd_cross(b - a, camera.position - p), length = simd_length(across)
                return length > 0 ? across / length * size(p) : .zero
            }
            add(a - side(a), a + side(a), b + side(b), a - side(a), b + side(b), b - side(b))
        }
        for p in hasDiscs ? marks : [] {
            let toEye = simd_normalize(camera.position - p), up = abs(toEye.z) > 0.99 ? SIMD3<Float>(0, 1, 0) : [0, 0, 1]
            let x = simd_normalize(simd_cross(up, toEye)), y = simd_cross(toEye, x), radius = size(p) * 2.5
            func rim(_ i: Int) -> SIMD3<Float> {
                let angle = Float(i) / 12 * 2 * .pi
                return p + radius * (cos(angle) * x + sin(angle) * y)
            }
            for i in 0..<12 { add(p, rim(i), rim(i + 1)) }
        }
        var color = SIMD4<Float16>(Float16(color.x), Float16(color.y), Float16(color.z), 1)
        guard !points.isEmpty, let buffer = device.makeBuffer(bytes: points, length: points.count * 4, options: .storageModeShared) else { return }
        encoder.setFragmentBytes(&color, length: MemoryLayout<SIMD4<Float16>>.stride, index: 1)
        encoder.setVertexBuffer(buffer, offset: 0, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: points.count / 3)
    }

    private func draw(_ points: any MTLBuffer, _ count: Int, _ type: MTLPrimitiveType, _ color: SIMD3<Float>, _ encoder: any MTLRenderCommandEncoder) {
        var color = SIMD4<Float16>(Float16(color.x), Float16(color.y), Float16(color.z), 1)
        encoder.setFragmentBytes(&color, length: MemoryLayout<SIMD4<Float16>>.stride, index: 1)
        encoder.setVertexBuffer(points, offset: 0, index: 0)
        encoder.drawPrimitives(type: type, vertexStart: 0, vertexCount: count)
    }

    private func draw(_ lines: ToolpathScene.Lines, _ layers: Range<Int>, _ encoder: any MTLRenderCommandEncoder, upTo lastMove: Int? = nil) {
        let range = lines.range(of: layers), count = lastMove.map { lines.count(in: range, upTo: $0) } ?? range.count
        guard count > 0 else { return }
        encoder.setVertexBuffer(lines.indices, offset: range.lowerBound * 4, index: 1)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: count)
    }
}
