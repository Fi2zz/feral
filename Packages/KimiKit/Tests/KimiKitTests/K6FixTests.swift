import Foundation
import Testing
import KimiKit

@Suite("K6 审查后修复（Phase A 行为回归）")
struct K6FixTests {
    private let sid = "s1"

    private func makeTurn(
        _ id: String,
        ordinal: Int,
        kind: String = "agent",
        status: String = "running",
        outcome: String? = nil,
        endReason: String? = nil,
        continuation: String? = nil,
        error: KimiErrorInfo? = nil,
        items: [KimiItem] = []
    ) -> KimiTurn {
        KimiTurn(
            turnId: id, ordinal: ordinal, turnNumber: nil, kind: kind, status: status,
            outcome: outcome, endReason: endReason, continuation: continuation,
            error: error, items: items
        )
    }

    // MARK: - Critical 1: itemEnded 临时 id -> 持久 id 去重

    @Test("Critical 1：缺 stepIndex 的 ended 替换半截流式块，不留双份")
    func missingStepIndexEndedReplacesHalfBlock() {
        var r = KimiAgentStreamReducer(sessionID: sid, agentID: "main")
        _ = r.apply(.turnStarted(sessionID: sid, agentID: "main", turn: makeTurn("t1", ordinal: 0)))
        _ = r.apply(.itemStarted(sessionID: sid, agentID: "main", turnID: "t1", item: KimiItem(
            type: "assistant_message", itemId: "31:0", turnId: "t1", stepIndex: 0,
            text: "半截", status: "running"
        )))
        // ended 省略 stepIndex 且使用持久 id
        _ = r.apply(.itemEnded(sessionID: sid, agentID: "main", turnID: "t1", item: KimiItem(
            type: "assistant_message", itemId: "persist-uuid-1", turnId: "t1", stepIndex: nil,
            text: "半截回复完整内容", outcome: "completed", status: "ended"
        )))
        let assistantItems = r.turns[0].items.filter { $0.type == "assistant_message" }
        #expect(assistantItems.count == 1, "ended 应替换半截块而非追加第二份")
        #expect(assistantItems.first?.itemId == "persist-uuid-1")
        let assistantMsgs = r.messages.filter { $0.role == "assistant" && $0.kindHint != "notify_user" }
        #expect(assistantMsgs.count == 1)
        #expect(assistantMsgs.first?.text == "半截回复完整内容")
        #expect(!r.needsFullPageRefresh, "已匹配替换的普通 assistant ended 不触发全页刷新")
    }

    @Test("Critical 1：旧 item 来自快照不在 transientItemIDs 时，仍通过未闭合/前缀判据替换")
    func snapshotOldItemReplacedOnEnded() {
        var r = KimiAgentStreamReducer(sessionID: sid, agentID: "main")
        r.applySnapshot(turns: [
            makeTurn("t1", ordinal: 0, items: [
                KimiItem(type: "assistant_message", itemId: "legacy-1", stepIndex: nil,
                         text: "快照半截", status: "running"),
                KimiItem(type: "reasoning", itemId: "legacy-r", stepIndex: nil,
                         text: "旧思考", outcome: "completed", status: "ended"),
            ]),
        ], hasMore: false)
        _ = r.apply(.itemEnded(sessionID: sid, agentID: "main", turnID: "t1", item: KimiItem(
            type: "assistant_message", itemId: "persist-1", stepIndex: nil,
            text: "快照半截补齐", outcome: "completed", status: "ended"
        )))
        // reasoning 旧块已结束但文本是新文本前缀：也属强判据
        _ = r.apply(.itemEnded(sessionID: sid, agentID: "main", turnID: "t1", item: KimiItem(
            type: "reasoning", itemId: "persist-r", stepIndex: nil,
            text: "旧思考完成", outcome: "completed", status: "ended"
        )))
        let assistantItems = r.turns[0].items.filter { $0.type == "assistant_message" }
        #expect(assistantItems.count == 1)
        #expect(assistantItems.first?.itemId == "persist-1")
        let reasoningItems = r.turns[0].items.filter { $0.type == "reasoning" }
        #expect(reasoningItems.count == 1)
        #expect(reasoningItems.first?.itemId == "persist-r")
        #expect(reasoningItems.first?.text == "旧思考完成")
    }

