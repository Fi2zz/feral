import Foundation
import Testing
import KimiKit

@Suite("K6 KimiAgentStreamReducer 状态机")
struct KimiAgentStreamReducerTests {
    private let sid = "s1"

    private func makeTurn(
        _ id: String,
        ordinal: Int,
        kind: String = "agent",
        status: String = "running",
        outcome: String? = nil,
        endReason: String? = nil,
        error: KimiErrorInfo? = nil,
        items: [KimiItem] = []
    ) -> KimiTurn {
        KimiTurn(
            turnId: id, ordinal: ordinal, kind: kind, status: status,
            outcome: outcome, endReason: endReason, error: error, items: items
        )
    }

    @Test("快照按 ordinal 范围整体替换：undo 后尾部旧轮绝不复活；空快照规则")
    func snapshotNoGhosts() {
        var reducer = KimiAgentStreamReducer(sessionID: sid, agentID: "main")
        let initial = (0..<5).map { i in
            makeTurn("t\(i)", ordinal: i, status: "ended", items: [
                KimiItem(type: "user_message", itemId: "u\(i)", text: "第 \(i) 轮"),
            ])
        }
        let effects = reducer.apply(.turns(sessionID: sid, agentID: "main", turns: initial, hasMore: true))
        #expect(reducer.turns.count == 5)
        #expect(reducer.hasMore)
        #expect(effects.contains(.snapshotChanged))
        #expect(effects.contains(.executionStateChanged(isWorking: false)))

        // 模拟 undo 到 ordinal 2 后服务端快照只含 ordinal 0–1
        let undoPage = Array(initial.prefix(2))
        _ = reducer.apply(.turns(sessionID: sid, agentID: "main", turns: undoPage, hasMore: false))
        #expect(reducer.turns.map(\.ordinal) == [0, 1])
        #expect(!reducer.hasMore)
        #expect(!reducer.messages.contains { $0.text.contains("第 2 轮") || $0.text.contains("第 4 轮") })

        // 本地更早分页 ordinal 0,1 + 最新页快照 3,4（替换 >=3 的全部本地轮，删掉不在快照里的旧 3,4,5）
        var r2 = KimiAgentStreamReducer(sessionID: sid, agentID: "main")
        r2.applySnapshot(turns: [makeTurn("t0", ordinal: 0), makeTurn("t1", ordinal: 1)], hasMore: true)
        r2.applySnapshot(turns: [
            makeTurn("t-old3", ordinal: 3), makeTurn("t4", ordinal: 4), makeTurn("t5", ordinal: 5),
        ], hasMore: true)
        r2.applySnapshot(turns: [makeTurn("t3", ordinal: 3), makeTurn("t4", ordinal: 4)], hasMore: true)
        #expect(r2.turns.map(\.turnId) == ["t0", "t1", "t3", "t4"], "ordinal >= 3 必须整体被快照替换")
        #expect(!r2.needsFullPageRefresh)

        // 空 turns 快照：hasMore=false 清空全部；hasMore=true 保持
        r2.applySnapshot(turns: [], hasMore: true)
        #expect(r2.turns.count == 4)
        r2.applySnapshot(turns: [], hasMore: false)
        #expect(r2.turns.isEmpty)
        #expect(!r2.hasMore)
    }

