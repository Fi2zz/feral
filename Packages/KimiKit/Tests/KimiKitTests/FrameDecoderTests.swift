import Foundation
import Testing
@testable import KimiKit

@Suite("K5 KimiFrameDecoder 平铺下行帧解码")
struct FrameDecoderTests {
    @Test("全部 32 种已知/未知 type 与 ping/pong 逐类解码到对应 case（不落入 .unknown）")
    func decodesEveryWireType() {
        struct Fixture {
            let label: String
            let json: String
            let check: (KimiInboundFrame) -> Bool
        }

        let fixtures: [Fixture] = [
            Fixture(label: "response", json: #"{"type":"response","request_id":"r1","code":0,"msg":"ok","task":{"task_id":"t1","status":"running"}}"#, check: {
                if case let .response(requestID, code, msg, task) = $0 {
                    return requestID == "r1" && code == 0 && msg == "ok" && task?.taskId == "t1"
                }
                return false
            }),
            Fixture(label: "ping", json: #"{"type":"ping"}"#, check: { $0 == .ping }),
            Fixture(label: "pong", json: #"{"type":"pong"}"#, check: { $0 == .pong }),
            Fixture(label: "turns", json: #"{"type":"turns","session_id":"s1","agent_id":"main","has_more":true,"turns":[{"turn_id":"tu1","ordinal":0,"status":"running","items":[{"type":"assistant_message","item_id":"i1","text":"hi"}]}]}"#, check: {
                if case let .turns(sessionID, agentID, turns, hasMore) = $0 {
                    return sessionID == "s1" && agentID == "main" && hasMore && turns.count == 1
                        && turns[0].turnId == "tu1" && turns[0].items.first?.turnId == "tu1"
                }
                return false
            }),
            Fixture(label: "turn.started", json: #"{"type":"turn.started","session_id":"s1","agent_id":"main","turn":{"turn_id":"tu2","ordinal":1,"status":"running","kind":"agent"}}"#, check: {
                if case let .turnStarted(sessionID, agentID, turn) = $0 {
                    return sessionID == "s1" && agentID == "main" && turn.turnId == "tu2" && turn.ordinal == 1
                }
                return false
            }),
            Fixture(label: "turn.ended", json: #"{"type":"turn.ended","session_id":"s1","agent_id":"sub1","turn":{"turn_id":"tu3","ordinal":2,"status":"ended","outcome":"completed","kind":"agent"}}"#, check: {
                if case let .turnEnded(sessionID, agentID, turn) = $0 {
                    return sessionID == "s1" && agentID == "sub1" && turn.turnId == "tu3" && turn.outcome == "completed"
                }
                return false
            }),
            Fixture(label: "turn.updated", json: #"{"type":"turn.updated","session_id":"s1","agent_id":"main","turn_id":"tu1","step":2,"retry":{"attempt":1,"delay_ms":500}}"#, check: {
                if case let .turnUpdated(sessionID, agentID, turnID, step, retry) = $0 {
                    return sessionID == "s1" && agentID == "main" && turnID == "tu1"
                        && step == .number(2) && retry?.attempt == 1 && retry?.delayMs == 500
                }
                return false
            }),
            Fixture(label: "item.started", json: #"{"type":"item.started","session_id":"s1","agent_id":"main","turn_id":"tu1","item":{"type":"tool_call","item_id":"it1","name":"Bash"}}"#, check: {
                if case let .itemStarted(sessionID, agentID, turnID, item) = $0 {
                    return sessionID == "s1" && agentID == "main" && turnID == "tu1" && item.itemId == "it1" && item.turnId == "tu1"
                }
                return false
            }),
            Fixture(label: "item.ended", json: #"{"type":"item.ended","session_id":"s1","agent_id":"main","turn_id":"tu1","item":{"type":"assistant_message","item_id":"it2","text":"done"}}"#, check: {
                if case let .itemEnded(sessionID, agentID, turnID, item) = $0 {
                    return sessionID == "s1" && agentID == "main" && turnID == "tu1" && item.itemId == "it2" && item.text == "done"
                }
                return false
            }),
            Fixture(label: "item.updated", json: #"{"type":"item.updated","session_id":"s1","agent_id":"main","turn_id":"tu1","item_id":"it1","set":{"stage":"executing","fields":{"k":1}}}"#, check: {
                if case let .itemUpdated(sessionID, agentID, turnID, itemID, set) = $0 {
                    return sessionID == "s1" && agentID == "main" && turnID == "tu1" && itemID == "it1"
                        && set["stage"] == .string("executing") && set["fields"]?["k"] == .number(1)
                }
                return false
            }),
            Fixture(label: "item.delta", json: #"{"type":"item.delta","session_id":"s1","agent_id":"main","turn_id":"tu1","item_id":"it1","field":"input_text","delta":"{\"cmd\""}"#, check: {
                if case let .itemDelta(sessionID, agentID, turnID, itemID, field, delta) = $0 {
                    return sessionID == "s1" && agentID == "main" && turnID == "tu1" && itemID == "it1"
                        && field == "input_text" && delta == "{\"cmd\""
                }
                return false
            }),
            Fixture(label: "item.removed", json: #"{"type":"item.removed","session_id":"s1","agent_id":"main","turn_id":"tu1","item_id":"it9"}"#, check: {
                if case let .itemRemoved(sessionID, agentID, turnID, itemID) = $0 {
                    return sessionID == "s1" && agentID == "main" && turnID == "tu1" && itemID == "it9"
                }
                return false
            }),
            Fixture(label: "turns.removed", json: #"{"type":"turns.removed","session_id":"s1","agent_id":"main","turn_ids":["tu8","tu9"]}"#, check: {
                if case let .turnsRemoved(sessionID, agentID, turnIDs) = $0 {
                    return sessionID == "s1" && agentID == "main" && turnIDs == ["tu8", "tu9"]
                }
                return false
            }),
            Fixture(label: "turns.failed", json: #"{"type":"turns.failed","session_id":"s1","agent_id":"main","code":50001,"msg":"load failed"}"#, check: {
                if case let .turnsFailed(sessionID, agentID, code, msg) = $0 {
                    return sessionID == "s1" && agentID == "main" && code == 50001 && msg == "load failed"
                }
                return false
            }),
            Fixture(label: "notice", json: #"{"type":"notice","session_id":"s1","agent_id":"main","level":"warning","title":"限流","detail":"稍后重试","code":"provider.rate_limit"}"#, check: {
                if case let .notice(sessionID, agentID, level, title, detail, code) = $0 {
                    return sessionID == "s1" && agentID == "main" && level == "warning" && title == "限流"
                        && detail == "稍后重试" && code == "provider.rate_limit"
                }
                return false
            }),
            Fixture(label: "agent", json: #"{"type":"agent","session_id":"s1","agent_id":"main","status":"running","model":"kimi-code/k3","swarm_mode":true,"profile_revision":12}"#, check: {
                if case let .agent(sessionID, agentID, state) = $0 {
                    return sessionID == "s1" && agentID == "main" && state.status == "running"
                        && state.model == "kimi-code/k3" && state.swarmMode == true && state.profileRevision == 12
                }
                return false
            }),
            Fixture(label: "context", json: #"{"type":"context","session_id":"s1","agent_id":"main","context_tokens":1234,"max_context_tokens":200000}"#, check: {
                if case let .context(sessionID, agentID, tokens, maxTokens) = $0 {
                    return sessionID == "s1" && agentID == "main" && tokens == 1234 && maxTokens == 200000
                }
                return false
            }),
            Fixture(label: "goal", json: #"{"type":"goal","session_id":"s1","agent_id":"main","goal":{"objective":"完成重构","status":"active","turns_used":2,"tokens_used":300,"wall_clock_ms":5000}}"#, check: {
                if case let .goal(sessionID, agentID, goal) = $0 {
                    return sessionID == "s1" && agentID == "main" && goal?.objective == "完成重构" && goal?.turnsUsed == 2
                }
                return false
            }),
            Fixture(label: "todo", json: #"{"type":"todo","session_id":"s1","agent_id":"main","items":[{"title":"写测试","status":"in_progress"}]}"#, check: {
                if case let .todo(sessionID, agentID, items) = $0 {
                    return sessionID == "s1" && agentID == "main" && items.count == 1 && items[0].title == "写测试" && items[0].status == "in_progress"
                }
                return false
            }),
            Fixture(label: "queue", json: #"{"type":"queue","session_id":"s1","agent_id":"main","inputs":[{"prompt_id":"p1","content":[{"type":"text","text":"排队"}]}],"canceled_prompt_ids":["p0"]}"#, check: {
                if case let .queue(sessionID, agentID, inputs, canceled) = $0 {
                    return sessionID == "s1" && agentID == "main" && inputs.count == 1 && inputs[0].promptId == "p1" && canceled == ["p0"]
                }
                return false
            }),
            Fixture(label: "task.list", json: #"{"type":"task.list","session_id":"s1","agent_id":"sub-9","tasks":[{"task_id":"sh1","kind":"shell","status":"running"},{"task_id":"sh2","kind":"shell","status":"running","child_agent_id":"child"}]}"#, check: {
                if case let .taskList(sessionID, agentID, tasks) = $0 {
                    return sessionID == "s1" && agentID == "sub-9" && tasks.count == 2
                        && tasks.allSatisfy { $0.ownerAgentId == "sub-9" && $0.effectiveAgentID == "sub-9" && $0.sessionId == "s1" }
                        && tasks[1].childAgentId == "child"
                }
                return false
            }),
            Fixture(label: "task (flat)", json: #"{"type":"task","session_id":"s1","agent_id":"sub-2","task_id":"sh9","kind":"shell","status":"ended","outcome":"completed","child_agent_id":"sub-child"}"#, check: {
                if case let .task(sessionID, agentID, task) = $0 {
                    return sessionID == "s1" && agentID == "sub-2" && task.taskId == "sh9" && task.status == "ended"
                        && task.ownerAgentId == "sub-2" && task.sessionId == "s1" && task.childAgentId == "sub-child"
                }
                return false
            }),
            Fixture(label: "task.output", json: #"{"type":"task.output","session_id":"s1","agent_id":"sub-2","task_id":"sh9","offset":42,"text":"输出"}"#, check: {
                if case let .taskOutput(sessionID, agentID, taskID, offset, text) = $0 {
                    return sessionID == "s1" && agentID == "sub-2" && taskID == "sh9" && offset == 42 && text == "输出"
                }
                return false
            }),
            Fixture(label: "interaction", json: #"{"type":"interaction","session_id":"s1","agent_id":"sub-3","interaction_id":"ia1","kind":"approval","status":"ended","outcome":"approved","tool_call_id":"tc1","request":{"tool_name":"Bash","action":"run ls"}}"#, check: {
                if case let .interaction(interaction) = $0 {
                    return interaction.interactionId == "ia1" && interaction.sessionId == "s1" && interaction.agentId == "sub-3"
                        && interaction.kind == "approval" && interaction.status == "ended" && interaction.outcome == "approved"
                        && interaction.toolCallId == "tc1" && interaction.request?.toolName == "Bash"
                        && !interaction.isPending && interaction.scopedSessionKey == "s1::sub-3"
                }
                return false
            }),
            Fixture(label: "session", json: #"{"type":"session","change":"created","session":{"id":"s-new","title":"新会话","cwd":"/tmp/a"}}"#, check: {
                if case let .sessionEvent(change, session) = $0 {
                    return change == "created" && session.id == "s-new" && session.title == "新会话" && session.directory == "/tmp/a"
                }
                return false
            }),
            Fixture(label: "workspace", json: #"{"type":"workspace","change":"updated","workspace":{"id":"w1","root":"/repo"}}"#, check: {
                if case let .workspaceEvent(change, workspace) = $0 {
                    return change == "updated" && workspace?["id"] == .string("w1") && workspace?["root"] == .string("/repo")
                }
                return false
            }),
            Fixture(label: "config", json: #"{"type":"config","config":{"model":"k3","thinking":"high"}}"#, check: {
                if case let .configChanged(value) = $0 {
                    return value?["model"] == .string("k3") && value?["thinking"] == .string("high")
                }
                return false
            }),
            Fixture(label: "invalidated", json: #"{"type":"invalidated","kind":"models"}"#, check: {
                if case let .invalidated(kind) = $0 { return kind == "models" }
                return false
            }),
            Fixture(label: "ui_preferences", json: #"{"type":"ui_preferences","revision":7,"changed":{"sidebar.pinned_sessions":["s1"]},"client_id":"other-client"}"#, check: {
                if case let .uiPreferences(revision, changed, clientID) = $0 {
                    return revision == 7 && changed["sidebar.pinned_sessions"] == .array([.string("s1")]) && clientID == "other-client"
                }
                return false
            }),
            Fixture(label: "event.capability.changed", json: #"{"type":"event.capability.changed","capability_id":"kimi-cu","install":{"state":"installing","progress":30}}"#, check: {
                if case let .capabilityChanged(capabilityID, install) = $0 {
                    return capabilityID == "kimi-cu" && install?["state"] == .string("installing")
                }
                return false
            }),
            Fixture(label: "event.host.changed", json: #"{"type":"event.host.changed"}"#, check: { $0 == .hostChanged }),
            Fixture(label: "future.unknown", json: #"{"type":"future.unknown","x":1}"#, check: { $0 == .unknown(type: "future.unknown") }),
        ]

        #expect(fixtures.count >= 30)
        for fixture in fixtures {
            let decoded = KimiFrameDecoder.decode(fixture.json)
            #expect(decoded != nil, "未解出帧：\(fixture.label)")
            if let decoded {
                #expect(fixture.check(decoded), "case 或字段不匹配：\(fixture.label)，实际 \(decoded)")
            }
        }
    }

    @Test("非法 JSON / 非对象 / 缺 type / 非字符串 type 返回 nil")
    func invalidInputsReturnNil() {
        #expect(KimiFrameDecoder.decode("") == nil)
        #expect(KimiFrameDecoder.decode("not json") == nil)
        #expect(KimiFrameDecoder.decode("[1,2,3]") == nil)
        #expect(KimiFrameDecoder.decode("\"hello\"") == nil)
        #expect(KimiFrameDecoder.decode("{}") == nil)
        #expect(KimiFrameDecoder.decode(#"{"type":123}"#) == nil)
        #expect(KimiFrameDecoder.decode(#"{"type":null}"#) == nil)
    }

    @Test("turns.removed 优先 turn_ids，缺省回退 removed_turn_ids")
    func turnsRemovedFallbackKey() {
        let both = KimiFrameDecoder.decode(#"{"type":"turns.removed","session_id":"s","agent_id":"main","turn_ids":["new"],"removed_turn_ids":["old"]}"#)
        #expect(both == .turnsRemoved(sessionID: "s", agentID: "main", turnIDs: ["new"]))

        let legacy = KimiFrameDecoder.decode(#"{"type":"turns.removed","session_id":"s","agent_id":"main","removed_turn_ids":["old"]}"#)
        #expect(legacy == .turnsRemoved(sessionID: "s", agentID: "main", turnIDs: ["old"]))
    }

    @Test("turn.updated 省略 retry 或 retry:null 均给出 nil（表示清除重试）")
    func turnUpdatedClearsRetry() {
        let omitted = KimiFrameDecoder.decode(#"{"type":"turn.updated","session_id":"s","turn_id":"t1"}"#)
        guard case let .turnUpdated(_, agentID, turnID, step, retry) = omitted else {
            Issue.record("应解码为 turnUpdated")
            return
        }
        #expect(agentID == "main")
        #expect(turnID == "t1")
        #expect(step == nil)
        #expect(retry == nil)

        let explicitNull = KimiFrameDecoder.decode(#"{"type":"turn.updated","session_id":"s","agent_id":"a","turn_id":"t1","retry":null}"#)
        if case let .turnUpdated(_, _, _, _, retry2) = explicitNull {
            #expect(retry2 == nil)
        } else {
            Issue.record("应解码为 turnUpdated")
        }
    }

    @Test("queue 省略 canceled_prompt_ids 得空数组；goal 缺省/为 null 得 nil；context 缺省 agent_id 得 main")
    func optionalFieldDefaults() {
        if case let .queue(_, _, _, canceled) = KimiFrameDecoder.decode(#"{"type":"queue","session_id":"s","inputs":[]}"#) {
            #expect(canceled.isEmpty)
        } else {
            Issue.record("queue 解码失败")
        }

        if case let .goal(_, _, goal) = KimiFrameDecoder.decode(#"{"type":"goal","session_id":"s"}"#) {
            #expect(goal == nil)
        } else {
            Issue.record("goal 解码失败")
        }

        if case let .goal(_, _, goal2) = KimiFrameDecoder.decode(#"{"type":"goal","session_id":"s","goal":null}"#) {
            #expect(goal2 == nil)
        } else {
            Issue.record("goal:null 解码失败")
        }

        #expect(KimiFrameDecoder.decode(#"{"type":"context","session_id":"s","context_tokens":88}"#)
                == .context(sessionID: "s", agentID: "main", contextTokens: 88, maxContextTokens: nil))
    }

    @Test("task 平铺优先、兼容嵌套 task 字典，并用外层 agent_id/session_id 回填归属（子代理 owner 非 main）")
    func taskOwnerBackfill() {
        // 子代理 task.list 元素本身不带 agent_id（甚至 child_agent_id 指向孙代理），owner 必须是外层 agent_id。
        let listFrame = KimiFrameDecoder.decode("""
        {"type":"task.list","session_id":"s9","agent_id":"agent-child",
         "tasks":[{"task_id":"k1","kind":"agent","status":"running","child_agent_id":"grandchild"}]}
        """)
        guard case let .taskList(sid, aid, tasks) = listFrame else {
            Issue.record("taskList 解码失败")
            return
        }
        #expect(sid == "s9" && aid == "agent-child")
        #expect(tasks.first?.ownerAgentId == "agent-child")
        #expect(tasks.first?.effectiveAgentID == "agent-child")
        #expect(tasks.first?.sessionId == "s9")
        #expect(tasks.first?.childAgentId == "grandchild")

        // 嵌套 task 字典兜底（平铺 task_id 缺失时）
        let nested = KimiFrameDecoder.decode("""
        {"type":"task","session_id":"s9","agent_id":"agent-child",
         "task":{"task_id":"k2","kind":"shell","status":"running"}}
        """)
        guard case let .task(_, _, nestedTask) = nested else {
            Issue.record("嵌套 task 解码失败")
            return
        }
        #expect(nestedTask.taskId == "k2")
        #expect(nestedTask.ownerAgentId == "agent-child")
        #expect(nestedTask.sessionId == "s9")

        // response.task 内层回填外层 session/agent
        let resp = KimiFrameDecoder.decode("""
        {"type":"response","request_id":"rq1","code":0,"session_id":"s9","agent_id":"agent-child",
         "task":{"task_id":"k3","kind":"shell","status":"running"}}
        """)
        guard case let .response(_, _, _, respTask) = resp else {
            Issue.record("response 解码失败")
            return
        }
        #expect(respTask?.taskId == "k3")
        #expect(respTask?.ownerAgentId == "agent-child")
        #expect(respTask?.sessionId == "s9")
    }

    @Test("interaction WS 帧顶层字段完整解出（status ended 不当 pending，request questions 解码）")
    func interactionQuestionAndEnded() {
        let questionJSON = """
        {"type":"interaction","session_id":"root-1","agent_id":"sub-1","interaction_id":"q-1","kind":"question","status":"pending",
         "request":{"questions":[{"id":"q0","question":"选哪个？","options":[{"id":"a","label":"A"}]}]}}
        """
        guard case let .interaction(q) = KimiFrameDecoder.decode(questionJSON) else {
            Issue.record("question interaction 解码失败")
            return
        }
        #expect(q.kind == "question" && q.status == "pending" && q.isPending)
        #expect(q.request?.questions.first?.question == "选哪个？")
        #expect(q.scopedSessionKey == "root-1::sub-1")
        #expect(q.sessionId == "root-1") // 回复 URL 仍用根 sessionId

        let endedJSON = """
        {"type":"interaction","session_id":"root-1","interaction_id":"q-1","kind":"question","status":"ended","outcome":"answered"}
        """
        guard case let .interaction(ended) = KimiFrameDecoder.decode(endedJSON) else {
            Issue.record("ended interaction 解码失败")
            return
        }
        #expect(ended.status == "ended" && !ended.isPending && ended.outcome == "answered")
    }

    @Test("非核心字段格式异常不导致整帧 nil；scoped session_id 用 resolveScope 拆根 session")
    func malformedFieldsAreTolerated() {
        // set 非对象 / item 缺字段 / turns 混入坏元素，仍应解出对应 case
        if case let .itemUpdated(_, _, _, _, set) = KimiFrameDecoder.decode(#"{"type":"item.updated","session_id":"s","turn_id":"t","item_id":"i","set":"bad"}"#) {
            #expect(set.isEmpty)
        } else {
            Issue.record("item.updated 坏 set 应容错")
        }

        if case let .turns(_, _, turns, hasMore) = KimiFrameDecoder.decode(#"{"type":"turns","session_id":"s::sub-5","has_more":false,"turns":["bad",{"turn_id":"t0"}]}"#) {
            #expect(!hasMore)
            #expect(turns.contains { $0.turnId == "t0" })
        } else {
            Issue.record("turns 坏元素应容错")
        }

        // scoped session_id 拆根 + 默认 agent
        if case let .context(sessionID, agentID, _, _) = KimiFrameDecoder.decode(#"{"type":"context","session_id":"s-root::sub-5","context_tokens":"12"}"#) {
            #expect(sessionID == "s-root")
            #expect(agentID == "sub-5")
        } else {
            Issue.record("scoped context 解码失败")
        }
    }

    @Test("session_event 别名兼容；KimiLiveStatus 默认构造与字段")
    func statusAndAliases() {
        let aliased = KimiFrameDecoder.decode(#"{"type":"session_event","change":"archived","session":{"id":"sx","title":"t"}}"#)
        if case let .sessionEvent(change, session) = aliased {
            #expect(change == "archived" && session.id == "sx")
        } else {
            Issue.record("session_event 别名应解为 sessionEvent")
        }

        let status = KimiLiveStatus()
        #expect(!status.openRequested && !status.opened && !status.connected)
        #expect(!status.subscriptionPending && !status.subscriptionAcknowledged)
        #expect(status.lastFrameAt == nil && status.lastError == nil && status.focusedSessionID == nil)
        #expect(status.subscribedAgentCount == 0)
        let legacy = KimiLiveStatus(openRequested: true, lastFrameAt: Date(timeIntervalSince1970: 10), subscriptionPending: true, subscriptionAcknowledged: false, lastError: "err")
        #expect(legacy.openRequested && legacy.subscriptionPending && legacy.lastError == "err")
    }
}
