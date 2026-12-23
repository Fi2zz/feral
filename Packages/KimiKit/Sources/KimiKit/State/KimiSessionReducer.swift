import Foundation

public struct KimiNotice: Sendable, Equatable, Codable {
    public var level: String
    public var title: String
    public var detail: String?
    public var code: String?

    public init(level: String = "info", title: String = "", detail: String? = nil, code: String? = nil) {
        self.level = level
        self.title = title
        self.detail = detail
        self.code = code
    }
}

public enum KimiStreamEffect: Sendable, Equatable {
    case snapshotChanged
    case itemsChanged
    case executionStateChanged(isWorking: Bool)
    case contextChanged
    case queueReplaced
    case queueItemsCanceled([String])
    case todoChanged
    case goalChanged
    case tasksChanged
    case interactionsChanged(removedIDs: [String], hasNewPending: Bool)
    case notice(KimiNotice)
    case turnFinished(outcome: String?, endReason: String?, errorMessage: String?)
    case agentStatusChanged(String?)
    case turnsRemoved([String])
    case streamLoadFailed(code: Int, msg: String)
}

/// 单个 `(sessionID, agentID)` 作用域的纯值类型流状态机。
/// 一个会话的 main 与各子代理 / btw 作用域各自持有一个实例。
public struct KimiAgentStreamReducer: Sendable {
    public static let maxStreamBufferBytes = 2 * 1024 * 1024
    public static let maxNotices = 20
    public static let recentEndedTaskLimit = 20

    public let sessionID: String
    public let agentID: String

    public private(set) var turns: [KimiTurn] = []
    public private(set) var hasMore: Bool = false
    public private(set) var contextTokens: Int?
    public private(set) var maxContextTokens: Int?
    public private(set) var agentState: KimiAgentState
    public private(set) var todos: [KimiTodoItem] = []
    public private(set) var goal: KimiGoal?
    public private(set) var queueInputs: [KimiQueueItem] = []
    public private(set) var canceledPromptIDs: [String] = []
    public private(set) var tasksByID: [String: KimiTask] = [:]
    public private(set) var pendingInteractions: [String: KimiInteraction] = [:]
    public private(set) var notices: [KimiNotice] = []
    public private(set) var lastTurnOutcome: String?
    public private(set) var lastTurnErrorMessage: String?
    public private(set) var lastTurnEndReason: String?
    public private(set) var needsFullPageRefresh: Bool = false
    /// 最近一次 `turn.ended` 收到的 turn header 副本（供桥接读取 `continuation` / `kind` / `turnID`，
    /// 不改变 `.turnFinished` 关联值签名）。
    public private(set) var lastFinishedTurn: KimiTurn?

    /// 通过 `item.started` / `item.delta` 收到的流式 item id（用于 ended 持久 id 替换临时 id 防重）。
    private var transientItemIDs: Set<String> = []

    public init(sessionID: String, agentID: String) {
        self.sessionID = sessionID
        self.agentID = agentID
        self.agentState = KimiAgentState()
    }

    // MARK: - Computed views

    public var isMainWorking: Bool {
        turns.contains { $0.kind != "system" && $0.status == "running" } || agentState.status == "running"
    }

    public var messages: [KimiMessage] {
        KimiTranscriptMapper.messages(from: turns)
    }

    public var activeRetry: KimiRetryState? {
        for turn in turns.reversed() where turn.status == "running" {
            if let retry = turn.retry { return retry }
        }
        return turns.reversed().compactMap(\.retry).first
    }

    public var retryMessage: String? {
        guard let retry = activeRetry else { return nil }
        if let message = nonBlank(retry.errorMessage) { return message }
        return "请求失败，正在重试（第 \(retry.attempt) 次）"
    }

    /// 聚合后的完整任务列表（绝不用单帧覆盖）。
    public var tasks: [KimiTask] {
        tasksByID.values.sorted { lhs, rhs in
            let lRun = lhs.status == "running" ? 0 : 1
            let rRun = rhs.status == "running" ? 0 : 1
            if lRun != rRun { return lRun < rRun }
            let lDate = lhs.startedAt ?? .distantPast
            let rDate = rhs.startedAt ?? .distantPast
            if lDate != rDate { return lDate < rDate }
            return lhs.taskId < rhs.taskId
        }
    }