    @Test("turns.removed 与 item.removed 立即精准删除并给出效果")
    func turnsAndItemsRemoved() {
        var r = KimiAgentStreamReducer(sessionID: sid, agentID: "main")
        r.applySnapshot(turns: [
            makeTurn("t1", ordinal: 0, items: [
                KimiItem(type: "assistant_message", itemId: "a1", text: "one"),
                KimiItem(type: "assistant_message", itemId: "a2", text: "two"),
            ]),
            makeTurn("t2", ordinal: 1, items: [
                KimiItem(type: "user_message", itemId: "u2", text: "hi"),
            ]),
        ], hasMore: false)

        let e1 = r.apply(.turnsRemoved(sessionID: sid, agentID: "main", turnIDs: ["t1"]))
        #expect(r.turns.map(\.turnId) == ["t2"])
        #expect(e1.contains(.snapshotChanged))
        #expect(e1.contains(.turnsRemoved(["t1"])))

        let e2 = r.apply(.itemRemoved(sessionID: sid, agentID: "main", turnID: "t2", itemID: "u2"))
        #expect(r.turns.first?.items.isEmpty == true)
        #expect(e2.contains(.itemsChanged))
        #expect(r.needsFullPageRefresh)
        r.markPageRefreshed()
        #expect(!r.needsFullPageRefresh)

        // 其它 session 或 agent 的帧忽略
        _ = r.apply(.turnsRemoved(sessionID: "other", agentID: "main", turnIDs: ["t2"]))
        _ = r.apply(.itemRemoved(sessionID: sid, agentID: "sub-1", turnID: "t2", itemID: "a2"))
        #expect(r.turns.map(\.turnId) == ["t2"])
    }

    @Test("流式临时 item id 与持久 item id 同 stepIndex 不重复出两条文本；delta 拼接")
    func streamingDeltaAndEndDedup() {
        var r = KimiAgentStreamReducer(sessionID: sid, agentID: "main")
        _ = r.apply(.turnStarted(sessionID: sid, agentID: "main", turn: makeTurn("t1", ordinal: 0)))

        _ = r.apply(.itemStarted(sessionID: sid, agentID: "main", turnID: "t1", item: KimiItem(
            type: "assistant_message", itemId: "0:0", turnId: "t1", stepIndex: 0, text: nil, status: "running"
        )))
        _ = r.apply(.itemDelta(sessionID: sid, agentID: "main", turnID: "t1", itemID: "0:0", field: "text", delta: "你好"))
        _ = r.apply(.itemDelta(sessionID: sid, agentID: "main", turnID: "t1", itemID: "0:0", field: "text", delta: "世界"))
        #expect(r.turns[0].items.first?.text == "你好世界")

        _ = r.apply(.itemEnded(sessionID: sid, agentID: "main", turnID: "t1", item: KimiItem(
            type: "assistant_message", itemId: "persist-a-99", turnId: "t1", stepIndex: 0, text: "你好世界！", status: "ended"
        )))
        let assistantItems = r.turns[0].items.filter { $0.type == "assistant_message" }
        #expect(assistantItems.count == 1, "同 stepIndex 流式临时 item 与 ended 持久 item 必须合并为 1 条")
        #expect(assistantItems.first?.text == "你好世界！")
        #expect(assistantItems.first?.itemId == "persist-a-99")
        let assistantMsgs = r.messages.filter { $0.role == "assistant" && $0.kindHint != "notify_user" }
        #expect(assistantMsgs.count == 1)
        #expect(assistantMsgs.first?.text == "你好世界！")

        // reasoning 同样去重
        _ = r.apply(.itemStarted(sessionID: sid, agentID: "main", turnID: "t1", item: KimiItem(
            type: "reasoning", itemId: "0:r0", stepIndex: 0, text: ""
        )))
        _ = r.apply(.itemDelta(sessionID: sid, agentID: "main", turnID: "t1", itemID: "0:r0", field: "text", delta: "思考"))
        _ = r.apply(.itemEnded(sessionID: sid, agentID: "main", turnID: "t1", item: KimiItem(
            type: "reasoning", itemId: "r-persist", stepIndex: 0, text: "思考完成", durationMs: 800
        )))
        #expect(r.turns[0].items.filter { $0.type == "reasoning" }.count == 1)
        #expect(r.messages.first { $0.role == "assistant" }?.reasoning == ["思考完成"])
    }