    @Test("Critical 1：tool_call 临时 id 换持久 id 替换不留两张工具卡")
    func toolCallTempToPersistentReplaced() {
        var r = KimiAgentStreamReducer(sessionID: sid, agentID: "main")
        _ = r.apply(.turnStarted(sessionID: sid, agentID: "main", turn: makeTurn("t1", ordinal: 0)))
        _ = r.apply(.itemStarted(sessionID: sid, agentID: "main", turnID: "t1", item: KimiItem(
            type: "tool_call", itemId: "0:tool", turnId: "t1", stepIndex: 0, name: "Bash",
            status: "running", inputText: "{\"command\":\"ls\"}"
        )))
        _ = r.apply(.itemEnded(sessionID: sid, agentID: "main", turnID: "t1", item: KimiItem(
            type: "tool_call", itemId: "tc-persist-1", turnId: "t1", stepIndex: 0, name: "Bash",
            outcome: "completed", status: "ended", output: "ok"
        )))
        let toolItems = r.turns[0].items.filter { $0.type == "tool_call" }
        #expect(toolItems.count == 1, "临时 id 的 running tool_call 必须被持久 id 替换")
        #expect(toolItems.first?.itemId == "tc-persist-1")
        #expect(toolItems.first?.status == "ended")
        let toolVMs = r.messages.flatMap(\.toolCalls)
        #expect(toolVMs.count == 1, "绝不残留一张永远 running 的工具卡")
        #expect(toolVMs.first?.status == "succeeded")
        #expect(!r.needsFullPageRefresh)
    }

    @Test("Critical 1：同 turn 两条真实的已完成 assistant 消息不被误并，未匹配 ended 追加兜底置刷新")
    func independentCompletedMessagesNotMerged() {
        var r = KimiAgentStreamReducer(sessionID: sid, agentID: "main")
        r.applySnapshot(turns: [
            makeTurn("t1", ordinal: 0, items: [
                KimiItem(type: "assistant_message", itemId: "a1", stepIndex: 0,
                         text: "第一段", outcome: "completed", status: "ended"),
                KimiItem(type: "assistant_message", itemId: "a2", stepIndex: 0,
                         text: "第二段", outcome: "completed", status: "ended"),
            ]),
        ], hasMore: false)
        _ = r.apply(.itemEnded(sessionID: sid, agentID: "main", turnID: "t1", item: KimiItem(
            type: "assistant_message", itemId: "a3", stepIndex: 0,
            text: "第三段", outcome: "completed", status: "ended"
        )))
        let assistantItems = r.turns[0].items.filter { $0.type == "assistant_message" }
        #expect(assistantItems.count == 3, "两条已完成的独立消息不能被误合并")
        #expect(assistantItems.map(\.itemId) == ["a1", "a2", "a3"])
        #expect(assistantItems.map(\.text) == ["第一段", "第二段", "第三段"])
        #expect(r.needsFullPageRefresh, "items 未匹配追加必须走整页补拉兜底")
    }

    @Test("Critical 1：同 turn 两个同名 running 工具候选不唯一时不猜测，追加并置刷新")
    func ambiguousRunningToolsAppendWithRefresh() {
        var r = KimiAgentStreamReducer(sessionID: sid, agentID: "main")
        r.applySnapshot(turns: [
            makeTurn("t1", ordinal: 0, items: [
                KimiItem(type: "tool_call", itemId: "0:t0", stepIndex: 0, name: "Bash", status: "running"),
                KimiItem(type: "tool_call", itemId: "0:t1", stepIndex: 0, name: "Bash", status: "running"),
            ]),
        ], hasMore: false)
        _ = r.apply(.itemEnded(sessionID: sid, agentID: "main", turnID: "t1", item: KimiItem(
            type: "tool_call", itemId: "tc-persist", stepIndex: 0, name: "Bash",
            outcome: "completed", status: "ended"
        )))
        #expect(r.turns[0].items.filter { $0.type == "tool_call" }.count == 3)
        #expect(r.needsFullPageRefresh)
    }

    // MARK: - Important 1: needsFullPageRefresh 收紧 + turnEnded 辅助轮