    public var runningTasks: [KimiTask] {
        tasks.filter { $0.status == "running" }
    }

    /// 最近 ended 的任务（按结束时间降序，最多 `recentEndedTaskLimit` 条）。
    public var recentEndedTasks: [KimiTask] {
        let ended = tasksByID.values.filter { $0.status != "running" }.sorted { lhs, rhs in
            let lDate = lhs.endedAt ?? lhs.startedAt ?? .distantPast
            let rDate = rhs.endedAt ?? rhs.startedAt ?? .distantPast
            if lDate != rDate { return lDate > rDate }
            return lhs.taskId < rhs.taskId
        }
        return Array(ended.prefix(Self.recentEndedTaskLimit))
    }

    public var shells: [KimiTask] {
        tasks.filter { $0.kind == "shell" }
    }

    public var jobs: [KimiTask] {
        tasks.filter { $0.kind != "shell" }
    }

    public func turn(withID turnID: String) -> KimiTurn? {
        turns.first { $0.turnId == turnID }
    }

    // MARK: - Snapshot & external sync

    /// **仅用于最新页**（WS `turns` 帧或 `beforeOrdinal == nil` 的最新 REST 页）。
    /// 保留本地 `ordinal < pageFirstOrdinal` 的更早轮次，用快照替换所有 `ordinal >= pageFirstOrdinal` 的轮次。
    /// 绝不保留 `ordinal >= pageFirstOrdinal` 但不在快照里的尾部旧轮（根治 undo 幽灵气泡）。
    /// 加载更早历史页请使用 `mergeOlderPage(turns:hasMore:)`，不要用旧分页调用本方法。
    public mutating func applySnapshot(turns pageTurns: [KimiTurn], hasMore: Bool) {
        self.hasMore = hasMore
        if pageTurns.isEmpty {
            if !hasMore {
                turns = []
                transientItemIDs.removeAll()
            }
            return
        }

        var pageByID: [String: KimiTurn] = [:]
        for turn in pageTurns {
            pageByID[turn.turnId] = normalizedItemTurnID(turn)
        }
        let cleanPage = pageByID.values.sorted { $0.ordinal < $1.ordinal }
        let pageFirst = cleanPage.first?.ordinal ?? 0

        let older = turns.filter { $0.ordinal < pageFirst && pageByID[$0.turnId] == nil }
        let keptItemIDs = Set(
            older.flatMap { $0.items.compactMap(\.itemId) }
                + cleanPage.flatMap { $0.items.compactMap(\.itemId) }
        )
        transientItemIDs = transientItemIDs.intersection(keptItemIDs)

        var merged = older + cleanPage
        merged.sort { $0.ordinal < $1.ordinal }
        turns = merged
        needsFullPageRefresh = false
    }

    /// 专用于「加载更早历史页」：按 `turnId` 去重把本地没有的轮合并进 `turns` 并按 `ordinal` 排序，
    /// 只更新更早分页的 `hasMore` 状态，绝不删除或覆盖本地已有的更新轮。
    public mutating func mergeOlderPage(turns olderTurns: [KimiTurn], hasMore: Bool) {
        self.hasMore = hasMore
        guard !olderTurns.isEmpty else { return }
        var knownIDs = Set(turns.map(\.turnId))
        var merged = turns
        for raw in olderTurns {
            let turn = normalizedItemTurnID(raw)
            guard knownIDs.insert(turn.turnId).inserted else { continue }
            merged.append(turn)
        }
        merged.sort { lhs, rhs in
            if lhs.ordinal != rhs.ordinal { return lhs.ordinal < rhs.ordinal }
            return lhs.turnId < rhs.turnId
        }
        turns = merged
    }

    public mutating func markPageRefreshed() {
        needsFullPageRefresh = false
    }

    public mutating func clearCanceledPromptIDs() {
        canceledPromptIDs = []
    }

    /// WS 每次断开重连时清空已存 `profile_revision`（revision 源自服务端时间戳，重连/重启可能回拨）。
    public mutating func resetProfileRevision() {
        agentState.profileRevision = nil
    }

