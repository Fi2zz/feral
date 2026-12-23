import Foundation
@testable import KimiKit

/// 测试共享 Fake WebSocket transport（K2 契约测试与 K5 `KimiLiveClient` 测试共用）。
///
/// 使用约定：
/// - `openErrors` 为队列：每次 `open` 弹出一个元素抛出；队列空则成功（可配 `openError` 持久失败）。
/// - `open` 若上次流已 finish/fail 会自动创建新流；未 finish 的流保持可写，因此测试在 `open` 前后调用 `frames()` 均可收到 `push`。
/// - 模拟服务端断线用 `fail(_:)`（抛错结束流）或 `finish()`（正常 EOF 结束流）。
final class FakeKimiTransport: KimiTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: AsyncThrowingStream<String, Error>.Continuation?
    private var streamStorage: AsyncThrowingStream<String, Error>?
    private var streamFinished = false
    private var openCallsStorage: [(url: URL, headers: [String: String])] = []
    private var sentStorage: [String] = []
    private var closeCountStorage = 0
    private var openErrorQueue: [any Error] = []

    private var openErrorStorage: (any Error)?
    private var sendErrorStorage: (any Error)?
    private var onOpenStorage: (@Sendable (URL, [String: String]) async throws -> Void)?
    private var onSendStorage: (@Sendable (String) async throws -> Void)?
    private var onCloseStorage: (@Sendable () async -> Void)?

    var openError: (any Error)? {
        get { lock.withLock { openErrorStorage } }
        set { lock.withLock { openErrorStorage = newValue } }
    }

    var sendError: (any Error)? {
        get { lock.withLock { sendErrorStorage } }
        set { lock.withLock { sendErrorStorage = newValue } }
    }

    var onOpen: (@Sendable (URL, [String: String]) async throws -> Void)? {
        get { lock.withLock { onOpenStorage } }
        set { lock.withLock { onOpenStorage = newValue } }
    }

    /// 可选上行发送钩子（默认 nil 不影响其它套件）：在记录到 `sent` 之前调用；抛错则不记录该次发送并向上抛出。
    var onSend: (@Sendable (String) async throws -> Void)? {
        get { lock.withLock { onSendStorage } }
        set { lock.withLock { onSendStorage = newValue } }
    }

    /// 可选关闭钩子（默认 nil 不影响其它套件）：在 `close` 完成本地流 finish 后调用，可用于模拟延迟返回的 close。
    var onClose: (@Sendable () async -> Void)? {
        get { lock.withLock { onCloseStorage } }
        set { lock.withLock { onCloseStorage = newValue } }
    }

    /// 每次 open 依次消费并抛出的错误队列（空位表示该次成功可用 nil 或只放错误元素）。
    var openErrors: [any Error] {
        get { lock.withLock { openErrorQueue } }
        set { lock.withLock { openErrorQueue = newValue } }
    }

    func queueOpenError(_ error: any Error) {
        lock.withLock { openErrorQueue.append(error) }
    }

    var openCalls: [(url: URL, headers: [String: String])] {
        lock.withLock { openCallsStorage }
    }

    var openURL: URL? {
        lock.withLock { openCallsStorage.last?.url }
    }

    var openHeaders: [String: String] {
        lock.withLock { openCallsStorage.last?.headers ?? [:] }
    }

    var openCount: Int {
        lock.withLock { openCallsStorage.count }
    }

    var sent: [String] {
        lock.withLock { sentStorage }
    }

    var sentTexts: [String] {
        lock.withLock { sentStorage }
    }

    var sentJSONObjects: [[String: Any]] {
        lock.withLock { sentStorage }.compactMap { text in
            guard let data = text.data(using: .utf8) else { return nil }
            return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        }
    }

    var closeCount: Int {
        lock.withLock { closeCountStorage }
    }

    func open(url: URL, headers: [String: String]) async throws {
        lock.withLock {
            openCallsStorage.append((url, headers))
            if streamStorage == nil || streamFinished {
                let (stream, newContinuation) = AsyncThrowingStream<String, Error>.makeStream()
                streamStorage = stream
                continuation = newContinuation
                streamFinished = false
            }
        }

        let (queuedError, persistentError, hook) = lock.withLock {
            (openErrorQueue.isEmpty ? nil : openErrorQueue.removeFirst(), openErrorStorage, onOpenStorage)
        }
        if let queuedError { throw queuedError }
        if let persistentError { throw persistentError }
        if let hook { try await hook(url, headers) }
    }

    func frames() -> AsyncThrowingStream<String, Error> {
        lock.withLock {
            if let streamStorage { return streamStorage }
            let (stream, newContinuation) = AsyncThrowingStream<String, Error>.makeStream()
            streamStorage = stream
            continuation = newContinuation
            streamFinished = false
            return stream
        }
    }

    func send(_ text: String) async throws {
        let hook = lock.withLock { onSendStorage }
        if let hook { try await hook(text) }
        let error = lock.withLock { sendErrorStorage }
        if let error { throw error }
        lock.withLock { sentStorage.append(text) }
    }

    func close() async {
        let (current, hook) = lock.withLock {
            () -> (AsyncThrowingStream<String, Error>.Continuation?, (@Sendable () async -> Void)?) in
            closeCountStorage += 1
            let hook = onCloseStorage
            guard !streamFinished else { return (nil, hook) }
            streamFinished = true
            return (continuation, hook)
        }
        current?.finish()
        if let hook { await hook() }
    }

    func push(_ text: String) {
        let current = lock.withLock { () -> AsyncThrowingStream<String, Error>.Continuation? in
            guard !streamFinished else { return nil }
            if streamStorage == nil {
                let (stream, newContinuation) = AsyncThrowingStream<String, Error>.makeStream()
                streamStorage = stream
                continuation = newContinuation
            }
            return continuation
        }
        current?.yield(text)
    }

    func fail(_ error: any Error) {
        let current = lock.withLock { () -> AsyncThrowingStream<String, Error>.Continuation? in
            guard !streamFinished else { return nil }
            streamFinished = true
            return continuation
        }
        current?.finish(throwing: error)
    }

    func finish() {
        let current = lock.withLock { () -> AsyncThrowingStream<String, Error>.Continuation? in
            guard !streamFinished else { return nil }
            streamFinished = true
            return continuation
        }
        current?.finish()
    }

    func reset() {
        let old = lock.withLock { () -> AsyncThrowingStream<String, Error>.Continuation? in
            let old = continuation
            streamStorage = nil
            continuation = nil
            streamFinished = false
            openCallsStorage = []
            sentStorage = []
            closeCountStorage = 0
            openErrorQueue = []
            openErrorStorage = nil
            sendErrorStorage = nil
            onSendStorage = nil
            onCloseStorage = nil
            return old
        }
        old?.finish()
    }
}

/// 轮询等待异步条件成立，避免测试裸睡长延时（K5 可直接复用）。
func eventually(
    timeout: TimeInterval = 1.0,
    pollInterval: TimeInterval = 0.01,
    condition: @Sendable () async -> Bool
) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if await condition() { return true }
        try? await Task.sleep(nanoseconds: UInt64(max(pollInterval, 0.001) * 1_000_000_000))
    }
    return await condition()
}