    @Test("input_text 在已有 inputText 前缀后追加；output delta 追加；未知 item 建占位")
    func inputTextAndOutputDelta() {
        var r = KimiAgentStreamReducer(sessionID: sid, agentID: "main")
        _ = r.apply(.turnStarted(sessionID: sid, agentID: "main", turn: makeTurn("t1", ordinal: 0)))
        _ = r.apply(.itemStarted(sessionID: sid, agentID: "main", turnID: "t1", item: KimiItem(
            type: "tool_call", itemId: "tool-1", stepIndex: 0, name: "Bash",
            status: "running", inputText: "{\"command\":\""
        )))
        _ = r.apply(.itemDelta(sessionID: sid, agentID: "main", turnID: "t1", itemID: "tool-1", field: "input_text", delta: "git status\"}"))
        #expect(r.turns[0].items[0].inputText == "{\"command\":\"git status\"}")

        _ = r.apply(.itemDelta(sessionID: sid, agentID: "main", turnID: "t1", itemID: "tool-1", field: "output", delta: "clean"))
        _ = r.apply(.itemDelta(sessionID: sid, agentID: "main", turnID: "t1", itemID: "tool-1", field: "output", delta: "!"))
        #expect(r.turns[0].items[0].output == "clean!")

        _ = r.apply(.itemDelta(sessionID: sid, agentID: "main", turnID: "t1", itemID: "unknown-tool", field: "input_text", delta: "{\"x\":"))
        let placeholder = r.turns[0].items.first { $0.itemId == "unknown-tool" }
        #expect(placeholder?.type == "tool_call")
        #expect(placeholder?.inputText == "{\"x\":")
        #expect(r.needsFullPageRefresh)
    }

    @Test("单 item text/inputText/output 2 MiB UTF-8 缓冲上限保护")
    func bufferCap2MiB() {
        let limit = 2 * 1024 * 1024
        var r = KimiAgentStreamReducer(sessionID: sid, agentID: "main")
        r.applySnapshot(turns: [makeTurn("t1", ordinal: 0, items: [
            KimiItem(type: "assistant_message", itemId: "a-big", stepIndex: 0, text: String(repeating: "a", count: limit - 10)),
            KimiItem(type: "tool_call", itemId: "t-big", stepIndex: 0, name: "Bash", inputText: String(repeating: "c", count: limit - 5), output: String(repeating: "d", count: limit - 5)),
        ])], hasMore: false)

        _ = r.apply(.itemDelta(sessionID: sid, agentID: "main", turnID: "t1", itemID: "a-big", field: "text", delta: String(repeating: "汉", count: 100)))
        _ = r.apply(.itemDelta(sessionID: sid, agentID: "main", turnID: "t1", itemID: "t-big", field: "input_text", delta: String(repeating: "e", count: 200)))
        _ = r.apply(.itemDelta(sessionID: sid, agentID: "main", turnID: "t1", itemID: "t-big", field: "output", delta: String(repeating: "f", count: 200)))

        let items = r.turns[0].items
        #expect((items[0].text?.utf8.count ?? Int.max) <= limit)
        #expect((items[1].inputText?.utf8.count ?? Int.max) <= limit)
        #expect((items[1].output?.utf8.count ?? Int.max) <= limit)
        #expect(items[0].text?.hasSuffix("汉汉汉") == true)
        #expect(items[1].inputText?.hasSuffix("eeee") == true)
        #expect(items[1].output?.hasSuffix("ffff") == true)
    }

    @Test("item.updated 浅合并 fields/output/note/status")
    func itemUpdatedMerge() {
        var r = KimiAgentStreamReducer(sessionID: sid, agentID: "main")
        r.applySnapshot(turns: [makeTurn("t1", ordinal: 0, items: [
            KimiItem(type: "tool_call", itemId: "tool-u", name: "Agent", status: "running", fields: ["keep": .string("yes"), "overwrite": .string("old")]),
        ])], hasMore: false)
        let effects = r.apply(.itemUpdated(
            sessionID: sid, agentID: "main", turnID: "t1", itemID: "tool-u",
            set: [
                "fields": .object(["newKey": .string("v2"), "overwrite": .string("new")]),
                "output": .string("部分输出"),
                "note": .string("子代理执行中"),
                "status": .string("running"),
            ]
        ))
        let item = r.turns[0].items[0]
        #expect(item.fields?["keep"]?.stringValue == "yes")
        #expect(item.fields?["newKey"]?.stringValue == "v2")
        #expect(item.fields?["overwrite"]?.stringValue == "new")
        #expect(item.output == "部分输出")
        #expect(item.note == "子代理执行中")
        #expect(item.status == "running")
        #expect(effects.contains(.itemsChanged))
    }

