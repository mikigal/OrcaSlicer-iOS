import SlicerEngine
import SwiftUI
import UniformTypeIdentifiers

// Slices a model with the engine this build has, without the real screens. Debug builds only; delete it when the plate
// and preview screens can do the same.

extension View {
    /// Adds the button that opens the engine check. Does nothing in release builds.
    func engineCheckButton() -> some View {
        #if DEBUG
        toolbar {
            NavigationLink {
                EngineCheckScreen()
            } label: {
                Label("Engine Check", systemImage: "stethoscope")
            }
            .accessibilityIdentifier(AccessibilityID.EngineCheck.open)
        }
        #else
        self
        #endif
    }
}

#if DEBUG
@Observable final class EngineCheck {
    /// The core allows one engine at a time, so it stays for as long as the app runs.
    static let shared = EngineCheck()

    private(set) var engine: (any SlicerEngine)?
    private(set) var selection: PresetSelection?
    private(set) var objects: [ModelObject] = []
    private(set) var progress: SliceProgress?
    private(set) var output: Output?
    private(set) var failure: String?
    private(set) var isWorking = false
    private var project: ProjectID?
    private var slicing: Task<Void, Never>?

    struct Output {
        let summary: SliceSummary
        let moves: Int
        let duration: Duration
        let file: URL
    }

    /// Opens the engine and selects a printer, which the core does not remember between launches yet.
    func start() async {
        guard engine == nil else { return }
        await run {
            let engine = try Engines.make()
            if try await !engine.vendors().contains(where: { $0.id == "BBL" && $0.installed }) {
                try await engine.installVendor(id: "BBL")
            }
            try await engine.selectPreset(.printer, slot: 0, name: "Bambu Lab X1 Carbon 0.4 nozzle")
            self.selection = try await engine.selection()
            self.engine = engine
        }
    }

    func open(_ url: URL) async {
        guard let engine else { return }
        await run {
            let isScoped = url.startAccessingSecurityScopedResource()
            defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
            let project = try await engine.createProject()
            do {
                try await engine.addFile(url, to: project)
            } catch {
                await engine.destroyProject(project)
                throw error
            }
            if let old = self.project { await engine.destroyProject(old) }
            self.project = project
            self.output = nil
            self.objects = try await engine.objects(in: project)
        }
    }

    func slice() {
        guard let engine, let project else { return }
        slicing = Task {
            await run {
                self.output = nil
                let start = ContinuousClock.now
                let result = try await engine.slice(project) { step in
                    Task { @MainActor in
                        // Steps can arrive out of order here.
                        if self.isWorking, step.percent >= self.progress?.percent ?? 0 { self.progress = step }
                    }
                }
                let duration = ContinuousClock.now - start
                let file = URL.temporaryDirectory.appending(path: result.summary.filename)
                try result.exportGCode(to: file)
                self.output = Output(summary: result.summary, moves: try result.preview().moves.count, duration: duration, file: file)
            }
        }
    }

    func cancel() {
        slicing?.cancel()
    }

    private func run(_ work: () async throws -> Void) async {
        guard !isWorking else { return }
        isWorking = true
        failure = nil
        do { try await work() } catch { failure = "\(error)" }
        progress = nil
        isWorking = false
    }
}

struct EngineCheckScreen: View {
    private let check = EngineCheck.shared
    @State private var isImporting = false

    private static let types = ["stl", "obj", "3mf", "step", "stp"].compactMap { UTType(filenameExtension: $0) }

    var body: some View {
        List {
            Section("Model") {
                ForEach(check.objects) { object in
                    LabeledContent(object.name, value: "\(object.triangles) triangles")
                }
                Button("Use Sample Cube") {
                    guard let url = MockFixtures.modelURL("cube-20mm.stl") else { return }
                    Task { await check.open(url) }
                }
                .accessibilityIdentifier(AccessibilityID.EngineCheck.sample)
                Button("Open File") { isImporting = true }
            }
            .disabled(check.engine == nil || check.isWorking)
            Section("Slice") {
                if let progress = check.progress {
                    ProgressView(value: Double(progress.percent), total: 100) { Text(progress.stage) }
                    Button("Cancel", role: .cancel) { check.cancel() }
                } else {
                    Button("Slice") { check.slice() }
                        .disabled(check.objects.isEmpty || check.isWorking)
                        .accessibilityIdentifier(AccessibilityID.EngineCheck.slice)
                }
                if let failure = check.failure {
                    Text(failure).foregroundStyle(.red)
                }
            }
            if let output = check.output {
                Section("Result") {
                    LabeledContent("Sliced in", value: output.duration.formatted(.units(allowed: [.seconds], fractionalPart: .show(length: 2))))
                    LabeledContent("Printing time", value: Duration.seconds(output.summary.time).formatted(.units(allowed: [.hours, .minutes])))
                    LabeledContent("Layers", value: "\(output.summary.layers)")
                        .accessibilityIdentifier(AccessibilityID.EngineCheck.layers)
                    LabeledContent("Moves", value: output.moves.formatted())
                    LabeledContent("Filament", value: output.summary.filaments.map { String(format: "%.2f g", $0.weight) }.joined(separator: ", "))
                    ForEach(output.summary.warnings, id: \.text) { Text($0.text) }
                    ShareLink("Share G-code", item: output.file)
                }
            }
            Section("Engine") {
                LabeledContent("Core", value: Engines.hasCore ? "Real" : "Mock")
                LabeledContent("Version", value: check.engine?.engineVersion ?? "–")
                LabeledContent("Printer", value: check.selection?.printer ?? "–")
                LabeledContent("Process", value: check.selection?.process ?? "–")
                LabeledContent("Filament", value: check.selection?.filaments.joined(separator: ", ") ?? "–")
            }
        }
        .navigationTitle("Engine Check")
        .navigationBarTitleDisplayMode(.inline)
        .task { await check.start() }
        .fileImporter(isPresented: $isImporting, allowedContentTypes: Self.types) { result in
            if case .success(let url) = result { Task { await check.open(url) } }
        }
    }
}
#endif
