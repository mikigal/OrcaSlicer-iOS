import Foundation
import Observation
import SlicerEngine
import UIKit

/// Opens the app's one engine. The core refuses a second one, so every screen uses this session.
@Observable
final class EngineSession {
    static let shared = EngineSession(
        store: LaunchOptions.current.selectionStore,
        plateStore: LaunchOptions.current.plateStore,
        make: {
            Workspace.removeOldFiles()
            LaunchOptions.current.plateStore?.removeUnused()
            return LaunchOptions.current.usesMockEngine ? try MockEngine() : try Engines.make()
        })

    enum State {
        case starting
        case ready(Workspace)
        case failed(String)
    }

    private(set) var state = State.starting
    private let store: SelectionStore?
    private let plateStore: PlateStore?
    private let make: () throws -> any SlicerEngine
    private var startup: Task<Void, Never>?

    init(store: SelectionStore? = nil, plateStore: PlateStore? = nil, make: @escaping () throws -> any SlicerEngine) {
        self.store = store
        self.plateStore = plateStore
        self.make = make
        // iOS can end the app at any time from here on.
        NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let workspace = self?.workspace else { return }
                // At once what can be written at once, and then the rest, which needs the engine.
                workspace.savePlate()
                let time = UIApplication.shared.beginBackgroundTask()
                Task {
                    await workspace.saveEverything()
                    UIApplication.shared.endBackgroundTask(time)
                }
            }
        }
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
                    let workspace = try await Workspace(engine: try make(), store: store, plateStore: plateStore, firstRun: LaunchOptions.current.firstRun)
                    await workspace.restorePlate()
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