    @Test("turn.updated retry 设置与 nil 清除、step 合并；turns.failed 不清空已有消息")
    func turnUpdatedRetryAndFailed() {
        var r = KimiAgentStreamReducer(sessionID: sid, agentID: "main")
        _ = r.apply(.turnStarted(sessionID: sid, agentID: "main", turn: makeTurn("t1", ordinal: 0)))
        let e1 = r.apply(.turnUpdated(
            sessionID: sid, agentID: "main", turnID: "t1",
            step: .object(["index": .number(2), "status": .string("running"), "step_id": .string("st-2")]),
            retry: KimiRetryState(attempt: 2, maxAttempts: 5, delayMs: 1000, errorMessage: "429 限流")
        ))
        #expect(r.activeRetry != nil)
        #expect(r.activeRetry?.attempt == 2)
        #expect(r.retryMessage != nil)
        #expect(r.turns[0].steps.contains { $0.index == 2 })
        #expect(e1.contains(.itemsChanged))

        _ = r.apply(.turnUpdated(sessionID: sid, agentID: "main", turnID: "t1", step: nil, retry: nil))
        #expect(r.activeRetry == nil)
        #expect(r.retryMessage == nil)

        let eFail = r.apply(.turnsFailed(sessionID: sid, agentID: "main", code: 40922, msg: "page token mismatch"))
        #expect(eFail.contains(.streamLoadFailed(code: 40922, msg: "page token mismatch")))
        #expect(r.turns.count == 1, "turns.failed 不得清空已有消息")
    }

    @Test("turn.started/ended 与 kind==system 对 isMainWorking 的影响、保留流式 items、turnFinished 效果")
    func turnLifecycleAndWorking() {
        var r = KimiAgentStreamReducer(sessionID: sid, agentID: "main")
        #expect(!r.isMainWorking)

        _ = r.apply(.turnStarted(sessionID: sid, agentID: "main", turn: makeTurn("sys-turn", ordinal: 0, kind: "system")))
        #expect(!r.isMainWorking, "kind == system 的 turn started 不影响主会话 working")

        _ = r.apply(.turnStarted(sessionID: sid, agentID: "main", turn: makeTurn("agent-turn", ordinal: 1, kind: "agent")))
        #expect(r.isMainWorking)

        _ = r.apply(.itemEnded(sessionID: sid, agentID: "main", turnID: "agent-turn", item: KimiItem(
            type: "assistant_message", itemId: "streamed-1", text: "流式半截回复", status: "running"
        )))
        let endedEffects = r.apply(.turnEnded(
            sessionID: sid, agentID: "main",
            turn: makeTurn("agent-turn", ordinal: 1, kind: "agent", status: "ended", outcome: "completed", endReason: "stop")
        ))
        #expect(r.turns.first { $0.turnId == "agent-turn" }?.items.contains { $0.itemId == "streamed-1" } == true, "turn.ended 必须保留已流式 items")
        #expect(r.lastTurnOutcome == "completed")
        #expect(r.lastTurnEndReason == "stop")
        #expect(r.lastTurnErrorMessage == nil)
        #expect(r.needsFullPageRefresh)
        #expect(endedEffects.contains(.turnFinished(outcome: "completed", endReason: "stop", errorMessage: nil)))
        #expect(endedEffects.contains(.executionStateChanged(isWorking: false)))

        // 非 tool_call 的 itemEnded 置 needsFullPageRefresh
        _ = r.apply(.itemEnded(sessionID: sid, agentID: "main", turnID: "agent-turn", item: KimiItem(
            type: "notification", itemId: "n-late", title: "压缩", body: "完成"
        )))
        #expect(r.needsFullPageRefresh)

        // turnEnded 带 error 且默认 status 参数容错
        let errEnd = r.apply(.turnEnded(
            sessionID: sid, agentID: "main",
            turn: makeTurn("agent-turn", ordinal: 1, kind: "agent", outcome: "failed", endReason: "error", error: KimiErrorInfo(message: "模型超时"))
        ))
        #expect(r.lastTurnErrorMessage == "模型超时")
        #expect(r.turns.first { $0.turnId == "agent-turn" }?.status != "running")
        #expect(errEnd.contains(.turnFinished(outcome: "failed", endReason: "error", errorMessage: "模型超时")))
    }

