import Foundation
import Testing

@testable import Feral

@Suite("Kimi 审批与提问", .serialized)
struct KimiInteractionTests {
    private func client() -> KimiClient {
        let auth = KimiAuthStore(
            http: TestKimiAuthHTTP(),
            credentials: TestKimiCredentialStore(testKimiCredential()),
            deviceID: "test-device"
        )
        return KimiClient(
            server: testKimiServer(),
            auth: auth,
            session: MockRemoteServer.session()
        )
    }


    private func body(of request: URLRequest?) -> Data? {
        guard let request else { return nil }
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4_096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            data.append(buffer, count: count)
        }
        return data
    }

    @Test("审批与提问映射成 pending requests")
    func mapsInteractions() async throws {
        MockRemoteServer.json(#"""
        {"code":0,"msg":"success","data":{"items":[
          {"interaction_id":"i1","session_id":"s1","agent_id":"main",
           "created_at":"2026-12-09T01:00:00.000Z","tool_call_id":"t1","kind":"approval",
           "request":{"tool_name":"Bash","action":"run: npm test",
                      "tool_input_display":{"kind":"command","command":"npm test"}}},
          {"interaction_id":"i2","session_id":"s1","agent_id":"main",
           "created_at":"2026-12-09T01:00:00.000Z","tool_call_id":"t2","kind":"question",
           "request":{"questions":[{"id":"q_0","question":"选哪个？","header":"方案","body":"正文说明",
             "options":[{"id":"opt_0_0","label":"A","description":"选项 A 说明"},{"id":"opt_0_1","label":"B"}],
             "multi_select":false,"allow_other":true,"other_label":"自己写"}]}}
        ]}}
        """#)

        let pending = try await client().pendingRequests(
            server: testKimiServer(), sessionID: "s1", directory: "/repo"
        )
        #expect(pending.permissions.map(\.id) == ["i1"])
        #expect(pending.permissions.first?.action.contains("Bash") == true)
        #expect(pending.permissions.first?.resources.contains("npm test") == true)
        #expect(pending.forms.map(\.id) == ["i2"])
        #expect(pending.forms.first?.title == "选哪个？")
        let field = try #require(pending.forms.first?.fields.first)
        #expect(field.key == "q_0")
        #expect(field.title == "选哪个？")
        #expect(field.description == "正文说明")
        #expect(field.otherLabel == "自己写")
        #expect(field.options?.map(\.value) == ["opt_0_0", "opt_0_1"])
        #expect(field.options?.first?.description == "选项 A 说明")
        #expect(field.custom == true)
    }

    @Test("审批决定映射：route 缺失时保守降级为一次批准，不带 scope")
    func repliesPermission() async throws {
        MockRemoteServer.json(#"{"code":0,"msg":"success","data":{}}"#)
        try await client().replyPermission(
            server: testKimiServer(), sessionID: "s1", requestID: "i1",
            decision: .always, message: nil
        )
        let firstBody = try #require(body(of: MockRemoteServer.lastRequest))
        var json = try #require(JSONSerialization.jsonObject(with: firstBody) as? [String: Any])
        #expect(json["kind"] as? String == "approval")
        #expect(json["decision"] as? String == "approved")
        #expect(json["scope"] == nil)

        try await client().replyPermission(
            server: testKimiServer(), sessionID: "s1", requestID: "i1",
            decision: .reject, message: "不行"
        )
        let secondBody = try #require(body(of: MockRemoteServer.lastRequest))
        json = try #require(JSONSerialization.jsonObject(with: secondBody) as? [String: Any])
        #expect(json["decision"] as? String == "rejected")
        #expect(json["feedback"] as? String == "不行")
    }

    @Test("未先调用 pendingRequests 直接对 Plan/goal_start 传 .always 绝不带 scope")
    func alwaysWithoutRouteNeverScopesPlanOrGoal() async throws {
        MockRemoteServer.json(#"{"code":0,"msg":"success","data":{}}"#)
        let c = client()
        for requestID in ["plan-direct", "goal-direct"] {
            try await c.replyPermissionFull(
                server: testKimiServer(), sessionID: "s1", requestID: requestID,
                decision: .always, message: nil, cancelled: false
            )
            let raw = try #require(body(of: MockRemoteServer.lastRequest))
            let json = try #require(JSONSerialization.jsonObject(with: raw) as? [String: Any])
            #expect(json["kind"] as? String == "approval")
            #expect(json["decision"] as? String == "approved")
            #expect(json["scope"] == nil)
        }
    }

    @Test("提问回答形状")
    func repliesQuestion() async throws {
        MockRemoteServer.json(#"{"code":0,"msg":"success","data":{}}"#)
        try await client().replyForm(
            server: testKimiServer(), sessionID: "s1", formID: "i2",
            answer: ["q_0": .selection(["opt_0_1"], nil)]
        )
        let body = try #require(body(of: MockRemoteServer.lastRequest))
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(json["kind"] as? String == "question")
        let answers = try #require(json["answers"] as? [String: Any])
        let answer = try #require(answers["q_0"] as? [String: Any])
        #expect(answer["kind"] as? String == "single")
        #expect(answer["option_id"] as? String == "opt_0_1")
    }

    @Test("多选 + 其他 精确形状")
    func multiWithOther() {
        let json = KimiAnswers.json(["q_0": .selection(["a", "b"], "自己写")])
        let answer = json["q_0"] as? [String: Any]
        #expect(answer?["kind"] as? String == "multi_with_other")
        #expect(answer?["option_ids"] as? [String] == ["a", "b"])
        #expect(answer?["other_text"] as? String == "自己写")
    }

    @Test("selection 不参与解码，编码降级")
    func selectionCodable() throws {
        let data = try JSONEncoder().encode(RemoteFormValue.selection(["a"], "b"))
        #expect(try JSONDecoder().decode(RemoteFormValue.self, from: data) == .strings(["a", "b"]))
        let single = try JSONEncoder().encode(RemoteFormValue.selection(["a"], nil))
        #expect(try JSONDecoder().decode(RemoteFormValue.self, from: single) == .string("a"))
    }
}
