import CSlicerCore
import Metal
import simd
import SlicerEngine
import Testing
@testable import SlicerRenderer

/// Draws offscreen and looks at the pixels.
struct ToolpathRendererTests {
    private let device: any MTLDevice
    private let renderer: ToolpathRenderer

    init() throws {
        device = try #require(MTLCreateSystemDefaultDevice())
        renderer = try ToolpathRenderer(device: device)
    }

    private struct Image {
        let size: Int
        let pixels: [SIMD4<UInt8>] // blue, green, red, alpha
        subscript(x: Int, y: Int) -> SIMD4<UInt8> { pixels[y * size + x] }
        /// Share of pixels that are not background.
        var coverage: Double { Double(pixels.count { $0.x > 0 || $0.y > 0 || $0.z > 0 }) / Double(pixels.count) }
    }

    private func image(_ scene: ToolpathScene, _ style: ToolpathStyle, _ camera: ToolpathCamera, layers: Range<Int>? = nil, size: Int = 256) throws -> Image {
        func texture(_ format: MTLPixelFormat, _ mode: MTLStorageMode) throws -> any MTLTexture {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: size, height: size, mipmapped: false)
            d.usage = [.renderTarget, .shaderRead]
            d.storageMode = mode
            return try #require(device.makeTexture(descriptor: d))
        }
        let color = try texture(ToolpathRenderer.colorFormat, .shared), depth = try texture(ToolpathRenderer.depthFormat, .private)
        let commands = try #require(device.makeCommandQueue()?.makeCommandBuffer())
        let pass = ToolpathRenderer.passDescriptor(color: color, depth: depth, background: MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1))
        let encoder = try #require(commands.makeRenderCommandEncoder(descriptor: pass))
        renderer.draw(scene, style: style, camera: camera, aspect: 1, layers: layers, into: encoder)
        encoder.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        #expect(commands.error == nil)
        var pixels = [SIMD4<UInt8>](repeating: .zero, count: size * size)
        color.getBytes(&pixels, bytesPerRow: size * 4, from: MTLRegionMake2D(0, 0, size, size), mipmapLevel: 0)
        return Image(size: size, pixels: pixels)
    }

    private func cubeResult() async throws -> any SliceResult {
        let engine = try MockEngine(behavior: .instant)
        let project = try await engine.createProject()
        try await engine.addFile(try #require(MockFixtures.modelURL("cube-20mm.stl")), to: project)
        return try await engine.slice(project) { _ in }
    }

    /// The cube stands at 118...138 on the plate and is 20 mm high.
    private let cubeCamera = ToolpathCamera.fitting(min: [118, 118, 0], max: [138, 138, 20], aspect: 1)

    @Test func usesTheEnginesMemory() async throws {
        let preview = try await cubeResult().preview()
        let scene = try #require(ToolpathScene(preview: preview, device: device))
        #if !targetEnvironment(simulator)
        #expect(scene.isZeroCopy)
        #expect(scene.moves.contents() == UnsafeMutableRawPointer(mutating: preview.moves.baseAddress))
        #endif
        #expect(scene.drawnCount == preview.moves.count { $0.move == PreviewMoveType.extrude.rawValue })
        let shell = try #require(ToolpathScene(preview: preview, content: .shell, device: device))
        #expect(shell.drawnCount > 0 && shell.drawnCount < scene.drawnCount)
    }

    @Test(arguments: ToolpathStyle.allCases)
    func drawsACube(style: ToolpathStyle) async throws {
        let scene = try #require(ToolpathScene(preview: try await cubeResult().preview(), device: device))
        let picture = try image(scene, style, cubeCamera)
        // Solid in the middle, in the orange of outer walls or the red of the top; nothing in the corners.
        let middle = picture[128, 128]
        #expect(middle.z > 100 && middle.z > middle.x)
        #expect(picture[2, 2] == SIMD4(0, 0, 0, 255) && picture[253, 2] == SIMD4(0, 0, 0, 255))
        #expect(picture.coverage > 0.2 && picture.coverage < 0.6)
    }

    @Test func stylesAgreeOnTheShape() async throws {
        let scene = try #require(ToolpathScene(preview: try await cubeResult().preview(), device: device))
        let coverage = try ToolpathStyle.allCases.map { try image(scene, $0, cubeCamera).coverage }
        #expect(coverage.max()! - coverage.min()! < 0.01, "\(coverage)")
        // The two strips are the same geometry.
        #expect(try image(scene, .ribbon, cubeCamera).pixels == image(scene, .ribbonPulled, cubeCamera).pixels)
    }

    @Test func layerRangeCutsThePrint() async throws {
        let scene = try #require(ToolpathScene(preview: try await cubeResult().preview(), device: device))
        let full = try image(scene, .ribbon, cubeCamera).coverage
        let half = try image(scene, .ribbon, cubeCamera, layers: 0..<50).coverage
        let none = try image(scene, .ribbon, cubeCamera, layers: 0..<0).coverage
        #expect(none == 0 && half > 0.05 && half < full * 0.9)
    }

    @Test func seenFromAboveTheCubeIsWhereItShouldBe() async throws {
        let scene = try #require(ToolpathScene(preview: try await cubeResult().preview(), content: .shell, device: device))
        let camera = ToolpathCamera(target: [128, 128, 20], distance: 100, yaw: -.pi / 2, pitch: 1.5)
        let picture = try image(scene, .ribbon, camera, layers: 99..<100)
        // 20 mm at 100 mm distance with a field of view of 45 degrees cover about 24% of the height.
        let lit = (0..<256).filter { picture[$0, 128].z > 0 }
        #expect(abs(lit.count - 61) <= 4, "\(lit.count)")
        #expect(abs((lit.first! + lit.last!) / 2 - 128) <= 2)
    }

    @Test(arguments: [10_000, 123_456])
    func stressDataIsConsistent(count: Int) throws {
        let preview = PreviewData.stress(moveCount: count)
        #expect(preview.moves.count == count)
        #expect(preview.layers.reduce(0) { $0 + Int($1.move_count) } == count)
        #expect(preview.moves.allSatisfy { $0.x.isFinite && $0.x > 0 && $0.x < 256 && $0.y > 0 && $0.y < 256 })
        // Ready for a Metal buffer without a copy.
        #expect(Int(bitPattern: preview.moves.baseAddress) % Int(getpagesize()) == 0)
        #expect(try #require(ToolpathScene(preview: preview, device: device)).drawnCount > count * 9 / 10)
    }
}
