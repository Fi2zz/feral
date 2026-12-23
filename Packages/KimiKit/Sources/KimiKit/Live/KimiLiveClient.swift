import Foundation

/// `KimiLiveClient` 可调参数（所有参数均有默认值，测试可注入小延时）。
public struct KimiLiveConfiguration: Sendable {
    public var staleThreshold: TimeInterval
    public var watchdogInterval: TimeInterval
    public var responseTimeout: TimeInterval
    public var reconnectBaseDelay: TimeInterval
    public var reconnectMaxDelay: TimeInterval
    public var reconnectJitterMax: TimeInterval
    public var subscribeRetryBaseDelay: TimeInterval
    public var subscribeRetryMaxDelay: TimeInterval
    public var subscribeRetryLongDelay: TimeInterval

    public init(
        staleThreshold: TimeInterval = 25,
        watchdogInterval: TimeInterval = 5,
        responseTimeout: TimeInterval = 5,
        reconnectBaseDelay: TimeInterval = 1,
        reconnectMaxDelay: TimeInterval = 30,
        reconnectJitterMax: TimeInterval = 0.25,
        subscribeRetryBaseDelay: TimeInterval = 0.25,
        subscribeRetryMaxDelay: TimeInterval = 4,
        subscribeRetryLongDelay: TimeInterval = 30
    ) {
        self.staleThreshold = staleThreshold
        self.watchdogInterval = watchdogInterval
        self.responseTimeout = responseTimeout
        self.reconnectBaseDelay = reconnectBaseDelay
        self.reconnectMaxDelay = reconnectMaxDelay
        self.reconnectJitterMax = reconnectJitterMax
        self.subscribeRetryBaseDelay = subscribeRetryBaseDelay
        self.subscribeRetryMaxDelay = subscribeRetryMaxDelay
        self.subscribeRetryLongDelay = subscribeRetryLongDelay
    }
}

public enum KimiLiveEvent: Sendable, Equatable {
    /// `transport.open` 握手确认成功返回后才发出。
    case connected
    case reconnecting(attempt: Int, delay: TimeInterval)
    case disconnected(reason: String)
    case authFailed(message: String)
    case subscriptionRejected(sessionID: String, code: Int, message: String)
    case subscriptionAcknowledged(sessionID: String)
    /// 业务下行帧（不含 ping/pong；`response` 内部消化不广播；`taskOutput` 走专用 case 避免重复）。
    case frame(KimiInboundFrame)
    /// `task.output` 专用出口：`contiguous == false` 表示偏移不连续，上层应以此块重建缓冲而非盲拼。
    case taskOutput(sessionID: String, agentID: String, taskID: String, offset: Int, text: String, contiguous: Bool)
}

