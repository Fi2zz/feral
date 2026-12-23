import Foundation
import Testing

@testable import Feral

@Suite("Kimi 子代理订阅与接口", .serialized)
struct KimiSubagentLiveFlowTests {
    private func auth() -> KimiAuthStore {
        KimiAuthStore(
            http: TestKimiAuthHTTP(),
            credentials: TestKimiCredentialStore(testKimiCredential()),
            deviceID: "test-device"
        )
    }

    private func client() -> KimiClient {
        KimiClient(
            server: testKimiServer(), auth: auth(),
            session: MockRemoteServer.session(), transport: FakeKimiTransport()
        )
    }

    private func sentSubscribes(_ transport: FakeKimiTransport, containing agentID: String) -> [[String: Any]] {
        transport.sent.compactMap { text -> [String: Any]? in
            guard let data = text.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  object["type"] as? String == "subscribe",
                  let ids = object["agent_ids"] as? [String],
                  ids.contains(agentID)
            else { return nil }
            return object
        }
    }

    @Test("发现 agent_refs 后增量订阅新 agent，增量被永久拒绝不影响主会话 ack 且桥不重复发现订阅")
    func subscribesDiscoveredAgents() async throws {
        let harness = BridgeLiveHarness()
        defer { _Concurrency.Task { await harness.stop() } }
        #expect(await harness.start(focus: "s1"))

        // 确认 main 初始批次 ack
        var mainRequestID: String?
        for _ in 0..<100 where mainRequestID == nil {
            mainRequestID = mainSubscribeRequestID(harness.transport)
            if mainRequestID == nil { try await _Concurrency.Task.sleep(for: .milliseconds(10)) }
        }
        let mainID = try #require(mainRequestID)
        harness.push(#"{"type":"response","request_id":"\#(mainID)","code":0}"#)
        var acked = false
        for _ in 0..<100 where !acked {
            acked = await harness.client.liveStatusSnapshot().subscriptionAcknowledged
            if !acked { try await _Concurrency.Task.sleep(for: .milliseconds(10)) }
        }
        #expect(acked)

        harness.push(#"""
        {"type":"item.started","session_id":"s1","agent_id":"main","turn_id":"t1",
         "item":{"type":"tool_call","item_id":"tc1","step_index":0,"name":"Agent","status":"running",
                 "display":{"kind":"agent_call","agent_name":"explore","prompt":"查代码"}}}
        """#)
        let update = #"""
        {"type":"item.updated","session_id":"s1","agent_id":"main","turn_id":"t1","item_id":"tc1",
         "set":{"agent_refs":[{"agent_id":"child-1","role":"child"}]}}
        """#
        harness.push(update)

        let gotBatch = await harness.waitFor {
            sentSubscribes(harness.transport, containing: "child-1").count >= 1
        }
        #expect(gotBatch)
        let batches = sentSubscribes(harness.transport, containing: "child-1")
        #expect(batches.count == 1)
        // K5 增量订阅只带本次新增 agent_id（区别于旧版每次带全量）
        #expect(Set(batches.first?["agent_ids"] as? [String] ?? []) == ["child-1"])

        let requestID = try #require(batches.first?["request_id"] as? String)
        harness.push(#"{"type":"response","request_id":"\#(requestID)","code":40001,"msg":"bad agent"}"#)
        try await _Concurrency.Task.sleep(for: .milliseconds(80))

        let snapshot = await harness.client.liveStatusSnapshot()
        #expect(snapshot.subscriptionAcknowledged)
        #expect(!harness.recorder.finished, "增量 agent 永久拒绝不应中断外层流")

        harness.push(update)
        try await _Concurrency.Task.sleep(for: .milliseconds(100))
        #expect(sentSubscribes(harness.transport, containing: "child-1").count == 1)
    }

    private func mainSubscribeRequestID(_ transport: FakeKimiTransport) -> String? {
        transport.sent.reversed().compactMap { text -> String? in
            guard let data = text.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  object["type"] as? String == "subscribe",
                  let ids = object["agent_ids"] as? [String], ids.contains("main")
            else { return nil }
            return object["request_id"] as? String
        }.first
    }

    @Test("子 key messagesPage 请求对应 agent 的 turns 接口")
    func childTurnsREST() async throws {
        MockRemoteServer.respond { request in
            let path = request.url?.path ?? ""
            #expect(path.hasSuffix("/api/v1/sessions/s1/agents/child-1/turns"))
            return (200, Data(#"""
            {"code":0,"msg":"ok","data":{"has_more":false,"turns":[
              {"turn_id":"ct1","ordinal":0,"status":"running","items":[
                {"type":"assistant_message","item_id":"a1","step_index":0,"text":"处理中","status":"running"}
              ]}
            ]}}
            """#.utf8))
        }
        let key = KimiSubagentKey.make(sessionID: "s1", agentID: "child-1")
        let page = try await client().messagesPage(server: testKimiServer(), sessionID: key, cursor: nil)
        #expect(page.messages.map(\.text) == ["处理中"])
    }

    @Test("子 key interrupt 带 agent_id 停止子代理，根 session 发空 agent_id body")
    func childInterrupt() async throws {
        MockRemoteServer.respond { request in
            #expect(request.url?.path.hasSuffix("/api/v1/sessions/s1:cancel") == true)
            return (200, Data(#"{"code":0,"msg":"ok","data":{"cancelled":true}}"#.utf8))
        }
        let key = KimiSubagentKey.make(sessionID: "s1", agentID: "child-1")
        try await client().interrupt(server: testKimiServer(), sessionID: key)
        let firstBody = MockRemoteServer.body(of: MockRemoteServer.lastRequest)
        let json = try JSONSerialization.jsonObject(with: firstBody ?? Data()) as? [String: Any]
        #expect(json?["agent_id"] as? String == "child-1")

        try await client().interrupt(server: testKimiServer(), sessionID: "s1")
        let rootBody = MockRemoteServer.body(of: MockRemoteServer.lastRequest)
        if let rootBody, !rootBody.isEmpty {
            let rootJSON = (try? JSONSerialization.jsonObject(with: rootBody)) as? [String: Any]
            #expect(rootJSON?.isEmpty == true)
            #expect(rootJSON?["agent_id"] == nil)
        }
    }
}