    /// 从 REST `/interactions` 同步 pending 列表（仅保留未 ended 且属于本作用域的项）。
    public mutating func replaceInteractions(_ items: [KimiInteraction]) {
        var next: [String: KimiInteraction] = [:]
        for item in items where item.isPending && matchesScope(sessionID: item.sessionId, agentID: item.agentId) {
            if !item.interactionId.isEmpty {
                next[item.interactionId] = item
            }
        }
        pendingInteractions = next
    }

    // MARK: - Frame application

    public mutating func apply(_ frame: KimiInboundFrame) -> [KimiStreamEffect] {
        switch frame {
        case let .interaction(interaction):
            guard matchesScope(sessionID: interaction.sessionId, agentID: interaction.agentId) else { return [] }
            return applyInteraction(interaction)

        case .sessionEvent, .workspaceEvent, .configChanged, .invalidated, .uiPreferences,
             .capabilityChanged, .hostChanged, .ping, .pong, .response, .unknown:
            return []

        default:
            break
        }

        // 其余需要处理的帧均带 session_id / agent_id
        if let frameSession = frame.sessionID, !frameSession.isEmpty, frameSession != sessionID {
            return []
        }
        if let frameAgent = frame.agentID {
            let normalizedAgent = frameAgent.isEmpty ? "main" : frameAgent
            if normalizedAgent != agentID { return [] }
        } else {
            return []
        }

        switch frame {
        case let .turns(_, _, pageTurns, hasMore):
            applySnapshot(turns: pageTurns, hasMore: hasMore)
            return [.snapshotChanged, .executionStateChanged(isWorking: isMainWorking)]

        case let .turnStarted(_, _, turn):
            upsertTurnHeader(turn, isEnd: false)
            return [.executionStateChanged(isWorking: isMainWorking)]

        case let .turnEnded(_, _, turn):
            upsertTurnHeader(turn, isEnd: true)
            lastFinishedTurn = turn
            let isAuxiliaryEnd = turn.kind == "system" || turn.continuation == "turn"
            if !isAuxiliaryEnd {
                lastTurnOutcome = turn.outcome
                lastTurnErrorMessage = turn.error?.message
                lastTurnEndReason = turn.endReason
                needsFullPageRefresh = true
            }
            // `continuation == "turn"` 表示紧接下一轮连续执行，不得闪结束；
            // `kind == "system"` 的自结束轮不应影响主会话 working（isMainWorking 已排除 system turn）。
            let isWorking = turn.continuation == "turn" ? true : isMainWorking
            return [
                .turnFinished(outcome: turn.outcome, endReason: turn.endReason, errorMessage: turn.error?.message),
                .executionStateChanged(isWorking: isWorking),
            ]

        case let .turnUpdated(_, _, turnID, step, retry):
            applyTurnUpdated(turnID: turnID, step: step, retry: retry)
            return [.itemsChanged]

        case let .itemStarted(_, _, turnID, item):
            return applyItemUpsert(turnID: turnID, item: item, isEnd: false)

        case let .itemEnded(_, _, turnID, item):
            return applyItemUpsert(turnID: turnID, item: item, isEnd: true)

        case let .itemDelta(_, _, turnID, itemID, field, delta):
            applyItemDelta(turnID: turnID, itemID: itemID, field: field, delta: delta)
            return [.itemsChanged]

        case let .itemUpdated(_, _, turnID, itemID, set):
            applyItemUpdated(turnID: turnID, itemID: itemID, set: set)
            return [.itemsChanged]

        case let .itemRemoved(_, _, turnID, itemID):
            if let tIdx = turns.firstIndex(where: { $0.turnId == turnID }) {
                turns[tIdx].items.removeAll { $0.itemId == itemID }
            }
            transientItemIDs.remove(itemID)
            needsFullPageRefresh = true
            return [.itemsChanged]

        case let .turnsRemoved(_, _, turnIDs):
            let removeSet = Set(turnIDs)
            let removedItemIDs = turns
                .filter { removeSet.contains($0.turnId) }
                .flatMap { $0.items.compactMap(\.itemId) }
            transientItemIDs.subtract(removedItemIDs)
            turns.removeAll { removeSet.contains($0.turnId) }
            return [.snapshotChanged, .turnsRemoved(turnIDs)]

        case let .turnsFailed(_, _, code, msg):
            // 官方语义：保持订阅，后续 turns 可恢复，不清空已有消息
            return [.streamLoadFailed(code: code, msg: msg)]

        case let .notice(_, _, level, title, detail, code):
            let notice = KimiNotice(level: level, title: title, detail: detail, code: code)
            notices.append(notice)
            if notices.count > Self.maxNotices {
                notices.removeFirst(notices.count - Self.maxNotices)
            }
            return [.notice(notice)]

        case let .agent(_, _, state):
            applyAgentState(state)
            if let status = state.status {
                return [.agentStatusChanged(status)]
            }
            return []

        case let .context(_, _, contextTokens, maxContextTokens):
            self.contextTokens = contextTokens
            if let maxContextTokens {
                self.maxContextTokens = maxContextTokens
            }
            return [.contextChanged]

        case let .goal(_, _, goal):
            self.goal = goal
            return [.goalChanged]

        case let .todo(_, _, items):
            self.todos = items
            return [.todoChanged]

        case let .queue(_, _, inputs, canceledPromptIDs):
            self.queueInputs = inputs
            self.canceledPromptIDs = canceledPromptIDs
            if canceledPromptIDs.isEmpty {
                return [.queueReplaced]
            }
            return [.queueReplaced, .queueItemsCanceled(canceledPromptIDs)]

        case let .taskList(_, _, tasks):
            var incomingIDs: Set<String> = []
            for task in tasks where !task.taskId.isEmpty {
                let owned = task.assigningOwner(agentID, sessionID: sessionID)
                incomingIDs.insert(owned.taskId)
                if let local = tasksByID[owned.taskId], local.status != "running", owned.status == "running" {
                    // 旧 task.list 快照的 running 不得把本地已 ended 的任务回退成 running
                    var preserved = local
                    if preserved.startedAt == nil { preserved.startedAt = owned.startedAt }
                    tasksByID[owned.taskId] = preserved
                } else {
                    tasksByID[owned.taskId] = owned
                }
            }
            // 从 task.list 中消失的原本 running 任务：标记为 ended 并归入 recentEndedTasks，
            // 防闪烁、防丢失、不留永久 running 僵尸。
            let vanishedIDs = tasksByID.compactMap { id, value -> String? in
                (value.status == "running" && !incomingIDs.contains(id)) ? id : nil
            }
            for id in vanishedIDs {
                guard var task = tasksByID[id] else { continue }
                task.status = "ended"
                if task.outcome == nil { task.outcome = "lost" }
                tasksByID[id] = task
            }
            return [.tasksChanged]

        case let .task(_, _, task):
            guard !task.taskId.isEmpty else { return [] }
            let owned = task.assigningOwner(agentID, sessionID: sessionID)
            tasksByID[owned.taskId] = owned
            return [.tasksChanged]

        case .taskOutput:
            // task.output 原始块由 LiveClient / 桥接 task 输出缓冲拼接，不改动 tasks 元数据
            return []

        default:
            return []
        }
    }

