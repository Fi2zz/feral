import Foundation
import KimiKit

/// 消费者流生命周期标记：`events()` 同步注册与 `onTermination` 异步注销可能乱序，用它避免留下已终止 continuation。
private final class KimiBridgeConsumerState: @unchecked Sendable {
    private let lock = NSLock()
    private var terminated = false

    func markTerminated() {
        lock.lock()
        terminated = true
        lock.unlock()
    }

    var isTerminated: Bool {
        lock.lock()
        defer { lock.unlock() }
        return terminated
    }
}

/// 连接 `KimiLiveClient` + `KimiAgentStreamReducer` / `KimiSessionListReducer`，把 KAP 实时帧桥接为 `RemoteEvent`。
/// 多播广播：支持多个外层 `events()` 流共享同一个上游连接与唯一转换循环；内部重连期间外层流不结束。
actor KimiBridgeLive {
    private let liveClient: KimiLiveClient
    private let rest: KimiRESTClient
    private let snapshotDebounce: TimeInterval
    private let pageRefreshDebounce: TimeInterval

    private var consumers: [UUID: AsyncThrowingStream<RemoteEvent, Error>.Continuation] = [:]
    private var upstreamTask: Task<Void, Never>?
    private var upstreamGeneration = 0
    private var isConnected = false

    private var focusedSessionID: String?
    private var mainModel: String?
    private var reducers: [String: KimiAgentStreamReducer] = [:]
    private var listReducer = KimiSessionListReducer()
    /// 当前 focus 下已请求订阅过的 agent（含 main、自动发现与手动添加），避免重复发增量 subscribe。
    private var subscribedAgentIDs: Set<String> = ["main"]

    private var taskOutputBuffers: [String: String] = [:]
    private var taskOwners: [String: (rootSessionID: String, agentID: String)] = [:]
    private var subagentTitles: [String: String] = [:]
    /// 桥接侧对 `item.updated` `set.agent_refs` 的增量合并缓存（防御 K6 reducer 暂不合并该键；K6 修好后同样兼容幂等）。
    private var itemRefOverrides: [String: [String: [KimiAgentRef]]] = [:]

    private var snapshotTasks: [String: Task<Void, Never>] = [:]
    private var pageRefreshTasks: [String: Task<Void, Never>] = [:]

    private static let maxTaskBufferBytes = 2 * 1024 * 1024

    init(
        liveClient: KimiLiveClient,
        rest: KimiRESTClient,
        snapshotDebounce: TimeInterval = 0.3,
        pageRefreshDebounce: TimeInterval = 0.3
    ) {
        self.liveClient = liveClient
        self.rest = rest
        self.snapshotDebounce = snapshotDebounce
        self.pageRefreshDebounce = pageRefreshDebounce
    }

    deinit {
        upstreamTask?.cancel()
        for task in snapshotTasks.values { task.cancel() }
        for task in pageRefreshTasks.values { task.cancel() }
    }

    // MARK: - Public stream lifecycle

    nonisolated func events() -> AsyncThrowingStream<RemoteEvent, Error> {
        AsyncThrowingStream { continuation in
            let id = UUID()
            let state = KimiBridgeConsumerState()
            continuation.onTermination = { [weak self] _ in
                state.markTerminated()
                guard let self else { return }
                Task { await self.unregister(id) }
            }
            Task { [weak self] in
                await self?.register(id, continuation: continuation, state: state)
            }
        }
    }

    private func register(
        _ id: UUID,
        continuation: AsyncThrowingStream<RemoteEvent, Error>.Continuation,
        state: KimiBridgeConsumerState
    ) async {
        guard !state.isTerminated else { return }
        consumers[id] = continuation
        await ensureStarted()
        guard !state.isTerminated else {
            consumers.removeValue(forKey: id)
            await stopIfIdle()
            return
        }
        // 给后加入的消费者补当前已知状态（不触发全量 REST）
        if isConnected {
            continuation.yield(.connected)
        }
        let scopeID = focusedSessionID ?? ""
        if let reducer = reducers[scopeID], !reducer.turns.isEmpty {
            continuation.yield(.snapshot(
                sessionID: scopeID,
                messages: KimiBridgeMapper.messages(from: reducer.turns, rootSessionID: scopeID),
                hasMore: localHasMore(reducer)
            ))
        }
    }

    private func unregister(_ id: UUID) async {
        consumers.removeValue(forKey: id)
        await stopIfIdle()
    }

    /// 最后一个消费者退出时停止上游与底层 transport，避免切回 Chat/退后台后仍保活重连。
    private func stopIfIdle() async {
        guard consumers.isEmpty else { return }
        guard upstreamTask != nil || isConnected else { return }
        await stop()
    }

    private func broadcast(_ events: [RemoteEvent]) {
        guard !events.isEmpty else { return }
        for event in events {
            for continuation in consumers.values {
                continuation.yield(event)
            }
        }
    }

    private func finishAllConsumers(throwing error: (any Error)? = nil) {
        let all = consumers.values
        consumers.removeAll()
        for continuation in all {
            if let error {
                continuation.finish(throwing: error)
            } else {
                continuation.finish()
            }
        }
    }

    private func finishConsumers(
        ids: Set<UUID>, throwing error: (any Error)? = nil
    ) {
        for id in ids {
            guard let continuation = consumers.removeValue(forKey: id) else { continue }
            if let error {
                continuation.finish(throwing: error)
            } else {
                continuation.finish()
            }
        }
    }

    func ensureStarted() async {
        guard upstreamTask == nil else { return }
        upstreamGeneration &+= 1
        let generation = upstreamGeneration
        // K5 生命周期：`stop()` 会 finish 当前所有流，重启前必须重新 `events()` 拿新流再 `start()`。
        let stream = liveClient.events()
        upstreamTask = Task { [weak self] in
            do {
                for try await event in stream {
                    if Task.isCancelled { return }
                    guard let self else { return }
                    await self.consume(event, generation: generation)
                }
                if !Task.isCancelled {
                    await self?.upstreamStreamEnded(generation: generation)
                }
            } catch {
                if !Task.isCancelled {
                    await self?.upstreamEnded(error, generation: generation)
                }
            }
        }
        await liveClient.start()
    }

    func start() async {
        await ensureStarted()
    }

    func stop() async {
        upstreamGeneration &+= 1
        let stoppingConsumerIDs = Set(consumers.keys)
        upstreamTask?.cancel()
        upstreamTask = nil
        cancelAllDebounceTasks()
        isConnected = false
        mainModel = nil
        subagentTitles = [:]
        listReducer = KimiSessionListReducer()
        reducers = [:]
        itemRefOverrides = [:]
        taskOutputBuffers = [:]
        taskOwners = [:]
        subscribedAgentIDs = ["main"]
        // 先 await liveClient.stop() 确保底层 transport 与上游流全部关闭，再只结束 stop 开始时的外层流。
        await liveClient.stop()
        finishConsumers(ids: stoppingConsumerIDs, throwing: nil)
    }

    private func cancelAllDebounceTasks() {
        for task in snapshotTasks.values { task.cancel() }
        snapshotTasks = [:]
        for task in pageRefreshTasks.values { task.cancel() }
        pageRefreshTasks = [:]
    }

    private func resetSessionState() {
        mainModel = nil
        subagentTitles = [:]
        reducers = [:]
        itemRefOverrides = [:]
        taskOutputBuffers = [:]
        taskOwners = [:]
        subscribedAgentIDs = ["main"]
    }

    private func upstreamStreamEnded(generation: Int) {
        guard generation == upstreamGeneration else { return }
        upstreamTask = nil
        isConnected = false
        cancelAllDebounceTasks()
        resetSessionState()
        finishAllConsumers(throwing: nil)
    }

    nonisolated static func upstreamError(_ error: any Error) -> RemoteError {
        KimiBridgeError.map(error)
    }

    private func upstreamEnded(_ error: any Error, generation: Int) {
        guard generation == upstreamGeneration else { return }
        upstreamTask = nil
        isConnected = false
        cancelAllDebounceTasks()
        resetSessionState()
        finishAllConsumers(throwing: Self.upstreamError(error))
    }

    // MARK: - Focus / subscriptions / task operations

    func setFocus(_ sessionID: String?) async {
        let rootID: String? = {
            guard let raw = KimiScope.nonBlank(sessionID) else { return nil }
            return KimiScope.root(raw)
        }()
        if rootID != focusedSessionID {
            focusedSessionID = rootID
            cancelAllDebounceTasks()
            mainModel = nil
            reducers = [:]
            taskOutputBuffers = [:]
            taskOwners = [:]
            subagentTitles = [:]
            itemRefOverrides = [:]
            subscribedAgentIDs = ["main"]
            listReducer.select(rootID)
        }
        await liveClient.setFocus(rootID)
        if rootID != nil || upstreamTask != nil {
            await ensureStarted()
        }
    }

    func statusSnapshot() async -> KimiLiveStatus {
        await liveClient.statusSnapshot()
    }

    func addAgents(_ agentIDs: [String], sessionID: String?) async {
        let rootID: String? = {
            if let s = KimiScope.nonBlank(sessionID) { return KimiScope.root(s) }
            return focusedSessionID
        }()
        let cleanIDs = Set(agentIDs.map { KimiScope.pureAgent($0) }.filter { !$0.isEmpty })
        guard !cleanIDs.isEmpty else { return }
        subscribedAgentIDs.formUnion(cleanIDs)
        if let rootID {
            for id in cleanIDs where id != "main" {
                let scopeKey = KimiSubagentKey.scopeKey(sessionID: rootID, agentID: id)
                if reducers[scopeKey] == nil {
                    reducers[scopeKey] = KimiAgentStreamReducer(sessionID: rootID, agentID: id)
                }
            }
        }
        await liveClient.addAgents(Array(cleanIDs).sorted(), sessionID: rootID)
    }

    func removeAgents(_ agentIDs: [String], sessionID: String?) async {
        let rootID: String? = {
            if let s = KimiScope.nonBlank(sessionID) { return KimiScope.root(s) }
            return focusedSessionID
        }()
        let cleanIDs = Set(agentIDs.map { KimiScope.pureAgent($0) }.filter { $0 != "main" && !$0.isEmpty })
        guard !cleanIDs.isEmpty else { return }
        subscribedAgentIDs.subtract(cleanIDs)
        for id in cleanIDs {
            if let rootID {
                let scopeKey = KimiSubagentKey.scopeKey(sessionID: rootID, agentID: id)
                reducers.removeValue(forKey: scopeKey)
                snapshotTasks[scopeKey]?.cancel()
                snapshotTasks.removeValue(forKey: scopeKey)
                pageRefreshTasks[scopeKey]?.cancel()
                pageRefreshTasks.removeValue(forKey: scopeKey)
            }
        }
        await liveClient.removeAgents(Array(cleanIDs).sorted(), sessionID: rootID)
    }

    func subagentTitle(rootSessionID: String, agentID: String) -> String? {
        subagentTitles[KimiSubagentKey.scopeKey(sessionID: rootSessionID, agentID: agentID)]
    }

    func ingestLatestRESTTurns(sessionID: String, agentID: String, turns: [KimiTurn], hasMore: Bool) async {
        let rootID = KimiScope.root(sessionID)
        let scopeKey = KimiSubagentKey.scopeKey(sessionID: rootID, agentID: agentID)
        if let existing = reducers[scopeKey],
           Self.isLatestRESTPageStale(turns, than: existing) {
            // 旧 REST 最新页晚到时不覆盖 WS 已推进的 reducer 状态。
            return
        }
        if reducers[scopeKey] == nil {
            reducers[scopeKey] = KimiAgentStreamReducer(sessionID: rootID, agentID: agentID)
        }
        reducers[scopeKey]?.applySnapshot(turns: turns, hasMore: hasMore)
        await collectSubagents(from: turns.flatMap(\.items), rootID: rootID)
    }

    private static func isLatestRESTPageStale(
        _ restTurns: [KimiTurn], than reducer: KimiAgentStreamReducer
    ) -> Bool {
        let currentTurns = reducer.turns
        guard !currentTurns.isEmpty else { return false }
        guard !restTurns.isEmpty else { return true }
        let restMax = restTurns.map(\.ordinal).max() ?? Int.min
        let currentMax = currentTurns.map(\.ordinal).max() ?? Int.min
        if currentMax > restMax { return true }
        if restMax > currentMax { return false }
        guard let restLatest = restTurns.max(by: { $0.ordinal < $1.ordinal }),
              let currentLatest = currentTurns.max(by: { $0.ordinal < $1.ordinal })
        else { return false }
        if restLatest.turnId != currentLatest.turnId { return true }
        return !turnProgressIsNewer(restLatest, than: currentLatest)
    }

    /// 比较同一 turn 的进展信号（结束/outcome/items/文本长度），用于判定 REST 页是否不旧于 reducer。
    private static func turnProgressIsNewer(_ candidate: KimiTurn, than current: KimiTurn) -> Bool {
        let candidateScore = turnProgressScore(candidate)
        let currentScore = turnProgressScore(current)
        for index in 0..<candidateScore.count {
            if candidateScore[index] != currentScore[index] {
                return candidateScore[index] > currentScore[index]
            }
        }
        return false
    }

    private static func turnProgressScore(_ turn: KimiTurn) -> [Int] {
        let ended = turn.status != "running" ? 1 : 0
        let hasOutcome = (turn.outcome?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false) ? 1 : 0
        let itemCount = turn.items.count
        let textLength = turn.items.reduce(0) { partial, item in
            partial + (item.text?.count ?? 0) + (item.output?.count ?? 0)
        }
        return [ended, hasOutcome, itemCount, textLength]
    }

    func runningShells(sessionID: String?) -> [RemoteShell] {
        let rootID = sessionID.map { KimiScope.root($0) } ?? focusedSessionID
        guard let rootID, let reducer = reducers[rootID] else { return [] }
        return reducer.shells
            .filter { $0.status == "running" }
            .map { task in
                RemoteShell(
                    id: task.taskId,
                    command: task.command ?? task.description ?? "shell",
                    status: task.status,
                    output: taskOutputBuffers[task.taskId] ?? ""
                )
            }
    }

    func runningJobs(sessionID: String?) -> [RemoteJob] {
        let rootID = sessionID.map { KimiScope.root($0) } ?? focusedSessionID
        guard let rootID, let reducer = reducers[rootID] else { return [] }
        return reducer.jobs
            .filter { $0.status == "running" }
            .map { task in
                RemoteJob(
                    id: task.taskId,
                    kind: task.kind.isEmpty ? "task" : task.kind,
                    sessionID: task.sessionId ?? rootID,
                    status: task.status
                )
            }
    }

    func shellOutput(taskID: String, sessionID: String?) async -> String {
        let owner = taskOwners[taskID]
        let rootID = owner?.rootSessionID
            ?? sessionID.map { KimiScope.root($0) }
            ?? focusedSessionID
            ?? ""
        let agentID = owner?.agentID ?? "main"
        if !rootID.isEmpty {
            await liveClient.watchTask(sessionID: rootID, agentID: agentID, taskID: taskID)
        }
        // 已缓存有内容直接返回；否则最多等 ~300ms 首块输出。
        if let cached = taskOutputBuffers[taskID], !cached.isEmpty { return cached }
        for _ in 0..<10 {
            try? await Task.sleep(for: .milliseconds(30))
            if Task.isCancelled { break }
            if let cached = taskOutputBuffers[taskID], !cached.isEmpty { return cached }
        }
        return taskOutputBuffers[taskID] ?? ""
    }

    func stopTask(taskID: String, sessionID: String?) async throws {
        var owner = taskOwners[taskID]
        if owner == nil {
            for reducer in reducers.values {
                if let task = reducer.tasksByID[taskID] {
                    let rootID = task.sessionId.map { KimiScope.root($0) } ?? reducer.sessionID
                    owner = (rootID, task.effectiveAgentID)
                    break
                }
            }
        }
        let rootID = owner?.rootSessionID
            ?? sessionID.map { KimiScope.root($0) }
            ?? focusedSessionID
            ?? ""
        let agentID = owner?.agentID ?? "main"
        guard !rootID.isEmpty else {
            throw RemoteError("找不到任务所属会话，无法停止。")
        }
        do {
            try await liveClient.stopTask(sessionID: rootID, agentID: agentID, taskID: taskID)
        } catch {
            if KimiBridgeError.isCancellation(error) { throw CancellationError() }
            throw KimiBridgeError.map(error)
        }
    }

    // MARK: - Upstream consume

    private func consume(_ event: KimiLiveEvent, generation: Int) async {
        guard generation == upstreamGeneration else { return }
        switch event {
        case .connected:
            isConnected = true
            for key in reducers.keys { reducers[key]?.resetProfileRevision() }
            broadcast([.connected])

        case .reconnecting, .disconnected:
            // K5 内部自动重连：保持外层流打开，不通知 store 断线重连。
            isConnected = false

        case let .authFailed(message):
            isConnected = false
            upstreamGeneration &+= 1
            upstreamTask?.cancel()
            upstreamTask = nil
            cancelAllDebounceTasks()
            resetSessionState()
            let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
            finishAllConsumers(throwing: RemoteError(
                text.isEmpty ? "Kimi 登录已失效，请重新登录。" : text,
                statusCode: 401
            ))

        case let .subscriptionRejected(sessionID, code, message):
            if code == 40401 {
                broadcast([.sessionDeleted(sessionID: sessionID)])
            } else {
                broadcast([.kimiNotice(
                    sessionID: sessionID, level: "warning", title: "订阅被拒绝",
                    detail: message, code: String(code)
                )])
            }

        case .subscriptionAcknowledged:
            break

        case let .taskOutput(sessionID, agentID, taskID, _, text, contiguous):
            handleTaskOutput(
                rootSessionID: KimiScope.root(sessionID), agentID: agentID,
                taskID: taskID, text: text, contiguous: contiguous
            )

        case let .frame(frame):
            await handleFrame(frame)
        }
    }

    private func handleTaskOutput(
        rootSessionID: String, agentID: String, taskID: String, text: String, contiguous: Bool
    ) {
        taskOwners[taskID] = (rootSessionID, agentID)
        if contiguous {
            var buffer = taskOutputBuffers[taskID, default: ""]
            buffer.append(contentsOf: text)
            taskOutputBuffers[taskID] = cappedBuffer(buffer)
        } else {
            taskOutputBuffers[taskID] = cappedBuffer(text)
        }
    }

    private func cappedBuffer(_ raw: String) -> String {
        let bytes = raw.utf8
        guard bytes.count > Self.maxTaskBufferBytes else { return raw }
        let dropCount = bytes.count - Self.maxTaskBufferBytes
        var sliced = raw.utf8.dropFirst(dropCount)
        while let first = sliced.first, (first & 0xC0) == 0x80 {
            sliced = sliced.dropFirst()
        }
        return "…" + String(decoding: sliced, as: UTF8.self)
    }

    // MARK: - Frame routing

    private func handleFrame(_ frame: KimiInboundFrame) async {
        var events: [RemoteEvent] = []

        // 1. 全局会话列表与 invalidated 帧
        let listEffects = listReducer.applyGlobalFrame(frame)
        for effect in listEffects {
            switch effect {
            case let .upserted(session):
                if session.archived == true {
                    events.append(.sessionArchived(sessionID: session.id))
                } else {
                    events.append(.sessionUpserted(KimiBridgeMapper.session(session)))
                }
            case let .removed(id):
                events.append(.sessionDeleted(sessionID: id))
            case .modelsInvalidated:
                events.append(.modelsInvalidated)
            case let .uiPreferencesChanged(revision, changed, clientID):
                let pinned: [String]?
                if let value = changed["sidebar.pinned_sessions"] {
                    pinned = (value.arrayValue ?? []).compactMap(\.stringValue).filter { !$0.isEmpty }
                } else {
                    pinned = nil
                }
                events.append(.uiPreferencesUpdated(
                    revision: revision, pinnedSessionIDs: pinned, clientID: clientID
                ))
            }
        }

        // 2. 作用域 reducer 路由
        let rootID: String
        let agentID: String
        if case let .interaction(interaction) = frame {
            let fallbackRoot = focusedSessionID ?? ""
            rootID = KimiScope.nonBlank(interaction.sessionId) ?? fallbackRoot
            agentID = KimiScope.nonBlank(interaction.agentId) ?? "main"
        } else {
            guard let rawSession = frame.sessionID, !rawSession.isEmpty else {
                broadcast(events)
                return
            }
            let split = KimiScope.split(rawSession)
            rootID = split.root
            agentID = frame.agentID.flatMap { KimiScope.nonBlank($0) } ?? "main"
        }

        if let focused = focusedSessionID, rootID != focused {
            broadcast(events)
            return
        }
        guard !rootID.isEmpty else {
            broadcast(events)
            return
        }

        let scopeKey = KimiSubagentKey.scopeKey(sessionID: rootID, agentID: agentID)
        if reducers[scopeKey] == nil {
            reducers[scopeKey] = KimiAgentStreamReducer(sessionID: rootID, agentID: agentID)
        }

        // 跟踪任务归属（供 stopTask 使用真实 ownerAgentId）
        switch frame {
        case let .taskList(_, _, tasks):
            for task in tasks where !task.taskId.isEmpty {
                taskOwners[task.taskId] = (rootID, task.effectiveAgentID)
            }
        case let .task(_, _, task):
            if !task.taskId.isEmpty { taskOwners[task.taskId] = (rootID, task.effectiveAgentID) }
        default:
            break
        }

        // item.updated 增量字段合并（桥侧防御 agent_refs；其余键 reducer 已处理）
        switch frame {
        case .turns:
            itemRefOverrides[scopeKey] = nil
        case let .itemUpdated(_, _, _, itemID, set):
            if let rawRefs = set["agent_refs"] ?? set["agentRefs"] {
                itemRefOverrides[scopeKey, default: [:]][itemID] = Self.decodeAgentRefs(rawRefs)
            }
        case let .itemStarted(_, _, _, item), let .itemEnded(_, _, _, item):
            if let id = item.itemId, item.agentRefs != nil {
                itemRefOverrides[scopeKey]?[id] = nil
            }
        default:
            break
        }

        let effects = reducers[scopeKey]?.apply(frame) ?? []

        // 子代理自动发现（只在携带 items 或 agent_refs 变化的帧上扫描，itemDelta 不扫描）
        switch frame {
        case let .turns(_, _, pageTurns, _):
            await collectSubagents(from: pageTurns.flatMap(\.items), rootID: rootID)
        case let .turnStarted(_, _, turn), let .turnEnded(_, _, turn):
            await collectSubagents(from: turn.items, rootID: rootID)
        case let .itemStarted(_, _, _, item), let .itemEnded(_, _, _, item):
            await collectSubagents(from: [item], rootID: rootID)
        case let .itemUpdated(_, _, _, itemID, _):
            if let item = findItem(scopeKey: scopeKey, turnID: nil, itemID: itemID) {
                await collectSubagents(
                    from: [effectiveItem(item, scopeKey: scopeKey)], rootID: rootID
                )
            }
        default:
            break
        }

        // 3. Reducer effects 翻译
        for effect in effects {
            switch effect {
            case .snapshotChanged:
                break // 在下方按 frame 精确处理（turns 立即快照；turnsRemoved 立即快照）
            case .itemsChanged:
                scheduleSnapshot(scopeKey: scopeKey)
            case .executionStateChanged:
                break // 由 turn.started / turn.ended 按 kind/continuation 规则精确发出
            case .contextChanged:
                if agentID == "main", let reducer = reducers[scopeKey],
                   let tokens = reducer.contextTokens {
                    events.append(.contextUsage(RemoteContextUsage(
                        tokens: tokens,
                        modelProviderID: nil,
                        modelID: mainModel ?? reducer.agentState.model,
                        maxTokens: reducer.maxContextTokens
                    )))
                }
            case .queueReplaced:
                if agentID == "main", let reducer = reducers[scopeKey] {
                    let items = reducer.queueInputs.map { item in
                        RemoteInboxItem(
                            id: item.promptId, sessionID: rootID,
                            text: item.text ?? "", delivery: .queue, isCompaction: false
                        )
                    }
                    events.append(.inboxReplaced(sessionID: rootID, items: items))
                }
            case let .queueItemsCanceled(ids):
                if agentID == "main" {
                    for id in ids {
                        events.append(.inboxCancelled(sessionID: rootID, inputID: id))
                    }
                }
            case .todoChanged:
                if let reducer = reducers[scopeKey] {
                    events.append(.todoUpdated(sessionID: rootID, agentID: agentID, items: reducer.todos))
                }
            case .goalChanged:
                if agentID == "main", let reducer = reducers[scopeKey] {
                    events.append(.goalUpdated(sessionID: rootID, goal: reducer.goal))
                }
            case .tasksChanged:
                if agentID == "main", let reducer = reducers[scopeKey] {
                    let shells = reducer.shells
                        .filter { $0.status == "running" }
                        .map { task in
                            RemoteShell(
                                id: task.taskId,
                                command: task.command ?? task.description ?? "shell",
                                status: task.status,
                                output: taskOutputBuffers[task.taskId] ?? ""
                            )
                        }
                    let jobs = reducer.jobs
                        .filter { $0.status == "running" }
                        .map { task in
                            RemoteJob(
                                id: task.taskId,
                                kind: task.kind.isEmpty ? "task" : task.kind,
                                sessionID: task.sessionId ?? rootID,
                                status: task.status
                            )
                        }
                    events.append(.tasks(sessionID: rootID, shells: shells, jobs: jobs))
                }
            case let .interactionsChanged(removedIDs, hasNewPending):
                events.append(.interactionsChanged(
                    sessionID: rootID, removedIDs: removedIDs, hasPendingHint: hasNewPending
                ))
            case let .notice(notice):
                events.append(.kimiNotice(
                    sessionID: rootID, level: notice.level, title: notice.title,
                    detail: notice.detail, code: notice.code
                ))
            case .turnFinished:
                break // turn.ended frame 分支统一发 turnOutcome / executionEnded
            case .agentStatusChanged:
                break // agent frame 分支按 state 全量发（status 为 nil 时 effects 不含它）
            case let .turnsRemoved(ids):
                events.append(.turnsRemoved(sessionID: scopeKey, turnIDs: ids))
                if let reducer = reducers[scopeKey] {
                    snapshotTasks[scopeKey]?.cancel()
                    snapshotTasks.removeValue(forKey: scopeKey)
                    events.append(.snapshot(
                        sessionID: scopeKey,
                        messages: KimiBridgeMapper.messages(
                            from: reducer.turns, rootSessionID: rootID,
                            agentRefOverrides: itemRefOverrides[scopeKey]
                        ),
                        hasMore: localHasMore(reducer)
                    ))
                }
            case let .streamLoadFailed(code, msg):
                events.append(.kimiNotice(
                    sessionID: rootID, level: "error", title: "历史加载失败",
                    detail: msg, code: String(code)
                ))
            }
        }

        // 4. 各帧类型的补充事件（流式 delta、tool、agent 状态、interaction、turn 边界）
        switch frame {
        case .turns:
            if let reducer = reducers[scopeKey] {
                snapshotTasks[scopeKey]?.cancel()
                snapshotTasks.removeValue(forKey: scopeKey)
                events.append(.snapshot(
                    sessionID: scopeKey,
                    messages: KimiBridgeMapper.messages(from: reducer.turns, rootSessionID: rootID),
                    hasMore: localHasMore(reducer)
                ))
                if reducer.isMainWorking {
                    events.append(.executionStarted(sessionID: scopeKey))
                }
            }

        case let .turnStarted(_, _, turn):
            if turn.kind != "system" {
                events.append(.executionStarted(sessionID: scopeKey))
            }

        case let .turnEnded(_, _, turn):
            if turn.kind != "system" && turn.continuation != "turn" {
                events.append(.executionEnded(sessionID: scopeKey))
            }
            if turn.kind != "system" || turn.outcome != nil {
                events.append(.turnOutcome(
                    sessionID: scopeKey,
                    turnID: turn.turnId.isEmpty ? nil : turn.turnId,
                    outcome: turn.outcome ?? "",
                    endReason: turn.endReason,
                    errorMessage: turn.error?.message,
                    continuation: turn.continuation,
                    kind: turn.kind
                ))
            }
            if agentID == "main" {
                events.append(.turnRetryUpdated(
                    sessionID: rootID, attempt: nil, maxAttempts: nil, delayMs: nil, message: nil
                ))
            }

        case let .turnUpdated(_, _, _, _, retry):
            let message: String? = retry.map { r in
                KimiScope.nonBlank(r.errorMessage) ?? "请求失败，正在重试（第 \(r.attempt) 次）"
            }
            events.append(.turnRetryUpdated(
                sessionID: scopeKey,
                attempt: retry?.attempt,
                maxAttempts: retry?.maxAttempts,
                delayMs: retry?.delayMs,
                message: message
            ))

        case let .itemDelta(_, _, turnID, itemID, field, delta):
            events.append(contentsOf: handleDelta(
                scopeKey: scopeKey, rootID: rootID, agentID: agentID,
                turnID: turnID, itemID: itemID, field: field, delta: delta
            ))

        case let .itemStarted(_, _, turnID, item):
            if let event = toolEvent(scopeKey: scopeKey, rootID: rootID, agentID: agentID, turnID: turnID, item: item) {
                events.append(event)
            }

        case let .itemEnded(_, _, turnID, item):
            if item.type == "tool_call" {
                let mergedItem = findItem(scopeKey: scopeKey, turnID: turnID, itemID: item.itemId ?? "") ?? item
                if let event = toolEvent(scopeKey: scopeKey, rootID: rootID, agentID: agentID, turnID: turnID, item: mergedItem) {
                    events.append(event)
                }
            }

        case let .itemUpdated(_, _, turnID, itemID, _):
            if let item = findItem(scopeKey: scopeKey, turnID: turnID, itemID: itemID), item.type == "tool_call" {
                if let event = toolEvent(scopeKey: scopeKey, rootID: rootID, agentID: agentID, turnID: turnID, item: item) {
                    events.append(event)
                }
            }

        case let .agent(_, _, state):
            let mergedState = reducers[scopeKey]?.agentState ?? state
            if KimiSubagentKey.mainAgentID(agentID) {
                if let m = mergedState.model { mainModel = m }
                events.append(.agentState(
                    sessionID: rootID,
                    model: mergedState.model,
                    thinking: mergedState.thinking,
                    permissionMode: mergedState.permissionMode
                ))
                if let swarm = mergedState.swarmMode {
                    events.append(.swarmModeUpdated(
                        sessionID: rootID, enabled: swarm, revision: mergedState.profileRevision
                    ))
                }
            }
            events.append(.kimiProfileUpdated(
                sessionID: scopeKey,
                model: mergedState.model,
                thinking: mergedState.thinking,
                permissionMode: mergedState.permissionMode,
                planMode: mergedState.planMode,
                compacting: mergedState.compacting ?? false,
                pendingCompactionPromptID: mergedState.pendingCompaction?.promptId,
                pendingCompactionInstruction: mergedState.pendingCompaction?.instruction,
                towerMode: mergedState.towerMode,
                missingModel: mergedState.missingModel,
                profileRevision: mergedState.profileRevision,
                agentStatus: mergedState.status
            ))
            if !KimiSubagentKey.mainAgentID(agentID) && mergedState.status == "ended" {
                events.append(.kimiAgentEnded(sessionID: rootID, agentID: agentID))
            }

        case let .interaction(interaction):
            if interaction.status == "ended" {
                if interaction.kind == "question" {
                    events.append(.formReplied(sessionID: rootID, formID: interaction.interactionId))
                } else {
                    events.append(.permissionReplied(sessionID: rootID, requestID: interaction.interactionId))
                }
            } else {
                if interaction.kind == "question" {
                    events.append(.formCreated(sessionID: rootID))
                } else {
                    events.append(.permissionAsked(sessionID: rootID))
                }
            }

        default:
            break
        }

        // 5. 需要全量最新页对账的防抖 REST 补拉（turnEnded / 非 tool itemEnded / itemRemoved 等）
        schedulePageRefreshIfNeeded(scopeKey: scopeKey, rootID: rootID, agentID: agentID)
        broadcast(events)
    }

    private func handleDelta(
        scopeKey: String, rootID: String, agentID: String,
        turnID: String, itemID: String, field: String, delta: String
    ) -> [RemoteEvent] {
        guard let turn = reducers[scopeKey]?.turn(withID: turnID) else {
            scheduleSnapshot(scopeKey: scopeKey)
            return []
        }
        let item = turn.items.first { $0.itemId == itemID }
        guard let messageID = KimiBridgeMapper.stepMessageID(turn: turn, itemID: itemID) else {
            // 找不到对应稳定 KimiMessage.id 时不硬发 delta 到不存在 id，交给防抖 snapshot 对齐
            scheduleSnapshot(scopeKey: scopeKey)
            return []
        }
        let ordinal = item?.stepIndex ?? 0

        switch field {
        case "text":
            if item?.type == "reasoning" {
                return [.reasoningDelta(sessionID: scopeKey, messageID: messageID, ordinal: ordinal, delta: delta)]
            }
            return [.textDelta(sessionID: scopeKey, messageID: messageID, ordinal: ordinal, delta: delta)]
        case "output", "input_text":
            guard let item, let event = toolEvent(
                scopeKey: scopeKey, rootID: rootID, agentID: agentID, turnID: turnID, item: item
            ) else { return [] }
            return [event]
        default:
            return []
        }
    }

    private func toolEvent(
        scopeKey: String, rootID: String, agentID: String, turnID: String, item: KimiItem
    ) -> RemoteEvent? {
        guard item.type == "tool_call" else { return nil }
        let item = effectiveItem(item, scopeKey: scopeKey)
        // NotifyUser 进展卡由 snapshot 渲染为 system 行，绝不能再向主 step 发 .tool 造成幽灵工具卡。
        if KimiBridgeMapper.isNotifyProgressItem(item) { return nil }
        guard let turn = reducers[scopeKey]?.turn(withID: turnID) else { return nil }
        let targetItemID = item.itemId ?? ""
        guard let messageID = KimiBridgeMapper.stepMessageID(turn: turn, itemID: targetItemID) else {
            return nil
        }
        let vm = KimiToolPresenter.viewModel(from: item, sessionID: rootID)
        let sub = KimiBridgeMapper.subagentInfo(vm: vm, sourceItem: item, rootSessionID: rootID)
        return .tool(
            sessionID: scopeKey,
            messageID: messageID,
            toolID: vm.id,
            name: vm.name,
            status: KimiBridgeMapper.toolStatus(vm.status),
            output: vm.outputText,
            input: KimiScope.nonBlank(vm.inputSummary) ?? vm.inputJSONText,
            subagent: sub
        )
    }

    private func findItem(scopeKey: String, turnID: String?, itemID: String) -> KimiItem? {
        guard !itemID.isEmpty, let reducer = reducers[scopeKey] else { return nil }
        if let turnID, let turn = reducer.turn(withID: turnID) {
            return turn.items.first { $0.itemId == itemID }
        }
        for turn in reducer.turns {
            if let item = turn.items.first(where: { $0.itemId == itemID }) { return item }
        }
        return nil
    }

    private func effectiveItem(_ item: KimiItem, scopeKey: String) -> KimiItem {
        guard let id = item.itemId, let refs = itemRefOverrides[scopeKey]?[id] else { return item }
        var copy = item
        copy.agentRefs = refs
        return copy
    }

    private static func decodeAgentRefs(_ value: JSONValue) -> [KimiAgentRef] {
        guard value != .null, let array = value.arrayValue else { return [] }
        return array.compactMap { entry in
            guard let obj = entry.objectValue else { return nil }
            let id = obj["agent_id"]?.stringValue ?? obj["agentId"]?.stringValue ?? ""
            guard !id.isEmpty else { return nil }
            return KimiAgentRef(
                agentId: id,
                role: obj["role"]?.stringValue,
                swarmIndex: obj["swarm_index"]?.intValue ?? obj["swarmIndex"]?.intValue,
                taskId: obj["task_id"]?.stringValue ?? obj["taskId"]?.stringValue
            )
        }
    }

    private func localHasMore(_ reducer: KimiAgentStreamReducer) -> Bool {
        let minOrdinal = reducer.turns.map(\.ordinal).min() ?? 0
        // 只有本地没有更早 ordinal 且 reducer 帧说没有更多时才算耗尽；不把 WS 快照 hasMore=false 误当全历史耗尽。
        return reducer.hasMore || minOrdinal > 0
    }

    private func collectSubagents(from items: [KimiItem], rootID: String) async {
        var found: Set<String> = []
        var titles: [String: String] = [:]
        for item in items {
            guard item.type == "tool_call" || (item.agentRefs?.isEmpty == false) else { continue }
            let members = KimiSubagentSupport.members(from: item, sessionID: rootID)
            let info = KimiSubagentSupport.info(for: item, sessionID: rootID)
            for member in members where member.agentID != "main" && !member.agentID.isEmpty {
                found.insert(member.agentID)
                let summary = KimiScope.nonBlank(member.summary)
                    ?? KimiScope.nonBlank(item.input?["description"]?.stringValue)
                    ?? KimiScope.nonBlank(info.description)
                if let summary, let key = member.scopedKey {
                    titles[key] = summary
                }
            }
            for ref in item.agentRefs ?? [] where ref.agentId != "main" && !ref.agentId.isEmpty {
                found.insert(ref.agentId)
            }
        }
        for (key, value) in titles { subagentTitles[key] = value }
        let fresh = found.subtracting(subscribedAgentIDs).subtracting(["main"])
        guard !fresh.isEmpty else { return }
        subscribedAgentIDs.formUnion(fresh)
        for id in fresh {
            let scopeKey = KimiSubagentKey.scopeKey(sessionID: rootID, agentID: id)
            if reducers[scopeKey] == nil {
                reducers[scopeKey] = KimiAgentStreamReducer(sessionID: rootID, agentID: id)
            }
        }
        await liveClient.addAgents(Array(fresh).sorted(), sessionID: rootID)
    }

    private func scheduleSnapshot(scopeKey: String) {
        // 窗口合并防抖：0.3s 窗口内多次变化只发一次；窗口内持续到达也不会无限推迟首帧对账。
        guard snapshotTasks[scopeKey] == nil else { return }
        let delay = snapshotDebounce
        snapshotTasks[scopeKey] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self else { return }
            await self.emitDebouncedSnapshot(scopeKey: scopeKey)
        }
    }

    private func emitDebouncedSnapshot(scopeKey: String) {
        snapshotTasks.removeValue(forKey: scopeKey)
        guard let reducer = reducers[scopeKey] else { return }
        broadcast([.snapshot(
            sessionID: scopeKey,
            messages: KimiBridgeMapper.messages(
                from: reducer.turns, rootSessionID: reducer.sessionID,
                agentRefOverrides: itemRefOverrides[scopeKey]
            ),
            hasMore: localHasMore(reducer)
        )])
    }

    private func schedulePageRefreshIfNeeded(scopeKey: String, rootID: String, agentID: String) {
        guard reducers[scopeKey]?.needsFullPageRefresh == true else { return }
        guard pageRefreshTasks[scopeKey] == nil else { return }
        let delay = pageRefreshDebounce
        pageRefreshTasks[scopeKey] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self else { return }
            await self.performPageRefresh(scopeKey: scopeKey, rootID: rootID, agentID: agentID)
        }
    }

    private func performPageRefresh(scopeKey: String, rootID: String, agentID: String) async {
        pageRefreshTasks.removeValue(forKey: scopeKey)
        guard !Task.isCancelled, reducers[scopeKey]?.needsFullPageRefresh == true else { return }
        if let focused = focusedSessionID, focused != rootID { return }

        guard let page = try? await rest.turns(
            sessionID: rootID, agentID: agentID, beforeOrdinal: nil, pageSize: 20
        ), !Task.isCancelled else {
            // 失败不空转重试：保留本地 reducer 已知 items，清 flag 并发一次本地快照。
            reducers[scopeKey]?.markPageRefreshed()
            emitDebouncedSnapshot(scopeKey: scopeKey)
            return
        }

        reducers[scopeKey]?.applySnapshot(turns: page.turns, hasMore: page.hasMore)
        await collectSubagents(from: page.turns.flatMap(\.items), rootID: rootID)
        guard let reducer = reducers[scopeKey], !Task.isCancelled else { return }
        snapshotTasks[scopeKey]?.cancel()
        snapshotTasks.removeValue(forKey: scopeKey)
        broadcast([.snapshot(
            sessionID: scopeKey,
            messages: KimiBridgeMapper.messages(from: reducer.turns, rootSessionID: rootID),
            hasMore: localHasMore(reducer)
        )])
    }
}


