import os
import CSlicerCore
import Metal
import simd
import SlicerEngine
import Testing
@testable import SlicerRenderer

/// Draws offscreen and looks at the pixels.
struct SceneRendererTests {
    private let device: any MTLDevice
    private let renderer: SceneRenderer

    init() throws {
        device = try #require(MTLCreateSystemDefaultDevice())
        renderer = try SceneRenderer(device: device)
    }

    private struct Image {
        let size: Int
        let pixels: [SIMD4<UInt8>] // blue, green, red, alpha
        subscript(x: Int, y: Int) -> SIMD4<UInt8> { pixels[y * size + x] }
        /// Share of pixels that are not background.
        var coverage: Double { Double(pixels.count { $0.x > 0 || $0.y > 0 || $0.z > 0 }) / Double(pixels.count) }
        /// How much neighbours in a column differ, on average: high for flicker and moiré.
        var roughness: Double {
            var sum = 0, n = 0
            for x in 0..<size { for y in 1..<size where self[x, y].w > 0 && self[x, y].z > 40 && self[x, y - 1].z > 40 {
                sum += abs(Int(self[x, y].z) - Int(self[x, y - 1].z)); n += 1
            } }
            return n == 0 ? 0 : Double(sum) / Double(n)
        }
    }

    private func image(_ content: SceneContent, _ camera: Camera, size: Int = 256) throws -> Image {
        func texture(_ format: MTLPixelFormat, _ mode: MTLStorageMode) throws -> any MTLTexture {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: size, height: size, mipmapped: false)
            d.usage = [.renderTarget, .shaderRead]
            d.storageMode = mode
            return try #require(device.makeTexture(descriptor: d))
        }
        let pass = MTLRenderPassDescriptor()
        let color = try texture(SceneRenderer.colorFormat, .shared)
        pass.colorAttachments[0].texture = color
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        pass.depthAttachment.texture = try texture(SceneRenderer.depthFormat, .private)
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 0
        let commands = try #require(device.makeCommandQueue()?.makeCommandBuffer())
        let encoder = try #require(commands.makeRenderCommandEncoder(descriptor: pass))
        renderer.draw(content, camera: camera, width: size, height: size, into: encoder)
        encoder.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        #expect(commands.error == nil)
        var pixels = [SIMD4<UInt8>](repeating: .zero, count: size * size)
        color.getBytes(&pixels, bytesPerRow: size * 4, from: MTLRegionMake2D(0, 0, size, size), mipmapLevel: 0)
        return Image(size: size, pixels: pixels)
    }

    /// A cube of 20 mm in the middle of the plate, at 118...138, sliced.
    private func cube() async throws -> (plate: BuildPlate, mesh: ObjectMesh, preview: PreviewData) {
        let engine = try MockEngine(behavior: .instant)
        let project = try await engine.createProject()
        try await engine.addFile(try #require(MockFixtures.modelURL("cube-20mm.stl")), to: project)
        let object = try #require(try await engine.objects(in: project).first)
        return (try await engine.plate(), try await engine.mesh(of: object.id, in: project),
                try await engine.slice(project) { _ in }.preview())
    }

    private let cubeCamera = Camera.fitting(min: [118, 118, 0], max: [138, 138, 20], aspect: 1)

    private func content(_ scene: ToolpathScene, layers: Range<Int>? = nil, isReduced: Bool = false) -> SceneContent {
        var content = SceneContent()
        content.toolpaths = scene
        content.layers = layers
        content.isReduced = isReduced
        return content
    }

    // MARK: Toolpaths

    @Test func usesTheEnginesMemory() async throws {
        let preview = try await cube().preview
        let scene = try #require(ToolpathScene(preview: preview, device: device))
        #if !targetEnvironment(simulator)
        #expect(scene.isZeroCopy)
        #expect(scene.moves.contents() == UnsafeMutableRawPointer(mutating: preview.moves.baseAddress))
        #endif
        #expect(scene.lineCount == preview.moves.count { $0.move == PreviewMoveType.extrude.rawValue })
        #expect(!scene.canReduce)
    }

    @Test func drawsASlicedCube() async throws {
        let scene = try #require(ToolpathScene(preview: try await cube().preview, device: device))
        let picture = try image(content(scene), cubeCamera)
        // Solid in the middle, in the orange of outer walls or the red of the top; nothing in the corners.
        let middle = picture[128, 128]
        #expect(middle.z > 100 && middle.z > middle.x)
        #expect(picture[2, 2] == SIMD4(0, 0, 0, 255) && picture[253, 2] == SIMD4(0, 0, 0, 255))
        #expect(picture.coverage > 0.2 && picture.coverage < 0.6)
    }

    @Test func layerRangeCutsThePrint() async throws {
        let scene = try #require(ToolpathScene(preview: try await cube().preview, device: device))
        let full = try image(content(scene), cubeCamera).coverage
        let half = try image(content(scene, layers: 0..<50), cubeCamera).coverage
        #expect(try image(content(scene, layers: 0..<0), cubeCamera).coverage == 0)
        #expect(half > 0.05 && half < full * 0.9)
        #expect(try image(content(scene, layers: 0..<500), cubeCamera).coverage == full)
    }

    /// Fewer lines, but the same picture from outside, also where the slider cuts the print.
    @Test func aLayerCanBeCutAtAMove() async throws {
        let scene = try #require(ToolpathScene(preview: try await cube().preview, device: device))
        let layer = scene.preview.layers[49], first = Int(layer.first_move), last = first + Int(layer.move_count) - 1
        func image(upTo move: Int?) throws -> Image {
            var cut = content(scene, layers: 49..<50)
            cut.lastMove = move
            return try self.image(cut, cubeCamera)
        }
        let all = try image(upTo: nil).coverage
        #expect(try image(upTo: first - 1).coverage == 0)
        #expect(try image(upTo: last).coverage == all)
        let half = try image(upTo: (first + last) / 2).coverage
        #expect(half > 0 && half < all)
        // A mark is on top of the lines.
        var marked = content(scene)
        marked.marks = [[128, 128, 10]]
        let plain = try self.image(content(scene), cubeCamera), picture = try self.image(marked, cubeCamera)
        #expect((0..<256).contains { x in (0..<256).contains { y in picture[x, y] != plain[x, y] } })
    }

    @Test(arguments: [nil, 0..<50] as [Range<Int>?])
    func theReducedPictureLooksTheSame(layers: Range<Int>?) async throws {
        let scene = try #require(ToolpathScene(preview: try await cube().preview, device: device, reduceAbove: 1500))
        #expect(scene.canReduce)
        // Part of the print is left out, but not its top.
        let first = scene.firstDetailedLayer(of: layers ?? 0..<100)
        #expect(first > 10 && first < (layers?.upperBound ?? 100) - 1, "\(first)")
        #expect(try #require(scene.outside).count < scene.lineCount / 2)
        let full = try image(content(scene, layers: layers), cubeCamera)
        let reduced = try image(content(scene, layers: layers, isReduced: true), cubeCamera)
        let different = zip(full.pixels, reduced.pixels).count { abs(Int($0.z) - Int($1.z)) > 24 }
        #expect(Double(different) / Double(full.pixels.count) < 0.01, "\(different) pixels")
    }

    @Test func hiddenLinesAreNotDrawn() async throws {
        let scene = try #require(ToolpathScene(preview: try await cube().preview, device: device))
        var content = content(scene)
        let full = try image(content, cubeCamera).coverage
        content.style.hidden = [.outerWall, .innerWall]
        #expect(try image(content, cubeCamera).coverage < full)
        content.style.hidden = Set(PreviewRole.allCases)
        #expect(try image(content, cubeCamera).coverage == 0)
    }

    @Test func colorsFollowTheSpeed() async throws {
        let scene = try #require(ToolpathScene(preview: try await cube().preview, device: device))
        var content = content(scene)
        content.style.coloring = .speed
        // The mock prints the first layer with 50 mm/s and inner walls with 300.
        #expect(scene.statistics.range(of: .speed) == 50...300)
        #expect(scene.statistics.range(of: .lineType) == nil)
        let camera = Camera(target: [128, 128, 0], distance: 60, yaw: -.pi / 2, pitch: 1.5)
        content.layers = 0..<1
        let slow = try image(content, camera)[128, 128]
        content.layers = 50..<51
        content.style.hidden = [.sparseInfill, .outerWall]
        let picture = try image(content, camera)
        let fast = try #require(picture.pixels.first { $0.y > 60 })
        // Dark blue for slow lines, yellow for fast ones.
        #expect(slow.x > slow.z && fast.z > fast.x && fast.y > slow.y, "\(slow) \(fast)")
    }

    /// The engine gives the values, and the legend needs their range.
    @Test func colorsFollowTheEnginesValues() async throws {
        let engine = try MockEngine(behavior: .instant), project = try await engine.createProject()
        try await engine.addFile(try #require(MockFixtures.modelURL("cube-20mm.stl")), to: project)
        let result = try await engine.slice(project) { _ in }
        let scene = try #require(ToolpathScene(preview: try result.preview(), device: device))
        func draw(_ coloring: ToolpathColoring, _ values: ToolpathValues?) throws -> [SIMD4<UInt8>] {
            var content = content(scene)
            content.style.coloring = coloring
            content.values = values
            let picture = try image(content, cubeCamera)
            return (0..<256).flatMap { y in (0..<256).map { picture[$0, y] } }
        }
        let plain = try draw(.lineType, nil)
        for coloring in ToolpathColoring.allCases where coloring.needsValues {
            let values = try #require(try ToolpathValues(coloring, of: result, device: device)), range = try #require(values.range)
            #expect(range.lowerBound >= 0 && range.upperBound > 0, "\(coloring)")
            #expect(try draw(coloring, values) != plain, "\(coloring)")
            // Until they are there, and for other ones.
            #expect(try draw(coloring, nil) == plain)
        }
        #expect(try ToolpathValues(.speed, of: result, device: device) == nil)
    }

    @Test func statisticsListWhatIsInThePrint() async throws {
        let statistics = ToolpathStatistics(try await cube().preview)
        #expect(statistics.roles.map(\.role) == [.innerWall, .outerWall, .sparseInfill, .solidInfill, .topSurface, .bottomSurface, .skirt])
        #expect(abs(statistics.roles.reduce(0) { $0 + $1.share } - 1) < 0.0001)
        #expect(statistics.range(of: .lineWidth)?.lowerBound == 0.42)
    }

    @Test func seenFromAboveTheCubeIsWhereItShouldBe() async throws {
        let scene = try #require(ToolpathScene(preview: try await cube().preview, device: device))
        let camera = Camera(target: [128, 128, 20], distance: 100, yaw: -.pi / 2, pitch: 1.5)
        let picture = try image(content(scene, layers: 99..<100), camera)
        // 20 mm at 100 mm distance with a field of view of 45 degrees cover about 24% of the height.
        let lit = (0..<256).filter { picture[$0, 128].z > 0 }
        #expect(abs(lit.count - 61) <= 4, "\(lit.count)")
        #expect(abs((lit.first! + lit.last!) / 2 - 128) <= 2)
    }

    /// 250 layers on about 100 pixels: without the far normals this is a moiré pattern.
    @Test func distantLayersDoNotFlicker() throws {
        let scene = try #require(ToolpathScene(preview: .stress(moveCount: 2_500_000), device: device))
        let camera = Camera(target: [128, 128, 25], distance: 500, yaw: -.pi / 2, pitch: 0.15)
        let roughness = try image(content(scene), camera).roughness
        #expect(roughness < 4, "\(roughness)")
    }

    @Test(arguments: [10_000, 123_456])
    func stressDataIsConsistent(count: Int) throws {
        let preview = PreviewData.stress(moveCount: count)
        #expect(preview.moves.count == count)
        #expect(preview.layers.reduce(0) { $0 + Int($1.move_count) } == count)
        #expect(preview.moves.allSatisfy { $0.x.isFinite && $0.x > 0 && $0.x < 256 && $0.y > 0 && $0.y < 256 })
        // Ready for a Metal buffer without a copy.
        #expect(Int(bitPattern: preview.moves.baseAddress) % Int(getpagesize()) == 0)
        #expect(try #require(ToolpathScene(preview: preview, device: device)).lineCount > count * 9 / 10)
    }

    // MARK: Plate and models

    @Test func drawsAModelOnThePlate() async throws {
        let (plate, mesh, _) = try await cube()
        var content = SceneContent()
        content.plate = PlateGeometry(plate: plate, device: device)
        let empty = try image(content, cubeCamera)
        content.meshes = [PlacedMesh(try #require(MeshGeometry(mesh: mesh, device: device)))]
        let picture = try image(content, cubeCamera)
        // The model is green, the plate grey.
        #expect(picture[128, 128].y > picture[128, 128].z + 30)
        #expect(abs(Int(empty[128, 128].y) - Int(empty[128, 128].z)) < 20 && empty.coverage > 0.9)
        let bounds = try #require(content.bounds)
        #expect(bounds.min == [0, 0, 0] && bounds.max == [256, 256, 20])
    }

    /// A modifier is most often inside a model.
    @Test func glassIsSeenInsideAModelAndHidesNothing() async throws {
        let (plate, mesh, _) = try await cube()
        var content = SceneContent()
        content.plate = PlateGeometry(plate: plate, device: device)
        let geometry = try #require(MeshGeometry(mesh: mesh, device: device))
        content.meshes = [PlacedMesh(geometry)]
        content.meshes[0].color = [0, 200, 0, 255]
        let without = try image(content, cubeCamera)
        // Half as large around the middle of the cube, so completely inside.
        var inside = matrix_identity_float4x4
        for i in 0..<3 { inside[i][i] = 0.5 }
        inside[3] = [64, 64, 5, 1]
        var glass = PlacedMesh(geometry, transform: inside)
        glass.color = [255, 0, 0, 255]
        glass.isGlass = true
        // The order does not matter.
        content.meshes.insert(glass, at: 0)
        let with = try image(content, cubeCamera)
        // Blue comes first.
        #expect(with[128, 128].z > without[128, 128].z + 40 && with[128, 128].y > 60, "red, and the green around it: \(with[128, 128]), \(without[128, 128])")
        #expect(with.coverage == without.coverage && with[2, 2] == without[2, 2])
    }

    @Test func aModelIsDrawnAndTouchedWhereItWasMoved() async throws {
        let geometry = try #require(MeshGeometry(mesh: try await cube().mesh, device: device))
        var transform = matrix_identity_float4x4
        transform.columns.3 = SIMD4(50, 0, 0, 1)
        var content = SceneContent()
        content.meshes = [PlacedMesh(geometry, transform: transform)]
        // From above, 256 points wide: the cube is right of the middle now.
        let camera = Camera(target: [128, 128, 0], distance: 300, yaw: -.pi / 2, pitch: 1.55)
        let picture = try image(content, camera)
        let lit = (0..<256).filter { picture[$0, 128].y > 0 }
        let middle = (try #require(lit.first) + lit.last!) / 2
        #expect(picture[128, 128].y == 0 && middle > 150)
        func touch(_ x: Int, _ y: Int = 128) -> Float? { geometry.hit(camera.ray(at: [Float(x), Float(y)], width: 256, height: 256), transform) }
        #expect(touch(128) == nil && touch(middle, 20) == nil)
        // The top is 20 mm above the plate.
        #expect(abs(try #require(touch(middle)) - 280) < 8)
        let bounds = content.meshes[0].bounds
        #expect(simd_distance(bounds.min, [168, 118, 0]) < 0.01 && simd_distance(bounds.max, [188, 138, 20]) < 0.01)
    }

    @Test func aRayMeetsThePlate() throws {
        let camera = Camera(target: [100, 120, 0], distance: 200)
        let point = try #require(camera.ray(at: [150, 200], width: 300, height: 400).point(atHeight: 0))
        #expect(simd_distance(point, [100, 120, 0]) < 0.01)
        #expect(Ray(origin: [0, 0, 5], direction: [0, 0, 1]).point(atHeight: 0) == nil)
    }

    /// Controls lie on the right of the view. The target is in the middle of what is left, for the eye and for the finger.
    @Test func theTargetIsBesideWhatCoversTheView() async throws {
        var content = SceneContent(), camera = cubeCamera
        content.meshes = [PlacedMesh(try #require(MeshGeometry(mesh: try await cube().mesh, device: device)))]
        func middle(_ camera: Camera) throws -> Int {
            let picture = try image(content, camera), empty = picture[0, 0]
            let lit = (0..<256).filter { picture[$0, 128] != empty }
            return (try #require(lit.first) + lit.last!) / 2
        }
        let before = try middle(camera)
        camera.covered = 0.25
        #expect(abs(try middle(camera) - (before - 32)) <= 2)
        let point = try #require(camera.ray(at: [96, 128], width: 256, height: 256).point(atHeight: camera.target.z))
        #expect(simd_distance(point, camera.target) < 0.01)
    }

    @Test func gridStaysInsideThePlate() {
        let square = PlateGeometry.gridLines([[0, 0], [30, 0], [30, 20], [0, 20]], spacing: 10, z: 0)
        // Lines at x = 10 and 20 and at y = 10, and four sides.
        #expect(square.count / 6 == 2 + 1 + 4)
        let circle = (0..<64).map { i -> SIMD2<Float> in
            let angle = Float(i) / 32 * .pi
            return SIMD2(100 + 100 * cos(angle), 100 + 100 * sin(angle))
        }
        let points = PlateGeometry.gridLines(circle, spacing: 10, z: 0)
        for i in stride(from: 0, to: points.count, by: 3) {
            let point = SIMD2<Float>(points[i], points[i + 1])
            #expect(simd_distance(point, SIMD2<Float>(100, 100)) < 100.01)
        }
    }

    // MARK: Pictures

    @Test(arguments: [(128, 128), (300, 200), (48, 48)])
    func picturesShowTheModelsOnly(width: Int, height: Int) async throws {
        let renderer = try SceneRenderer(device: device, sampleCount: 4), queue = try #require(device.makeCommandQueue())
        let geometry = try #require(MeshGeometry(mesh: try await cube().mesh, device: device))
        let mesh = PlacedMesh(geometry, isSelected: true)
        let picture = try #require(renderer.picture(of: [mesh], width: width, height: height, queue: queue))
        #expect(picture.rgba.count == width * height * 4)
        func pixel(_ x: Int, _ y: Int) -> [UInt8] { Array(picture.rgba[(y * width + x) * 4..<(y * width + x) * 4 + 4]) }
        // Empty around the model, and green like every model that is not selected.
        #expect(pixel(0, 0) == [0, 0, 0, 0] && pixel(width - 1, height - 1) == [0, 0, 0, 0])
        let middle = pixel(width / 2, height / 2)
        #expect(middle[3] == 255 && middle[1] > middle[0] + 30)
        let covered = stride(from: 3, to: picture.rgba.count, by: 4).count { picture.rgba[$0] > 0 }
        #expect(Double(covered) / Double(width * height) > 0.15)
        // Half covered edges keep the colour of the model and do not get dark.
        for i in stride(from: 0, to: picture.rgba.count, by: 4) where picture.rgba[i + 3] > 60 && picture.rgba[i + 3] < 200 {
            #expect(picture.rgba[i + 1] > 100)
        }
        #expect(picture.cgImage?.width == width)
        #expect(renderer.picture(of: [], width: width, height: height, queue: queue) == nil)
    }

    /// The four pictures of a file for a printer. Programs read the flat ones, so their colours have to be exact.
    @Test(arguments: PlatePicture.View.allCases) func picturesForAPrinter(view: PlatePicture.View) async throws {
        let renderer = try SceneRenderer(device: device, sampleCount: 4), queue = try #require(device.makeCommandQueue())
        let engine = try MockEngine(behavior: .instant), project = try await engine.createProject()
        for (x, y) in [(40.0, 40.0), (200, 180)] {
            try await engine.addFile(try #require(MockFixtures.modelURL("cube-20mm.stl")), to: project)
            try await engine.placeObject(try #require(try await engine.objects(in: project).last).id, at: ObjectPlacement(position: [x, y, 0]), in: project)
        }
        var meshes: [ObjectID: (geometry: MeshGeometry, matrix: simd_double4x4)] = [:]
        for object in try await engine.objects(in: project) {
            meshes[object.id] = (try #require(MeshGeometry(mesh: try await engine.mesh(of: object.id, in: project), device: device)), object.matrix)
        }
        let drawn = OSAllocatedUnfairLock(initialState: [PlatePicture.View: (PlatePicture, Picture?)]())
        let all = meshes
        _ = try await engine.slice(project, pictures: { picture in
            let image = renderer.picture(picture, of: all, queue: queue)
            drawn.withLock { $0[picture.view] = (picture, image) }
            return image?.rgba
        }) { _ in }
        let (wanted, image) = try #require(drawn.withLock { $0[view] }), rgba = try #require(image).rgba
        func pixel(_ x: Int, _ y: Int) -> [UInt8] { let i = (y * wanted.width + x) * 4; return Array(rgba[i..<i + 4]) }
        #expect(pixel(0, 0) == [0, 0, 0, 0])
        let colors = Set(stride(from: 0, to: rgba.count, by: 4).map { Array(rgba[$0..<$0 + 4]) })
        let given = Set(wanted.objects.map { [$0.color.x, $0.color.y, $0.color.z, $0.color.w] })
        switch view {
        case .frontFlat, .topFlat: #expect(colors == given.union([[0, 0, 0, 0]]))
        case .front: #expect(colors.count > 3) // three sides in different light
        case .top: #expect(colors.count > 1)
        }
        if view == .top || view == .topFlat {
            // From above, the first cube is at the lower left: 40 of 256 mm from both edges.
            let at = Int(40.0 / 256 * 512)
            #expect(pixel(at, 511 - at)[3] == wanted.objects[0].color.w && pixel(at, at)[3] == 0)
            #expect(pixel(Int(200.0 / 256 * 512), 511 - Int(180.0 / 256 * 512))[3] == wanted.objects[1].color.w)
            // As large as it is: 20 mm are 40 points.
            let width = (0..<256).count { pixel($0, 511 - at)[3] > 128 }
            #expect(abs(width - 40) <= 1)
        }
    }

    /// The engine will ask for pictures on its own threads.
    @Test func picturesCanBeDrawnOnSeveralThreads() async throws {
        let renderer = try SceneRenderer(device: device, sampleCount: 4), queue = try #require(device.makeCommandQueue())
        let mesh = PlacedMesh(try #require(MeshGeometry(mesh: try await cube().mesh, device: device)))
        let first = renderer.picture(of: [mesh], width: 64, height: 64, queue: queue)?.rgba
        await withTaskGroup(of: [UInt8]?.self) { group in
            for _ in 0..<8 { group.addTask { renderer.picture(of: [mesh], width: 64, height: 64, queue: queue)?.rgba } }
            for await rgba in group { #expect(rgba == first && rgba != nil) }
        }
    }

    // MARK: Camera

    @Test func gesturesMoveTheCamera() {
        var camera = Camera(target: [128, 128, 0], distance: 300, yaw: -.pi / 2, pitch: 0.5)
        camera.orbit(by: [0, 10_000])
        #expect(camera.pitch < .pi / 2)
        camera.orbit(by: [0, -10_000])
        #expect(camera.pitch > -.pi / 2)
        camera.zoom(by: 2)
        #expect(camera.distance == 150)
        camera.zoom(by: 1000)
        #expect(camera.distance == 5)

        // From the front, moving the fingers right moves the picture right, so the camera looks further left.
        camera = Camera(target: [128, 128, 0], distance: 300, yaw: -.pi / 2, pitch: 0.5)
        camera.pan(by: [100, 0], height: 800)
        #expect(camera.target.x < 128 && abs(camera.target.y - 128) < 0.01)
    }
}