    // MARK: - Private helpers

    private mutating func upsertTurnHeader(_ turn: KimiTurn, isEnd: Bool) {
        var normalized = turn
        if isEnd {
            if normalized.status == "running" || normalized.status.isEmpty {
                normalized.status = "ended"
            }
        } else if normalized.status.isEmpty {
            normalized.status = "running"
        }

        if let idx = turns.firstIndex(where: { $0.turnId == normalized.turnId }) {
            let existing = turns[idx]
            if isEnd {
                // 保留已流式收到的 items 直到下次快照或后续 item 更新
                normalized.items = existing.items.isEmpty ? normalized.items : existing.items
                normalized.retry = nil
            } else {
                normalized.items = normalized.items.isEmpty ? existing.items : normalized.items
                normalized.retry = normalized.retry ?? existing.retry
            }
            normalized.startedAt = normalized.startedAt ?? existing.startedAt
            normalized.durationMs = normalized.durationMs ?? existing.durationMs
            normalized.steps = normalized.steps.isEmpty ? existing.steps : normalized.steps
            normalized.promptIds = normalized.promptIds ?? existing.promptIds
            normalized.turnNumber = normalized.turnNumber ?? existing.turnNumber
            normalized.usage = normalized.usage ?? existing.usage
            if normalized.error == nil, !isEnd {
                normalized.error = existing.error
            }
            turns[idx] = normalizedItemTurnID(normalized)
        } else {
            turns.append(normalizedItemTurnID(normalized))
        }
        sortTurns()
    }

