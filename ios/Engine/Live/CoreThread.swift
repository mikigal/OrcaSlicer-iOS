import Foundation

/// Runs an actor on one thread of its own. Reading a STEP or 3MF file can take seconds and needs more stack than
/// Swift's own threads have.
final class CoreThread: SerialExecutor {
    private let queue = Queue()

    init(name: String, stackSize: Int = 16 << 20) {
        let queue = queue
        let thread = Thread { queue.run() }
        thread.name = name
        thread.stackSize = stackSize
        thread.qualityOfService = .userInitiated
        thread.start()
    }

    deinit {
        queue.stop()
    }

    func enqueue(_ job: consuming ExecutorJob) {
        queue.add(UnownedJob(job), executor: asUnownedSerialExecutor())
    }

    /// Lives as long as the thread, which can outlive the executor for a moment.
    private final class Queue: @unchecked Sendable {
        private let condition = NSCondition()
        private var jobs: [(job: UnownedJob, executor: UnownedSerialExecutor)] = []
        private var isStopped = false

        func add(_ job: UnownedJob, executor: UnownedSerialExecutor) {
            condition.withLock {
                jobs.append((job, executor))
                condition.signal()
            }
        }

        func stop() {
            condition.withLock {
                isStopped = true
                condition.signal()
            }
        }

        func run() {
            while let next = next() {
                autoreleasepool {
                    next.job.runSynchronously(on: next.executor)
                }
            }
        }

        private func next() -> (job: UnownedJob, executor: UnownedSerialExecutor)? {
            condition.withLock {
                while jobs.isEmpty && !isStopped { condition.wait() }
                return jobs.isEmpty ? nil : jobs.removeFirst()
            }
        }
    }
}
