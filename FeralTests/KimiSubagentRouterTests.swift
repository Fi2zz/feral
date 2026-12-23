import Foundation
import Testing

@testable import Feral

@Suite("Kimi 子代理桥接帧路由与作用域 key")
struct KimiSubagentRouterTests {
    @Test("子作用域 key 编解码与 main 兼容")
    func scopeKeys() {
        let key = KimiSubagentKey.make(sessionID: "s1", agentID: "agent-9")
        #expect(key == "s1::agent-9")
        let parsed = KimiSubagentKey.parse(key)
        #expect(parsed?.sessionID == "s1")
        #expect(parsed?.agentID == "agent-9")
        #expect(KimiSubagentKey.parse("plain") == nil)
        #expect(KimiSubagentKey.scopeKey(sessionID: "s1", agentID: "main") == "s1")
        #expect(KimiSubagentKey.scopeKey(sessionID: "s1", agentID: nil) == "s1")
        #expect(KimiSubagentKey.scopeKey(sessionID: "s1", agentID: "a2") == "s1::a2")
    }

    @Test("Agent 工具先出短标题，item.updated 带 agent_refs 后补子会话 key 并自动订阅新 agent")
    func agentToolLifecycle() async throws {
        let harness = BridgeLiveHarness()
        defer { _Concurrency.Task { await harness.stop() } }
        #expect(await harness.start(focus: "s1"))

        let started = #"""
        {"type":"item.started","session_id":"s1","agent_id":"main","turn_id":"t1",
         "item":{"type":"tool_call","item_id":"tc1","step_index":0,"name":"Agent","status":"running",
                 "input":{"description":"梳理登录","prompt":"完整长任务提示词"},
                 "display":{"kind":"agent_call","agent_name":"explore","prompt":"梳理登录流程"}}}
        """#
        harness.push(started)

        let firstTool = await harness.waitFor {
            harness.recorder.events.contains { event in
                guard case let .tool(sid, _, toolID, name, status, _, input, subagent) = event else { return false }
                return sid == "s1" && toolID == "tc1" && name == "Agent"
                    && status == .running && input == "梳理登录"
                    && subagent?.agent == "explore"
                    && subagent?.description == "梳理登录"
                    && subagent?.sessionID == nil
            }
        }
        #expect(firstTool)

        let updated = #"""
        {"type":"item.updated","session_id":"s1","agent_id":"main","turn_id":"t1","item_id":"tc1",
         "set":{"agent_refs":[{"agent_id":"child-1","role":"child"}]}}
        """#
        harness.push(updated)

        let secondTool = await harness.waitFor {
            harness.recorder.events.contains { event in
                guard case let .tool(_, _, toolID, _, _, _, secondInput, subagent) = event else { return false }
                return toolID == "tc1" && secondInput == "梳理登录"
                    && subagent?.agent == "explore"
                    && subagent?.sessionID == "s1::child-1"
                    && subagent?.sessionIDs == ["s1::child-1"]
            }
        }
        #expect(secondTool)

        // 自动向 live 发出订阅 child-1 的增量 subscribe
        let subscribed = await harness.waitFor {
            harness.transport.sent.contains { text in
                guard let data = text.data(using: .utf8),
                      let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      object["type"] as? String == "subscribe",
                      let ids = object["agent_ids"] as? [String]
                else { return false }
                return ids.contains("child-1")
            }
        }
        #expect(subscribed)
    }

    @Test("item.updated 的 set.output 合并进工具输出且 messageID 与 step 一致")
    func toolOutputUpdate() async throws {
        let harness = BridgeLiveHarness()
        defer { _Concurrency.Task { await harness.stop() } }
        #expect(await harness.start(focus: "s1"))

        harness.push(#"""
        {"type":"item.started","session_id":"s1","turn_id":"t1",
         "item":{"type":"tool_call","item_id":"b1","step_index":1,"name":"Bash","status":"running",
                 "display":{"kind":"command","command":"make test"}}}
        """#)
        harness.push(#"""
        {"type":"item.updated","session_id":"s1","turn_id":"t1","item_id":"b1",
         "set":{"output":"running tests","status":"running"}}
        """#)

        let ok = await harness.waitFor {
            harness.recorder.events.contains { event in
                guard case let .tool(sid, messageID, toolID, name, _, output, input, _) = event else { return false }
                return sid == "s1" && messageID == "t1:step:1" && toolID == "b1"
                    && name == "Bash" && output == "running tests" && input?.contains("make test") == true
            }
        }
        #expect(ok)
    }

    @Test("子 agent 的 turns/delta/turn 事件走子 key，不污染根会话 context 与 tasks")
    func childAgentRouting() async throws {
        let harness = BridgeLiveHarness()
        defer { _Concurrency.Task { await harness.stop() } }
        #expect(await harness.start(focus: "s1"))
        harness.recorder.clearEvents()

        let turns = #"{"type":"turns","session_id":"s1","agent_id":"child-1","has_more":false,"turns":[{"turn_id":"ct1","ordinal":0,"status":"running","items":[{"type":"user_message","item_id":"cu1","step_index":0,"text":"子任务"},{"type":"tool_call","item_id":"cb1","step_index":1,"name":"Bash","status":"running"}]}]}"#
        harness.push(turns)

        let gotChildSnapshot = await harness.waitFor {
            let events = harness.recorder.events
            let snap = events.contains { e in
                guard case let .snapshot(sid, messages, _) = e else { return false }
                return sid == "s1::child-1" && messages.map(\.id) == ["cu1", "ct1:step:1"]
            }
            return snap && events.contains(.executionStarted(sessionID: "s1::child-1"))
        }
        #expect(gotChildSnapshot)

        harness.push(#"""
        {"type":"item.started","session_id":"s1","agent_id":"child-1","turn_id":"ct1",
         "item":{"type":"assistant_message","item_id":"ca1","step_index":2,"text":""}}
        """#)
        harness.push(#"""
        {"type":"item.delta","session_id":"s1","agent_id":"child-1","turn_id":"ct1",
         "item_id":"ca1","field":"text","delta":"好"}
        """#)
        harness.push(#"{"type":"context","session_id":"s1","agent_id":"child-1","context_tokens":9}"#)
        harness.push(#"""
        {"type":"turn.ended","session_id":"s1","agent_id":"child-1","turn_id":"ct1",
         "turn":{"turn_id":"ct1","kind":"agent","status":"ended"}}
        """#)

        let routed = await harness.waitFor {
            harness.recorder.events.contains(
                .textDelta(sessionID: "s1::child-1", messageID: "ct1:step:2", ordinal: 2, delta: "好")
            ) && harness.recorder.events.contains(
                .executionEnded(sessionID: "s1::child-1")
            )
        }
        #expect(routed)
        #expect(!harness.recorder.events.contains {
            if case .contextUsage = $0 { return true }
            return false
        })
    }

    @Test("tool 事件 input 在 inputSummary 为空时回退 inputJSONText")
    func toolInputFallsBackToJSONText() async throws {
        let harness = BridgeLiveHarness()
        defer { _Concurrency.Task { await harness.stop() } }
        #expect(await harness.start(focus: "s1"))

        harness.push(#"""
        {"type":"item.started","session_id":"s1","turn_id":"t1",
         "item":{"type":"tool_call","item_id":"tc-empty","step_index":1,"name":"","status":"running","input":""}}
        """#)

        let gotInput = await harness.waitFor {
            harness.recorder.events.contains { event in
                guard case let .tool(sid, _, toolID, _, _, _, input, _) = event else { return false }
                return sid == "s1" && toolID == "tc-empty" && input != nil
            }
        }
        #expect(gotInput)
    }

    @Test("goal 帧只让 main 更新根会话 goal，子代理 goal 不覆盖")
    func goalFramesMainOnly() async throws {
        let harness = BridgeLiveHarness()
        defer { _Concurrency.Task { await harness.stop() } }
        #expect(await harness.start(focus: "s1"))

        harness.push(#"{"type":"goal","session_id":"s1","agent_id":"main","goal":{"objective":"主目标","status":"active"}}"#)
        let mainGoal = await harness.waitFor {
            harness.recorder.events.contains { event in
                guard case let .goalUpdated(sid, goal) = event else { return false }
                return sid == "s1" && goal?.objective == "主目标"
            }
        }
        #expect(mainGoal)

        harness.recorder.clearEvents()
        harness.push(#"{"type":"goal","session_id":"s1","agent_id":"child-1","goal":{"objective":"子目标","status":"active"}}"#)
        try await _Concurrency.Task.sleep(for: .milliseconds(80))
        #expect(!harness.recorder.events.contains { event in
            guard case let .goalUpdated(_, goal) = event else { return false }
            return goal?.objective == "子目标"
        })
        #expect(!harness.recorder.events.contains { event in
            if case .goalUpdated = event { return true }
            return false
        })
    }

    @Test("isSubagentCall 覆盖 Agent 与 AgentSwarm")
    func subagentToolNames() {
        #expect(RemoteTool(id: "1", name: "Agent", status: .running).isSubagentCall)
        #expect(RemoteTool(id: "2", name: "task", status: .running).isSubagentCall)
        #expect(RemoteTool(id: "3", name: "AgentSwarm", status: .running).isSubagentCall)
    }
}