    private mutating func applyTurnUpdated(turnID: String, step: JSONValue?, retry: KimiRetryState?) {
        if turns.first(where: { $0.turnId == turnID }) == nil {
            let nextOrdinal = (turns.map(\.ordinal).max() ?? -1) + 1
            turns.append(KimiTurn(turnId: turnID, ordinal: nextOrdinal, status: "running", retry: retry))
            sortTurns()
            needsFullPageRefresh = true
        }
        guard let idx = turns.firstIndex(where: { $0.turnId == turnID }) else { return }
        turns[idx].retry = retry

        if let step, let decoded = decodeStepSummary(step) {
            var steps = turns[idx].steps
            if let matchIdx = steps.firstIndex(where: { s in
                if let i = decoded.index, s.index == i { return true }
                if let id = decoded.stepId, !id.isEmpty, s.stepId == id { return true }
                return false
            }) {
                steps[matchIdx] = decoded
            } else {
                steps.append(decoded)
            }
            steps.sort { ($0.index ?? Int.max) < ($1.index ?? Int.max) }
            turns[idx].steps = steps
        }
    }

    private mutating func applyItemUpsert(turnID: String, item: KimiItem, isEnd: Bool) -> [KimiStreamEffect] {
        if turns.first(where: { $0.turnId == turnID }) == nil {
            let nextOrdinal = (turns.map(\.ordinal).max() ?? -1) + 1
            turns.append(KimiTurn(turnId: turnID, ordinal: nextOrdinal, status: "running"))
            sortTurns()
            needsFullPageRefresh = true
        }
        guard let tIdx = turns.firstIndex(where: { $0.turnId == turnID }) else {
            needsFullPageRefresh = true
            return [.itemsChanged]
        }

        var items = turns[tIdx].items
        var matchIndex: Int? = nil

        if let itemID = item.itemId, !itemID.isEmpty {
            matchIndex = items.firstIndex { $0.itemId == itemID }
        }

        if matchIndex == nil {
            if isEnd {
                // ended 临时/旧 id 与持久 id 不一致（含缺 stepIndex、旧项来自快照、tool_call 临时 id）：
                // 仅当同类型候选唯一且满足强判据时替换，避免「旧半截 + 新全量」双份与永远 running 工具卡。
                matchIndex = endedReplacementCandidate(for: item, in: items)
            } else if item.type == "assistant_message" || item.type == "reasoning",
                      let stepIndex = item.stepIndex {
                // 流式 itemStarted 同 stepIndex 临时 id 去重（保留原行为）
                matchIndex = items.firstIndex { existing in
                    guard existing.type == item.type, existing.stepIndex == stepIndex else { return false }
                    if let eid = existing.itemId, !eid.isEmpty {
                        return transientItemIDs.contains(eid)
                    }
                    return true
                }
            }
        }

        let didAppend = matchIndex == nil
        var merged = item
        if merged.turnId == nil { merged.turnId = turnID }

        if let iIdx = matchIndex {
            let oldID = items[iIdx].itemId
            if isEnd {
                items[iIdx] = merged
                if let oldID { transientItemIDs.remove(oldID) }
                if let newID = merged.itemId { transientItemIDs.remove(newID) }
            } else {
                // itemStarted 浅合并：不清掉已经通过 delta 收到的文本
                if nonBlank(merged.text) == nil { merged.text = items[iIdx].text }
                if nonBlank(merged.inputText) == nil { merged.inputText = items[iIdx].inputText }
                if merged.output == nil { merged.output = items[iIdx].output }
                if merged.stepIndex == nil { merged.stepIndex = items[iIdx].stepIndex }
                if merged.name == nil { merged.name = items[iIdx].name }
                items[iIdx] = merged
                if let newID = merged.itemId { transientItemIDs.insert(newID) }
            }
        } else {
            items.append(merged)
            if !isEnd, let newID = merged.itemId, !newID.isEmpty {
                transientItemIDs.insert(newID)
            }
        }

        turns[tIdx].items = items

        if isEnd {
            // 普通 assistant_message / reasoning / tool_call 的 ended 已带全文，无需整页刷新；
            // system / notification / user_message 或任何未匹配追加兜底才防抖补拉最新页。
            let nonDeltaTypes: Set<String> = ["system", "notification", "user_message"]
            if didAppend || nonDeltaTypes.contains(item.type) {
                needsFullPageRefresh = true
            }
        }
        return [.itemsChanged]
    }