    @Test("agent profileRevision 防乱序：旧帧不改 model/permissionMode 但更新 status/compacting，全量替换与重置")
    func agentRevisionRules() {
        var r = KimiAgentStreamReducer(sessionID: sid, agentID: "main")
        _ = r.apply(.agent(sessionID: sid, agentID: "main", state: KimiAgentState(
            status: "running", compacting: false, model: "model-new", permissionMode: "auto", planMode: true, profileRevision: 10
        )))
        #expect(r.agentState.model == "model-new")
        #expect(r.agentState.permissionMode == "auto")

        _ = r.apply(.agent(sessionID: sid, agentID: "main", state: KimiAgentState(
            status: "idle", compacting: true, model: "model-old", permissionMode: "manual", planMode: false, profileRevision: 5
        )))
        #expect(r.agentState.model == "model-new", "旧 revision 不得覆盖新 model")
        #expect(r.agentState.permissionMode == "auto", "旧 revision 不得覆盖新 permissionMode")
        #expect(r.agentState.planMode == true)
        #expect(r.agentState.compacting == true, "compacting 不受 revision 门影响仍更新")
        #expect(r.agentState.status == "idle")
        #expect(r.agentState.profileRevision == 10)

        // 同 revision（>=）应用设置字段且全量替换：model 缺失且无 missing_model 也置 nil
        _ = r.apply(.agent(sessionID: sid, agentID: "main", state: KimiAgentState(
            status: "running", compacting: false, model: nil, profileRevision: 10
        )))
        #expect(r.agentState.model == nil)
        #expect(r.agentState.compacting == false)

        // missing_model 非 nil 时 model 置 nil
        _ = r.apply(.agent(sessionID: sid, agentID: "main", state: KimiAgentState(
            status: "running", model: nil, missingModel: "removed-alias", profileRevision: 12
        )))
        #expect(r.agentState.model == nil)
        #expect(r.agentState.missingModel == "removed-alias")

        r.resetProfileRevision()
        #expect(r.agentState.profileRevision == nil)

        // 非 main status == ended 发 agentStatusChanged("ended")
        var sub = KimiAgentStreamReducer(sessionID: sid, agentID: "sub-9")
        let subEffects = sub.apply(.agent(sessionID: sid, agentID: "sub-9", state: KimiAgentState(status: "ended")))
        #expect(sub.agentState.status == "ended")
        #expect(subEffects.contains(.agentStatusChanged("ended")))
    }

