import Foundation

public typealias URLSessionWebSocketTransport = URLSessionKimiTransport

public final class URLSessionKimiTransport: KimiTransport, @unchecked Sendable {
    private let configuration: URLSessionConfiguration
    private let handshakeTimeout: TimeInterval

    private let lock = NSLock()
    private var task: URLSessionWebSocketTask?
    private var session: URLSession?
    private var delegate: WSHandshakeDelegate?
    private var box: WSHandshakeBox?
    private var stream: AsyncThrowingStream<String, Error>?
    private var streamFinished = true
    private var continuation: AsyncThrowingStream<String, Error>.Continuation?
    private var receiveTask: Task<Void, Never>?
    private var isOpen = false
    private var generation: UInt64 = 0

    public init(session: URLSession? = nil, handshakeTimeout: TimeInterval = 15) {
        if let session {
            self.configuration = (session.configuration.copy() as? URLSessionConfiguration)
                ?? URLSessionConfiguration.ephemeral
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.httpShouldSetCookies = false
            configuration.httpCookieStorage = nil
            configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
            self.configuration = configuration
        }
        self.handshakeTimeout = handshakeTimeout
    }

    /// 打开 WebSocket 并挂起等待真实握手结果（`didOpenWithProtocol` 成功才返回）。
    ///
    /// - 每次 `open` 先清理旧 task/session 并 `finish` 旧 stream continuation，再新建 stream。
    ///   因此请在 `open` 成功后再调用 `frames()` 获取当前连接的流。
    /// - continuation **恰好 resume 一次**：握手结果、超时 Task、`didCompleteWithError`、调用方取消
    ///   统一进入 `WSHandshakeBox`，由内部 `NSLock` + `resumed` 布尔去重。
    public func open(url: URL, headers: [String: String]) async throws {
        let (newStream, newContinuation) = AsyncThrowingStream<String, Error>.makeStream()
        let box = WSHandshakeBox()
        let delegate = WSHandshakeDelegate(box: box)
        let newSession = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)

        var request = URLRequest(url: url, timeoutInterval: max(handshakeTimeout, 1))
        for (name, value) in headers.sorted(by: { $0.key < $1.key }) {
            request.setValue(value, forHTTPHeaderField: name)
        }
        let wsTask = newSession.webSocketTask(with: request)

        box.setOnPostOpenComplete { [weak self, weak wsTask] error in
            newContinuation.finish(throwing: error)
            if let wsTask {
                self?.markNotOpenIfCurrent(wsTask)
            }
        }

        // 单次加锁原子替换全部连接状态，旧资源在锁外关闭，杜绝并发 open 交错写状态。
        let swap: (
            oldTask: URLSessionWebSocketTask?,
            oldSession: URLSession?,
            oldContinuation: AsyncThrowingStream<String, Error>.Continuation?,
            oldLoop: Task<Void, Never>?,
            oldBox: WSHandshakeBox?,
            generation: UInt64
        ) = lock.withLock {
            let snapshot = (task, session, continuation, receiveTask, self.box)
            generation &+= 1
            stream = newStream
            streamFinished = false
            continuation = newContinuation
            task = wsTask
            session = newSession
            self.delegate = delegate
            self.box = box
            isOpen = false
            return (snapshot.0, snapshot.1, snapshot.2, snapshot.3, snapshot.4, generation)
        }
        swap.oldBox?.invalidate()
        swap.oldLoop?.cancel()
        swap.oldTask?.cancel(with: .goingAway, reason: nil)
        swap.oldSession?.invalidateAndCancel()
        swap.oldContinuation?.finish()
        let myGeneration = swap.generation