    @Test("Important 1：普通 assistant/reasoning/tool_call 匹配 ended 不置 needsFullPageRefresh；system/notification/user_message 置 true")
    func itemEndedRefreshScope() {
        var r = KimiAgentStreamReducer(sessionID: sid, agentID: "main")
        r.applySnapshot(turns: [
            makeTurn("t1", ordinal: 0, items: [
                KimiItem(type: "assistant_message", itemId: "a1", stepIndex: 0, text: "旧", status: "running"),
                KimiItem(type: "reasoning", itemId: "r1", stepIndex: 0, text: "旧思考", status: "running"),
                KimiItem(type: "tool_call", itemId: "tc1", stepIndex: 0, name: "Bash", status: "running"),
                KimiItem(type: "system", itemId: "s1", text: "系统", status: "running"),
                KimiItem(type: "notification", itemId: "n1", status: "running", title: "通知", body: "完成"),
                KimiItem(type: "user_message", itemId: "u1", text: "用户", status: "running", origin: KimiOrigin(kind: "user")),
            ]),
        ], hasMore: false)

        r.markPageRefreshed()
        _ = r.apply(.itemEnded(sessionID: sid, agentID: "main", turnID: "t1", item: KimiItem(
            type: "assistant_message", itemId: "a1", stepIndex: 0, text: "新", status: "ended"
        )))
        #expect(!r.needsFullPageRefresh)

        _ = r.apply(.itemEnded(sessionID: sid, agentID: "main", turnID: "t1", item: KimiItem(
            type: "reasoning", itemId: "r1", stepIndex: 0, text: "新思考", status: "ended"
        )))
        #expect(!r.needsFullPageRefresh)

        _ = r.apply(.itemEnded(sessionID: sid, agentID: "main", turnID: "t1", item: KimiItem(
            type: "tool_call", itemId: "tc1", stepIndex: 0, name: "Bash", outcome: "completed", status: "ended"
        )))
        #expect(!r.needsFullPageRefresh)

        _ = r.apply(.itemEnded(sessionID: sid, agentID: "main", turnID: "t1", item: KimiItem(
            type: "system", itemId: "s1", text: "系统完成", status: "ended"
        )))
        #expect(r.needsFullPageRefresh)
        r.markPageRefreshed()

        _ = r.apply(.itemEnded(sessionID: sid, agentID: "main", turnID: "t1", item: KimiItem(
            type: "notification", itemId: "n1", status: "ended", title: "通知", body: "完成"
        )))
        #expect(r.needsFullPageRefresh)
        r.markPageRefreshed()

        _ = r.apply(.itemEnded(sessionID: sid, agentID: "main", turnID: "t1", item: KimiItem(
            type: "user_message", itemId: "u1", text: "用户", status: "ended", origin: KimiOrigin(kind: "user")
        )))
        #expect(r.needsFullPageRefresh)
    }

    @Test("Important 1：kind==system 的 turnEnded 不改主结局、不置刷新、不谎报主会话结束")
    func systemTurnEndedDoesNotClobberMainOutcome() {
        var r = KimiAgentStreamReducer(sessionID: sid, agentID: "main")
        _ = r.apply(.turnStarted(sessionID: sid, agentID: "main", turn: makeTurn("prev", ordinal: 0)))
        _ = r.apply(.turnEnded(sessionID: sid, agentID: "main", turn: makeTurn(
            "prev", ordinal: 0, status: "ended", outcome: "failed", endReason: "error",
            error: KimiErrorInfo(message: "旧错")
        )))
        #expect(r.lastTurnOutcome == "failed")
        r.markPageRefreshed()

        _ = r.apply(.turnStarted(sessionID: sid, agentID: "main", turn: makeTurn("main-now", ordinal: 1)))
        _ = r.apply(.turnStarted(sessionID: sid, agentID: "main", turn: makeTurn("sys", ordinal: 2, kind: "system")))
        let effects = r.apply(.turnEnded(sessionID: sid, agentID: "main", turn: makeTurn(
            "sys", ordinal: 2, kind: "system", status: "ended", outcome: "completed", endReason: "stop"
        )))
        #expect(!r.needsFullPageRefresh)
        #expect(r.lastTurnOutcome == "failed", "system 轮不得覆盖主轮结局")
        #expect(r.lastTurnErrorMessage == "旧错")
        #expect(!effects.contains(.executionStateChanged(isWorking: false)), "system 轮结束不得谎报主会话结束")
        #expect(effects.contains(.executionStateChanged(isWorking: true)))
    }

    @Test("Important 1：continuation==turn 的 turnEnded 不改主结局、不置刷新、不闪结束")
    func continuationTurnEndedDoesNotFlashEnding() {
        var r = KimiAgentStreamReducer(sessionID: sid, agentID: "main")
        _ = r.apply(.turnStarted(sessionID: sid, agentID: "main", turn: makeTurn("prev", ordinal: 0)))
        _ = r.apply(.turnEnded(sessionID: sid, agentID: "main", turn: makeTurn(
            "prev", ordinal: 0, status: "ended", outcome: "failed", endReason: "error",
            error: KimiErrorInfo(message: "旧错")
        )))
        r.markPageRefreshed()

        _ = r.apply(.turnStarted(sessionID: sid, agentID: "main", turn: makeTurn("cont", ordinal: 1)))
        let effects = r.apply(.turnEnded(sessionID: sid, agentID: "main", turn: makeTurn(
            "cont", ordinal: 1, status: "ended", outcome: "completed", endReason: "stop", continuation: "turn"
        )))
        #expect(!r.needsFullPageRefresh)
        #expect(r.lastTurnOutcome == "failed", "continuation==turn 不得覆写主结局")
        #expect(r.lastTurnErrorMessage == "旧错")
        #expect(effects.contains(.executionStateChanged(isWorking: true)), "连续执行中不得闪结束")
        #expect(!effects.contains(.executionStateChanged(isWorking: false)))
    }

