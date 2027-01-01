#if DEBUG
import Foundation
import os
import SlicerEngine
import SwiftUI

/// Measures loading and slicing on this device with the engine of this build (task C0.4). Opened with
/// `-benchmark slicing`; only a real iPhone gives numbers that count. Results go to the screen and the console.
struct SliceBenchmarkScreen: View {
    @State private var model = SliceBenchmark()

    var body: some View {
        List {
            Text(model.status).font(.headline).accessibilityIdentifier(AccessibilityID.Benchmark.status)
            ForEach(model.results, id: \.self) { Text($0).font(.caption.monospacedDigit()) }
        }
        .task {
            UIApplication.shared.isIdleTimerDisabled = true
            await model.run()
        }
    }
}

@Observable
final class SliceBenchmark {
    private(set) var status = "Starting"
    private(set) var results: [String] = []

    func run() async {
        do {
            let engine = try Engines.make()
            if try await !engine.vendors().contains(where: { $0.id == "BBL" && $0.installed }) { try await engine.installVendor(id: "BBL") }
            try await engine.selectPreset(.printer, slot: 0, name: "Bambu Lab X1 Carbon 0.4 nozzle")
            report("engine \(engine.engineVersion), real core \(Engines.hasCore), idle \(Self.megabytes(Memory.footprint)) MB")
            for triangles in [20_000, 200_000, 1_000_000] {
                for process in ["0.20mm Standard @BBL X1C", "0.12mm Fine @BBL X1C"] { try await measure(engine, triangles, process) }
            }
            status = "Finished"
            print("BENCHMARK finished")
        } catch {
            status = "Failed: \(error)"
            print("BENCHMARK failed: \(error)")
        }
    }

    private func measure(_ engine: any SlicerEngine, _ triangles: Int, _ process: String) async throws {
        status = "\(triangles / 1000)k triangles, \(process)"
        let file = try await Task.detached { try Self.bumpySphere(triangles: triangles) }.value
        defer { try? FileManager.default.removeItem(at: file) }
        try await engine.selectPreset(.process, slot: 0, name: process)
        let project = try await engine.createProject()
        let memory = PeakMemory()
        let clock = ContinuousClock()
        let loading = try await clock.measure { try await engine.addFile(file, to: project) }
        let loaded = Memory.footprint
        var result: (any SliceResult)?
        let slicing = try await clock.measure { result = try await engine.slice(project) { _ in } }
        let peak = memory.stop()
        let moves = try result?.preview().moves.count ?? 0
        report("""
            \(triangles / 1000)k triangles, \(process): load \(Self.seconds(loading)) s, slice \(Self.seconds(slicing)) s, \
            \(result?.summary.layers ?? 0) layers, \(moves) moves, loaded \(Self.megabytes(loaded)) MB, peak \(Self.megabytes(peak)) MB, \
            still allowed \(Self.megabytes(Int(os_proc_available_memory()))) MB, thermal \(ProcessInfo.processInfo.thermalState.rawValue)
            """)
        result = nil
        await engine.destroyProject(project)
    }

    private func report(_ line: String) {
        results.append(line)
        print("BENCHMARK \(line)")
    }

    private static func seconds(_ duration: Duration) -> String { String(format: "%.1f", duration / .seconds(1)) }
    private static func megabytes(_ bytes: Int) -> Int { bytes / 1_048_576 }

    /// A sphere of 120 mm with bumps, flattened below so that it stands: many short lines, as in a figure.
    nonisolated static func bumpySphere(triangles: Int) throws -> URL {
        let rings = Int((Double(triangles) / 4).squareRoot()), sectors = rings * 2
        func point(_ ring: Int, _ sector: Int) -> SIMD3<Float> {
            let theta = Float(ring) / Float(rings) * .pi, phi = Float(sector % sectors) / Float(sectors) * 2 * .pi
            let radius = 58 + 2 * sin(theta * 24) * sin(phi * 24)
            return SIMD3(radius * sin(theta) * cos(phi), radius * sin(theta) * sin(phi), max(radius * cos(theta), -50))
        }
        var data = Data(count: 80)
        let count = rings * sectors * 2
        data.reserveCapacity(84 + 50 * count)
        withUnsafeBytes(of: UInt32(count).littleEndian) { data.append(contentsOf: $0) }
        for ring in 0..<rings {
            for sector in 0..<sectors {
                let a = point(ring, sector), b = point(ring + 1, sector), c = point(ring + 1, sector + 1), d = point(ring, sector + 1)
                for corners in [[a, b, c], [a, c, d]] {
                    data.append(contentsOf: [UInt8](repeating: 0, count: 12)) // the engine works the normal out itself
                    for corner in corners {
                        for value in [corner.x, corner.y, corner.z] { withUnsafeBytes(of: value.bitPattern.littleEndian) { data.append(contentsOf: $0) } }
                    }
                    data.append(contentsOf: [0, 0])
                }
            }
        }
        let url = URL.temporaryDirectory.appending(path: "sphere-\(triangles).stl")
        try data.write(to: url)
        return url
    }
}

enum Memory {
    /// What iOS charges to the app, in bytes.
    nonisolated static var footprint: Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return result == KERN_SUCCESS ? Int(info.phys_footprint) : 0
    }
}

/// Samples the footprint every 20 ms.
private final class PeakMemory: Sendable {
    private let peak = OSAllocatedUnfairLock(initialState: 0)
    private let sampler: Task<Void, Never>

    init() {
        let peak = peak
        sampler = Task.detached(priority: .high) {
            while !Task.isCancelled {
                let now = Memory.footprint
                peak.withLock { $0 = max($0, now) }
                try? await Task.sleep(for: .milliseconds(20))
            }
        }
    }

    func stop() -> Int {
        sampler.cancel()
        return peak.withLock { $0 }
    }
}
#endif