        let timeoutNanos = UInt64(max(handshakeTimeout, 0.05) * 1_000_000_000)
        do {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                    box.setContinuation(continuation)
                    let timeoutTask = Task { [weak box] in
                        try? await Task.sleep(nanoseconds: timeoutNanos)
                        guard !Task.isCancelled else { return }
                        box?.timeoutFired()
                    }
                    box.setTimeoutTask(timeoutTask)
                    if box.isFinished {
                        // 已进入即取消等场景：直接关闭任务与 session，不发起握手
                        wsTask.cancel(with: .goingAway, reason: nil)
                        newSession.invalidateAndCancel()
                        return
                    }
                    wsTask.resume()
                }
            } onCancel: {
                box.callerCancelled()
            }
        } catch {
            cleanupFailedOpen(task: wsTask, session: newSession, continuation: newContinuation, box: box)
            throw error
        }

        let isStillCurrent = lock.withLock { () -> Bool in
            guard self.task === wsTask, generation == myGeneration else { return false }
            isOpen = true
            return true
        }
        guard isStillCurrent else {
            wsTask.cancel(with: .goingAway, reason: nil)
            newSession.invalidateAndCancel()
            throw KimiWSError.notOpen
        }

        let loopTask = Task { [weak self, weak wsTask] in
            guard let wsTask else { return }
            do {
                while !Task.isCancelled {
                    let message = try await wsTask.receive()
                    switch message {
                    case let .string(text):
                        newContinuation.yield(text)
                    case let .data(data):
                        if let text = String(data: data, encoding: .utf8) {
                            newContinuation.yield(text)
                        }
                    @unknown default:
                        break
                    }
                }
            } catch {
                if !Task.isCancelled {
                    newContinuation.finish(throwing: KimiWSError.receiveFailed(error.localizedDescription))
                    self?.markNotOpenIfCurrent(wsTask)
                }
            }
        }
        let shouldCancelLoop = lock.withLock { () -> Bool in
            if self.task === wsTask, generation == myGeneration {
                receiveTask = loopTask
                return false
            }
            return true
        }
        if shouldCancelLoop { loopTask.cancel() }
    }

    public func frames() -> AsyncThrowingStream<String, Error> {
        lock.withLock {
            if let stream, !streamFinished { return stream }
            // 未 open / 已 close / 握手失败 / 已断流：返回立即结束的空流，绝不返回无人 finish 的新 continuation 流。
            return AsyncThrowingStream<String, Error> { continuation in
                continuation.finish()
            }
        }
    }

    public func send(_ text: String) async throws {
        let activeTask = lock.withLock { () -> URLSessionWebSocketTask? in
            isOpen ? task : nil
        }
        guard let activeTask else { throw KimiWSError.notOpen }
        try await activeTask.send(.string(text))
    }

    public func close() async {
        teardownCurrent()
    }

    deinit {
        let snapshot = lock.withLock {
            (task, session, continuation, receiveTask)
        }
        snapshot.3?.cancel()
        snapshot.0?.cancel(with: .goingAway, reason: nil)
        snapshot.1?.invalidateAndCancel()
        snapshot.2?.finish()
    }

    // MARK: - Private

    private func teardownCurrent() {
        let old = lock.withLock { () -> (URLSessionWebSocketTask?, URLSession?, AsyncThrowingStream<String, Error>.Continuation?, Task<Void, Never>?, WSHandshakeBox?) in
            generation &+= 1
            isOpen = false
            streamFinished = true
            let snapshot = (task, session, continuation, receiveTask, box)
            task = nil
            session = nil
            delegate = nil
            box = nil
            continuation = nil
            receiveTask = nil
            return snapshot
        }
        let (oldTask, oldSession, oldContinuation, oldLoop, oldBox) = old
        oldBox?.invalidate()
        oldLoop?.cancel()
        oldTask?.cancel(with: .goingAway, reason: nil)
        oldSession?.invalidateAndCancel()
        oldContinuation?.finish()
    }

    private func cleanupFailedOpen(
        task failedTask: URLSessionWebSocketTask,
        session failedSession: URLSession,
        continuation failedContinuation: AsyncThrowingStream<String, Error>.Continuation,
        box failedBox: WSHandshakeBox
    ) {
        failedBox.invalidate()
        let stillOwnsState = lock.withLock { () -> Bool in
            guard self.task === failedTask else { return false }
            self.task = nil
            self.session = nil
            self.delegate = nil
            self.box = nil
            self.continuation = nil
            isOpen = false
            streamFinished = true
            return true
        }
        failedTask.cancel(with: .goingAway, reason: nil)
        failedSession.invalidateAndCancel()
        if stillOwnsState {
            failedContinuation.finish()
        }
    }


    private func markNotOpenIfCurrent(_ wsTask: URLSessionTask) {
        lock.withLock {
            if task === wsTask {
                isOpen = false
                streamFinished = true
            }
        }
    }
}