    // MARK: - Important 2/3: snapshot / task.list / profileRevision

    @Test("Important 2：31 轮本地对 10 轮最新快照保留 ordinal < pageFirst 的较早轮")
    func latestSnapshotKeepsOlderTurns() {
        var r = KimiAgentStreamReducer(sessionID: sid, agentID: "main")
        let all = (1...31).map { makeTurn("t\($0)", ordinal: $0, status: "ended") }
        r.applySnapshot(turns: all, hasMore: true)
        let latest = Array(all.suffix(10)) // ordinals 22...31
        r.applySnapshot(turns: latest, hasMore: true)
        #expect(r.turns.map(\.turnId) == (1...31).map { "t\($0)" })
        #expect(r.turns.map(\.ordinal) == Array(1...31))
        #expect(r.hasMore)
        #expect(!r.needsFullPageRefresh)
    }

    @Test("Important 3：task.list 旧 running 快照不回退本地 ended；消失的 running 任务归入 ended 不留僵尸")
    func taskListAntiRegressionAndNoZombie() {
        var r = KimiAgentStreamReducer(sessionID: sid, agentID: "main")
        let oldEnd = Date(timeIntervalSince1970: 100)
        _ = r.apply(.task(sessionID: sid, agentID: "main", task: KimiTask(
            taskId: "t1", kind: "shell", status: "ended", outcome: "completed", endedAt: oldEnd
        )))
        _ = r.apply(.taskList(sessionID: sid, agentID: "main", tasks: [
            KimiTask(taskId: "t1", kind: "shell", status: "running", startedAt: Date(timeIntervalSince1970: 50)),
        ]))
        #expect(r.tasksByID["t1"]?.status == "ended", "旧 task.list 的 running 不得回退本地 ended")
        #expect(r.tasksByID["t1"]?.outcome == "completed")
        #expect(r.tasksByID["t1"]?.endedAt == oldEnd)

        _ = r.apply(.task(sessionID: sid, agentID: "main", task: KimiTask(
            taskId: "t2", kind: "shell", status: "running", startedAt: Date(timeIntervalSince1970: 60)
        )))
        _ = r.apply(.taskList(sessionID: sid, agentID: "main", tasks: [
            KimiTask(taskId: "t3", kind: "shell", status: "running"),
        ]))
        #expect(r.tasksByID["t2"] != nil, "消失的 running 任务不能凭空丢弃")
        #expect(r.tasksByID["t2"]?.status == "ended", "消失的 running 任务不得成为永久 running 僵尸")
        #expect(r.tasksByID["t2"]?.outcome != nil, "消失的任务应有缺省 outcome 标记")
        #expect(r.runningTasks.map(\.taskId) == ["t3"])
        #expect(r.recentEndedTasks.contains { $0.taskId == "t2" })
    }

    @Test("Important 3：applyAgentState 非 stale 且 incoming profileRevision 为 nil 时保留旧 revision")
    func agentStatePreservesRevisionWhenIncomingNil() {
        var r = KimiAgentStreamReducer(sessionID: sid, agentID: "main")
        _ = r.apply(.agent(sessionID: sid, agentID: "main", state: KimiAgentState(
            status: "running", model: "m1", profileRevision: 10
        )))
        _ = r.apply(.agent(sessionID: sid, agentID: "main", state: KimiAgentState(
            status: "idle", model: "m2", profileRevision: nil
        )))
        #expect(r.agentState.profileRevision == 10, "incoming 缺 revision 不得清掉旧 revision")
        #expect(r.agentState.model == "m2")
        #expect(r.agentState.status == "idle")
    }

    // MARK: - Critical 2: KimiToolPresenter.status

    @Test("Critical 2：显式 failed/cancelled/timed_out 等 status 判 failed；failedOutcomes 含 interrupted")
    func presenterFailedStatuses() {
        #expect(KimiToolPresenter.failedOutcomes.contains("interrupted"))
        for status in ["failed", "cancelled", "canceled", "denied", "killed", "timed_out", "lost"] {
            let item = KimiItem(type: "tool_call", name: "Bash", outcome: nil, status: status)
            #expect(KimiToolPresenter.status(for: item) == "failed", "status \(status) outcome nil 应为 failed")
        }
        let interrupted = KimiItem(type: "tool_call", name: "Bash", outcome: nil, status: "interrupted")
        #expect(KimiToolPresenter.status(for: interrupted) == "interrupted")
        let failedOutcomeInterrupted = KimiItem(type: "tool_call", name: "Bash", outcome: "interrupted", status: "ended")
        #expect(KimiToolPresenter.status(for: failedOutcomeInterrupted) == "interrupted")
    }

