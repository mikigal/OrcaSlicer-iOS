import CSlicerCore
import Foundation
import Metal
import simd
import SlicerEngine

/// Same layout as `Uniforms` in Toolpaths.metal.txt.
struct ToolpathUniforms {
    var viewProjection: simd_float4x4
    var cameraPosition: SIMD4<Float>
    var lightDirection: SIMD4<Float>
}

/// How a segment is turned into triangles. Spike A0.3 compares them; one will stay.
public enum ToolpathStyle: String, CaseIterable, Sendable {
    /// Prism with 8 vertices, like upstream's libvgcode.
    case tube
    /// Strip facing the camera with 4 vertices, instanced.
    case ribbon
    /// The same strip with 6 vertices and no instancing.
    case ribbonPulled
}

/// What to draw.
public enum ToolpathContent: String, CaseIterable, Sendable {
    /// Every extrusion.
    case all
    /// Only what can be seen from outside: outer walls, top and bottom surfaces.
    case shell
}

/// The GPU side of one sliced plate. Uses the engine's moves without a copy and adds 4 bytes for each drawn move.
public final class ToolpathScene {
    public let preview: PreviewData
    public let drawnCount: Int
    public let bytesAdded: Int
    public let isZeroCopy: Bool
    let moves: any MTLBuffer
    let visible: any MTLBuffer
    /// Index into `visible` where each layer starts, and the end.
    private let layerStarts: [Int]

    public init?(preview: PreviewData, content: ToolpathContent = .all, device: any MTLDevice) {
        guard let base = preview.moves.baseAddress else { return nil }
        let page = Int(getpagesize())
        let length = (preview.moves.count * MemoryLayout<sc_preview_move>.stride + page - 1) / page * page
        // The contract promises whole pages. The result must outlive the buffer; this object keeps it.
        // The simulator always gets a copy: it crashes on memory that does not come straight from mmap.
        #if targetEnvironment(simulator)
        let canShare = false
        #else
        let canShare = Int(bitPattern: base) % page == 0
        #endif
        if canShare,
           let shared = device.makeBuffer(bytesNoCopy: UnsafeMutableRawPointer(mutating: base), length: length, options: .storageModeShared) {
            moves = shared
            isZeroCopy = true
        } else if let copy = device.makeBuffer(bytes: base, length: preview.moves.count * MemoryLayout<sc_preview_move>.stride, options: .storageModeShared) {
            moves = copy
            isZeroCopy = false
        } else {
            return nil
        }

        let outside: Set<UInt8> = [PreviewRole.outerWall, .overhangWall, .topSurface, .bottomSurface, .ironing, .skirt, .brim].reduce(into: []) { $0.insert($1.rawValue) }
        var wanted = [Bool](repeating: content == .all, count: 256)
        for role in outside { wanted[Int(role)] = true }
        let extrude = PreviewMoveType.extrude.rawValue
        let drawn = preview.moves.reduce(0) { $0 + ($1.move == extrude && wanted[Int($1.role)] ? 1 : 0) }
        guard let indices = device.makeBuffer(length: max(4, drawn * 4), options: .storageModeShared) else { return nil }
        let out = indices.contents().bindMemory(to: UInt32.self, capacity: max(1, drawn))
        var n = 0
        var starts: [Int] = []
        starts.reserveCapacity(preview.layers.count + 1)
        for layer in preview.layers {
            starts.append(n)
            for i in Int(layer.first_move)..<Int(layer.first_move + layer.move_count) where i > 0 {
                let move = preview.moves[i]
                if move.move == extrude && wanted[Int(move.role)] {
                    out[n] = UInt32(i)
                    n += 1
                }
            }
        }
        starts.append(n)
        visible = indices
        layerStarts = starts
        drawnCount = n
        bytesAdded = indices.length + (isZeroCopy ? 0 : moves.length)
        self.preview = preview
    }

    /// Drawn segments of a range of layers.
    func range(of layers: Range<Int>?) -> Range<Int> {
        guard let layers else { return 0..<drawnCount }
        let limit = layerStarts.count - 1
        return layerStarts[min(layers.lowerBound, limit)]..<layerStarts[min(layers.upperBound, limit)]
    }
}

public struct ToolpathCamera: Sendable {
    public var target: SIMD3<Float>
    public var distance: Float
    /// Radians around the vertical axis, and above the plate.
    public var yaw: Float
    public var pitch: Float
    public var fieldOfView: Float = 45 * .pi / 180

    public init(target: SIMD3<Float>, distance: Float, yaw: Float, pitch: Float) {
        self.target = target
        self.distance = distance
        self.yaw = yaw
        self.pitch = pitch
    }

    /// Shows a box completely.
    public static func fitting(min lo: SIMD3<Float>, max hi: SIMD3<Float>, aspect: Float, yaw: Float = -0.7, pitch: Float = 0.5) -> ToolpathCamera {
        let radius = simd_length(hi - lo) / 2
        let half = Swift.min(45 * Float.pi / 360, atan(tan(45 * Float.pi / 360) * aspect))
        return ToolpathCamera(target: (lo + hi) / 2, distance: radius / sin(half), yaw: yaw, pitch: pitch)
    }

    public var position: SIMD3<Float> {
        target + distance * SIMD3(cos(pitch) * cos(yaw), cos(pitch) * sin(yaw), sin(pitch))
    }