/// Kimi WebSocket 实时客户端（连接监督、看门狗、订阅重试、任务 watch 与上行串行队列）。
///
/// 生命周期约定（供 K8 `KimiBridgeLive` 等上层遵循）：
/// - `events()` 仅注册一个广播消费者流，不隐式启动连接；`start()` 显式启动，`start()` 幂等。
/// - `stop()` 在首个 `await` 之前同步清理连接状态并 `finish` 当前已注册的所有 `events()` 流，
///   随后异步关闭底层 transport。因此 `stop()` 之后如需重启，必须**重新调用 `events()` 获取新流**再 `start()`。
/// - 并发调用 `stop()` 与随后的 `start()` 是安全的：旧 `stop()` 在 `await transport.close()` 返回后不再修改任何状态，
///   迟到/旧代际的 `close` 也不会关闭新代际已打开的 socket。
/// - 上层释放或替换 `KimiLiveClient` 实例前**必须先 `await client.stop()`**；
///   `deinit` 仅作为兜底取消残留 Task 与完成事件流，不替代显式 `stop()` 的确定性语义。
public actor KimiLiveClient {
    private static let permanentSubscribeCodes: Set<Int> = [40001, 40401, 40930]

    // MARK: - 事件广播 Hub（nonisolated 安全）

    private nonisolated let eventHub: KimiLiveEventHub

    // MARK: - 固定依赖

    private let endpoint: KimiServerEndpoint
    private let transport: any KimiTransport
    private let customTokenProvider: (@Sendable (Bool) async throws -> String)?
    private let clientID: String
    private let configuration: KimiLiveConfiguration

    // MARK: - 连接与监督状态

    private var started = false
    private var openRequested = false
    private var opened = false
    private var focusedSessionID: String?
    private var lastFrameAt: Date?
    private var connectedAt: Date?
    private var lastError: String?
    private var connectionGeneration = 0
    private var successfulOpenCount = 0
    private var disconnectReasonOverride: String?
    private var supervisorTask: Task<Void, Never>?
    private var watchdogTask: Task<Void, Never>?

    // MARK: - 上行串行队列与 transport 生命周期代际

    private enum SendFailureAction {
        case subscribeBatch(requestID: String)
        case pendingCommand(requestID: String, box: KimiLivePendingBox)
        case fireAndForget(requestID: String)
    }

    private struct SendItem {
        var text: String
        var generation: Int
        var failureAction: SendFailureAction?
    }

    private var sendQueue: [SendItem] = []
    private var sendDrainTask: Task<Void, Never>?
    private var activeSendDrainID: UUID?
    private var activeTransportGeneration: Int?
    private var transportOpenTail: Task<Void, Never>?

    // MARK: - 订阅状态

    private var focusSequence = 0
    private var desiredAgentIDs: [String: Set<String>] = [:]
    private var subscribedAgentIDs: Set<String> = []
    private var permanentlySkippedAgentIDs: Set<String> = []
    private var subscriptionAcknowledged = false
    private var pendingBatches: [String: SubscribeBatch] = [:]

    private struct SubscribeRetryEntry {
        var token: UUID
        var task: Task<Void, Never>
    }

    private var subscribeRetries: [String: SubscribeRetryEntry] = [:]
    private var subscribeRetryAttempts: [String: Int] = [:]

    // MARK: - 命令 ack / watch 状态

    private struct PendingCommandEntry {
        let box: KimiLivePendingBox
    }

    private typealias CommandAck = KimiLiveCommandAck

    private struct SubscribeBatch {
        var sessionID: String
        var addedAgents: Set<String>
        var isMainBatch: Bool
        /// 初始批次为 0；每次重发 +1。失败重试延时下标直接用当前 batch.attempt。
        var attempt: Int
        var generation: Int
        var timeoutTask: Task<Void, Never>?
    }

    private struct WatchEntry {
        var sessionID: String
        var agentID: String
        var taskID: String
        var tailBytes: Int
        var expectedOffset: Int?
    }



    private var pendingCommands: [String: PendingCommandEntry] = [:]
    private var fireAndForgetTasks: [String: Task<Void, Never>] = [:]
    private var watches: [String: WatchEntry] = [:]

    // MARK: - 初始化与事件流

    public init(
        endpoint: KimiServerEndpoint,
        transport: any KimiTransport = URLSessionKimiTransport(),
        tokenProvider: (@Sendable (Bool) async throws -> String)? = nil,
        clientID: String = KimiDeviceIdentity.current,
        configuration: KimiLiveConfiguration = .init()
    ) {
        self.endpoint = endpoint
        self.transport = transport
        self.customTokenProvider = tokenProvider
        self.clientID = clientID
        self.configuration = configuration
        self.eventHub = KimiLiveEventHub()
    }

    deinit {
        supervisorTask?.cancel()
        watchdogTask?.cancel()
        sendDrainTask?.cancel()
        transportOpenTail?.cancel()
        for batch in pendingBatches.values { batch.timeoutTask?.cancel() }
        for entry in subscribeRetries.values { entry.task.cancel() }
        for task in fireAndForgetTasks.values { task.cancel() }
        for entry in pendingCommands.values { entry.box.complete(.failure(CancellationError())) }
        eventHub.finishAll()
    }

    /// 多消费者广播事件流。`events()` 本身只注册消费者，不隐式启动连接；调用方显式调用 `start()`。
    public nonisolated func events() -> AsyncThrowingStream<KimiLiveEvent, Error> {
        let hub = eventHub
        let id = UUID()
        return AsyncThrowingStream { continuation in
            continuation.onTermination = { _ in hub.remove(id) }
            hub.add(id, continuation)
        }
    }

    private func emit(_ event: KimiLiveEvent) {
        eventHub.yield(event)
    }

    // MARK: - 生命周期

    public func start() async {
        guard !started else { return }
        started = true
        openRequested = true
        lastError = nil
        connectionGeneration &+= 1

        // supervisor 循环只持有 weakBox（内部 weak client），避免长驻循环把 self 强引用钉死导致 deinit 永不触发。
        let weakBox = KimiLiveWeakBox(self)
        supervisorTask = Task { [weakBox] in
            await Self.runSupervisorLoop(weakBox)
        }
        let interval = max(configuration.watchdogInterval, 0.01)
        watchdogTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(interval))
                if Task.isCancelled { return }
                await self?.checkWatchdog(now: Date())
            }
        }
    }

    public func stop() async {
        let closingGen = connectionGeneration
        // 所有状态清理与事件流 finish 必须在第一个 await（transport.close）之前同步完成：
        // close 期间新调 start() 产生的状态与新注册的 events() 流绝不被旧 stop() 尾段清掉。
        started = false
        openRequested = false
        opened = false
        connectedAt = nil
        lastFrameAt = nil
        subscriptionAcknowledged = false
        subscribedAgentIDs = []
        permanentlySkippedAgentIDs = []
        disconnectReasonOverride = nil
        connectionGeneration &+= 1

        supervisorTask?.cancel()
        supervisorTask = nil
        watchdogTask?.cancel()
        watchdogTask = nil

        cancelAllSubscriptionWork()
        cancelAllFireAndForgetAcks()
        resetSendQueue()
        failAllPendingCommands(KimiError(code: nil, message: "Kimi 连接已关闭。"))
        eventHub.finishAll()
        await closeTransport(closingGeneration: closingGen)
        // close 返回后不再触碰任何 actor 状态或事件流
    }

    private func stopSupervisionAfterTerminalState() async {
        let closingGen = connectionGeneration
        started = false
        openRequested = false
        opened = false
        connectedAt = nil
        lastFrameAt = nil
        subscriptionAcknowledged = false
        subscribedAgentIDs = []
        permanentlySkippedAgentIDs = []
        disconnectReasonOverride = nil
        connectionGeneration &+= 1

        watchdogTask?.cancel()
        watchdogTask = nil
        supervisorTask = nil // 当前就在 supervisor 内调用，返回后即结束

        cancelAllSubscriptionWork()
        cancelAllFireAndForgetAcks()
        resetSendQueue()
        failAllPendingCommands(KimiError(code: nil, message: "Kimi 连接已停止。"))
        await closeTransport(closingGeneration: closingGen)
    }

    // MARK: - 监督主循环（static loop + 短步 actor 方法，不跨帧/退避强持有 self）

    private enum OpenAttemptDisposition {
        case proceed
        case reconnect(delay: TimeInterval)
        case exit
    }

    private enum StreamEndDisposition {
        case reconnect(delay: TimeInterval)
        case exit
    }

    private static func runSupervisorLoop(_ box: KimiLiveWeakBox) async {
        var consecutiveFailures = 0
        while !Task.isCancelled {
            let gen = await box.client?.beginConnectionAttempt() ?? -1
            guard gen >= 0, !Task.isCancelled else { return }

            let openError: (any Error)? = await { () async -> (any Error)? in
                guard let client = box.client else { return CancellationError() }
                do {
                    try await client.openOnce(generation: gen)
                    return nil
                } catch {
                    return error
                }
            }()

            let openDisposition = await box.client?.finishOpenAttempt(
                generation: gen,
                error: openError,
                attemptIndex: consecutiveFailures
            ) ?? .exit

            switch openDisposition {
            case let .reconnect(delay):
                consecutiveFailures += 1
                await Self.sleepForBackoff(delay)
                continue
            case .exit:
                return
            case .proceed:
                consecutiveFailures = 0
            }

            guard let stream = await box.client?.currentFramesStream(), !Task.isCancelled else { return }
            let streamFailure: (any Error)? = await { () async -> (any Error)? in
                var failure: (any Error)?
                do {
                    for try await text in stream {
                        if Task.isCancelled { break }
                        // 每次仅单帧调用期间短暂持有 client，流挂起等待下一帧时不强持有 self。
                        await box.client?.handleIncomingText(text, generation: gen)
                    }
                } catch {
                    failure = error
                }
                return failure
            }()

            let endDisposition = await box.client?.handleStreamEnd(
                generation: gen,
                streamFailure: streamFailure,
                attemptIndex: consecutiveFailures
            ) ?? .exit

            switch endDisposition {
            case let .reconnect(delay):
                consecutiveFailures += 1
                await Self.sleepForBackoff(delay)
            case .exit:
                return
            }
        }
    }

    private func beginConnectionAttempt() -> Int {
        guard started else { return -1 }
        connectionGeneration &+= 1
        return connectionGeneration
    }

    private func currentFramesStream() -> AsyncThrowingStream<String, Error>? {
        guard started, opened else { return nil }
        return transport.frames()
    }

    private func finishOpenAttempt(
        generation: Int,
        error: (any Error)?,
        attemptIndex: Int
    ) async -> OpenAttemptDisposition {
        guard started, generation == connectionGeneration else {
            await closeTransport(closingGeneration: generation)
            return .exit
        }

        if let error {
            if error is CancellationError { return .exit }
            let message = error.localizedDescription
            lastError = message

            if error is LiveClientSetupError {
                opened = false
                emit(.disconnected(reason: message))
                await stopSupervisionAfterTerminalState()
                return .exit
            }

            if Self.isAuthFailure(error) {
                emit(.authFailed(message: message))
                await stopSupervisionAfterTerminalState()
                return .exit
            }

            opened = false
            connectedAt = nil
            subscriptionAcknowledged = false
            await closeTransport(closingGeneration: generation)
            guard started, generation == connectionGeneration else { return .exit }
            emit(.disconnected(reason: message))
            let delay = Self.reconnectDelay(forAttempt: attemptIndex, configuration: configuration)
            emit(.reconnecting(attempt: attemptIndex, delay: delay))
            return .reconnect(delay: delay)
        }

        opened = true
        connectedAt = Date()
        subscriptionAcknowledged = false
        subscribedAgentIDs = []
        permanentlySkippedAgentIDs = []
        successfulOpenCount += 1
        disconnectReasonOverride = nil
        emit(.connected)

        if let focus = focusedSessionID {
            sendSubscribe(
                sessionID: focus,
                agents: orderedDesiredAgents(for: focus),
                isMainBatch: true,
                attempt: 0
            )
        }
        // open 成功立即恢复活跃 watch（不依赖 main subscribe ack；服务端 task.watch 独立可用）。
        resendActiveWatches(includeSinceWhenZero: successfulOpenCount > 1)
        return .proceed
    }

    private func handleStreamEnd(
        generation: Int,
        streamFailure: (any Error)?,
        attemptIndex: Int
    ) async -> StreamEndDisposition {
        guard started, generation == connectionGeneration else {
            await closeTransport(closingGeneration: generation)
            return .exit
        }

        let reason: String
        if let override = disconnectReasonOverride {
            reason = override
        } else if let streamFailure {
            reason = streamFailure.localizedDescription
        } else {
            reason = "Kimi 事件流已结束。"
        }
        disconnectReasonOverride = nil

        opened = false
        connectedAt = nil
        subscriptionAcknowledged = false
        subscribedAgentIDs = []
        permanentlySkippedAgentIDs = []
        cancelAllSubscriptionWork()
        cancelAllFireAndForgetAcks()
        resetSendQueue()
        failAllPendingCommands(KimiError(code: nil, message: "Kimi 连接已断开，请重试。"))
        await closeTransport(closingGeneration: generation)
        guard started, generation == connectionGeneration else { return .exit }
        emit(.disconnected(reason: reason))

        if let streamFailure, Self.isAuthCloseFailure(streamFailure) {
            emit(.authFailed(message: reason))
            await stopSupervisionAfterTerminalState()
            return .exit
        }

        let delay = Self.reconnectDelay(forAttempt: attemptIndex, configuration: configuration)
        emit(.reconnecting(attempt: attemptIndex, delay: delay))
        return .reconnect(delay: delay)
    }

    private func openOnce(generation: Int) async throws {
        let url: URL
        do {
            url = try endpoint.webSocketURL(clientID: clientID)
        } catch {
            throw LiveClientSetupError.invalidEndpoint(error.localizedDescription)
        }

        do {
            let token = try await resolveToken(forceRefresh: false)
            guard started, !Task.isCancelled, generation == connectionGeneration else { throw CancellationError() }
            try await performSerializedTransportOpen(
                url: url,
                headers: Self.headers(forToken: token),
                generation: generation
            )
        } catch {
            guard started, !Task.isCancelled, generation == connectionGeneration else { throw CancellationError() }
            if error is CancellationError { throw error }

            // 401 只在本次尝试内强制刷新一次并立即重试 open 一次（防无限刷）。
            let canRefreshOn401: Bool
            if Self.isHandshake401(error) {
                if !endpoint.isDirect {
                    canRefreshOn401 = true
                } else {
                    // direct 静态 directToken 不强刷；仅当调用方显式注入 tokenProvider 时允许它轮换
                    canRefreshOn401 = customTokenProvider != nil && endpoint.resolvedDirectToken() == nil
                }
            } else {
                canRefreshOn401 = false
            }
            guard canRefreshOn401 else { throw error }

            let refreshedToken = try await resolveToken(forceRefresh: true)
            guard started, !Task.isCancelled, generation == connectionGeneration else { throw CancellationError() }
            try await performSerializedTransportOpen(
                url: url,
                headers: Self.headers(forToken: refreshedToken),
                generation: generation
            )
        }
    }

    /// `transport.open` 串行链：多次 open 不会并发重入底层 socket，但新 open 只等待前一个 open 完成，
    /// 绝不排在一个尚未返回的 `close` 后面（避免慢 close 阻塞快速 start）。调用方取消会透传取消内部 open Task。
    private func performSerializedTransportOpen(
        url: URL,
        headers: [String: String],
        generation: Int
    ) async throws {
        let previous = transportOpenTail
        let transport = self.transport
        let openTask = Task { [weak self] () -> Result<Void, any Error> in
            await previous?.value
            guard !Task.isCancelled else { return .failure(CancellationError()) }
            guard let client = self else { return .failure(CancellationError()) }
            let claimed = await client.claimTransportOpen(generation: generation)
            guard claimed, !Task.isCancelled else { return .failure(CancellationError()) }
            do {
                try await transport.open(url: url, headers: headers)
                return .success(())
            } catch {
                return .failure(error)
            }
        }
        transportOpenTail = Task { _ = await openTask.value }
        try await withTaskCancellationHandler {
            try await openTask.value.get()
        } onCancel: {
            openTask.cancel()
        }
    }

    private func claimTransportOpen(generation: Int) -> Bool {
        guard started, generation == connectionGeneration else { return false }
        activeTransportGeneration = generation
        return true
    }

    /// 代际保护的 close：只有目标代际仍拥有当前底层 socket 时才真正调用 `transport.close()`，
    /// 防止旧连接/旧 supervisor 迟到的 close 关掉刚 open 的新 socket。置 nil 与判断在同一 actor 同步段内原子完成。
    private func closeTransport(closingGeneration: Int) async {
        guard activeTransportGeneration == closingGeneration else { return }
        activeTransportGeneration = nil
        await transport.close()
    }

    private func resolveToken(forceRefresh: Bool) async throws -> String? {
        if endpoint.isDirect {
            if let direct = endpoint.resolvedDirectToken(), !direct.isEmpty {
                return direct
            }
            // K2 补充铁律：直连无 directToken 且未显式注入 provider 时，绝不默认调云端 OAuth refresh token。
            if let customTokenProvider {
                let token = try await customTokenProvider(forceRefresh)
                return token.isEmpty ? nil : token
            }
            return nil
        }

        if let customTokenProvider {
            let token = try await customTokenProvider(forceRefresh)
            return token.isEmpty ? nil : token
        }
        return try await KimiAuthStore.shared.bearerToken(forceRefresh: forceRefresh)
    }

    private static func headers(forToken token: String?) -> [String: String] {
        guard let token, !token.isEmpty else { return [:] }
        // 绝不使用 Sec-WebSocket-Protocol 携带 token（relay 回显风险），也不自定义 Origin。
        return ["Authorization": "Bearer \(token)"]
    }

    private static func sleepForBackoff(_ delay: TimeInterval) async {
        // 下限 5ms 兜底防止 delay=0 配置下 tight spin；Task.sleep 响应取消。
        let duration = max(delay, 0.005)
        try? await Task.sleep(for: .seconds(duration))
    }

    private static func reconnectDelay(
        forAttempt attempt: Int,
        configuration: KimiLiveConfiguration
    ) -> TimeInterval {
        let exponent = min(max(attempt, 0), 6)
        let base = min(
            configuration.reconnectMaxDelay,
            configuration.reconnectBaseDelay * pow(2.0, Double(exponent))
        )
        let jitter = configuration.reconnectJitterMax > 0
            ? Double.random(in: 0..<configuration.reconnectJitterMax)
            : 0
        return base + jitter
    }

    static func subscribeRetryDelay(
        attempt: Int,
        configuration: KimiLiveConfiguration
    ) -> TimeInterval {
        if attempt < 8 {
            return min(
                configuration.subscribeRetryMaxDelay,
                configuration.subscribeRetryBaseDelay * pow(2.0, Double(max(attempt, 0)))
            )
        }
        return configuration.subscribeRetryLongDelay
    }

    // MARK: - focus 与 agent 订阅公开接口

    public func setFocus(_ sessionID: String?) async {
        await applySetFocus(sessionID)
    }

    public func setFocus(sessionID: String?) async {
        await applySetFocus(sessionID)
    }

    private func applySetFocus(_ sessionID: String?) async {
        focusSequence &+= 1
        let seq = focusSequence

        var targetSession: String?
        var extraScopedAgent: String?
        if let sessionID {
            let trimmed = sessionID.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                let scope = KimiSubagentKey.resolveScope(trimmed)
                targetSession = scope.sessionID
                if scope.agentID != "main", !scope.agentID.isEmpty {
                    extraScopedAgent = scope.agentID
                }
            }
        }

        if let targetSession {
            var desired = desiredAgentIDs[targetSession] ?? ["main"]
            desired.insert("main")
            if let extraScopedAgent { desired.insert(extraScopedAgent) }
            desiredAgentIDs[targetSession] = desired
        }

        guard targetSession != focusedSessionID else { return }
        let previous = focusedSessionID
        focusedSessionID = targetSession
        subscriptionAcknowledged = false
        subscribedAgentIDs = []
        permanentlySkippedAgentIDs = []
        cancelSubscribeBatchesAndRetries()

        guard opened, started else { return }

        // enqueueSend 为 actor 内同步非 async 操作：退订与订阅之间不存在 await 交错窗口，
        // 且进入串行上行队列严格按 actor 状态变更顺序落到 socket。
        if let previous, !previous.isEmpty {
            sendFireAndForgetCommand([
                "type": "unsubscribe",
                "request_id": UUID().uuidString,
                "session_id": previous,
            ])
        }

        guard let targetSession,
              targetSession == focusedSessionID,
              seq == focusSequence,
              started,
              opened
        else { return }

        sendSubscribe(
            sessionID: targetSession,
            agents: orderedDesiredAgents(for: targetSession),
            isMainBatch: true,
            attempt: 0
        )
    }

    public func addAgents(_ agentIDs: [String], sessionID: String? = nil) async {
        var targetSession: String?
        var scopedAgent: String?
        if let sessionID {
            let scope = KimiSubagentKey.resolveScope(sessionID)
            if !scope.sessionID.isEmpty {
                targetSession = scope.sessionID
                if scope.agentID != "main" { scopedAgent = scope.agentID }
            }
        } else {
            targetSession = focusedSessionID
        }
        guard let targetSession, !targetSession.isEmpty else { return }

        var clean: [String] = []
        var seen: Set<String> = []
        for id in agentIDs + (scopedAgent.map { [$0] } ?? []) {
            guard !id.isEmpty, id != "main", !seen.contains(id) else { continue }
            seen.insert(id)
            clean.append(id)
        }
        guard !clean.isEmpty else { return }

        var desired = desiredAgentIDs[targetSession] ?? ["main"]
        desired.insert("main")
        desired.formUnion(clean)
        desiredAgentIDs[targetSession] = desired
        // 显式重新添加视为撤销之前的永久跳过标记
        permanentlySkippedAgentIDs.subtract(clean)

        guard opened, started, targetSession == focusedSessionID else { return }

        let inFlight = inFlightSubscribingAgents(sessionID: targetSession)
        let incremental = clean
            .filter { !subscribedAgentIDs.contains($0) && !inFlight.contains($0) }
            .sorted()
        guard !incremental.isEmpty else { return }

        sendSubscribe(
            sessionID: targetSession,
            agents: incremental,
            isMainBatch: false,
            attempt: 0
        )
    }

    public func removeAgents(_ agentIDs: [String], sessionID: String? = nil) async {
        let rawSession = sessionID ?? focusedSessionID
        guard let rawSession else { return }
        let targetSession = KimiSubagentKey.resolveScope(rawSession).sessionID
        guard !targetSession.isEmpty else { return }

        var seen: Set<String> = []
        let removing: [String] = agentIDs.compactMap { id in
            guard !id.isEmpty, id != "main", !seen.contains(id) else { return nil }
            seen.insert(id)
            return id
        }
        guard !removing.isEmpty else { return }

        var desired = desiredAgentIDs[targetSession] ?? ["main"]
        desired.subtract(removing)
        desired.insert("main")
        desiredAgentIDs[targetSession] = desired

        if targetSession == focusedSessionID {
            subscribedAgentIDs.subtract(removing)
        }

        guard opened, started, targetSession == focusedSessionID else { return }
        sendFireAndForgetCommand([
            "type": "unsubscribe",
            "request_id": UUID().uuidString,
            "session_id": targetSession,
            "agent_ids": removing.sorted(),
        ])
    }

    private func desiredSet(for sessionID: String) -> Set<String> {
        var set = desiredAgentIDs[sessionID] ?? ["main"]
        set.insert("main")
        return set
    }

    private func orderedDesiredAgents(for sessionID: String) -> [String] {
        Self.orderMainFirst(desiredSet(for: sessionID))
    }

    private static func orderMainFirst(_ set: Set<String>) -> [String] {
        let cleaned = set.filter { !$0.isEmpty }
        let hasMain = cleaned.contains("main")
        let rest = cleaned.filter { $0 != "main" }.sorted()
        return hasMain ? ["main"] + rest : rest
    }

    private func inFlightSubscribingAgents(sessionID: String) -> Set<String> {
        pendingBatches.values
            .filter { $0.sessionID == sessionID }
            .reduce(into: Set<String>()) { $0.formUnion($1.addedAgents) }
    }

    private func sendSubscribe(
        sessionID: String,
        agents: [String],
        isMainBatch: Bool,
        attempt: Int
    ) {
        guard opened, started else { return }
        let ordered = Self.orderMainFirst(Set(agents.filter { !$0.isEmpty }))
        guard !ordered.isEmpty else { return }

        let requestID = UUID().uuidString
        let gen = connectionGeneration
        var batch = SubscribeBatch(
            sessionID: sessionID,
            addedAgents: Set(ordered),
            isMainBatch: isMainBatch,
            attempt: attempt,
            generation: gen,
            timeoutTask: nil
        )

        let timeoutInterval = max(configuration.responseTimeout, 0.01)
        let timeoutTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(timeoutInterval))
            if Task.isCancelled { return }
            await self?.handleSubscribeBatchTimeout(requestID: requestID)
        }
        batch.timeoutTask = timeoutTask
        pendingBatches[requestID] = batch

        enqueueJSONObject(
            [
                "type": "subscribe",
                "request_id": requestID,
                "session_id": sessionID,
                "agent_ids": ordered,
            ],
            generation: gen,
            failureAction: .subscribeBatch(requestID: requestID)
        )
    }

    private func handleSubscribeBatchTimeout(requestID: String) {
        guard let batch = pendingBatches.removeValue(forKey: requestID) else { return }
        // 当前即该 timeoutTask 自身，不 cancel 自己
        guard started, opened, batch.generation == connectionGeneration else { return }
        guard batch.sessionID == focusedSessionID else { return }

        scheduleSubscribeRetry(sessionID: batch.sessionID, generation: batch.generation)
    }

    /// session 级单 timer + 单调退避计数：已有未触发 timer 时直接复用，不取消重排、不被增量失败拉回 base。
    private func scheduleSubscribeRetry(sessionID: String, generation: Int) {
        guard started, opened, generation == connectionGeneration else { return }
        guard subscribeRetries[sessionID] == nil else { return }

        let attempts = (subscribeRetryAttempts[sessionID] ?? 0) + 1
        subscribeRetryAttempts[sessionID] = attempts
        let delay = Self.subscribeRetryDelay(attempt: max(attempts - 1, 0), configuration: configuration)
        let token = UUID()
        let task = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(delay, 0.005)))
            guard !Task.isCancelled else { return }
            await self?.fireSubscribeRetry(
                sessionID: sessionID,
                token: token,
                generation: generation
            )
        }
        subscribeRetries[sessionID] = SubscribeRetryEntry(token: token, task: task)
    }

    private func fireSubscribeRetry(
        sessionID: String,
        token: UUID,
        generation: Int
    ) {
        guard !Task.isCancelled else { return }
        // token 匹配才移除自己，绝不误删后来重排的 timer。
        guard subscribeRetries[sessionID]?.token == token else { return }
        subscribeRetries.removeValue(forKey: sessionID)
        guard started, opened, generation == connectionGeneration else { return }
        guard focusedSessionID == sessionID else { return }

        // 只补「desired 减去已订阅与永久拒绝」的缺口；临时失败不加入永久跳过集合。
        let remaining = orderedDesiredAgents(for: sessionID).filter {
            !subscribedAgentIDs.contains($0) && !permanentlySkippedAgentIDs.contains($0)
        }
        guard !remaining.isEmpty else {
            subscribeRetryAttempts[sessionID] = nil
            return
        }

        let attemptIndex = max((subscribeRetryAttempts[sessionID] ?? 1) - 1, 0)
        sendSubscribe(
            sessionID: sessionID,
            agents: remaining,
            isMainBatch: remaining.contains("main"),
            attempt: attemptIndex
        )
    }

    private func cancelSubscribeBatchesAndRetries() {
        for batch in pendingBatches.values {
            batch.timeoutTask?.cancel()
        }
        pendingBatches.removeAll()
        for entry in subscribeRetries.values {
            entry.task.cancel()
        }
        subscribeRetries.removeAll()
        subscribeRetryAttempts.removeAll()
    }

    private func cancelAllSubscriptionWork() {
        cancelSubscribeBatchesAndRetries()
    }

    private func handleSubscribeResponse(batch: SubscribeBatch, code: Int, msg: String?) {
        guard started, opened, batch.generation == connectionGeneration else { return }
        guard batch.sessionID == focusedSessionID else { return }

        if code == 0 {
            let desired = desiredSet(for: batch.sessionID)
            subscribedAgentIDs.formUnion(batch.addedAgents.intersection(desired))
            let containsMain = batch.addedAgents.contains("main")
            if containsMain {
                subscriptionAcknowledged = true
            }
            let remaining = desired.subtracting(subscribedAgentIDs)
            if remaining.isEmpty || remaining.isSubset(of: permanentlySkippedAgentIDs) {
                subscribeRetries[batch.sessionID]?.task.cancel()
                subscribeRetries.removeValue(forKey: batch.sessionID)
                subscribeRetryAttempts[batch.sessionID] = nil
            }

            if containsMain {
                emit(.subscriptionAcknowledged(sessionID: batch.sessionID))
            }
            return
        }

        let message = msg ?? "订阅失败（code \(code)）。"
        lastError = message

        if Self.permanentSubscribeCodes.contains(code) {
            // 永久失败：不 kill WS、不安排重试、不发 subscriptionAcknowledged。
            permanentlySkippedAgentIDs.formUnion(batch.addedAgents)
            emit(.subscriptionRejected(sessionID: batch.sessionID, code: code, message: msg ?? ""))
        } else {
            // 临时失败：不永久拉黑 agent，按 session 单调退避重发未订阅缺口，不 finish 事件流。
            scheduleSubscribeRetry(sessionID: batch.sessionID, generation: connectionGeneration)
        }
    }

    // MARK: - 任务接口

    public func watchTask(
        sessionID: String,
        agentID: String,
        taskID: String,
        tailBytes: Int = 65536
    ) async {
        let scope = KimiSubagentKey.resolveScope(sessionID)
        let rootSession = scope.sessionID
        let resolvedAgent = agentID.isEmpty ? scope.agentID : agentID
        let clampedTail = min(max(tailBytes, 1024), 1_048_576)
        let key = Self.watchKey(sessionID: rootSession, agentID: resolvedAgent, taskID: taskID)

        // 同一活跃 watch key 重复显式 watch 幂等返回（内部重连恢复走 resendActiveWatches 独立路径照常发）。
        guard watches[key] == nil else { return }

        let entry = WatchEntry(
            sessionID: rootSession,
            agentID: resolvedAgent,
            taskID: taskID,
            tailBytes: clampedTail,
            expectedOffset: nil
        )
        watches[key] = entry

        guard opened, started else { return }
        sendWatch(entry, includeSinceWhenZero: false)
    }

    public func unwatchTask(sessionID: String, agentID: String, taskID: String) async {
        let scope = KimiSubagentKey.resolveScope(sessionID)
        let rootSession = scope.sessionID
        let resolvedAgent = agentID.isEmpty ? scope.agentID : agentID
        let key = Self.watchKey(sessionID: rootSession, agentID: resolvedAgent, taskID: taskID)
        watches.removeValue(forKey: key)

        guard opened, started else { return }
        sendFireAndForgetCommand([
            "type": "task.unwatch",
            "request_id": UUID().uuidString,
            "session_id": rootSession,
            "agent_id": resolvedAgent,
            "task_id": taskID,
        ])
    }

    public func stopTask(sessionID: String, agentID: String, taskID: String) async throws {
        try await performAwaitedTaskCommand(
            type: "task.stop",
            sessionID: sessionID,
            agentID: agentID,
            taskID: taskID
        )
    }

    public func backgroundTask(sessionID: String, agentID: String, taskID: String) async throws {
        try await performAwaitedTaskCommand(
            type: "task.background",
            sessionID: sessionID,
            agentID: agentID,
            taskID: taskID
        )
    }

    private func performAwaitedTaskCommand(
        type: String,
        sessionID: String,
        agentID: String,
        taskID: String
    ) async throws {
        guard opened, started else {
            throw KimiError(code: nil, message: "Kimi WebSocket 尚未连接，请稍后再试。")
        }
        let scope = KimiSubagentKey.resolveScope(sessionID)
        let resolvedAgent = agentID.isEmpty ? scope.agentID : agentID
        let requestID = UUID().uuidString
        let message: [String: Any] = [
            "type": type,
            "request_id": requestID,
            "session_id": scope.sessionID,
            "agent_id": resolvedAgent,
            "task_id": taskID,
        ]

        let box = KimiLivePendingBox()
        pendingCommands[requestID] = PendingCommandEntry(box: box)
        let timeoutInterval = max(configuration.responseTimeout, 0.01)
        let timeoutTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(timeoutInterval))
            if Task.isCancelled { return }
            await self?.handleCommandTimeout(requestID: requestID)
        }
        box.setTimeoutTask(timeoutTask)

        // 进入串行上行队列；send 抛错由 drain 通过 per-item 回调精确 complete 该 box，绝不吞错导致悬挂。
        enqueueJSONObject(
            message,
            generation: connectionGeneration,
            failureAction: .pendingCommand(requestID: requestID, box: box)
        )

        let ack = try await withTaskCancellationHandler {
            try await box.wait()
        } onCancel: { [weak self] in
            Task { await self?.cancelPendingCommand(requestID: requestID) }
        }

        guard ack.code == 0 else {
            let detail = (ack.msg?.isEmpty == false) ? ack.msg! : "操作失败"
            throw KimiError(code: ack.code, message: "\(detail)（code \(ack.code)）。")
        }
    }

    private func handleCommandTimeout(requestID: String) {
        guard let entry = pendingCommands.removeValue(forKey: requestID) else { return }
        entry.box.complete(.failure(KimiError(code: nil, message: "Kimi 操作超时，请重试。")))
    }

    private func cancelPendingCommand(requestID: String) {
        guard let entry = pendingCommands.removeValue(forKey: requestID) else { return }
        entry.box.complete(.failure(CancellationError()))
    }

    private func failAllPendingCommands(_ error: any Error) {
        let entries = pendingCommands.values
        pendingCommands.removeAll()
        for entry in entries {
            entry.box.complete(.failure(error))
        }
    }

    private func cancelAllFireAndForgetAcks() {
        for task in fireAndForgetTasks.values {
            task.cancel()
        }
        fireAndForgetTasks.removeAll()
    }

    private static func watchKey(sessionID: String, agentID: String, taskID: String) -> String {
        "\(sessionID)|\(agentID)|\(taskID)"
    }

    private func resendActiveWatches(includeSinceWhenZero: Bool) {
        guard opened, started else { return }
        let entries = watches.values.sorted {
            Self.watchKey(sessionID: $0.sessionID, agentID: $0.agentID, taskID: $0.taskID)
                < Self.watchKey(sessionID: $1.sessionID, agentID: $1.agentID, taskID: $1.taskID)
        }
        for entry in entries {
            guard opened, started else { return }
            sendWatch(entry, includeSinceWhenZero: includeSinceWhenZero)
        }
    }

    private func sendWatch(_ entry: WatchEntry, includeSinceWhenZero: Bool) {
        var object: [String: Any] = [
            "type": "task.watch",
            "request_id": UUID().uuidString,
            "session_id": entry.sessionID,
            "agent_id": entry.agentID,
            "task_id": entry.taskID,
            "tail_bytes": entry.tailBytes,
        ]
        if let expected = entry.expectedOffset {
            object["since_offset"] = max(0, expected)
        } else if includeSinceWhenZero {
            object["since_offset"] = 0
        }
        sendFireAndForgetCommand(object)
    }

    /// 非阻塞等待 ack 的上行（unsubscribe/task.watch/task.unwatch）：
    /// 用可超时清理的 task 记录 request_id，收到 response 或超时或 send 抛错时移除，永不泄漏。
    private func sendFireAndForgetCommand(_ object: [String: Any]) {
        guard let requestID = object["request_id"] as? String, !requestID.isEmpty else { return }
        let timeoutInterval = max(configuration.responseTimeout, 0.01)
        let timeoutTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(timeoutInterval))
            if Task.isCancelled { return }
            await self?.expireFireAndForget(requestID: requestID)
        }
        fireAndForgetTasks[requestID] = timeoutTask

        enqueueJSONObject(
            object,
            generation: connectionGeneration,
            failureAction: .fireAndForget(requestID: requestID)
        )
    }

    private func expireFireAndForget(requestID: String) {
        fireAndForgetTasks.removeValue(forKey: requestID)
    }

    // MARK: - 状态快照与看门狗

    public func statusSnapshot() async -> KimiLiveStatus {
        KimiLiveStatus(
            openRequested: openRequested,
            lastFrameAt: lastFrameAt,
            subscriptionPending: !pendingBatches.isEmpty,
            subscriptionAcknowledged: subscriptionAcknowledged,
            lastError: lastError,
            opened: opened,
            focusedSessionID: focusedSessionID,
            subscribedAgentCount: subscribedAgentIDs.count
        )
    }

    public func checkWatchdog(now: Date = Date()) async {
        guard started, opened else { return }
        guard disconnectReasonOverride == nil else { return }
        // 以「当前连接内最近一次活跃时刻」为基准：max(最近帧时刻, 本连接 open 时刻)。
        // 旧连接遗留的 lastFrameAt 绝不会把刚 open 的新连接误判为假死（避免永久重连 livelock）。
        let reference = max(lastFrameAt ?? .distantPast, connectedAt ?? .distantPast)
        guard reference != .distantPast else { return }
        guard now.timeIntervalSince(reference) > configuration.staleThreshold else { return }

        let reason = "WebSocket 超过 \(Int(configuration.staleThreshold)) 秒无帧，主动断开重连。"
        lastError = reason
        disconnectReasonOverride = reason
        // close 会 finish frames() 流（含正常 EOF），监督循环退出流迭代后走统一断线退避重连。
        await closeTransport(closingGeneration: connectionGeneration)
    }

    // MARK: - 入站帧与响应消化

    private func handleIncomingText(_ text: String, generation: Int) {
        // 每次收到任意帧（含 ping/pong/response）都刷新 lastFrameAt
        lastFrameAt = Date()
        guard started, opened, generation == connectionGeneration else { return }
        guard let frame = KimiFrameDecoder.decode(text) else { return }

        switch frame {
        case .ping:
            var pong: [String: Any] = ["type": "pong"]
            if let data = text.data(using: .utf8),
               let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
               let nonce = object["nonce"] {
                pong["nonce"] = nonce
            }
            enqueueJSONObject(pong, generation: generation, failureAction: nil)

        case .pong:
            break

        case let .response(requestID, code, msg, _):
            handleResponse(requestID: requestID, code: code, msg: msg)

        case let .taskOutput(sessionID, agentID, taskID, offset, text):
            let key = Self.watchKey(sessionID: sessionID, agentID: agentID, taskID: taskID)
            // unwatch 之后迟到的 task.output 直接忽略，不再广播给已关闭 sheet。
            guard var entry = watches[key] else { return }
            var contiguous = true
            if let expected = entry.expectedOffset {
                contiguous = (offset == expected)
            }
            entry.expectedOffset = offset + text.utf8.count
            watches[key] = entry
            emit(.taskOutput(
                sessionID: sessionID,
                agentID: agentID,
                taskID: taskID,
                offset: offset,
                text: text,
                contiguous: contiguous
            ))

        default:
            emit(.frame(frame))
        }
    }

    private func handleResponse(requestID: String, code: Int, msg: String?) {
        if let batch = pendingBatches.removeValue(forKey: requestID) {
            batch.timeoutTask?.cancel()
            handleSubscribeResponse(batch: batch, code: code, msg: msg)
            return
        }
        if let entry = pendingCommands.removeValue(forKey: requestID) {
            entry.box.complete(.success(CommandAck(code: code, msg: msg)))
            return
        }
        if let task = fireAndForgetTasks.removeValue(forKey: requestID) {
            task.cancel()
            if code != 0 {
                lastError = msg ?? "请求失败（code \(code)）。"
            }
            return
        }
        // 未匹配的迟到/其它响应静默消化，不污染 pending 也不广播噪音。
    }

    // MARK: - 上行编码与串行发送队列

    private func enqueueJSONObject(
        _ object: [String: Any],
        generation: Int,
        failureAction: SendFailureAction?
    ) {
        guard let data = try? JSONSerialization.data(withJSONObject: object),
              let text = String(data: data, encoding: .utf8) else {
            if let failureAction {
                handleSendFailure(
                    failureAction,
                    error: KimiError(code: nil, message: "上行消息编码失败。"),
                    isCancellation: true
                )
            }
            return
        }
        enqueueSend(text, generation: generation, failureAction: failureAction)
    }

    /// 同步非 async 入队：严格保持 actor 内调用顺序，并由单一 drain Task 串行 `transport.send`，
    /// 上一帧 send 返回后才发下一帧；绝不出现并发 send 乱序或后发先至。
    private func enqueueSend(_ text: String, generation: Int, failureAction: SendFailureAction?) {
        sendQueue.append(SendItem(text: text, generation: generation, failureAction: failureAction))
        guard activeSendDrainID == nil else { return }
        let drainID = UUID()
        activeSendDrainID = drainID
        sendDrainTask = Task { [weak self, drainID] in
            await self?.runSendDrain(id: drainID)
        }
    }

    private func runSendDrain(id: UUID) async {
        while !Task.isCancelled {
            guard activeSendDrainID == id else { return }
            guard !sendQueue.isEmpty else {
                activeSendDrainID = nil
                sendDrainTask = nil
                return
            }
            let item = sendQueue.removeFirst()
            guard item.generation == connectionGeneration, started, opened else {
                handleSendFailure(
                    item.failureAction,
                    error: CancellationError(),
                    isCancellation: true
                )
                continue
            }
            do {
                try await transport.send(item.text)
            } catch {
                handleSendFailure(item.failureAction, error: error, isCancellation: false)
            }
        }
        if activeSendDrainID == id {
            activeSendDrainID = nil
            sendDrainTask = nil
        }
    }

    private func resetSendQueue() {
        let dropped = sendQueue
        sendQueue.removeAll()
        sendDrainTask?.cancel()
        sendDrainTask = nil
        activeSendDrainID = nil
        for item in dropped {
            handleSendFailure(item.failureAction, error: CancellationError(), isCancellation: true)
        }
    }

    private func handleSendFailure(
        _ action: SendFailureAction?,
        error: any Error,
        isCancellation: Bool
    ) {
        guard let action else { return }
        switch action {
        case let .subscribeBatch(requestID):
            guard let batch = pendingBatches.removeValue(forKey: requestID) else { return }
            batch.timeoutTask?.cancel()
            if !isCancellation {
                lastError = error.localizedDescription
            }
            // send 抛错不能静默漏订：清掉 pending batch（subscriptionPending 立即回落）后按 session 退避重发缺口。
            if !isCancellation,
               started,
               opened,
               batch.generation == connectionGeneration,
               batch.sessionID == focusedSessionID {
                scheduleSubscribeRetry(sessionID: batch.sessionID, generation: batch.generation)
            }

        case let .pendingCommand(requestID, box):
            pendingCommands.removeValue(forKey: requestID)
            box.complete(.failure(error))

        case let .fireAndForget(requestID):
            if let task = fireAndForgetTasks.removeValue(forKey: requestID) {
                task.cancel()
                if !isCancellation {
                    lastError = error.localizedDescription
                }
            }
        }
    }

    // MARK: - 错误判定与内部类型

    private static func isHandshake401(_ error: any Error) -> Bool {
        if let wsError = error as? KimiWSError,
           case let .handshakeFailed(status, _) = wsError,
           status == 401 {
            return true
        }
        if let urlError = error as? URLError, urlError.code == .userAuthenticationRequired { return true }
        return false
    }

    private static func isAuthFailure(_ error: any Error) -> Bool {
        if isHandshake401(error) { return true }
        if let authError = error as? KimiAuthError {
            switch authError {
            case .notLoggedIn, .unauthorized, .expiredToken, .refreshFailed:
                return true
            case let .http(status):
                return status == 401
            case let .server(_, status):
                return status == 401
            default:
                return false
            }
        }
        if let kimiError = error as? KimiError {
            return kimiError.httpStatus == 401 || kimiError.code == 40101
        }
        return false
    }

    private static func isAuthCloseFailure(_ error: any Error) -> Bool {
        if let kimiError = error as? KimiError, kimiError.code == 1008 { return true }
        // 精确匹配 close code 1008 表达（如 "WebSocket closed（code 1008）" / "code 1008"），
        // 绝不用宽泛 contains("1008") 误判 "端口 11008" / "code 11008" 等网络错误。
        let candidateText: String?
        if let wsError = error as? KimiWSError, case let .receiveFailed(message) = wsError {
            candidateText = message
        } else if let kimiError = error as? KimiError {
            candidateText = kimiError.message
        } else {
            candidateText = nil
        }
        guard let text = candidateText,
              let regex = try? NSRegularExpression(pattern: #"code\s+1008\b"#, options: [.caseInsensitive])
        else { return false }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.firstMatch(in: text, options: [], range: range) != nil
    }
}