    @Test("Critical 2：ended 带 error 字段判 failed；running 带 output/note 仍 running；completed outcome 容错")
    func presenterErrorAndRunningBoundaries() {
        let endedErrorText = KimiItem(type: "tool_call", name: "Bash", outcome: nil, status: "ended", errorText: "boom")
        #expect(KimiToolPresenter.status(for: endedErrorText) == "failed")
        let endedErrorInfo = KimiItem(
            type: "tool_call", name: "Bash", outcome: nil, status: "ended",
            errorInfo: KimiErrorInfo(message: "权限不足")
        )
        #expect(KimiToolPresenter.status(for: endedErrorInfo) == "failed")
        let endedOk = KimiItem(type: "tool_call", name: "Bash", outcome: nil, status: "ended")
        #expect(KimiToolPresenter.status(for: endedOk) == "succeeded")

        let runningWithOutput = KimiItem(
            type: "tool_call", name: "Bash", outcome: nil, status: "running",
            output: "partial stdout", note: "执行中"
        )
        #expect(KimiToolPresenter.status(for: runningWithOutput) == "running")
        let runningExecuting = KimiItem(type: "tool_call", name: "Bash", status: "running", stage: "executing")
        #expect(KimiToolPresenter.status(for: runningExecuting) == "running")
        let stageOnly = KimiItem(type: "tool_call", name: "Bash", status: nil, output: "partial", stage: "executing")
        #expect(KimiToolPresenter.status(for: stageOnly) == "running")

        let awaiting = KimiItem(type: "tool_call", name: "Bash", status: "running", stage: "awaiting_approval")
        #expect(KimiToolPresenter.status(for: awaiting) == "awaiting_approval")

        let completedWithError = KimiItem(
            type: "tool_call", name: "Bash", outcome: "completed", status: "ended",
            errorInfo: KimiErrorInfo(message: "minor")
        )
        #expect(KimiToolPresenter.status(for: completedWithError) == "succeeded")
    }

    // MARK: - Item 5: Mapper 确定性 ID / notify role / 附件 / plugin_command

    @Test("Item 5：notify_user 行 role 为 system、id 固定为 turnID:notify:chunkSeq")
    func notifyRoleAndID() {
        let turn = KimiTurn(turnId: "nu", ordinal: 0, status: "ended", items: [
            KimiItem(type: "assistant_message", itemId: "a1", stepIndex: 0, text: "正式回答"),
            KimiItem(
                type: "tool_call", itemId: "nu-tool", stepIndex: 0, name: "NotifyUser",
                outcome: "completed", status: "ended",
                input: .object(["title": .string("进展"), "message": .string("已完成一半")]),
                output: KimiToolPresenter.notifyUserReceipt
            ),
        ])
        let messages = KimiTranscriptMapper.messages(from: [turn])
        let cards = messages.filter { $0.kindHint == "notify_user" }
        #expect(cards.count == 1)
        #expect(cards.first?.role == "system")
        #expect(cards.first?.id == "nu:notify:0")
        #expect(messages.first { $0.role == "assistant" }?.id == "nu:step:0")
    }

    @Test("Item 5：同 baseID 多段 chunk 使用稳定 #chunkN 后缀，且不受前段仅 NotifyUser 卡影响")
    func stableChunkSuffixIDs() {
        let user = KimiItem(
            type: "user_message", itemId: "u1", text: "插话",
            origin: KimiOrigin(kind: "user"), placement: "steer"
        )
        let notifyOnly = KimiItem(
            type: "tool_call", itemId: "n1", stepIndex: 0, name: "NotifyUser",
            outcome: "completed", status: "ended",
            input: .object(["title": .string("进展"), "message": .string("一半")]),
            output: KimiToolPresenter.notifyUserReceipt
        )
        let withText = KimiTurn(turnId: "st", ordinal: 0, status: "ended", items: [
            KimiItem(type: "assistant_message", itemId: "a0", stepIndex: 0, text: "前段"),
            user,
            KimiItem(type: "assistant_message", itemId: "a2", stepIndex: 0, text: "后段"),
        ])
        let withNotify = KimiTurn(turnId: "st", ordinal: 0, status: "ended", items: [
            notifyOnly,
            user,
            KimiItem(type: "assistant_message", itemId: "a2", stepIndex: 0, text: "后段"),
        ])
        let msgsA = KimiTranscriptMapper.messages(from: [withText])
        let msgsB = KimiTranscriptMapper.messages(from: [withNotify])
        let tailA = msgsA.first { $0.role == "assistant" && $0.text == "后段" }
        let tailB = msgsB.first { $0.role == "assistant" && $0.text == "后段" }
        #expect(msgsA.first { $0.text == "前段" }?.id == "st:step:0")
        #expect(tailA?.id == "st:step:0#chunk1")
        #expect(tailB?.id == "st:step:0#chunk1", "前段仅 NotifyUser 卡不得让后段 id 漂移成无后缀")
        #expect(msgsB.first { $0.kindHint == "notify_user" }?.id == "st:notify:0")

        // 同一 baseID 中间隔着其他 step chunk 时，后缀取结构序号 chunk.sequence（稳定可预测）
        let mixed = KimiTurn(turnId: "mix", ordinal: 0, status: "ended", items: [
            KimiItem(type: "assistant_message", itemId: "m0", stepIndex: 0, text: "甲"),
            KimiItem(type: "assistant_message", itemId: "m1", stepIndex: 1, text: "乙"),
            user,
            KimiItem(type: "assistant_message", itemId: "m2", stepIndex: 0, text: "丙"),
        ])
        let mixedMsgs = KimiTranscriptMapper.messages(from: [mixed])
        #expect(mixedMsgs.first { $0.text == "甲" }?.id == "mix:step:0")
        #expect(mixedMsgs.first { $0.text == "乙" }?.id == "mix:step:1")
        #expect(mixedMsgs.first { $0.text == "丙" }?.id == "mix:step:0#chunk2")
    }

