import Foundation
import Observation
import SlicerEngine

/// Opens the app's one engine. The core refuses a second one, so every screen uses this session.
@Observable
final class EngineSession {
    static let shared = EngineSession(
        store: LaunchOptions.current.usesMockEngine ? nil : SelectionStore(),
        make: {
            Workspace.removeOldFiles()
            return LaunchOptions.current.usesMockEngine ? try MockEngine() : try Engines.make()
        })

    enum State {
        case starting
        case ready(Workspace)
        case failed(String)
    }

    private(set) var state = State.starting
    private let store: SelectionStore?
    private let make: () throws -> any SlicerEngine
    private var startup: Task<Void, Never>?

    init(store: SelectionStore? = nil, make: @escaping () throws -> any SlicerEngine) {
        self.store = store
        self.make = make
    }

    var workspace: Workspace? {
        if case .ready(let workspace) = state { workspace } else { nil }
    }

    /// Opens the engine once. Later calls wait for the same start, and try again only after a failure.
    func start() async {
        if case .failed = state { startup = nil }
        if startup == nil {
            state = .starting
            startup = Task {
                do {
                    let workspace = try await Workspace(engine: try make(), store: store, firstRun: LaunchOptions.current.firstRun)
                    await workspace.open(LaunchOptions.current.models)
                    state = .ready(workspace)
                } catch {
                    state = .failed((error as? EngineError)?.message.translated ?? error.localizedDescription)
                }
            }
        }
        await startup?.value
    }
}