/// 仅供 supervisor 长驻 static 循环持有的弱引用盒（本身被 Task 强持有，但不强持有 client）。
private final class KimiLiveWeakBox: @unchecked Sendable {
    weak var client: KimiLiveClient?

    init(_ client: KimiLiveClient) {
        self.client = client
    }
}

private struct KimiLiveCommandAck {
    var code: Int
    var msg: String?
}

private enum LiveClientSetupError: Error, LocalizedError {
    case invalidEndpoint(String)

    var errorDescription: String? {
        switch self {
        case let .invalidEndpoint(message): return message
        }
    }
}

private final class KimiLiveEventHub: @unchecked Sendable {
    private let lock = NSLock()
    private var continuations: [UUID: AsyncThrowingStream<KimiLiveEvent, Error>.Continuation] = [:]

    func add(_ id: UUID, _ continuation: AsyncThrowingStream<KimiLiveEvent, Error>.Continuation) {
        lock.withLock { continuations[id] = continuation }
    }

    func remove(_ id: UUID) {
        lock.withLock { _ = continuations.removeValue(forKey: id) }
    }

    func yield(_ event: KimiLiveEvent) {
        let targets = lock.withLock { Array(continuations.values) }
        for continuation in targets {
            continuation.yield(event)
        }
    }