    @Test("Item 5：无碰撞时 step id 保持原格式")
    func noCollisionStepIDsUnchanged() {
        let turn = KimiTurn(turnId: "nc", ordinal: 4, status: "ended", items: [
            KimiItem(type: "user_message", itemId: "u0", text: "问题 0", origin: KimiOrigin(kind: "user")),
            KimiItem(type: "assistant_message", itemId: "a3", stepIndex: nil, text: "答 无 step"),
            KimiItem(type: "user_message", itemId: "u1", text: "问题 1", origin: KimiOrigin(kind: "user")),
            KimiItem(type: "assistant_message", itemId: "a1", stepIndex: 0, text: "答 0"),
            KimiItem(type: "user_message", itemId: "u2", text: "问题 2", origin: KimiOrigin(kind: "user")),
            KimiItem(type: "assistant_message", itemId: "a2", stepIndex: 1, text: "答 1"),
        ])
        let messages = KimiTranscriptMapper.messages(from: [turn])
        #expect(messages.first { $0.text == "答 0" }?.id == "nc:step:0")
        #expect(messages.first { $0.text == "答 1" }?.id == "nc:step:1")
        #expect(messages.first { $0.text == "答 无 step" }?.id == "nc:step:4")
    }

    @Test("Item 5：两个无 itemId 同名工具 id 不重复（#2 去重）")
    func duplicateToolIDsDeduplicated() {
        let turn = KimiTurn(turnId: "tid", ordinal: 0, status: "ended", items: [
            KimiItem(
                type: "tool_call", itemId: nil, stepIndex: 0, name: "Bash",
                outcome: "completed", status: "ended",
                input: .object(["command": .string("ls")])
            ),
            KimiItem(
                type: "tool_call", itemId: nil, stepIndex: 0, name: "Bash",
                outcome: "completed", status: "ended",
                input: .object(["command": .string("pwd")])
            ),
        ])
        let tools = KimiTranscriptMapper.messages(from: [turn]).flatMap(\.toolCalls)
        #expect(tools.count == 2)
        #expect(Set(tools.map(\.id)).count == 2)
        #expect(tools.map(\.id).contains { $0.hasSuffix("#2") })
    }

    @Test("Minor 4：feral_file_paths 按非图片文件独立下标匹配，不被图片附件错位")
    func filePathsIndexSkipsImages() {
        let item = KimiItem(
            type: "user_message", itemId: "u-att", text: "附件如下",
            origin: KimiOrigin(kind: "user"), placement: "opener",
            attachments: [
                KimiAttachment(kind: "image", fileId: "img-1", name: "photo.png"),
                KimiAttachment(kind: "file", fileId: nil, name: "报告.pdf"),
                KimiAttachment(kind: "file", fileId: nil, name: "数据.csv"),
            ],
            metadata: [
                "feral_file_paths": .array([
                    .object(["name": .string("报告.pdf"), "path": .string("/tmp/报告.pdf")]),
                    .object(["name": .string("数据.csv"), "path": .string("/tmp/数据.csv")]),
                ]),
            ]
        )
        let msg = KimiTranscriptMapper.messages(from: [
            KimiTurn(turnId: "att", ordinal: 0, status: "ended", items: [item]),
        ]).first
        #expect(msg?.attachments.count == 1)
        #expect(msg?.attachmentFiles.count == 2)
        #expect(msg?.attachmentFiles.first { $0.name == "报告.pdf" }?.path == "/tmp/报告.pdf")
        #expect(msg?.attachmentFiles.first { $0.name == "数据.csv" }?.path == "/tmp/数据.csv")
    }