private final class WSHandshakeBox: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, any Error>?
    /// 首个到达的结果（成功或失败）。一旦非 nil 表示已完成，保证恰好 resume 一次。
    private var pendingResult: Result<Void, any Error>?
    private var opened = false
    private var statusCode = 0
    private var timeoutTask: Task<Void, Never>?
    private var onPostOpenComplete: (@Sendable ((any Error)?) -> Void)?

    var isFinished: Bool {
        lock.withLock { pendingResult != nil }
    }

    func setOnPostOpenComplete(_ callback: @escaping @Sendable ((any Error)?) -> Void) {
        lock.lock()
        onPostOpenComplete = callback
        lock.unlock()
    }

    /// 若结果已先于 continuation 到达（如进入 `withTaskCancellationHandler` 时已被取消，`onCancel` 先执行），
    /// 立即用已保存的结果恢复该 continuation；否则保存 continuation 等待后续 `resume`。
    func setContinuation(_ continuation: CheckedContinuation<Void, any Error>) {
        let alreadyResult = lock.withLock { () -> Result<Void, any Error>? in
            if let result = pendingResult { return result }
            self.continuation = continuation
            return nil
        }
        if let alreadyResult {
            continuation.resume(with: alreadyResult)
        }
    }

    func setTimeoutTask(_ task: Task<Void, Never>) {
        let cancelImmediately = lock.withLock { () -> Bool in
            if pendingResult != nil { return true }
            timeoutTask = task
            return false
        }
        if cancelImmediately { task.cancel() }
    }

    func recordStatus(_ status: Int) {
        lock.lock()
        statusCode = status
        lock.unlock()
    }

    func handshakeOpened() {
        lock.lock()
        opened = true
        lock.unlock()
        resume(with: .success(()))
    }

    func timeoutFired() {
        let status = lock.withLock { statusCode }
        resume(with: .failure(KimiWSError.handshakeFailed(
            status: status,
            message: "WebSocket 握手超时"
        )))
    }

    func callerCancelled() {
        resume(with: .failure(CancellationError()))
    }

    func taskCompleted(error: (any Error)?, httpStatus: Int?) {
        let isOpened = lock.withLock { () -> Bool in
            if let httpStatus { statusCode = httpStatus }
            return opened
        }

        if isOpened {
            let callback = lock.withLock { onPostOpenComplete }
            callback?(error)
            return
        }

        let status = lock.withLock { statusCode }
        if status > 0, status != 101 {
            let reason = HTTPURLResponse.localizedString(forStatusCode: status)
            resume(with: .failure(KimiWSError.handshakeFailed(status: status, message: reason)))
        } else if let error {
            resume(with: .failure(error))
        } else {
            resume(with: .failure(KimiWSError.handshakeFailed(
                status: status,
                message: status > 0 ? "HTTP \(status)" : "WebSocket 握手未完成即断开"
            )))
        }
    }

    /// 连接被 close/新 open 取代时调用：以取消错误结束仍在等待的握手 continuation（已结束则幂等无操作）。
    func invalidate() {
        resume(with: .failure(CancellationError()))
    }

    private func resume(with result: Result<Void, any Error>) {
        let pair: (CheckedContinuation<Void, any Error>?, Task<Void, Never>?)? = lock.withLock {
            guard pendingResult == nil else { return nil }
            pendingResult = result
            let continuation = self.continuation
            self.continuation = nil
            let timeoutTask = self.timeoutTask
            self.timeoutTask = nil
            return (continuation, timeoutTask)
        }
        guard let pair else { return }
        pair.1?.cancel()
        pair.0?.resume(with: result)
    }
}

private final class WSHandshakeDelegate: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {
    private let box: WSHandshakeBox

    init(box: WSHandshakeBox) {
        self.box = box
        super.init()
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        box.handshakeOpened()
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        let status = (webSocketTask.response as? HTTPURLResponse)?.statusCode
        let closeError: (any Error)? = closeCode == .normalClosure
            ? nil
            : KimiWSError.receiveFailed("WebSocket closed（code \(closeCode.rawValue)）")
        box.taskCompleted(error: closeError, httpStatus: status)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        if let status = (metrics.transactionMetrics.last?.response as? HTTPURLResponse)?.statusCode {
            box.recordStatus(status)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let status = (task.response as? HTTPURLResponse)?.statusCode
        box.taskCompleted(error: error, httpStatus: status)
    }
}
