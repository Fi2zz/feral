import Foundation

@MainActor
final class RemoteOutboxCoordinator {
    private var tail: Task<Void, Never>?
    private var scheduled: [String: Task<Void, Never>] = [:]

    func run(_ operation: @escaping @MainActor () async -> Void) async {
        let previous = tail
        let task = Task {
            await previous?.value
            await operation()
        }
        tail = task
        await task.value
    }

    func schedule(
        id: String, delay: TimeInterval,
        operation: @escaping @MainActor () async -> Void
    ) {
        scheduled[id]?.cancel()
        scheduled[id] = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(delay))
            } catch { return }
            guard !Task.isCancelled, let self else { return }
            await operation()
            self.scheduled.removeValue(forKey: id)
        }
    }

    func cancel(_ id: String) {
        scheduled.removeValue(forKey: id)?.cancel()
    }
}