    @Test("Minor 4：plugin_command 无 command/args 时 text 非空且不为光秃 /")
    func pluginCommandEmptyFallback() {
        let noCommand = KimiItem(
            type: "user_message", itemId: "o-plugin-none", text: "模板全文",
            origin: KimiOrigin(kind: "plugin_command", pluginId: "p1"),
            placement: "opener"
        )
        let emptyCommand = KimiItem(
            type: "user_message", itemId: "o-plugin-empty", text: "模板全文",
            origin: KimiOrigin(kind: "plugin_command", args: "", pluginId: "p1", command: ""),
            placement: "opener"
        )
        let turn = KimiTurn(turnId: "plug", ordinal: 0, status: "ended", items: [noCommand, emptyCommand])
        let messages = KimiTranscriptMapper.messages(from: [turn])
        #expect(messages.count == 2)
        for msg in messages {
            #expect(msg.text == "（插件命令）")
            #expect(msg.text != "/")
        }
    }

    // MARK: - Phase B: 新增公开属性/方法（completedAt / isBlockStreaming / mergeOlderPage / lastFinishedTurn）

    @Test("Phase B：KimiMessage 默认 completedAt=nil、isBlockStreaming=false；ended turn 所有产出 completedAt 非 nil")
    func messageCompletedAtAndBlockStreaming() {
        let bare = KimiMessage(id: "bare", turnID: "t", ordinal: 0, role: "user", text: "hi")
        #expect(bare.completedAt == nil)
        #expect(!bare.isBlockStreaming)

        let turnEndedAt = Date(timeIntervalSince1970: 1_000)
        let endedTurn = KimiTurn(
            turnId: "done", ordinal: 0, kind: "agent", status: "ended",
            outcome: "completed", endedAt: turnEndedAt,
            items: [
                KimiItem(type: "user_message", itemId: "u1", text: "问", origin: KimiOrigin(kind: "user")),
                KimiItem(type: "assistant_message", itemId: "a1", stepIndex: 0, text: "答",
                         endedAt: Date(timeIntervalSince1970: 500)),
                KimiItem(
                    type: "tool_call", itemId: "nu1", stepIndex: 0, name: "NotifyUser",
                    outcome: "completed", status: "ended",
                    input: .object(["title": .string("进展"), "message": .string("完成")]),
                    output: KimiToolPresenter.notifyUserReceipt
                ),
                KimiItem(type: "system", itemId: "s1", kind: "notice_text", text: "系统"),
                KimiItem(type: "notification", itemId: "n1", title: "通知", body: "正文"),
            ]
        )
        let endedMsgs = KimiTranscriptMapper.messages(from: [endedTurn])
        #expect(!endedMsgs.isEmpty)
        for msg in endedMsgs {
            #expect(msg.completedAt == turnEndedAt, "turn.endedAt 应作为 completedAt 首选：\(msg.id)")
            #expect(!msg.isBlockStreaming)
        }

        // turn.endedAt 缺失时用块内 item 最大 endedAt（不同块各自取）
        let stepA = Date(timeIntervalSince1970: 100)
        let stepB = Date(timeIntervalSince1970: 200)
        let userEnd = Date(timeIntervalSince1970: 50)
        let noTurnEnd = KimiTurn(
            turnId: "blocks", ordinal: 1, kind: "agent", status: "ended",
            startedAt: Date(timeIntervalSince1970: 10),
            items: [
                KimiItem(type: "user_message", itemId: "u1", text: "问", endedAt: userEnd, origin: KimiOrigin(kind: "user")),
                KimiItem(type: "assistant_message", itemId: "a1", stepIndex: 0, text: "答", endedAt: stepA),
                KimiItem(type: "reasoning", itemId: "r1", stepIndex: 0, text: "想", endedAt: stepB),
            ]
        )
        let blockMsgs = KimiTranscriptMapper.messages(from: [noTurnEnd])
        let userMsg = blockMsgs.first { $0.text == "问" }
        let assistantMsg = blockMsgs.first { $0.text == "答" }
        #expect(userMsg?.completedAt == userEnd)
        #expect(assistantMsg?.completedAt == stepB, "主块应取块内 item 最大 endedAt")
        for msg in blockMsgs {
            #expect(msg.completedAt != nil)
        }

        // 所有时间都缺失时 ended turn 仍保证非 nil
        let noTimes = KimiTurn(
            turnId: "notime", ordinal: 2, status: "ended", outcome: "failed",
            error: KimiErrorInfo(message: "boom"),
            items: [KimiItem(type: "assistant_message", itemId: "a", stepIndex: 0, text: "半截")]
        )
        let noTimeMsgs = KimiTranscriptMapper.messages(from: [noTimes])
        #expect(!noTimeMsgs.isEmpty)
        for msg in noTimeMsgs {
            #expect(msg.completedAt != nil)
        }

        // running turn：completedAt 为 nil，未闭合块 isBlockStreaming == true
        let running = KimiTurn(
            turnId: "run", ordinal: 3, status: "running",
            items: [
                KimiItem(type: "assistant_message", itemId: "a-run", stepIndex: 0, text: "流式中", status: "running"),
            ]
        )
        let runningMsgs = KimiTranscriptMapper.messages(from: [running])
        #expect(runningMsgs.allSatisfy { $0.completedAt == nil })
        #expect(runningMsgs.first?.isBlockStreaming == true)
    }