    @Test("queue 全量替换与 canceledPromptIDs、todo 替换清空、goal 更新置 nil、context max 保留、notice 上限 20")
    func queueTodoGoalContextNotices() {
        var r = KimiAgentStreamReducer(sessionID: sid, agentID: "main")
        let q1 = KimiQueueItem(promptId: "p1", content: [.string("排队 1")])
        let q2 = KimiQueueItem(promptId: "p2", content: [.string("排队 2")])
        let qEffects = r.apply(.queue(sessionID: sid, agentID: "main", inputs: [q1, q2], canceledPromptIDs: ["p0"]))
        #expect(r.queueInputs.map(\.promptId) == ["p1", "p2"])
        #expect(r.canceledPromptIDs == ["p0"])
        #expect(qEffects.contains(.queueReplaced))
        #expect(qEffects.contains(.queueItemsCanceled(["p0"])))
        r.clearCanceledPromptIDs()
        #expect(r.canceledPromptIDs.isEmpty)

        _ = r.apply(.queue(sessionID: sid, agentID: "main", inputs: [q2], canceledPromptIDs: []))
        #expect(r.queueInputs.map(\.promptId) == ["p2"])

        _ = r.apply(.todo(sessionID: sid, agentID: "main", items: [
            KimiTodoItem(title: "A", status: "in_progress"), KimiTodoItem(title: "B", status: "pending"),
        ]))
        #expect(r.todos.count == 2)
        let todoClear = r.apply(.todo(sessionID: sid, agentID: "main", items: []))
        #expect(r.todos.isEmpty)
        #expect(todoClear.contains(.todoChanged))

        let goal = KimiGoal(objective: "实现 K6", status: "active", turnsUsed: 1, tokensUsed: 100, wallClockMs: 500)
        _ = r.apply(.goal(sessionID: sid, agentID: "main", goal: goal))
        #expect(r.goal == goal)
        let gNil = r.apply(.goal(sessionID: sid, agentID: "main", goal: nil))
        #expect(r.goal == nil)
        #expect(gNil.contains(.goalChanged))

        let c1 = r.apply(.context(sessionID: sid, agentID: "main", contextTokens: 12000, maxContextTokens: 128000))
        #expect(r.contextTokens == 12000)
        #expect(r.maxContextTokens == 128000)
        #expect(c1.contains(.contextChanged))
        _ = r.apply(.context(sessionID: sid, agentID: "main", contextTokens: 15000, maxContextTokens: nil))
        #expect(r.contextTokens == 15000)
        #expect(r.maxContextTokens == 128000, "maxContextTokens 为 nil 时不得覆盖已有非 nil 值")

        for i in 0..<25 {
            let ne = r.apply(.notice(sessionID: sid, agentID: "main", level: "warning", title: "提示 \(i)", detail: nil, code: "c\(i)"))
            #expect(ne.contains(.notice(KimiNotice(level: "warning", title: "提示 \(i)", detail: nil, code: "c\(i)"))))
        }
        #expect(r.notices.count == 20)
        #expect(r.notices.last?.title == "提示 24")
    }

    @Test("task.list 只替换 running 保留 ended 与外层 agent_id 回填；单条 task upsert 绝不抹掉其它运行中任务")
    func taskUpsertAndList() {
        var r = KimiAgentStreamReducer(sessionID: sid, agentID: "main")

        // 其它 agent 的 task.list 不污染本 reducer
        _ = r.apply(.taskList(sessionID: sid, agentID: "sub-x", tasks: [
            KimiTask(taskId: "other-agent-task", kind: "shell", status: "running"),
        ]))
        #expect(r.tasksByID.isEmpty)

        // 先有一个已结束任务和一个旧 running 任务
        _ = r.apply(.task(sessionID: sid, agentID: "main", task: KimiTask(taskId: "t-ended", kind: "shell", status: "ended", outcome: "completed")))
        _ = r.apply(.task(sessionID: sid, agentID: "main", task: KimiTask(taskId: "t-stale-run", kind: "shell", status: "running")))
        #expect(r.runningTasks.count == 1)

        let listEffects = r.apply(.taskList(sessionID: sid, agentID: "main", tasks: [
            KimiTask(taskId: "t-sh1", kind: "shell", status: "running"),
            KimiTask(taskId: "t-job1", kind: "agent", status: "running"),
        ]))
        #expect(listEffects.contains(.tasksChanged))
        #expect(r.runningTasks.map(\.taskId).sorted() == ["t-job1", "t-sh1"])
        #expect(r.tasksByID["t-stale-run"]?.status == "ended", "消失的 running 任务标记 ended 而非永久 running")
        #expect(r.tasksByID["t-stale-run"]?.outcome == "lost")
        #expect(!r.runningTasks.contains { $0.taskId == "t-stale-run" })
        #expect(r.tasksByID["t-ended"] != nil, "task.list 保留已结束任务")
        #expect(r.tasksByID["t-sh1"]?.ownerAgentId == "main", "ownerAgentId 必须用外层 agent_id 回填")
        #expect(r.tasksByID["t-job1"]?.ownerAgentId == "main")

        // 单条 task 帧 upsert 绝不抹掉其它运行中任务！
        _ = r.apply(.task(sessionID: sid, agentID: "main", task: KimiTask(taskId: "t-sh2", kind: "shell", status: "running")))
        #expect(r.tasksByID["t-sh1"] != nil)
        #expect(r.tasksByID["t-job1"] != nil)
        #expect(r.runningTasks.count == 3)

        _ = r.apply(.task(sessionID: sid, agentID: "main", task: KimiTask(taskId: "t-sh1", kind: "shell", status: "ended", outcome: "completed", resultSummary: "ok")))
        #expect(r.runningTasks.count == 2)
        #expect(r.recentEndedTasks.contains { $0.taskId == "t-sh1" })
        #expect(r.recentEndedTasks.count == 3)
        #expect(r.shells.allSatisfy { $0.kind == "shell" })
        #expect(r.jobs.allSatisfy { $0.kind != "shell" })
        #expect(r.shells.contains { $0.taskId == "t-sh2" })
        #expect(r.jobs.contains { $0.taskId == "t-job1" })
        #expect(r.tasks.count == r.tasksByID.count)

        // 超过 20 条 ended 截断
        for i in 0..<25 {
            _ = r.apply(.task(sessionID: sid, agentID: "main", task: KimiTask(taskId: "end-\(i)", kind: "shell", status: "ended")))
        }
        #expect(r.recentEndedTasks.count == 20)
    }