    private mutating func applyItemDelta(turnID: String, itemID: String, field: String, delta: String) {
        if turns.first(where: { $0.turnId == turnID }) == nil {
            let nextOrdinal = (turns.map(\.ordinal).max() ?? -1) + 1
            turns.append(KimiTurn(turnId: turnID, ordinal: nextOrdinal, status: "running"))
            sortTurns()
            needsFullPageRefresh = true
        }
        guard let tIdx = turns.firstIndex(where: { $0.turnId == turnID }) else {
            needsFullPageRefresh = true
            return
        }

        var items = turns[tIdx].items
        let iIdx = items.firstIndex { $0.itemId == itemID && !itemID.isEmpty }

        if let iIdx {
            switch field {
            case "input_text":
                items[iIdx].inputText = Self.appendingCapped(items[iIdx].inputText, delta)
            case "output":
                items[iIdx].output = Self.appendingCapped(items[iIdx].output, delta)
            default:
                items[iIdx].text = Self.appendingCapped(items[iIdx].text, delta)
            }
        } else {
            let inferredType = (field == "input_text" || field == "output") ? "tool_call" : "assistant_message"
            let stepIndex = itemID.split(separator: ":").first.flatMap { Int($0) }
            var placeholder = KimiItem(
                type: inferredType,
                itemId: itemID.isEmpty ? nil : itemID,
                turnId: turnID,
                stepIndex: stepIndex
            )
            switch field {
            case "input_text":
                placeholder.inputText = Self.appendingCapped(nil, delta)
            case "output":
                placeholder.output = Self.appendingCapped(nil, delta)
            default:
                placeholder.text = Self.appendingCapped(nil, delta)
            }
            items.append(placeholder)
            needsFullPageRefresh = true
        }

        if !itemID.isEmpty {
            transientItemIDs.insert(itemID)
        }
        turns[tIdx].items = items
    }

    private mutating func applyItemUpdated(turnID: String, itemID: String, set: [String: JSONValue]) {
        guard let tIdx = turns.firstIndex(where: { $0.turnId == turnID }),
              let iIdx = turns[tIdx].items.firstIndex(where: { $0.itemId == itemID })
        else {
            needsFullPageRefresh = true
            return
        }

        var item = turns[tIdx].items[iIdx]
        for (key, value) in set {
            switch key {
            case "fields":
                if let dict = value.objectValue {
                    var merged = item.fields ?? [:]
                    for (k, v) in dict { merged[k] = v }
                    item.fields = merged
                }
            case "output":
                if value != .null {
                    item.output = value.stringValue ?? value.text
                }
            case "note":
                item.note = value.stringValue
            case "status":
                if let s = value.stringValue { item.status = s }
            case "outcome":
                if let s = value.stringValue { item.outcome = s }
            case "stage":
                if let s = value.stringValue { item.stage = s }
            case "text":
                if let s = value.stringValue { item.text = s }
            default:
                break
            }
        }
        turns[tIdx].items[iIdx] = item
    }

