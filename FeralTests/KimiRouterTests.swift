import Foundation
import Testing

@testable import Feral

@Suite("Kimi WebSocket 帧路由")
struct KimiRouterTests {
    private func events(_ json: String, router: inout KimiFrameRouter) -> [RemoteEvent] {
        router.handle(json)
    }

    @Test("快照建立 item → step 映射，delta 贴到对应消息")
    func snapshotAndDelta() {
        var router = KimiFrameRouter()
        router.focus("s1")
        let turn = #"""
        {"turn_id":"t1","ordinal":1,"status":"ended","outcome":"completed",
         "items":[
          {"type":"user_message","item_id":"u1","step_index":0,"text":"hi","attachments":[]},
          {"type":"assistant_message","item_id":"a1","step_index":0,"text":"你","status":"ended"}
         ]}
        """#
        let frame = #"{"type":"turns","session_id":"s1","has_more":true,"turns":["# + turn + #"]}"#
        let snapshot = events(frame, router: &router)
        #expect(snapshot.count == 1)
        guard case let .snapshot(sessionID, messages, hasMore) = snapshot[0] else {
            Issue.record("不是 snapshot"); return
        }
        #expect(sessionID == "s1")
        #expect(hasMore)
        #expect(messages.map(\.id) == ["u1", "t1:0"])

        let delta = #"{"type":"item.delta","session_id":"s1","turn_id":"t1","item_id":"a1","field":"text","delta":"好"}"#
        #expect(events(delta, router: &router) == [
            .textDelta(sessionID: "s1", messageID: "t1:0", ordinal: 0, delta: "好"),
        ])
    }

    @Test("reasoning 的 delta 进思考而不是正文")
    func reasoningDelta() {
        var router = KimiFrameRouter()
        router.focus("s1")
        let turn = #"""
        {"turn_id":"t1","ordinal":1,"status":"ended","outcome":"completed",
         "items":[{"type":"reasoning","item_id":"r1","step_index":0,"text":"想","status":"ended"}]}
        """#
        _ = router.handle(#"{"type":"turns","session_id":"s1","has_more":false,"turns":["# + turn + #"]}"#)
        let delta = #"{"type":"item.delta","session_id":"s1","turn_id":"t1","item_id":"r1","field":"text","delta":"法"}"#
        #expect(router.handle(delta) == [
            .reasoningDelta(sessionID: "s1", messageID: "t1:0", ordinal: 0, delta: "法"),
        ])
    }

    @Test("agent、context、task、session_event 映射")
    func stateFrames() {
        var router = KimiFrameRouter()
        router.focus("s1")
        #expect(events(#"{"type":"agent","session_id":"s1","model":"kimi-code/k3.1-pro","thinking":"high","permission_mode":"yolo"}"#, router: &router) == [
            .agentState(sessionID: "s1", model: "kimi-code/k3.1-pro", thinking: "high", permissionMode: "yolo"),
        ])
        #expect(events(#"{"type":"context","session_id":"s1","context_tokens":42,"max_context_tokens":100}"#, router: &router) == [
            .contextUsage(RemoteContextUsage(tokens: 42, modelProviderID: nil, modelID: nil)),
        ])
        #expect(events(#"{"type":"task.list","session_id":"s1","tasks":[{"task_id":"t1","kind":"shell","status":"running","command":"npm test"}]}"#, router: &router) == [
            .tasks(sessionID: "s1", shells: [RemoteShell(id: "t1", command: "npm test", status: "running")], jobs: []),
        ])
        #expect(events(#"{"type":"session","change":"renamed","session":{"id":"s1","title":"新标题"}}"#, router: &router) == [
            .sessionRenamed(sessionID: "s1", title: "新标题"),
        ])
    }

    @Test("其他会话的增量被忽略")
    func ignoresOtherSessions() {
        var router = KimiFrameRouter()
        router.focus("s1")
        let delta = #"{"type":"item.delta","session_id":"s2","turn_id":"t1","item_id":"a1","field":"text","delta":"x"}"#
        #expect(events(delta, router: &router).isEmpty)
    }
}