    @Test("interaction pending upsert、ended 精准删除且 hasNewPending=false、replaceInteractions、跨 agent 过滤")
    func interactionsFlow() {
        var r = KimiAgentStreamReducer(sessionID: sid, agentID: "main")
        let pending1 = KimiInteraction(interactionId: "ia-1", sessionId: sid, agentId: "main", kind: "approval", status: "pending")
        let e1 = r.apply(.interaction(pending1))
        #expect(r.pendingInteractions["ia-1"] != nil)
        #expect(e1.contains(.interactionsChanged(removedIDs: [], hasNewPending: true)))

        // nil status 的 REST pending 也按 pending upsert
        let pending2 = KimiInteraction(interactionId: "ia-2", sessionId: sid, agentId: nil, kind: "question", status: nil)
        _ = r.apply(.interaction(pending2))
        #expect(r.pendingInteractions["ia-2"] != nil)

        // 子代理 interaction 不进入 main 的 scoped pendingInteractions
        let subInteraction = KimiInteraction(interactionId: "ia-sub", sessionId: sid, agentId: "sub-7", kind: "approval", status: "pending")
        _ = r.apply(.interaction(subInteraction))
        #expect(r.pendingInteractions["ia-sub"] == nil)

        // ended 精准移除，hasNewPending 必须 false（不触发 markAttention）
        let ended = KimiInteraction(interactionId: "ia-1", sessionId: sid, agentId: "main", kind: "approval", status: "ended")
        let eEnd = r.apply(.interaction(ended))
        #expect(r.pendingInteractions["ia-1"] == nil)
        #expect(r.pendingInteractions["ia-2"] != nil, "其它 pending interaction 不受影响")
        #expect(eEnd.contains(.interactionsChanged(removedIDs: ["ia-1"], hasNewPending: false)))
        for effect in eEnd {
            if case let .interactionsChanged(_, hasNew) = effect {
                #expect(!hasNew)
            }
        }

        // replaceInteractions 排除 ended，按本作用域过滤
        let restList = [
            KimiInteraction(interactionId: "r1", sessionId: sid, agentId: "main", kind: "approval", status: nil),
            KimiInteraction(interactionId: "r2", sessionId: sid, agentId: "main", kind: "approval", status: "ended"),
            KimiInteraction(interactionId: "r3", sessionId: sid, agentId: "main", kind: "question", status: "pending"),
        ]
        r.replaceInteractions(restList)
        #expect(Set(r.pendingInteractions.keys) == Set(["r1", "r3"]))
    }
}