    private mutating func applyAgentState(_ state: KimiAgentState) {
        let isStale: Bool = {
            guard let current = agentState.profileRevision, let incoming = state.profileRevision else { return false }
            return incoming < current
        }()

        if isStale {
            // revision 更旧：设置类字段与 profileRevision 不动，status / compacting 仍更新
            if let status = state.status {
                agentState.status = status
            }
            if let compacting = state.compacting {
                agentState.compacting = compacting
                agentState.compactingStartedAt = state.compactingStartedAt
                agentState.pendingCompaction = state.pendingCompaction
            } else if let pending = state.pendingCompaction {
                agentState.pendingCompaction = pending
            }
        } else {
            // KAP agent 帧为全量替换客户端副本（model 缺失即置 nil）；
            // incoming 缺少 profile_revision 时保留旧 revision，避免防乱序门失效。
            let previousRevision = agentState.profileRevision
            agentState = state
            if agentState.profileRevision == nil {
                agentState.profileRevision = previousRevision
            }
        }
    }

    /// `itemEnded` 找不到精确 `itemId` 时的同类型候选替换判定。
    /// 强判据（满足其一）：候选项未结束（outcome==nil 且 status 非终态，或 tool_call 仍 running 且同 name）、
    /// 旧文本非空且是新文本前缀、旧 itemId 看似临时格式（含 `:` 或仍在 transientItemIDs 中）。
    /// 双方均带 stepIndex 且不同则排除该候选；最终仅当候选唯一（numberOfMatches == 1）才替换。
    private func endedReplacementCandidate(for item: KimiItem, in items: [KimiItem]) -> Int? {
        guard ["assistant_message", "reasoning", "tool_call"].contains(item.type) else { return nil }
        let newText = item.text ?? ""
        let matches = items.indices.filter { idx in
            let existing = items[idx]
            guard existing.type == item.type else { return false }
            if let lhs = existing.stepIndex, let rhs = item.stepIndex, lhs != rhs { return false }

            if item.type == "tool_call" {
                guard existing.name == item.name else { return false }
                return !isClosedItem(existing)
            }

            let oldText = existing.text ?? ""
            let isExtension = !oldText.isEmpty && !newText.isEmpty && newText.hasPrefix(oldText)
            let oldID = existing.itemId ?? ""
            let looksTransientID = !oldID.isEmpty
                && (oldID.contains(":") || transientItemIDs.contains(oldID))
            return !isClosedItem(existing) || isExtension || looksTransientID
        }
        return matches.count == 1 ? matches[0] : nil
    }

    private func isClosedItem(_ item: KimiItem) -> Bool {
        if item.outcome != nil { return true }
        guard let rawStatus = item.status?.lowercased(), !rawStatus.isEmpty else { return false }
        let closedStatuses: Set<String> = [
            "ended", "completed", "succeeded", "success", "failed", "cancelled", "canceled",
            "denied", "killed", "timed_out", "lost", "interrupted",
        ]
        return closedStatuses.contains(rawStatus)
    }

    private mutating func applyInteraction(_ interaction: KimiInteraction) -> [KimiStreamEffect] {
        let id = interaction.interactionId
        guard !id.isEmpty else { return [] }
        if interaction.status == "ended" {
            pendingInteractions.removeValue(forKey: id)
            return [.interactionsChanged(removedIDs: [id], hasNewPending: false)]
        }
        pendingInteractions[id] = interaction
        return [.interactionsChanged(removedIDs: [], hasNewPending: true)]
    }

    private func matchesScope(sessionID frameSessionID: String?, agentID frameAgentID: String?) -> Bool {
        if let frameSessionID, !frameSessionID.isEmpty, frameSessionID != sessionID {
            return false
        }
        let normalizedAgent: String = {
            guard let frameAgentID, !frameAgentID.isEmpty else { return "main" }
            return frameAgentID
        }()
        return normalizedAgent == agentID
    }

    private mutating func sortTurns() {
        turns.sort { lhs, rhs in
            if lhs.ordinal != rhs.ordinal { return lhs.ordinal < rhs.ordinal }
            return lhs.turnId < rhs.turnId
        }
    }

    private func normalizedItemTurnID(_ turn: KimiTurn) -> KimiTurn {
        var copy = turn
        for idx in copy.items.indices where copy.items[idx].turnId == nil {
            copy.items[idx].turnId = copy.turnId
        }
        return copy
    }

