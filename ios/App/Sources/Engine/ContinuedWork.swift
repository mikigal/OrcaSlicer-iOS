import BackgroundTasks
import os
import UIKit
import UserNotifications

/// Lets work that a person has started go on when the app is in the background or the phone is locked. iOS shows its progress
/// there, and a person can stop it there. Without this iOS suspends the app, and the work waits until somebody comes back.
///
/// iOS can refuse, for example in the simulator. The work then only goes on while the app is open, as before.
final class ContinuedWork {
    private static let log = Logger(subsystem: "slicer", category: "background")

    private let title: String
    private var task: BGContinuedProcessingTask?
    private var percent = 0
    private var isFinished = false
    private var success = true
    private let stopped: () -> Void

    /// - Parameter stopped: a person or iOS wants the work to end.
    init(title: String, subtitle: String, stopped: @escaping () -> Void) {
        self.title = title
        self.stopped = stopped
        // Each needs a name of its own, because a handler can be registered only once.
        let name = (Bundle.main.bundleIdentifier ?? "") + ".slice." + UUID().uuidString
        let isKnown = BGTaskScheduler.shared.register(forTaskWithIdentifier: name, using: .main) { [weak self] task in
            nonisolated(unsafe) let task = task // on the main queue, as asked for
            MainActor.assumeIsolated {
                guard let self, let task = task as? BGContinuedProcessingTask else { return task.setTaskCompleted(success: true) }
                self.begin(task)
            }
        }
        let request = BGContinuedProcessingTaskRequest(identifier: name, title: title, subtitle: subtitle)
        // The work does not wait for iOS.
        request.strategy = .fail
        guard isKnown else {
            Self.log.error("The identifier for work in the background is not in Info.plist.")
            return
        }
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            Self.log.notice("No work in the background: \(error)")
        }
    }

    private func begin(_ task: BGContinuedProcessingTask) {
        guard !isFinished else { return task.setTaskCompleted(success: true) }
        self.task = task
        task.progress.totalUnitCount = 100
        task.progress.completedUnitCount = Int64(percent)
        task.expirationHandler = { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                if self.isFinished { self.end() } else { self.stopped() }
            }
        }
    }

    /// iOS ends work that does not get on, so call it for every step.
    func update(percent: Int, stage: String) {
        self.percent = percent
        task?.progress.completedUnitCount = Int64(percent)
        task?.updateTitle(title, subtitle: stage)
    }

    enum Result: Equatable {
        case done
        /// A person has stopped it, and knows that.
        case stopped
        case failed(String)
    }

    /// Nobody sees the app while it is in the background, so a failure is told where the progress was, and with a notification.
    func finish(_ result: Result) {
        isFinished = true
        guard case .failed(let reason) = result, UIApplication.shared.applicationState != .active else {
            success = result == .done
            return end()
        }
        success = false
        Self.notify(reason)
        guard let task else { return }
        task.updateTitle(String(localized: "Slicing Failed"), subtitle: reason)
        // iOS takes the text away with the task, so it waits until somebody can have read it or comes back to the app.
        Task {
            for _ in 0..<25 where self.task != nil && UIApplication.shared.applicationState != .active { try? await Task.sleep(for: .seconds(1)) }
            end()
        }
    }

    private func end() {
        task?.setTaskCompleted(success: success)
        task = nil
    }

    private static func notify(_ reason: String) {
        Task {
            let center = UNUserNotificationCenter.current()
            // Provisional ones need no question: they arrive quietly, and iOS lets the person decide about them there.
            guard (try? await center.requestAuthorization(options: [.alert, .provisional])) == true else { return }
            let content = UNMutableNotificationContent()
            content.title = String(localized: "Slicing Failed")
            content.body = reason
            try? await center.add(UNNotificationRequest(identifier: "slicing", content: content, trigger: nil))
        }
    }
}
