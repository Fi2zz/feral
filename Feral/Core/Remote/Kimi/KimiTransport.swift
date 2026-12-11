import Foundation

nonisolated protocol KimiTransport: Sendable {
    func open(url: URL, headers: [String: String]) async throws
    func frames() -> AsyncThrowingStream<String, Error>
    func send(_ text: String) async throws
    func close() async
}

final class URLSessionWebSocketTransport: KimiTransport, @unchecked Sendable {
    private let session: URLSession
    private let lock = NSLock()
    private var task: URLSessionWebSocketTask?
    private var stream: AsyncThrowingStream<String, Error>?
    private var continuation: AsyncThrowingStream<String, Error>.Continuation?

    init(session: URLSession = .kimi) {
        self.session = session
    }

    func open(url: URL, headers: [String: String]) async throws {
        var request = URLRequest(url: url)
        for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        let task = session.webSocketTask(with: request)
        lock.lock()
        self.task = task
        self.stream = nil
        self.continuation = nil
        lock.unlock()

        _ = frames()
        lock.lock()
        let continuation = self.continuation
        lock.unlock()
        task.resume()
        receive(task, continuation: continuation)
    }

    func frames() -> AsyncThrowingStream<String, Error> {
        lock.lock()
        defer { lock.unlock() }
        if let stream { return stream }
        let stream = AsyncThrowingStream<String, Error> { continuation in
            self.continuation = continuation
        }
        self.stream = stream
        return stream
    }

    func send(_ text: String) async throws {
        lock.lock()
        let task = self.task
        lock.unlock()
        guard let task else { throw RemoteError("Kimi WebSocket 还没有连接。") }
        try await task.send(.string(text))
    }

    func close() async {
        lock.lock()
        let task = self.task
        let continuation = self.continuation
        self.task = nil
        self.continuation = nil
        self.stream = nil
        lock.unlock()
        task?.cancel(with: .goingAway, reason: nil)
        continuation?.finish()
    }

    private func receive(
        _ task: URLSessionWebSocketTask,
        continuation: AsyncThrowingStream<String, Error>.Continuation?
    ) {
        task.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case let .success(message):
                switch message {
                case let .string(text):
                    continuation?.yield(text)
                case let .data(data):
                    if let text = String(data: data, encoding: .utf8) {
                        continuation?.yield(text)
                    }
                @unknown default:
                    break
                }
                self.receive(task, continuation: continuation)
            case let .failure(error):
                continuation?.finish(throwing: error)
            }
        }
    }
}