    func viewProjection(aspect: Float) -> simd_float4x4 {
        let eye = position
        let back = simd_normalize(eye - target)
        let right = simd_normalize(simd_cross(SIMD3(0, 0, 1), back))
        let up = simd_cross(back, right)
        let view = simd_float4x4(SIMD4(right.x, up.x, back.x, 0), SIMD4(right.y, up.y, back.y, 0), SIMD4(right.z, up.z, back.z, 0),
                                 SIMD4(-simd_dot(right, eye), -simd_dot(up, eye), -simd_dot(back, eye), 1))
        // Reversed depth with a far plane at infinity keeps thin layers apart at any distance.
        let near = Swift.max(0.1, distance * 0.01), f = 1 / tan(fieldOfView / 2)
        let projection = simd_float4x4(SIMD4(f / aspect, 0, 0, 0), SIMD4(0, f, 0, 0), SIMD4(0, 0, 0, -1), SIMD4(0, 0, near, 0))
        return projection * view
    }
}

/// Draws toolpaths into any render pass.
public final class ToolpathRenderer {
    public static let colorFormat = MTLPixelFormat.bgra8Unorm_srgb
    public static let depthFormat = MTLPixelFormat.depth32Float

    public let device: any MTLDevice
    private let pipelines: [ToolpathStyle: any MTLRenderPipelineState]
    private let depthState: any MTLDepthStencilState
    private let tubeIndices: any MTLBuffer
    private let palette: any MTLBuffer

    public init(device: any MTLDevice) throws {
        final class BundleToken {}
        self.device = device
        guard let source = Bundle(for: BundleToken.self).url(forResource: "Toolpaths.metal", withExtension: "txt") else {
            throw EngineError(.internalError, "The preview's shaders are missing from the app.")
        }
        let library = try device.makeLibrary(source: String(contentsOf: source, encoding: .utf8), options: nil)
        func pipeline(_ vertex: String) throws -> any MTLRenderPipelineState {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = library.makeFunction(name: vertex)
            d.fragmentFunction = library.makeFunction(name: "toolpath_fragment")
            d.colorAttachments[0].pixelFormat = Self.colorFormat
            d.depthAttachmentPixelFormat = Self.depthFormat
            return try device.makeRenderPipelineState(descriptor: d)
        }
        pipelines = [.tube: try pipeline("tube_vertex"), .ribbon: try pipeline("ribbon_vertex"), .ribbonPulled: try pipeline("ribbon_pulled_vertex")]

        let depth = MTLDepthStencilDescriptor()
        depth.depthCompareFunction = .greater
        depth.isDepthWriteEnabled = true
        // Four sides, two triangles each, counter-clockwise from outside.
        let indices: [UInt16] = (0..<4).flatMap { (c: UInt16) -> [UInt16] in
            let n = (c + 1) % 4
            return [c, n, c + 4, n, n + 4, c + 4]
        }
        let colors = Self.roleColors
        guard let depthState = device.makeDepthStencilState(descriptor: depth),
              let tubeIndices = device.makeBuffer(bytes: indices, length: indices.count * 2, options: .storageModeShared),
              let palette = device.makeBuffer(bytes: colors, length: colors.count * MemoryLayout<SIMD4<Float16>>.stride, options: .storageModeShared)
        else { throw EngineError(.outOfMemory, "The preview cannot be prepared.") }
        self.depthState = depthState
        self.tubeIndices = tubeIndices
        self.palette = palette
    }

    public static func passDescriptor(color: any MTLTexture, depth: any MTLTexture, background: MTLClearColor) -> MTLRenderPassDescriptor {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = color
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = background
        pass.depthAttachment.texture = depth
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.storeAction = .dontCare
        pass.depthAttachment.clearDepth = 0
        return pass
    }

    /// `layers` limits what is drawn, for the layer slider; nil draws everything.
    public func draw(_ scene: ToolpathScene, style: ToolpathStyle, camera: ToolpathCamera, aspect: Float, layers: Range<Int>? = nil,
                     into encoder: any MTLRenderCommandEncoder) {
        let range = scene.range(of: layers)
        guard !range.isEmpty, let pipeline = pipelines[style] else { return }
        let toCamera = simd_normalize(camera.position - camera.target)
        let light = simd_normalize(toCamera + SIMD3(0, 0, 0.8))
        var uniforms = ToolpathUniforms(viewProjection: camera.viewProjection(aspect: aspect),
                                        cameraPosition: SIMD4(camera.position, 1), lightDirection: SIMD4(light, 0))
        encoder.setRenderPipelineState(pipeline)
        encoder.setDepthStencilState(depthState)
        encoder.setFrontFacing(.counterClockwise)
        encoder.setCullMode(style == .tube ? .back : .none)
        encoder.setVertexBuffer(scene.moves, offset: 0, index: 0)
        encoder.setVertexBuffer(scene.visible, offset: range.lowerBound * 4, index: 1)
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<ToolpathUniforms>.stride, index: 2)
        encoder.setVertexBuffer(palette, offset: 0, index: 3)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<ToolpathUniforms>.stride, index: 0)
        switch style {
        case .tube:
            encoder.drawIndexedPrimitives(type: .triangle, indexCount: 24, indexType: .uint16, indexBuffer: tubeIndices,
                                          indexBufferOffset: 0, instanceCount: range.count)
        case .ribbon:
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: range.count)
        case .ribbonPulled:
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: range.count * 6)
        }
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