    private static func appendingCapped(_ current: String?, _ delta: String) -> String {
        let base = current ?? ""
        let combined = delta.isEmpty ? base : base + delta
        let limit = Self.maxStreamBufferBytes
        if combined.utf8.count <= limit { return combined }

        let marker = "…"
        let budget = limit - marker.utf8.count
        let bytes = Array(combined.utf8)
        var start = max(0, bytes.count - budget)
        // 跳过 UTF-8 续字节确保落在完整字符边界
        while start < bytes.count && (bytes[start] & 0xC0) == 0x80 {
            start += 1
        }
        let tail = String(decoding: bytes[start...], as: UTF8.self)
        var result = marker + tail
        if result.utf8.count > limit {
            let excess = result.utf8.count - limit
            result = String(String.UnicodeScalarView(result.unicodeScalars.dropFirst(excess)))
        }
        return result
    }

    private func decodeStepSummary(_ json: JSONValue) -> KimiStepSummary? {
        let encoder = JSONEncoder()
        guard let data = try? encoder.encode(json) else { return nil }
        return try? JSONDecoder().decode(KimiStepSummary.self, from: data)
    }

    private func nonBlank(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : value
    }
}

/// Spec / K8 别名兼容：`KimiSessionReducer` 指单作用域 `KimiAgentStreamReducer`。
public typealias KimiSessionReducer = KimiAgentStreamReducer

public enum KimiListEffect: Sendable, Equatable {
    case upserted(KimiSession)
    case removed(String)
    case modelsInvalidated
    case uiPreferencesChanged(revision: Int, changed: [String: JSONValue], clientID: String?)
}

/// 全局会话列表帧 reducer（只做行级变更，绝不触发全量 refresh）。
public struct KimiSessionListReducer: Sendable {
    public private(set) var sessions: [KimiSession]
    public var selectedSessionID: String?
    public private(set) var activeSessionIDs: Set<String>
    public private(set) var backgroundSessionIDs: Set<String>

    public init(sessions: [KimiSession] = [], selectedSessionID: String? = nil) {
        self.sessions = Self.sortedByUpdatedAt(sessions)
        self.selectedSessionID = selectedSessionID
        self.activeSessionIDs = []
        self.backgroundSessionIDs = []
        recomputeActivitySets()
    }

    public mutating func applySessions(_ list: [KimiSession]) {
        sessions = Self.sortedByUpdatedAt(list)
        recomputeActivitySets()
    }

    public mutating func select(_ sessionID: String?) {
        selectedSessionID = sessionID
    }

    public mutating func applyGlobalFrame(_ frame: KimiInboundFrame) -> [KimiListEffect] {
        switch frame {
        case let .sessionEvent(change, rawSession):
            if change == "deleted" {
                sessions.removeAll { $0.id == rawSession.id }
                recomputeActivitySets()
                return [.removed(rawSession.id)]
            }

            var session = rawSession
            if change == "archived", session.archived == nil {
                session.archived = true
            } else if change == "restored", session.archived == nil {
                session.archived = false
            }

            if let idx = sessions.firstIndex(where: { $0.id == session.id }) {
                sessions[idx] = session
            } else {
                sessions.append(session)
            }
            sessions = Self.sortedByUpdatedAt(sessions)
            recomputeActivitySets()
            return [.upserted(session)]

        case let .invalidated(kind):
            return kind == "models" ? [.modelsInvalidated] : []

        case let .uiPreferences(revision, changed, clientID):
            return [.uiPreferencesChanged(revision: revision, changed: changed, clientID: clientID)]

        default:
            return []
        }
    }

    private mutating func recomputeActivitySets() {
        activeSessionIDs = Set(sessions.filter { $0.activity == "turn" }.map(\.id))
        backgroundSessionIDs = Set(sessions.filter { $0.activity == "background" }.map(\.id))
    }

    private static func sortedByUpdatedAt(_ list: [KimiSession]) -> [KimiSession] {
        list.sorted { lhs, rhs in
            let lDate = lhs.updatedAt ?? .distantPast
            let rDate = rhs.updatedAt ?? .distantPast
            if lDate != rDate { return lDate > rDate }
            return lhs.id < rhs.id
        }
    }
}
