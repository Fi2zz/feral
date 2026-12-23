import Foundation
import Testing

@testable import Feral

@Suite("Kimi Bridge Live 帧路由")
struct KimiRouterTests {
    @Test("快照建立映射，delta 贴到与 snapshot 相同的 KimiMessage.id")
    func snapshotAndDelta() async throws {
        let harness = BridgeLiveHarness()
        defer { _Concurrency.Task { await harness.stop() } }
        #expect(await harness.start(focus: "s1"))

        let turn = #"""
        {"turn_id":"t1","ordinal":1,"status":"ended","outcome":"completed",
         "items":[
          {"type":"user_message","item_id":"u1","step_index":0,"text":"hi","attachments":[]},
          {"type":"assistant_message","item_id":"a1","step_index":0,"text":"你","status":"ended"}
         ]}
        """#
        harness.push(#"{"type":"turns","session_id":"s1","has_more":true,"turns":["# + turn + #"]}"#)

        let gotSnapshot = await harness.waitFor {
            harness.recorder.events.contains { event in
                if case let .snapshot(sessionID, messages, hasMore) = event {
                    return sessionID == "s1" && hasMore && messages.map(\.id) == ["u1", "t1:step:0"]
                }
                return false
            }
        }
        #expect(gotSnapshot)

        harness.push(#"{"type":"item.delta","session_id":"s1","turn_id":"t1","item_id":"a1","field":"text","delta":"好"}"#)
        let gotDelta = await harness.waitFor {
            harness.recorder.events.contains(
                .textDelta(sessionID: "s1", messageID: "t1:step:0", ordinal: 0, delta: "好")
            )
        }
        #expect(gotDelta)
    }

    @Test("reasoning 的 delta 进思考而不是正文")
    func reasoningDelta() async throws {
        let harness = BridgeLiveHarness()
        defer { _Concurrency.Task { await harness.stop() } }
        #expect(await harness.start(focus: "s1"))

        let turn = #"""
        {"turn_id":"t1","ordinal":1,"status":"ended","outcome":"completed",
         "items":[{"type":"reasoning","item_id":"r1","step_index":0,"text":"想","status":"ended"}]}
        """#
        harness.push(#"{"type":"turns","session_id":"s1","has_more":false,"turns":["# + turn + #"]}"#)
        harness.push(#"{"type":"item.delta","session_id":"s1","turn_id":"t1","item_id":"r1","field":"text","delta":"法"}"#)

        let ok = await harness.waitFor {
            harness.recorder.events.contains(
                .reasoningDelta(sessionID: "s1", messageID: "t1:step:0", ordinal: 0, delta: "法")
            )
        }
        #expect(ok)
        #expect(!harness.recorder.events.contains(
            .textDelta(sessionID: "s1", messageID: "t1:step:0", ordinal: 0, delta: "法")
        ))
    }

    @Test("agent、context(maxTokens)、task、全局 session 帧映射")
    func stateFrames() async throws {
        let harness = BridgeLiveHarness()
        defer { _Concurrency.Task { await harness.stop() } }
        #expect(await harness.start(focus: "s1"))

        harness.push(#"{"type":"agent","session_id":"s1","model":"kimi-code/k3.1-pro","thinking":"high","permission_mode":"yolo"}"#)
        harness.push(#"{"type":"context","session_id":"s1","context_tokens":42,"max_context_tokens":100}"#)
        harness.push(#"{"type":"task.list","session_id":"s1","tasks":[{"task_id":"t1","kind":"shell","status":"running","command":"npm test"}]}"#)
        harness.push(#"{"type":"session","change":"renamed","session":{"id":"s1","title":"新标题","activity":"idle","updated_at":"2026-12-09T01:00:00Z"}}"#)

        let ok = await harness.waitFor {
            let events = harness.recorder.events
            let hasAgent = events.contains(.agentState(
                sessionID: "s1", model: "kimi-code/k3.1-pro", thinking: "high", permissionMode: "yolo"
            ))
            let hasContext = events.contains(.contextUsage(
                RemoteContextUsage(tokens: 42, modelProviderID: nil, modelID: "kimi-code/k3.1-pro", maxTokens: 100)
            ))
            let hasTasks = events.contains { e in
                guard case let .tasks(sid, shells, jobs) = e else { return false }
                return sid == "s1" && shells.map(\.id) == ["t1"] && jobs.isEmpty
            }
            let hasUpsert = events.contains { e in
                guard case let .sessionUpserted(s) = e else { return false }
                return s.id == "s1" && s.title == "新标题"
            }
            return hasAgent && hasContext && hasTasks && hasUpsert
        }
        #expect(ok)
    }

    @Test("其他会话的增量被忽略")
    func ignoresOtherSessions() async throws {
        let harness = BridgeLiveHarness()
        defer { _Concurrency.Task { await harness.stop() } }
        #expect(await harness.start(focus: "s1"))
        harness.recorder.clearEvents()

        harness.push(#"{"type":"item.delta","session_id":"s2","turn_id":"t1","item_id":"a1","field":"text","delta":"x"}"#)
        harness.push(#"{"type":"turns","session_id":"s2","has_more":false,"turns":[]}"#)
        try await _Concurrency.Task.sleep(for: .milliseconds(80))

        let foreign = harness.recorder.events.filter { event in
            switch event {
            case let .snapshot(sid, _, _), let .textDelta(sid, _, _, _):
                return sid == "s2"
            default:
                return false
            }
        }
        #expect(foreign.isEmpty)
    }
}
