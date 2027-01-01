#if DEBUG
import MetalKit
import os
import SlicerEngine
import SlicerRenderer
import SwiftUI

/// Spike A0.3: draws large synthetic prints and measures time and memory. Opened with `-benchmark toolpaths`; only a
/// real iPhone gives numbers that count. Results go to the screen, the console and Documents/toolpath-benchmark.json.
struct ToolpathBenchmarkScreen: View {
    @State private var model = ToolpathBenchmark()

    var body: some View {
        VStack(spacing: 0) {
            BenchmarkCanvas(benchmark: model).ignoresSafeArea(edges: .top)
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    Text(model.status).font(.headline).accessibilityIdentifier(AccessibilityID.Benchmark.status)
                    ForEach(model.results) { r in
                        Text(r.summary).font(.caption.monospacedDigit())
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
            }
            .frame(height: 260)
        }
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
    }
}

struct BenchmarkResult: Codable, Identifiable {
    let moves: Int
    let content: String
    let view: String
    let drawn: Int
    /// Milliseconds the GPU worked on a frame.
    let gpuMedian: Double
    let gpuWorst: Double
    /// Frames that reached the screen in a second.
    let framesPerSecond: Double
    /// Memory charged to the app, and what iOS still allows, in megabytes.
    let footprint: Double
    let available: Double
    let thermalState: Int
    let preparation: Double

    var id: String { "\(moves)-\(content)-\(view)" }
    var summary: String {
        "\(moves / 1_000_000)M \(content) \(view): GPU \(String(format: "%.1f", gpuMedian)) ms, \(String(format: "%.0f", framesPerSecond)) fps, \(Int(footprint)) MB"
    }
}

@Observable
final class ToolpathBenchmark: NSObject, MTKViewDelegate {
    private(set) var status = "Preparing"
    private(set) var results: [BenchmarkResult] = []

    private struct Step {
        let moves: Int
        let isReduced: Bool
        let close: Bool
    }

    /// `step` tells late frames of the previous step apart.
    private struct Sample { var step: Int; var gpu: Double; var presented: Double }

    @ObservationIgnored let device = MTLCreateSystemDefaultDevice()!
    @ObservationIgnored private lazy var renderer = try! SceneRenderer(device: device)
    @ObservationIgnored private lazy var queue = device.makeCommandQueue()!
    @ObservationIgnored private var steps: [Step] = [1_000_000, 5_000_000, 10_000_000].flatMap { moves in
        [false, true].flatMap { isReduced in [false, true].map { Step(moves: moves, isReduced: isReduced, close: $0) } }
    }
    @ObservationIgnored private var scene: ToolpathScene?
    @ObservationIgnored private var sceneStep: Step?
    @ObservationIgnored private var preparation = 0.0
    @ObservationIgnored private var frame = 0
    @ObservationIgnored private var finished = false
    @ObservationIgnored private let samples = OSAllocatedUnfairLock<[Sample]>(initialState: [])
    @ObservationIgnored private let inFlight = DispatchSemaphore(value: 3)
    private static let warmUp = 20, measured = 90

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard !finished else { return }
        guard let step = steps.first else { return finish() }
        if scene == nil || sceneStep?.moves != step.moves { prepare(step) }
        guard let scene, let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable else { return }

        inFlight.wait()
        let commands = queue.makeCommandBuffer()!
        let encoder = commands.makeRenderCommandEncoder(descriptor: pass)!
        let aspect = Float(view.drawableSize.width / view.drawableSize.height)
        let top = scene.preview.layers.last?.z ?? 1
        var camera = Camera.fitting(min: [30, 30, 0], max: [226, 226, top], aspect: aspect, yaw: Float(frame) * 0.02)
        if step.close {
            // A hand's width of the wall fills the screen.
            camera.target = SIMD3(128 + 75 * cos(camera.yaw), 128 + 75 * sin(camera.yaw), top * 0.8)
            camera.distance = 25
        }
        var content = SceneContent()
        content.toolpaths = scene
        content.isReduced = step.isReduced
        renderer.draw(content, camera: camera, width: Int(view.drawableSize.width), height: Int(view.drawableSize.height), into: encoder)
        encoder.endEncoding()
        let isMeasured = frame >= Self.warmUp, number = results.count
        #if !targetEnvironment(simulator) // not available there
        drawable.addPresentedHandler { [samples] drawable in
            let time = drawable.presentedTime
            if isMeasured && time > 0 { samples.withLock { $0.append(Sample(step: number, gpu: 0, presented: time)) } }
        }
        #endif
        commands.addCompletedHandler { [samples, inFlight] buffer in
            let gpu = (buffer.gpuEndTime - buffer.gpuStartTime) * 1000
            if isMeasured { samples.withLock { $0.append(Sample(step: number, gpu: gpu, presented: 0)) } }
            inFlight.signal()
        }
        commands.present(drawable)
        commands.commit()

