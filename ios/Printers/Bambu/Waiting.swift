import SlicerEngine

/// Runs `work`, which has to end when it is cancelled, and gives up after `limit`.
func within<Value: Sendable>(_ limit: Duration, orThrow late: @autoclosure () -> PrinterError, _ work: @escaping @Sendable () async throws(PrinterError) -> Value) async throws(PrinterError) -> Value {
    let first = await withTaskGroup(of: Result<Value, PrinterError>?.self) { group in
        group.addTask {
            do throws(PrinterError) { return .success(try await work()) } catch { return .failure(error) }
        }
        group.addTask {
            try? await Task.sleep(for: limit)
            return nil
        }
        let first = await group.next() ?? nil
        group.cancelAll()
        return first
    }
    if case .success(let value) = first { return value }
    if Task.isCancelled { throw .canceled }
    guard case .failure(let error) = first else { throw late() }
    throw error
}

/// Runs `work` to its end, also when the caller is cancelled.
func toTheEnd<Value: Sendable>(_ work: @escaping @Sendable () async throws(PrinterError) -> Value) async throws(PrinterError) -> Value {
    let task = Task<Result<Value, PrinterError>, Never> {
        do throws(PrinterError) { return .success(try await work()) } catch { return .failure(error) }
    }
    return try await task.value.get()
}