    @Test("Phase B：mergeOlderPage 合并更早页不删除本地更新轮、按 turnId 去重且更新 hasMore")
    func mergeOlderPageKeepsLocalNewerTurns() {
        var r = KimiAgentStreamReducer(sessionID: sid, agentID: "main")
        let localTurns = (21...30).map { ordinal in
            makeTurn("t\(ordinal)", ordinal: ordinal, status: "ended", items: [
                KimiItem(type: "assistant_message", itemId: "a\(ordinal)", stepIndex: 0, text: "local-\(ordinal)"),
            ])
        }
        r.applySnapshot(turns: localTurns, hasMore: false)
        #expect(!r.hasMore)

        let olderTurns = (1...20).map { ordinal in
            makeTurn("t\(ordinal)", ordinal: ordinal, status: "ended", items: [
                KimiItem(type: "assistant_message", itemId: "a\(ordinal)", stepIndex: 0, text: "old-\(ordinal)"),
            ])
        }
        r.mergeOlderPage(turns: olderTurns, hasMore: true)
        #expect(r.turns.map(\.turnId) == (1...30).map { "t\($0)" })
        #expect(r.turns.map(\.ordinal) == Array(1...30))
        #expect(r.hasMore)
        #expect(r.messages.contains { $0.text == "old-1" })
        #expect(r.messages.contains { $0.text == "local-30" })

        // 重复 turnId 去重：本地更新版本优先，不被旧页覆盖
        let duplicatePage = [
            makeTurn("t25", ordinal: 25, status: "ended", items: [
                KimiItem(type: "assistant_message", itemId: "dup", stepIndex: 0, text: "stale-25"),
            ]),
            makeTurn("t0", ordinal: 0, status: "ended"),
        ]
        r.mergeOlderPage(turns: duplicatePage, hasMore: false)
        #expect(r.turns.map(\.turnId).prefix(2) == ["t0", "t1"])
        #expect(r.turns.count == 31)
        #expect(r.turns.first { $0.turnId == "t25" }?.items.first?.text == "local-25")
        #expect(!r.hasMore)
        #expect(r.turns.contains { $0.turnId == "t30" })
    }

    @Test("Phase B：lastFinishedTurn 记录最近结束的 turn header（含 system / continuation）")
    func lastFinishedTurnRecorded() {
        var r = KimiAgentStreamReducer(sessionID: sid, agentID: "main")
        #expect(r.lastFinishedTurn == nil)

        _ = r.apply(.turnStarted(sessionID: sid, agentID: "main", turn: makeTurn("main-1", ordinal: 0)))
        _ = r.apply(.turnEnded(sessionID: sid, agentID: "main", turn: makeTurn(
            "main-1", ordinal: 0, status: "ended", outcome: "completed", endReason: "stop"
        )))
        #expect(r.lastFinishedTurn?.turnId == "main-1")
        #expect(r.lastFinishedTurn?.kind == "agent")
        #expect(r.lastFinishedTurn?.continuation == nil)
        #expect(r.lastFinishedTurn?.outcome == "completed")

        _ = r.apply(.turnEnded(sessionID: sid, agentID: "main", turn: makeTurn(
            "cont-1", ordinal: 1, status: "ended", outcome: "completed", continuation: "turn"
        )))
        #expect(r.lastFinishedTurn?.turnId == "cont-1")
        #expect(r.lastFinishedTurn?.continuation == "turn")
        #expect(r.lastTurnOutcome == "completed", "辅助结束轮不覆盖主结局")

        _ = r.apply(.turnEnded(sessionID: sid, agentID: "main", turn: makeTurn(
            "sys-1", ordinal: 2, kind: "system", status: "ended", outcome: "failed"
        )))
        #expect(r.lastFinishedTurn?.turnId == "sys-1")
        #expect(r.lastFinishedTurn?.kind == "system")
        #expect(r.lastTurnOutcome == "completed", "system 轮不得覆写主结局")
    }
}
