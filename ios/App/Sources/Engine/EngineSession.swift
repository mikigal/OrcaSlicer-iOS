import Observation
import SlicerEngine

/// The app's one engine and what is selected in it. The core refuses a second engine, so every screen uses this one.
@Observable
final class EngineSession {
    static let shared = EngineSession(make: {
        LaunchOptions.current.usesMockEngine ? try MockEngine() : try Engines.make()
    })

    enum State {
        case starting
        case ready(any SlicerEngine, SettingsModel)
        case failed(String)
    }

    private(set) var state = State.starting
    private let make: () throws -> any SlicerEngine
    private var startup: Task<Void, Never>?

    init(make: @escaping () throws -> any SlicerEngine) {
        self.make = make
    }

    var engine: (any SlicerEngine)? {
        if case .ready(let engine, _) = state { engine } else { nil }
    }

    /// Opens the engine once. Later calls wait for the same start, and try again only after a failure.
    func start() async {
        if case .failed = state { startup = nil }
        if startup == nil {
            state = .starting
            startup = Task {
                do {
                    let engine = try make()
                    try await Self.choosePrinter(engine)
                    let settings = SettingsModel(engine: engine)
                    try await settings.load()
                    state = .ready(engine, settings)
                } catch {
                    state = .failed((error as? EngineError)?.message ?? error.localizedDescription)
                }
            }
        }
        await startup?.value
    }

    /// Until there is a screen to choose a printer (M1): the engine starts without any, and nothing works without one.
    private static func choosePrinter(_ engine: any SlicerEngine) async throws {
        if try await !engine.vendors().contains(where: { $0.id == "BBL" && $0.installed }) {
            try await engine.installVendor(id: "BBL")
        }
        try await engine.selectPreset(.printer, slot: 0, name: "Bambu Lab X1 Carbon 0.4 nozzle")
    }
}