    func finishAll() {
        let targets: [AsyncThrowingStream<KimiLiveEvent, Error>.Continuation] = lock.withLock {
            let all = Array(continuations.values)
            continuations.removeAll()
            return all
        }
        for continuation in targets {
            continuation.finish()
        }
    }
}

/// 一次性 pending command 响应盒：线程安全、恰好 resume 一次，支持响应先于 wait() 到达、超时取消定时器。
private final class KimiLivePendingBox: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<KimiLiveCommandAck, any Error>?
    private var result: Result<KimiLiveCommandAck, any Error>?
    private var timeoutTask: Task<Void, Never>?

    func setTimeoutTask(_ task: Task<Void, Never>) {
        let cancelNow: Bool = lock.withLock {
            if result != nil { return true }
            timeoutTask = task
            return false
        }
        if cancelNow { task.cancel() }
    }

    func complete(_ newResult: Result<KimiLiveCommandAck, any Error>) {
        let pair: (CheckedContinuation<KimiLiveCommandAck, any Error>?, Task<Void, Never>?)? = lock.withLock {
            guard result == nil else { return nil }
            result = newResult
            let cont = continuation
            continuation = nil
            let timer = timeoutTask
            timeoutTask = nil
            return (cont, timer)
        }
        guard let pair else { return }
        pair.1?.cancel()
        pair.0?.resume(with: newResult)
    }

    func wait() async throws -> KimiLiveCommandAck {
        try await withCheckedThrowingContinuation { cont in
            let existing: Result<KimiLiveCommandAck, any Error>? = lock.withLock {
                if let result { return result }
                continuation = cont
                return nil
            }
            if let existing { cont.resume(with: existing) }
        }
    }
}
