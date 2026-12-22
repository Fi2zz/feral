import Foundation
import Testing

@testable import Feral

@Suite("Kimi 子代理帧路由与作用域 key")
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

    @Test("Agent 工具先出标题与任务，item.updated 带 agent_refs 后补子会话 key 并发现新 agent")
    func agentToolLifecycle() throws {
        var router = KimiFrameRouter()
        router.focus("s1")
        let started = #"""
        {"type":"item.started","session_id":"s1","agent_id":"main","turn_id":"t1",
         "item":{"type":"tool_call","item_id":"tc1","step_index":0,"name":"Agent","status":"running",
                 "display":{"kind":"agent_call","agent_name":"explore","prompt":"梳理登录流程"}}}
        """#
        let first = router.handle(started)
        guard case let .tool(sessionID, _, _, name, status, _, input, subagent) = first.first else {
            Issue.record("未产出 tool 事件"); return
        }
        #expect(sessionID == "s1")
        #expect(name == "Agent")
        #expect(status == .running)
        #expect(input == "梳理登录流程")
        #expect(subagent?.agent == "explore")
        #expect(subagent?.description == "梳理登录流程")
        #expect(subagent?.sessionID == nil)
        #expect(router.drainDiscoveredAgentIDs().isEmpty)

        let updated = #"""
        {"type":"item.updated","session_id":"s1","agent_id":"main","turn_id":"t1","item_id":"tc1",
         "set":{"agent_refs":[{"agent_id":"child-1","role":"child"}]}}
        """#
        let second = router.handle(updated)
        guard case let .tool(_, _, _, _, _, _, secondInput, secondInfo) = second.first else {
            Issue.record("item.updated 未产出 tool 事件"); return
        }
        #expect(secondInput == "梳理登录流程")
        #expect(secondInfo?.sessionID == "s1::child-1")
        #expect(secondInfo?.agent == "explore")
        #expect(router.drainDiscoveredAgentIDs() == ["child-1"])
        #expect(router.drainDiscoveredAgentIDs().isEmpty)
    }

    @Test("item.updated 的 set.output 合并进工具输出")
    func toolOutputUpdate() {
        var router = KimiFrameRouter()
        router.focus("s1")
        _ = router.handle(#"""
        {"type":"item.started","session_id":"s1","turn_id":"t1",
         "item":{"type":"tool_call","item_id":"b1","step_index":1,"name":"Bash","status":"running",
                 "display":{"kind":"command","command":"make test"}}}
        """#)
        let events = router.handle(#"""
        {"type":"item.updated","session_id":"s1","turn_id":"t1","item_id":"b1",
         "set":{"output":"running tests","status":"running"}}
        """#)
        guard case let .tool(sessionID, messageID, _, name, _, output, input, _) = events.first else {
            Issue.record("未产出 output 更新"); return
        }
        #expect(sessionID == "s1")
        #expect(messageID == "t1:1")
        #expect(name == "Bash")
        #expect(output == "running tests")
        #expect(input?.contains("make test") == true)
    }

    @Test("子 agent 的 turns/delta/turn 事件走子 key，不污染根会话 context")
    func childAgentRouting() {
        var router = KimiFrameRouter()
        router.focus("s1")
        let turns = #"{"type":"turns","session_id":"s1","agent_id":"child-1","has_more":false,"turns":[{"turn_id":"ct1","ordinal":0,"status":"running","items":[{"type":"user_message","item_id":"cu1","step_index":0,"text":"子任务"},{"type":"tool_call","item_id":"cb1","step_index":1,"name":"Bash","status":"running"}]}]}"#
        let snapshotEvents = router.handle(turns)
        #expect(snapshotEvents.count == 2)
        guard case let .snapshot(sessionID, messages, _) = snapshotEvents[0] else {
            Issue.record("缺少子快照"); return
        }
        #expect(sessionID == "s1::child-1")
        #expect(messages.map(\.id) == ["cu1", "ct1:1"])
        #expect(snapshotEvents[1] == .executionStarted(sessionID: "s1::child-1"))

        let delta = router.handle(#"""
        {"type":"item.delta","session_id":"s1","agent_id":"child-1","turn_id":"ct1",
         "item_id":"ca1","field":"text","delta":"好"}
        """#)
        #expect(delta.isEmpty)

        _ = router.handle(#"""
        {"type":"item.started","session_id":"s1","agent_id":"child-1","turn_id":"ct1",
         "item":{"type":"assistant_message","item_id":"ca1","step_index":2,"text":""}}
        """#)
        #expect(router.handle(#"""
        {"type":"item.delta","session_id":"s1","agent_id":"child-1","turn_id":"ct1",
         "item_id":"ca1","field":"text","delta":"好"}
        """#) == [.textDelta(sessionID: "s1::child-1", messageID: "ct1:2", ordinal: 2, delta: "好")])
        #expect(router.handle(#"""
        {"type":"turn.ended","session_id":"s1","agent_id":"child-1","turn_id":"ct1","turn":{"turn_id":"ct1"}}
        """#) == [.executionEnded(sessionID: "s1::child-1")])
        #expect(router.handle(#"{"type":"context","session_id":"s1","agent_id":"child-1","context_tokens":9}"#).isEmpty)
    }

    @Test("isSubagentCall 覆盖 Agent 且不包含 AgentSwarm")
    func subagentToolNames() {
        #expect(RemoteTool(id: "1", name: "Agent", status: .running).isSubagentCall)
        #expect(RemoteTool(id: "2", name: "task", status: .running).isSubagentCall)
        #expect(!RemoteTool(id: "3", name: "AgentSwarm", status: .running).isSubagentCall)
    }
}
