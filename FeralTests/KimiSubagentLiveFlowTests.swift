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
            server: testKimiServer(), auth: auth(), session: MockRemoteServer.session()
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

    @Test("发现 agent_refs 后增量订阅新 agent，增量失败不中断主连接且不重试")
    func subscribesDiscoveredAgents() async throws {
        let transport = FakeKimiTransport()
        let live = KimiLive(
            server: testKimiServer(), auth: auth(), transport: transport, clientID: "client-1"
        )
        let stream = live.events()
        let consumer = _Concurrency.Task {
            do { for try await _ in stream {} } catch {}
        }
        await live.focus(sessionID: "s1")
        try await _Concurrency.Task.sleep(for: .milliseconds(100))
        let mainBatches = sentSubscribes(transport, containing: "main")
        if let mainRequestID = mainBatches.last?["request_id"] as? String {
            transport.push(#"{"type":"response","request_id":"\#(mainRequestID)","code":0}"#)
        }
        try await _Concurrency.Task.sleep(for: .milliseconds(60))

        transport.push(#"""
        {"type":"item.started","session_id":"s1","agent_id":"main","turn_id":"t1",
         "item":{"type":"tool_call","item_id":"tc1","step_index":0,"name":"Agent","status":"running",
                 "display":{"kind":"agent_call","agent_name":"explore","prompt":"查代码"}}}
        """#)
        let update = #"""
        {"type":"item.updated","session_id":"s1","agent_id":"main","turn_id":"t1","item_id":"tc1",
         "set":{"agent_refs":[{"agent_id":"child-1","role":"child"}]}}
        """#
        transport.push(update)
        try await _Concurrency.Task.sleep(for: .milliseconds(120))

        let batches = sentSubscribes(transport, containing: "child-1")
        #expect(batches.count == 1)
        #expect(Set(batches.first?["agent_ids"] as? [String] ?? []) == ["main", "child-1"])
        guard let requestID = batches.first?["request_id"] as? String else {
            Issue.record("缺少 request_id"); consumer.cancel(); return
        }
        transport.push(#"{"type":"response","request_id":"\#(requestID)","code":40001,"msg":"bad agent"}"#)
        try await _Concurrency.Task.sleep(for: .milliseconds(80))

        let snapshot = await live.statusSnapshot()
        #expect(snapshot.subscriptionAcknowledged)
        #expect(snapshot.lastError == nil)

        transport.push(update)
        try await _Concurrency.Task.sleep(for: .milliseconds(100))
        #expect(sentSubscribes(transport, containing: "child-1").count == 1)
        consumer.cancel()
        await live.stop()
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

    @Test("子 key interrupt 带 agent_id 停止子代理，根 session 仍发空 body")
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
        #expect(MockRemoteServer.body(of: MockRemoteServer.lastRequest) == nil)
    }
}
