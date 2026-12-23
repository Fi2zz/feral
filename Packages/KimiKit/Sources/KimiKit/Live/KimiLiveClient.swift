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

    // MARK: - 订阅状态

    private var desiredAgentIDs: [String: Set<String>] = [:]
    private var subscribedAgentIDs: Set<String> = []
    private var permanentlySkippedAgentIDs: Set<String> = []
    private var subscriptionAcknowledged = false
    private var pendingBatches: [String: SubscribeBatch] = [:]
    private var subscribeRetryTasks: [String: Task<Void, Never>] = [:]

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
    private var watchesResentGeneration = -1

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

        supervisorTask = Task { [weak self] in
            await self?.runSupervisor()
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
        started = false
        openRequested = false
        opened = false
        connectedAt = nil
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
        failAllPendingCommands(KimiError(code: nil, message: "Kimi 连接已关闭。"))
        await transport.close()
        eventHub.finishAll()
    }

    private func stopSupervisionAfterTerminalState() async {
        started = false
        openRequested = false
        opened = false
        connectedAt = nil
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
        failAllPendingCommands(KimiError(code: nil, message: "Kimi 连接已停止。"))
        await transport.close()
    }

    // MARK: - 监督主循环

    private func runSupervisor() async {
        var consecutiveFailures = 0
        while started && !Task.isCancelled {
            connectionGeneration &+= 1
            let gen = connectionGeneration

            do {
                try await openOnce(generation: gen)
            } catch {
                guard started, !Task.isCancelled, gen == connectionGeneration else {
                    if !started { await transport.close() }
                    return
                }
                if error is CancellationError { return }

                let message = error.localizedDescription
                lastError = message

                if error is LiveClientSetupError {
                    // 端点本身非法（如非官方 relay / 缺 deviceID）：停止重试，不空转
                    opened = false
                    emit(.disconnected(reason: message))
                    await stopSupervisionAfterTerminalState()
                    return
                }

                if Self.isAuthFailure(error) {
                    emit(.authFailed(message: message))
                    await stopSupervisionAfterTerminalState()
                    return
                }

                await transport.close()
                guard started, !Task.isCancelled, gen == connectionGeneration else { return }
                opened = false
                subscriptionAcknowledged = false
                emit(.disconnected(reason: message))
                let delay = Self.reconnectDelay(forAttempt: consecutiveFailures, configuration: configuration)
                emit(.reconnecting(attempt: consecutiveFailures, delay: delay))
                consecutiveFailures += 1
                await Self.sleepForBackoff(delay)
                continue
            }

            guard started, !Task.isCancelled, gen == connectionGeneration else {
                if !started { await transport.close() }
                return
            }

            opened = true
            connectedAt = Date()
            subscriptionAcknowledged = false
            subscribedAgentIDs = []
            permanentlySkippedAgentIDs = []
            watchesResentGeneration = -1
            successfulOpenCount += 1
            consecutiveFailures = 0
            disconnectReasonOverride = nil
            emit(.connected)

            if let focus = focusedSessionID {
                await sendSubscribe(
                    sessionID: focus,
                    agents: orderedDesiredAgents(for: focus),
                    isMainBatch: true,
                    attempt: 0
                )
            } else {
                await resendActiveWatches(includeSinceWhenZero: successfulOpenCount > 1)
            }

            let stream = transport.frames()
            var streamFailure: (any Error)?
            do {
                for try await text in stream {
                    if Task.isCancelled || !started || gen != connectionGeneration { break }
                    await handleIncomingText(text, generation: gen)
                }
            } catch {
                streamFailure = error
            }

            guard started, !Task.isCancelled, gen == connectionGeneration else {
                if !started { await transport.close() }
                return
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
            failAllPendingCommands(KimiError(code: nil, message: "Kimi 连接已断开，请重试。"))
            await transport.close()
            guard started, !Task.isCancelled, gen == connectionGeneration else { return }
            emit(.disconnected(reason: reason))

            if let streamFailure, Self.isAuthCloseFailure(streamFailure) {
                emit(.authFailed(message: reason))
                await stopSupervisionAfterTerminalState()
                return
            }

            let delay = Self.reconnectDelay(forAttempt: consecutiveFailures, configuration: configuration)
            emit(.reconnecting(attempt: consecutiveFailures, delay: delay))
            consecutiveFailures += 1
            await Self.sleepForBackoff(delay)
        }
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
            try await transport.open(url: url, headers: Self.headers(forToken: token))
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
            try await transport.open(url: url, headers: Self.headers(forToken: refreshedToken))
        }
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

        if let previous, !previous.isEmpty {
            await sendFireAndForgetCommand([
                "type": "unsubscribe",
                "request_id": UUID().uuidString,
                "session_id": previous,
            ])
        }

        if let targetSession {
            await sendSubscribe(
                sessionID: targetSession,
                agents: orderedDesiredAgents(for: targetSession),
                isMainBatch: true,
                attempt: 0
            )
        }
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

        await sendSubscribe(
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
        await sendFireAndForgetCommand([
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
    ) async {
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
        pendingBatches[requestID] = batch

        let timeoutInterval = max(configuration.responseTimeout, 0.01)
        let timeoutTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(timeoutInterval))
            if Task.isCancelled { return }
            await self?.handleSubscribeBatchTimeout(requestID: requestID)
        }
        batch.timeoutTask = timeoutTask
        pendingBatches[requestID] = batch

        do {
            try await sendJSONObject([
                "type": "subscribe",
                "request_id": requestID,
                "session_id": sessionID,
                "agent_ids": ordered,
            ])
        } catch {
            // send 抛错立即移除刚插入的 batch 并取消超时 task，绝不残留 subscriptionPending
            if let removed = pendingBatches.removeValue(forKey: requestID) {
                removed.timeoutTask?.cancel()
            }
            lastError = error.localizedDescription
        }
    }

    private func handleSubscribeBatchTimeout(requestID: String) {
        guard let batch = pendingBatches.removeValue(forKey: requestID) else { return }
        // 当前即该 timeoutTask 自身，不 cancel 自己
        guard started, opened, batch.generation == connectionGeneration else { return }
        guard batch.sessionID == focusedSessionID else { return }

        scheduleSubscribeRetry(
            sessionID: batch.sessionID,
            delayIndex: batch.attempt,
            nextAttempt: batch.attempt + 1,
            isMainBatch: batch.isMainBatch,
            generation: connectionGeneration
        )
    }

    private func scheduleSubscribeRetry(
        sessionID: String,
        delayIndex: Int,
        nextAttempt: Int,
        isMainBatch: Bool,
        generation: Int
    ) {
        subscribeRetryTasks[sessionID]?.cancel()
        let delay = Self.subscribeRetryDelay(attempt: delayIndex, configuration: configuration)
        subscribeRetryTasks[sessionID] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(delay, 0.005)))
            if Task.isCancelled { return }
            await self?.fireSubscribeRetry(
                sessionID: sessionID,
                nextAttempt: nextAttempt,
                isMainBatch: isMainBatch,
                generation: generation
            )
        }
    }

    private func fireSubscribeRetry(
        sessionID: String,
        nextAttempt: Int,
        isMainBatch: Bool,
        generation: Int
    ) async {
        subscribeRetryTasks.removeValue(forKey: sessionID)
        guard started, opened, generation == connectionGeneration else { return }
        guard focusedSessionID == sessionID else { return }

        // 只补「desired 减去已订阅与永久拒绝」的缺口；临时失败不加入永久跳过集合。
        let remaining = orderedDesiredAgents(for: sessionID).filter {
            !subscribedAgentIDs.contains($0) && !permanentlySkippedAgentIDs.contains($0)
        }
        guard !remaining.isEmpty else { return }

        await sendSubscribe(
            sessionID: sessionID,
            agents: remaining,
            isMainBatch: isMainBatch,
            attempt: nextAttempt
        )
    }

    private func cancelSubscribeBatchesAndRetries() {
        for batch in pendingBatches.values {
            batch.timeoutTask?.cancel()
        }
        pendingBatches.removeAll()
        for task in subscribeRetryTasks.values {
            task.cancel()
        }
        subscribeRetryTasks.removeAll()
    }

    private func cancelAllSubscriptionWork() {
        cancelSubscribeBatchesAndRetries()
    }

    private func handleSubscribeResponse(batch: SubscribeBatch, code: Int, msg: String?) async {
        guard started, opened, batch.generation == connectionGeneration else { return }
        guard batch.sessionID == focusedSessionID else { return }

        if code == 0 {
            let desired = desiredSet(for: batch.sessionID)
            subscribedAgentIDs.formUnion(batch.addedAgents.intersection(desired))
            if batch.isMainBatch {
                subscriptionAcknowledged = true
            }
            let remaining = desired.subtracting(subscribedAgentIDs)
            if remaining.isEmpty || remaining.isSubset(of: permanentlySkippedAgentIDs) {
                subscribeRetryTasks[batch.sessionID]?.cancel()
                subscribeRetryTasks.removeValue(forKey: batch.sessionID)
            }

            emit(.subscriptionAcknowledged(sessionID: batch.sessionID))

            if batch.isMainBatch, watchesResentGeneration != connectionGeneration {
                watchesResentGeneration = connectionGeneration
                await resendActiveWatches(includeSinceWhenZero: successfulOpenCount > 1)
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
            // 临时失败：不永久拉黑 agent，按退避重发未订阅缺口，不 finish 事件流。
            scheduleSubscribeRetry(
                sessionID: batch.sessionID,
                delayIndex: batch.attempt,
                nextAttempt: batch.attempt + 1,
                isMainBatch: batch.isMainBatch,
                generation: connectionGeneration
            )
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

        let entry = WatchEntry(
            sessionID: rootSession,
            agentID: resolvedAgent,
            taskID: taskID,
            tailBytes: clampedTail,
            expectedOffset: watches[key]?.expectedOffset
        )
        watches[key] = entry

        guard opened, started else { return }
        await sendWatch(entry, includeSinceWhenZero: false)
    }

    public func unwatchTask(sessionID: String, agentID: String, taskID: String) async {
        let scope = KimiSubagentKey.resolveScope(sessionID)
        let rootSession = scope.sessionID
        let resolvedAgent = agentID.isEmpty ? scope.agentID : agentID
        let key = Self.watchKey(sessionID: rootSession, agentID: resolvedAgent, taskID: taskID)
        watches.removeValue(forKey: key)

        guard opened, started else { return }
        await sendFireAndForgetCommand([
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

        do {
            try await sendJSONObject(message)
        } catch {
            pendingCommands.removeValue(forKey: requestID)
            box.complete(.failure(error))
            throw error
        }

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

    private func resendActiveWatches(includeSinceWhenZero: Bool) async {
        guard opened, started else { return }
        let entries = watches.values.sorted {
            Self.watchKey(sessionID: $0.sessionID, agentID: $0.agentID, taskID: $0.taskID)
                < Self.watchKey(sessionID: $1.sessionID, agentID: $1.agentID, taskID: $1.taskID)
        }
        for entry in entries {
            guard opened, started else { return }
            await sendWatch(entry, includeSinceWhenZero: includeSinceWhenZero)
        }
    }

    private func sendWatch(_ entry: WatchEntry, includeSinceWhenZero: Bool) async {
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
        await sendFireAndForgetCommand(object)
    }

    /// 非阻塞等待 ack 的上行（subscribe 增量之外的 unsubscribe/task.watch/task.unwatch）：
    /// 用可超时清理的 task 记录 request_id，收到 response 或超时或 send 抛错时移除，永不泄漏。
    private func sendFireAndForgetCommand(_ object: [String: Any]) async {
        guard let requestID = object["request_id"] as? String, !requestID.isEmpty else { return }
        let timeoutInterval = max(configuration.responseTimeout, 0.01)
        let timeoutTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(timeoutInterval))
            if Task.isCancelled { return }
            await self?.expireFireAndForget(requestID: requestID)
        }
        fireAndForgetTasks[requestID] = timeoutTask

        do {
            try await sendJSONObject(object)
        } catch {
            fireAndForgetTasks.removeValue(forKey: requestID)?.cancel()
            lastError = error.localizedDescription
        }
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
        guard let reference = lastFrameAt ?? connectedAt else { return }
        guard now.timeIntervalSince(reference) > configuration.staleThreshold else { return }

        let reason = "WebSocket 超过 \(Int(configuration.staleThreshold)) 秒无帧，主动断开重连。"
        lastError = reason
        disconnectReasonOverride = reason
        // close 会 finish frames() 流（含正常 EOF），监督循环退出流迭代后走统一断线退避重连。
        await transport.close()
    }

    // MARK: - 入站帧与响应消化

    private func handleIncomingText(_ text: String, generation: Int) async {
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
            try? await sendJSONObject(pong)

        case .pong:
            break

        case let .response(requestID, code, msg, _):
            await handleResponse(requestID: requestID, code: code, msg: msg)

        case let .taskOutput(sessionID, agentID, taskID, offset, text):
            let key = Self.watchKey(sessionID: sessionID, agentID: agentID, taskID: taskID)
            var contiguous = true
            if var entry = watches[key] {
                if let expected = entry.expectedOffset {
                    contiguous = (offset == expected)
                }
                entry.expectedOffset = offset + text.utf8.count
                watches[key] = entry
            }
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

    private func handleResponse(requestID: String, code: Int, msg: String?) async {
        if let batch = pendingBatches.removeValue(forKey: requestID) {
            batch.timeoutTask?.cancel()
            await handleSubscribeResponse(batch: batch, code: code, msg: msg)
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

    // MARK: - 上行编码发送

    private func sendJSONObject(_ object: [String: Any]) async throws {
        let data = try JSONSerialization.data(withJSONObject: object)
        guard let text = String(data: data, encoding: .utf8) else { return }
        try await transport.send(text)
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
        let text = error.localizedDescription
        return text.contains("1008")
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