        frame += 1
        if frame == Self.warmUp + Self.measured {
            commands.waitUntilCompleted()
            record(step, scene)
            steps.removeFirst()
            frame = 0
            samples.withLock { $0 = [] }
        }
    }

    private func prepare(_ step: Step) {
        status = "Preparing \(step.moves / 1_000_000) million moves"
        scene = nil
        let start = CACurrentMediaTime()
        scene = ToolpathScene(preview: .stress(moveCount: step.moves), device: device, reduceAbove: step.moves > 1_500_000 ? 1_500_000 : 0)
        preparation = CACurrentMediaTime() - start
        sceneStep = step
        status = "Measuring \(step.moves / 1_000_000) million moves"
    }

    private func record(_ step: Step, _ scene: ToolpathScene) {
        let number = results.count
        let all = samples.withLock { $0 }.filter { $0.step == number }
        let gpu = all.map(\.gpu).filter { $0 > 0 }.sorted(), shown = all.map(\.presented).filter { $0 > 0 }.sorted()
        let span = (shown.last ?? 0) - (shown.first ?? 0)
        let result = BenchmarkResult(
            moves: step.moves, content: step.isReduced ? "reduced" : "all", view: step.close ? "close" : "whole",
            drawn: scene.lineCount, gpuMedian: gpu.isEmpty ? 0 : gpu[gpu.count / 2], gpuWorst: gpu.last ?? 0,
            framesPerSecond: span > 0 ? Double(shown.count - 1) / span : 0, footprint: Self.footprint(),
            available: Double(os_proc_available_memory()) / 1_048_576, thermalState: ProcessInfo.processInfo.thermalState.rawValue,
            preparation: preparation)
        results.insert(result, at: 0)
        print("BENCHMARK \(result.summary), worst \(String(format: "%.1f", result.gpuWorst)) ms, available \(Int(result.available)) MB, zero copy \(scene.isZeroCopy), prepared in \(String(format: "%.2f", preparation)) s, thermal \(result.thermalState)")
    }

    private func finish() {
        finished = true
        scene = nil
        status = "Finished"
        var info = utsname()
        uname(&info)
        let machine = withUnsafeBytes(of: &info.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        struct Report: Encodable { let machine: String; let system: String; let gpu: String; let results: [BenchmarkResult] }
        let report = Report(machine: machine, system: UIDevice.current.systemVersion, gpu: device.name, results: results.reversed())
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(report) {
            try? data.write(to: URL.documentsDirectory.appending(path: "toolpath-benchmark.json"))
        }
        print("BENCHMARK finished on \(machine), iOS \(report.system), \(device.name)")
    }

    private static func footprint() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return result == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
    }
}

private struct BenchmarkCanvas: UIViewRepresentable {
    let benchmark: ToolpathBenchmark

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: benchmark.device)
        view.colorPixelFormat = SceneRenderer.colorFormat
        view.depthStencilPixelFormat = SceneRenderer.depthFormat
        view.clearDepth = 0
        view.clearColor = MTLClearColor(red: 0.02, green: 0.02, blue: 0.03, alpha: 1)
        view.preferredFramesPerSecond = 120
        view.delegate = benchmark
        return view
    }

    func updateUIView(_ view: MTKView, context: Context) {}
}
#endif
