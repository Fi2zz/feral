import Foundation
import KimiKit
import Testing

@testable import Feral

@Suite("K8 Kimi 桥接集成契约", .serialized)
@MainActor
struct KimiBridgeIntegrationTests {
    private func makeClient(
        server: RemoteServer? = nil,
        transport: (any KimiTransport)? = nil,
        configuration: KimiLiveConfiguration? = nil
    ) -> KimiClient {
        let s = server ?? testKimiServer()
        let auth = KimiAuthStore(
            http: TestKimiAuthHTTP(),
            credentials: TestKimiCredentialStore(testKimiCredential()),
            deviceID: "test-device"
        )
        return KimiClient(
            server: s, auth: auth, session: MockRemoteServer.session(),
            transport: transport ?? FakeKimiTransport(),
            liveConfiguration: configuration ?? KimiLiveConfiguration(
                responseTimeout: 0.5, reconnectBaseDelay: 0.1, reconnectJitterMax: 0
            )
        )
    }

    private nonisolated func jsonBody(_ request: URLRequest?) -> [String: Any]? {
        guard let data = MockRemoteServer.body(of: request) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private nonisolated func queryValue(_ request: URLRequest?, _ name: String) -> String? {
        guard let url = request?.url else { return nil }
        return URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == name })?.value
    }

    // MARK: - Outbox 原字节快照与回执

    @Test("outbox contentData 原字节回放为 content 块，URL 用纯根，delivery/agent_id/wasAborted 透传")
    func outboxContentSnapshotReplayedByteExact() async throws {
        let raw = Data(#"[{"type":"text","text":"旧快照原文"},{"type":"image","source":{"kind":"file","file_id":"img-9"}}]"#.utf8)
        MockRemoteServer.json(#"{"code":0,"data":{"prompt_id":"p-out","status":"running","aborted":true}}"#)
        let client = makeClient()
        await client.setMeta(testKimiMeta(version: "2.10.1"))

        let receipt = try await client.prompt(RemotePromptRequest(
            server: testKimiServer(), sessionID: "s1::sub-7",
            text: "绝不应发送的新 builder 文本", images: [], files: [],
            delivery: .queue, messageID: "p-out",
            submissionMode: .put, contentData: raw, allowRouteFallback: false
        ))

        #expect(receipt.promptID == "p-out")
        #expect(receipt.status == .running)
        #expect(receipt.wasAborted == true)
        let req = try #require(MockRemoteServer.lastRequest)
        #expect(req.httpMethod == "PUT")
        #expect(req.url?.path.hasSuffix("/api/v1/sessions/s1/prompts/p-out") == true)
        #expect(req.url?.path.contains("::") == false)

        let body = try #require(jsonBody(req))
        #expect(body["prompt_id"] == nil)
        #expect(body["delivery"] as? String == "queue")
        #expect(body["agent_id"] as? String == "sub-7")
        let content = try #require(body["content"] as? [[String: Any]])
        #expect(content.count == 2)
        #expect(content[0]["text"] as? String == "旧快照原文")
        #expect((content[1]["source"] as? [String: Any])?["file_id"] as? String == "img-9")
    }

    @Test("KimiPromptContentBuilder.data 输出 content 数组 JSON 且远端 file_id 图片编成 image 块")
    func promptContentBuilderProducesArrayWithImageFileID() throws {
        let imgRef = RemoteImage(
            id: "i1", remote: RemoteImageRef(sessionID: "s1", fileID: "file_img_1", mime: "image/png", name: "a.png")
        )
        let data = try KimiPromptContentBuilder.data(text: "看图", images: [imgRef], files: [])
        let array = try #require(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        #expect(array.count == 2)
        #expect(array[0]["type"] as? String == "text")
        #expect(array[1]["type"] as? String == "image")
        let source = try #require(array[1]["source"] as? [String: Any])
        #expect(source["kind"] as? String == "file")
        #expect(source["file_id"] as? String == "file_img_1")
    }

    @Test("inbox 只返回 queued 队列项，绝不把 active 混进可撤回列表")
    func inboxOnlyQueued() async throws {
        MockRemoteServer.json(#"""
        {"code":0,"data":{
          "active":{"prompt_id":"active-1","status":"running","content":[{"type":"text","text":"正在执行"}]},
          "queued":[{"prompt_id":"q-1","status":"queued","content":[{"type":"text","text":"排队 1"}]}]
        }}
        """#)
        let client = makeClient()
        let items = try await client.inbox(server: testKimiServer(), sessionID: "s1::sub")
        #expect(items.map(\.id) == ["q-1"])
        #expect(items.first?.delivery == .queue)
        #expect(items.first?.sessionID == "s1")
        #expect(items.first?.text == "排队 1")
    }

    // MARK: - 子代理审批 scoped key、路由表双保险、富字段与 question 编码

    private var richInteractionsJSON: String {
        #"""
        {"code":0,"data":{"items":[
          {"interaction_id":"i-sub","session_id":"s1","agent_id":"child-9","kind":"approval",
           "request":{"tool_name":"Bash","action":"执行命令",
             "tool_input_display":{"kind":"command","command":"sudo rm -rf /tmp/x","cwd":"/work"},
             "approval_detail":{"risk":"high","reason":"危险命令"},
             "expires_at":"2026-12-25T00:00:00Z"}},
          {"interaction_id":"i-plan","session_id":"s1","agent_id":"main","kind":"approval",
           "request":{"tool_name":"ExitPlanMode","action":"审阅计划",
             "tool_input_display":{"kind":"plan_review","plan":"# 计划正文",
               "options":[{"label":"A 方案","description":"详细 A"},{"label":"B 方案","description":"详细 B"}]}}},
          {"interaction_id":"i-goal","session_id":"s1","agent_id":"main","kind":"approval",
           "request":{"tool_name":"CreateGoal","action":"启动目标",
             "tool_input_display":{"kind":"goal_start","objective":"完成迁移","completionCriterion":"测试全绿"}}},
          {"interaction_id":"i-edit","session_id":"s1","agent_id":"main","kind":"approval",
           "request":{"tool_name":"Edit","action":"修改",
             "tool_input_display":{"kind":"file_io","operation":"edit","path":"a.swift","before":"one\ntwo\nthree","after":"one\nTWO\nthree"}}},
          {"interaction_id":"i-write","session_id":"s1","agent_id":"main","kind":"approval",
           "request":{"tool_name":"Write","action":"写入",
             "tool_input_display":{"kind":"file_io","operation":"write","path":"b.swift","content":"hello world"}}},
          {"interaction_id":"q-sub","session_id":"s1","agent_id":"child-9","kind":"question",
           "request":{"questions":[
             {"id":"q_a","question":"多选哪些？","header":"多选","multi_select":true,"allow_other":true,
              "options":[{"id":"o1","label":"一","description":"第一项说明"},{"id":"o2","label":"二"}]},
             {"id":"q_b","question":"单选哪个？","multi_select":false,"allow_other":false,
              "options":[{"id":"x1","label":"X"},{"id":"x2","label":"Y"}]}
           ]}}
        ]}}
        """#
    }

    @Test("子代理审批带 scoped sessionID，Plan/goal_start 禁 scope，Write/Edit/diff/危险命令字段全填")
    func richPendingAndSubagentApprovalRouting() async throws {
        MockRemoteServer.json(richInteractionsJSON)
        let client = makeClient()
        let pending = try await client.pendingRequests(
            server: testKimiServer(), sessionID: "s1", directory: "/repo"
        )

        let byID = Dictionary(uniqueKeysWithValues: pending.permissions.map { ($0.id, $0) })
        let sub = try #require(byID["i-sub"])
        #expect(sub.sessionID == "s1::child-9")
        #expect(sub.supportsSessionScope)
        #expect(sub.commandCWD == "/work")
        #expect(sub.dangerWarnings.contains { $0.contains("sudo") })
        #expect(sub.approvalRisk == "high")
        #expect(sub.approvalReason == "危险命令")
        #expect(sub.expiresAt != nil)
        #expect(sub.sourceAgentID == "child-9")

        let plan = try #require(byID["i-plan"])
        #expect(!plan.supportsSessionScope)
        #expect(plan.planMarkdown == "# 计划正文")
        #expect(plan.planOptions?.map(\.label) == ["A 方案", "B 方案"])
        #expect(plan.planOptions?.first?.detail == "详细 A")

        let goal = try #require(byID["i-goal"])
        #expect(goal.isGoalStart)
        #expect(!goal.supportsSessionScope)
        #expect(goal.goalObjective == "完成迁移")
        #expect(goal.goalCriterion == "测试全绿")

        let edit = try #require(byID["i-edit"])
        #expect(edit.diff?.contains("-two") == true)
        #expect(edit.diff?.contains("+TWO") == true)
        #expect(edit.diff?.contains(" one") == true)

        #expect(byID["i-write"]?.writeContent == "hello world")

        let form = try #require(pending.forms.first { $0.id == "q-sub" })
        #expect(form.sessionID == "s1::child-9")
        #expect(form.metadata?["kind"] == "question")
        #expect(form.fields[0].type == .multiselect)
        #expect(form.fields[0].options?.first?.description == "第一项说明")

        // 用根 sessionID + 子代理 requestID 回复：URL 必须走根 sessionID，绝不带 ::
        MockRemoteServer.json(#"{"code":0,"data":{}}"#)
        try await client.replyPermission(
            server: testKimiServer(), sessionID: "s1", requestID: "i-sub",
            decision: .always, message: "执行吧"
        )
        var req = try #require(MockRemoteServer.lastRequest)
        #expect(req.url?.path == "/devices/dev-1/api/v1/sessions/s1/interactions/i-sub")
        var body = try #require(jsonBody(req))
        #expect(body["scope"] as? String == "session")
        #expect(body["feedback"] as? String == "执行吧")

        // 反向传 scoped sessionID 同样稳定
        try await client.replyPermission(
            server: testKimiServer(), sessionID: "s1::child-9", requestID: "i-sub",
            decision: .once, message: nil
        )
        req = try #require(MockRemoteServer.lastRequest)
        #expect(req.url?.path == "/devices/dev-1/api/v1/sessions/s1/interactions/i-sub")

        // Plan 即使传 .always 也绝不带 scope；cancelled 发 decision: "cancelled"
        try await client.replyPermissionFull(
            server: testKimiServer(), sessionID: "s1", requestID: "i-plan",
            decision: .always, message: nil, cancelled: false
        )
        body = try #require(jsonBody(MockRemoteServer.lastRequest))
        #expect(body["scope"] == nil)
        #expect(body["decision"] as? String == "approved")

        try await client.replyPermissionFull(
            server: testKimiServer(), sessionID: "s1", requestID: "i-sub",
            decision: .once, message: nil, cancelled: true
        )
        body = try #require(jsonBody(MockRemoteServer.lastRequest))
        #expect(body["decision"] as? String == "cancelled")
        #expect(body["scope"] == nil)

        // question：multi_with_other 用 other_text，空多选与未答题都发 skipped，绝不发空 option_ids
        try await client.replyForm(
            server: testKimiServer(), sessionID: "s1", formID: "q-sub",
            answer: ["q_a": .selection(["o1", "o2"], "自定义补充")]
        )
        req = try #require(MockRemoteServer.lastRequest)
        #expect(req.url?.path == "/devices/dev-1/api/v1/sessions/s1/interactions/q-sub")
        body = try #require(jsonBody(req))
        #expect(body["kind"] as? String == "question")
        #expect(body["dismissed"] == nil)
        let answers = try #require(body["answers"] as? [String: Any])
        let qa = try #require(answers["q_a"] as? [String: Any])
        #expect(qa["kind"] as? String == "multi_with_other")
        #expect(qa["option_ids"] as? [String] == ["o1", "o2"])
        #expect(qa["other_text"] as? String == "自定义补充")
        #expect(qa["text"] == nil)
        let qb = try #require(answers["q_b"] as? [String: Any])
        #expect(qb["kind"] as? String == "skipped")

        // 空多选 selection([], nil) 也是 skipped；单选 selection 单 id 是 single
        try await client.replyForm(
            server: testKimiServer(), sessionID: "s1", formID: "q-sub",
            answer: ["q_a": .selection([], nil), "q_b": .selection(["x1"], nil)]
        )
        body = try #require(jsonBody(MockRemoteServer.lastRequest))
        let answers2 = try #require(body["answers"] as? [String: Any])
        #expect((answers2["q_a"] as? [String: Any])?["kind"] as? String == "skipped")
        let qb2 = try #require(answers2["q_b"] as? [String: Any])
        #expect(qb2["kind"] as? String == "single")
        #expect(qb2["option_id"] as? String == "x1")

        try await client.cancelForm(server: testKimiServer(), sessionID: "s1", formID: "q-sub")
        body = try #require(jsonBody(MockRemoteServer.lastRequest))
        #expect(body["dismissed"] as? Bool == true)
        #expect(body["answers"] == nil)
    }

    @Test("isInteractionGone 只认指定错误码；40901/40931 不删审批卡")
    func interactionGoneAndStoreDoesNotDrop40931() async throws {
        #expect(!RemoteError("busy", statusCode: 409, code: 40901).isInteractionGone)
        #expect(!RemoteError("occupied", statusCode: 409, code: 40931).isInteractionGone)
        #expect(RemoteError("ended", statusCode: 200, code: 40902).isInteractionGone)
        #expect(RemoteError("notfound", statusCode: 404, code: 40404).isInteractionGone)
        #expect(RemoteError("gone", statusCode: 410, code: nil).isInteractionGone)
        #expect(RemoteError("conflict", statusCode: 409, code: nil).isInteractionGone)

        // 桥透传 40931 业务码且 statusCode 如实为 409 时 isInteractionGone 为 false
        MockRemoteServer.json(richInteractionsJSON)
        let client = makeClient()
        _ = try await client.pendingRequests(server: testKimiServer(), sessionID: "s1", directory: "/repo")
        MockRemoteServer.json(#"{"code":40931,"msg":"会话被占用","data":null}"#)
        do {
            try await client.replyPermission(
                server: testKimiServer(), sessionID: "s1", requestID: "i-sub",
                decision: .once, message: nil
            )
            Issue.record("40931 不应返回成功")
        } catch let error as RemoteError {
            #expect(error.code == 40931)
            #expect(error.statusCode == 409)
            #expect(!error.isInteractionGone)
        }

        // store 对 40931 保留卡片，对 40902 移除卡片
        for (code, shouldRemove) in [(40931, false), (40901, false), (40902, true)] {
            let api = FakeRemoteAPI()
            let card = RemotePermissionRequest(
                id: "p1", sessionID: "s1", action: "bash", resources: [], save: nil
            )
            api.infoHandler = { _, _ in RemoteServerInfo(version: "2.10.1", pid: nil, urls: nil) }
            api.sessionsHandler = { _ in [
                RemoteSession(id: "s1", projectID: "p", title: "A", directory: "/repo",
                              updatedAt: .init(), idleMilliseconds: nil, viewedMilliseconds: nil,
                              model: nil, parentID: nil)
            ] }
            api.sessionHandler = { _, id in
                RemoteSession(id: id, projectID: "p", title: id, directory: "/repo",
                              updatedAt: .init(), idleMilliseconds: nil, viewedMilliseconds: nil,
                              model: nil, parentID: nil)
            }
            api.eventsHandler = { _ in AsyncThrowingStream { _ in } }
            api.messagesHandler = { _, _, _ in RemoteMessagesPage(messages: []) }
            let stateBox = ReplyStateBox()
            api.pendingHandler = { _, _, _ in
                stateBox.consumed ? RemotePendingRequests() : RemotePendingRequests(permissions: [card])
            }
            api.replyPermissionHandler = { _, _, _, _, _ in
                if code == 40902 { stateBox.consumed = true }
                throw RemoteError("占用或冲突", statusCode: 409, code: code)
            }
            let store = RemoteMonitorStore(
                server: testKimiServer(), api: api, persistServer: { _ in }, sleep: { _ in }
            )
            await store.connect()
            await store.select("s1")
            #expect(store.pendingPermissions.count == 1)
            await store.replyPermission(store.pendingPermissions[0], decision: .once)
            #expect(store.pendingPermissions.isEmpty == shouldRemove)
        }
    }

    // MARK: - contextLimit 修复

    @Test("contextLimit 优先 maxTokens，修复 nil==nil 误配 models[0]，再非空匹配 modelID")
    func contextLimitPriorityAndNilSafety() async {
        let api = FakeRemoteAPI()
        api.infoHandler = { _, _ in RemoteServerInfo(version: "2.10.1", pid: nil, urls: nil) }
        let s1 = RemoteSession(
            id: "s1", projectID: "p", title: "A", directory: "/repo",
            updatedAt: .init(), idleMilliseconds: nil, viewedMilliseconds: nil,
            model: "m2", parentID: nil
        )
        api.sessionsHandler = { _ in [s1] }
        api.eventsHandler = { _ in AsyncThrowingStream { _ in } }
        api.messagesHandler = { _, _, _ in RemoteMessagesPage(messages: []) }
        api.modelsHandler = { _, _ in [
            RemoteModelInfo(providerID: "p", modelID: "m1", name: "M1", catalogID: nil, contextLimit: 100_000),
            RemoteModelInfo(providerID: "p", modelID: "m2", name: "M2", catalogID: nil, contextLimit: 256_000),
        ] }
        let store = RemoteMonitorStore(
            server: testKimiServer(), api: api, persistServer: { _ in }, sleep: { _ in }
        )
        await store.connect()
        await store.select("s1")

        // modelID 为 nil 时不得因 catalogID == nil 匹配到 models[0]；退回当前会话模型 m2 的上限 256k
        store.handle(.contextUsage(RemoteContextUsage(tokens: 10, modelProviderID: nil, modelID: nil, maxTokens: nil)))
        #expect(store.contextLimit == 256_000)

        // maxTokens 最优先
        store.handle(.contextUsage(RemoteContextUsage(tokens: 10, modelProviderID: nil, modelID: "m1", maxTokens: 512_000)))
        #expect(store.contextLimit == 512_000)

        // maxTokens 缺省时按非空 modelID 匹配
        store.handle(.contextUsage(RemoteContextUsage(tokens: 10, modelProviderID: nil, modelID: "m1", maxTokens: nil)))
        #expect(store.contextLimit == 100_000)
    }

    // MARK: - 快照合并、messageID 一致与长会话历史加载

    @Test("Kimi 快照不保留 trailing 幽灵，delta 与 snapshot 同 id 不重复；.turnsRemoved 按 sourceTurnID 删")
    func kimiSnapshotTailRemovalAndDeltaConsistency() async {
        let api = FakeRemoteAPI()
        api.infoHandler = { _, _ in RemoteServerInfo(version: "2.10.1", pid: nil, urls: nil) }
        let s1 = RemoteSession(
            id: "s1", projectID: "p", title: "A", directory: "/repo",
            updatedAt: .init(), idleMilliseconds: nil, viewedMilliseconds: nil,
            model: nil, parentID: nil
        )
        api.sessionsHandler = { _ in [s1] }
        api.eventsHandler = { _ in AsyncThrowingStream { _ in } }
        api.sessionHandler = { _, _ in s1 }
        api.pendingHandler = { _, _, _ in RemotePendingRequests() }
        api.inboxHandler = { _, _ in [] }
        api.messagesHandler = { _, _, _ in
            RemoteMessagesPage(messages: [
                RemoteMessage(id: "u1", role: .user, text: "第一问", sourceTurnID: "t1", ordinal: 1),
                RemoteMessage(id: "t1:step:0", role: .assistant, text: "第一答", sourceTurnID: "t1", ordinal: 1),
                RemoteMessage(id: "u2", role: .user, text: "第二问", sourceTurnID: "t2", ordinal: 2),
                RemoteMessage(id: "t2:step:0", role: .assistant, text: "半截", sourceTurnID: "t2", ordinal: 2),
            ])
        }
        let store = RemoteMonitorStore(
            server: testKimiServer(), api: api,
            cache: RemoteCache(root: FileManager.default.temporaryDirectory.appendingPathComponent("k8-merge-\(UUID().uuidString)")),
            persistServer: { _ in }, sleep: { _ in }
        )
        await store.connect()
        await store.select("s1")
        #expect(store.messages.count == 4)

        // 流式 delta 与 reducer 快照使用同一 messageID：累加后快照替换为权威文本，绝不出现两行或重复文本
        store.handle(.textDelta(sessionID: "s1", messageID: "t2:step:0", ordinal: 0, delta: "补充"))
        #expect(store.messages.last?.text == "半截补充")
        store.handle(.snapshot(sessionID: "s1", messages: [
            RemoteMessage(id: "u1", role: .user, text: "第一问", sourceTurnID: "t1", ordinal: 1),
            RemoteMessage(id: "t1:step:0", role: .assistant, text: "第一答", sourceTurnID: "t1", ordinal: 1),
            RemoteMessage(id: "u2", role: .user, text: "第二问", sourceTurnID: "t2", ordinal: 2),
            RemoteMessage(id: "t2:step:0", role: .assistant, text: "半截补充", sourceTurnID: "t2", ordinal: 2),
        ], hasMore: true))
        #expect(store.messages.filter { $0.id == "t2:step:0" }.count == 1)
        #expect(store.messages.last?.text == "半截补充")

        // 尾部消息从最新页删除后不复活（trailing 已去）
        store.handle(.snapshot(sessionID: "s1", messages: [
            RemoteMessage(id: "u1", role: .user, text: "第一问", sourceTurnID: "t1", ordinal: 1),
            RemoteMessage(id: "t1:step:0", role: .assistant, text: "第一答", sourceTurnID: "t1", ordinal: 1),
        ], hasMore: true))
        #expect(store.messages.map(\.id) == ["u1", "t1:step:0"])

        // turns.removed 精准按 sourceTurnID 删除
        store.handle(.turnsRemoved(sessionID: "s1", turnIDs: ["t1"]))
        #expect(store.messages.isEmpty)
    }

    @Test("10 轮以上长会话：WS 快照覆盖最新页后 earlierMessagesCursor 保留且仍能加载更早历史")
    func longSessionSnapshotKeepsCursorAndLoadsEarlier() async throws {
        func makeTurn(_ ordinal: Int) -> String {
            #"""
            {"turn_id":"t\#(ordinal)","ordinal":\#(ordinal),"kind":"agent","status":"ended","outcome":"completed",
             "items":[
              {"type":"user_message","item_id":"u\#(ordinal)","text":"问题\#(ordinal)","origin":{"kind":"user"},"placement":"opener"},
              {"type":"assistant_message","item_id":"a\#(ordinal)","step_index":0,"text":"回答\#(ordinal)","status":"ended"}
             ]}
            """#
        }

        MockRemoteServer.respond { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/api/v1/meta") {
                return (200, Data(#"{"code":0,"data":{"product":"kimi-code-cli","server_version":"2.10.1","kimi_agent_protocol_version":"1.0.0"}}"#.utf8))
            }
            if path.hasSuffix("/api/v1/models") {
                return (200, Data(#"{"code":0,"data":{"items":[]}}"#.utf8))
            }
            if path.hasSuffix("/api/v1/sessions") {
                return (200, Data(#"{"code":0,"data":{"items":[{"id":"s1","workspace_id":"w1","cwd":"/repo","title":"长会话","activity":"idle","updated_at":"2026-12-24T00:00:00Z"}],"has_more":false}}"#.utf8))
            }
            if path.hasSuffix("/interactions") {
                return (200, Data(#"{"code":0,"data":{"items":[]}}"#.utf8))
            }
            if path.hasSuffix("/prompts") {
                return (200, Data(#"{"code":0,"data":{"active":null,"queued":[]}}"#.utf8))
            }
            if path.hasSuffix("/agents/main/turns") {
                let before = self.queryValue(request, "before_ordinal").flatMap(Int.init)
                if before == nil {
                    let turns = (25...34).map(makeTurn).joined(separator: ",")
                    return (200, Data("{\"code\":0,\"data\":{\"turns\":[\(turns)],\"has_more\":true}}".utf8))
                }
                if before == 25 {
                    let turns = (15...24).map(makeTurn).joined(separator: ",")
                    return (200, Data("{\"code\":0,\"data\":{\"turns\":[\(turns)],\"has_more\":true}}".utf8))
                }
                let turns = (5...14).map(makeTurn).joined(separator: ",")
                return (200, Data("{\"code\":0,\"data\":{\"turns\":[\(turns)],\"has_more\":false}}".utf8))
            }
            return (404, Data())
        }

        let transport = FakeKimiTransport()
        let client = makeClient(transport: transport)
        let server = testKimiServer()
        let cacheRoot = FileManager.default.temporaryDirectory.appendingPathComponent("k8-long-\(UUID().uuidString)")
        let store = RemoteMonitorStore(
            server: server, api: client, cache: RemoteCache(root: cacheRoot),
            persistServer: { _ in }, sleep: { _ in }
        )
        defer {
            store.disconnect()
            _Concurrency.Task { await client.stopLive() }
        }

        await store.connect()
        #expect(store.phase == .connected)
        await store.select("s1")
        #expect(store.earlierMessagesCursor == "25")
        #expect(store.canLoadEarlierMessages)

        // 等 WS 打开并订阅 focus s1
        _ = await eventuallySync { transport.openCount >= 1 }
        try await Task.sleep(for: .milliseconds(40))

        // WS 推最新 10 轮 (30...39)，WS 帧 has_more=false（模拟服务端该页边界），但本地 minOrdinal=25 > 0 绝不能误发 hasMore=false 清游标
        let wsTurns = (30...39).map(makeTurn).joined(separator: ",")
        transport.push("{\"type\":\"turns\",\"session_id\":\"s1\",\"agent_id\":\"main\",\"has_more\":false,\"turns\":[\(wsTurns)]}")

        for _ in 0..<200 where !store.messages.contains(where: { $0.id == "u39" }) {
            try await Task.sleep(for: .milliseconds(15))
        }
        #expect(store.messages.contains { $0.id == "u39" })
        #expect(store.earlierMessagesCursor != nil)
        #expect(store.canLoadEarlierMessages)

        let beforeCount = store.messages.count
        await store.loadEarlierMessages()
        #expect(store.messages.count > beforeCount)
        #expect(store.messages.contains { $0.id == "u15" })
        #expect(store.earlierMessagesCursor == "15")
        // 不重复消息 id
        let ids = store.messages.map(\.id)
        #expect(Set(ids).count == ids.count)
    }

    // MARK: - 其它 KimiFeatureAPI 方法验证

    @Test("stopSessionWithResult 返回真实 cancelled Bool 并传 include_background")
    func stopSessionWithResultBool() async throws {
        var responses = [false, true]
        MockRemoteServer.respond { _ in
            let next = responses.isEmpty ? false : responses.removeFirst()
            return (200, Data("{\"code\":0,\"data\":{\"cancelled\":\(next)}}".utf8))
        }
        let client = makeClient()
        let r1 = try await client.stopSessionWithResult(
            server: testKimiServer(), sessionID: "s1", includeBackground: true
        )
        #expect(r1 == false)
        #expect(jsonBody(MockRemoteServer.lastRequest)?["include_background"] as? Bool == true)

        let r2 = try await client.stopSessionWithResult(
            server: testKimiServer(), sessionID: "s1", includeBackground: false
        )
        #expect(r2 == true)
        #expect(jsonBody(MockRemoteServer.lastRequest)?["include_background"] == nil)
    }

    @Test("设备删除/停用自动带 currentDeviceID=server.deviceID 保护当前电脑（零请求拒绝），其它设备放行")
    func deviceCurrentProtectionInBridge() async throws {
        let server = testKimiServer(deviceID: "dev-self")
        MockRemoteServer.respond { _ in
            (200, Data(#"{"code":0,"data":{"ok":true}}"#.utf8))
        }
        let client = makeClient(server: server)

        do {
            try await client.deleteDevice(server: server, id: " dev-self ")
            Issue.record("当前设备删除应被拦截")
        } catch let error as KimiError {
            #expect(error.message == "不能对当前正在连接的电脑执行此操作，否则会立即断开远程控制连接")
        }
        do {
            try await client.deactivateDevice(server: server, id: "dev-self")
            Issue.record("当前设备停用应被拦截")
        } catch let error as KimiError {
            #expect(error.message == "不能对当前正在连接的电脑执行此操作，否则会立即断开远程控制连接")
        }
        #expect(MockRemoteServer.requests.isEmpty)

        try await client.deleteDevice(server: server, id: "dev-other")
        let req = try #require(MockRemoteServer.lastRequest)
        #expect(req.httpMethod == "DELETE")
        #expect(req.url?.path.hasSuffix("/api/v1/remote-control/devices/dev-other") == true)
    }

    @Test("配额重置卡走显式 gates，kind:error 原样抛 message，URL 路径 /use 无冒号")
    func quotaResetCardBridge() async throws {
        MockRemoteServer.respond { request in
            let path = request.url?.path ?? ""
            #expect(path.contains("::") == false)
            if path.hasSuffix("/use") {
                return (200, Data(#"{"code":0,"data":{"kind":"error","message":"重置卡已使用","error_code":"used"}}"#.utf8))
            }
            return (200, Data(#"{"code":0,"data":{"kind":"ok","usable":true,"reason":"none"}}"#.utf8))
        }
        let client = makeClient()
        await client.setMeta(testKimiMeta(version: "2.11.0"))

        let eligibility = try await client.quotaEligibility(server: testKimiServer(), cardID: "card1")
        #expect(eligibility.usable)
        #expect(eligibility.reasonText == "可使用")
        #expect(queryValue(MockRemoteServer.lastRequest, "language") == "zh")

        do {
            _ = try await client.useQuotaCard(server: testKimiServer(), cardID: "card1")
            Issue.record("kind:error 应抛错")
        } catch let error as KimiError {
            #expect(error.message == "重置卡已使用")
            #expect(error.localizedDescription == "重置卡已使用")
        }
        let useReq = try #require(MockRemoteServer.lastRequest)
        #expect(useReq.httpMethod == "POST")
        #expect(useReq.url?.path.hasSuffix("/api/v1/oauth/quota-reset-cards/card1/use") == true)
    }

    @Test("undo/compact/createGoal 两步/fileHistory/contextItems 去重转发正确")
    func featureForwardingContracts() async throws {
        MockRemoteServer.respond { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix(":undo") {
                return (200, Data(#"{"code":0,"data":{"removed_turn_ids":["t3","t4"]}}"#.utf8))
            }
            if path.hasSuffix(":compact") {
                return (200, Data(#"{"code":0,"data":{"accepted_as":"queue","prompt_id":"cp-1"}}"#.utf8))
            }
            if path.hasSuffix("/profile") {
                return (200, Data(#"{"code":0,"data":{"agent":{"status":"running"}}}"#.utf8))
            }
            if path.contains("/prompts/") {
                return (200, Data(#"{"code":0,"data":{"prompt_id":"p-g","accepted_as":"turn"}}"#.utf8))
            }
            if path.hasSuffix("/file-history/content") {
                return (200, Data(#"{"code":0,"data":{"content":null}}"#.utf8))
            }
            if path.hasSuffix("/context/items") {
                return (200, Data(#"{"code":0,"data":{"items":[{"id":"i1","role":"user","preview":"p","tokens":10}],"tools":[{"id":"i1","role":"tool","preview":"t","tokens":10}],"total":1,"has_more":false}}"#.utf8))
            }
            return (200, Data(#"{"code":0,"data":{}}"#.utf8))
        }
        let client = makeClient()
        await client.setMeta(testKimiMeta(version: "2.10.1"))
        let server = testKimiServer()

        let removed = try await client.undoTurn(server: server, sessionID: "s1", turnID: "t3")
        #expect(removed == ["t3", "t4"])
        #expect(jsonBody(MockRemoteServer.lastRequest)?["turn_id"] as? String == "t3")

        let compact = try await client.compactSession(server: server, sessionID: "s1", instruction: "留重点")
        #expect(compact.acceptedAs == "queue")
        #expect(compact.promptID == "cp-1")
        #expect(jsonBody(MockRemoteServer.lastRequest)?["instruction"] as? String == "留重点")

        let countBeforeGoal = MockRemoteServer.requests.count
        try await client.createGoal(
            server: server, sessionID: "s1", objective: "发布 1.0", initialPromptText: "先跑构建"
        )
        let goalRequests = Array(MockRemoteServer.requests.dropFirst(countBeforeGoal))
        let paths = goalRequests.map { "\($0.httpMethod ?? "") \($0.url?.path ?? "")" }
        #expect(goalRequests.count == 2, "Goal 创建应为 profile + prompt 两步，实际 \(paths)")
        #expect(paths.first?.contains("POST /devices/dev-1/api/v1/sessions/s1/profile") == true)
        #expect(paths.last?.contains("PUT /devices/dev-1/api/v1/sessions/s1/prompts/") == true)
        let promptBody = jsonBody(goalRequests.last)
        let promptContent = promptBody?["content"] as? [[String: Any]]
        #expect(promptContent?.first?["text"] as? String == "先跑构建")
        let goalProfileBody = try #require(goalRequests.compactMap { jsonBody($0) }.first {
            ($0["agent_config"] as? [String: Any])?["goal_objective"] != nil
        })
        let goalConfig = try #require(goalProfileBody["agent_config"] as? [String: Any])
        #expect(goalConfig["goal_objective"] as? String == "发布 1.0")
        #expect(goalConfig["plan_mode"] as? Bool == false)
        #expect(goalConfig["tower_mode"] as? Bool == false)

        let hist = try await client.fileHistoryTextContent(
            server: server, sessionID: "s1", turnNumber: 5, path: "a.swift", phase: "end"
        )
        #expect(hist.isUnavailable)
        #expect(hist.fileExists == false)
        #expect(hist.text == nil)

        let page = try await client.contextItemsPage(
            server: server, sessionID: "s1", agentID: nil, roles: nil, offset: 0, limit: 50
        )
        #expect(page.items.count == 1, "items 与 tools 重叠 id 必须去重")
        #expect(page.total == 1)
    }

    // MARK: - K8 审查修复

    @Test("sessionUpserted 保留 existing 的 model/modelVariant/agent/cost/viewed/parentID")
    func sessionUpsertedPreservesExistingFields() async {
        let api = FakeRemoteAPI()
        api.infoHandler = { _, _ in RemoteServerInfo(version: "2.10.1", pid: nil, urls: nil) }
        var existing = RemoteSession(
            id: "s1", projectID: "p", title: "A", directory: "/repo",
            updatedAt: Date(timeIntervalSince1970: 1), idleMilliseconds: nil,
            viewedMilliseconds: 100, model: "m2", parentID: "p-root"
        )
        existing.modelVariant = "high"
        existing.agent = "explore"
        existing.cost = 1.5
        api.sessionsHandler = { _ in [existing] }
        api.sessionHandler = { _, _ in existing }
        api.eventsHandler = { _ in AsyncThrowingStream { _ in } }
        api.messagesHandler = { _, _, _ in RemoteMessagesPage(messages: []) }
        let cache = RemoteCache(
            root: FileManager.default.temporaryDirectory.appendingPathComponent("k8-upsert-\(UUID().uuidString)")
        )
        let store = RemoteMonitorStore(
            server: testKimiServer(), api: api, cache: cache,
            persistServer: { _ in }, sleep: { _ in }
        )
        await store.connect()
        await store.select("s1")

        store.handle(.agentState(sessionID: "s1", model: "m3", thinking: "low", permissionMode: nil))
        #expect(store.selectedSession?.model == "m3")
        let incoming = RemoteSession(
            id: "s1", projectID: "p", title: "新标题", directory: "/repo",
            updatedAt: Date(timeIntervalSince1970: 2), idleMilliseconds: nil,
            viewedMilliseconds: nil, model: nil, parentID: nil, activity: "turn"
        )
        store.handle(.sessionUpserted(incoming))
        let merged = store.sessions.first { $0.id == "s1" }
        #expect(merged?.title == "新标题")
        #expect(merged?.activity == "turn")
        #expect(merged?.model == "m3")
        #expect(merged?.modelVariant == "high")
        #expect(merged?.agent == "explore")
        #expect(merged?.cost == 1.5)
        #expect(merged?.viewedMilliseconds == 100)
        #expect(merged?.parentID == "p-root")
        #expect(store.selectedSession?.model == "m3")
    }

    @Test("Kimi 缓存恢复保留 ordinal/sourceTurnID，select 合并最新页不丢更早历史")
    func cacheRestoreKeepsEarlierKimiHistory() async {
        let cache = RemoteCache(
            root: FileManager.default.temporaryDirectory.appendingPathComponent("k8-cache-hist-\(UUID().uuidString)")
        )
        cache.saveMessages([
            RemoteMessage(id: "u0", role: .user, text: "旧问", sourceTurnID: "t0", ordinal: 0),
            RemoteMessage(
                id: "a0", role: .assistant, text: "旧答",
                completedMilliseconds: 1, sourceTurnID: "t0", ordinal: 0
            ),
        ], sessionID: "s1")
        let api = FakeRemoteAPI()
        api.infoHandler = { _, _ in RemoteServerInfo(version: "2.10.1", pid: nil, urls: nil) }
        let s1 = RemoteSession(
            id: "s1", projectID: "p", title: "A", directory: "/repo",
            updatedAt: .init(), idleMilliseconds: nil, viewedMilliseconds: nil,
            model: nil, parentID: nil
        )
        api.sessionsHandler = { _ in [s1] }
        api.sessionHandler = { _, _ in s1 }
        api.eventsHandler = { _ in AsyncThrowingStream { _ in } }
        api.messagesHandler = { _, _, _ in
            RemoteMessagesPage(messages: [
                RemoteMessage(id: "u1", role: .user, text: "新问", sourceTurnID: "t1", ordinal: 1),
                RemoteMessage(
                    id: "a1", role: .assistant, text: "新答",
                    completedMilliseconds: 2, sourceTurnID: "t1", ordinal: 1
                ),
            ])
        }
        let store = RemoteMonitorStore(
            server: testKimiServer(), api: api, cache: cache,
            persistServer: { _ in }, sleep: { _ in }
        )
        await store.connect()
        await store.select("s1")
        #expect(store.messages.map(\.id) == ["u0", "a0", "u1", "a1"])
        #expect(store.messages.first?.ordinal == 0)
        #expect(store.messages.first?.sourceTurnID == "t0")
    }

    @Test("outbox 对账通过轻量 queuePromptIDs 识别 active prompt，不翻历史 turns 不重发")
    func outboxActivePromptReconciledViaQueueInfo() async throws {
        var promptWrites = 0
        var queueReads = 0
        var turnReads = 0
        MockRemoteServer.respond { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/api/v1/meta") {
                return (200, Data(#"{"code":0,"data":{"product":"kimi-code-cli","server_version":"2.10.1","kimi_agent_protocol_version":"1.0.0"}}"#.utf8))
            }
            if path.hasSuffix("/api/v1/models") {
                return (200, Data(#"{"code":0,"data":{"items":[]}}"#.utf8))
            }
            if path.hasSuffix("/api/v1/sessions"), request.httpMethod == "GET" {
                return (200, Data(#"{"code":0,"data":{"items":[{"id":"s1","workspace_id":"w1","cwd":"/repo","title":"S","activity":"idle","updated_at":"2026-12-24T00:00:00Z"}],"has_more":false}}"#.utf8))
            }
            if path.hasSuffix("/prompts"), request.httpMethod == "GET" {
                queueReads += 1
                return (200, Data(#"{"code":0,"data":{"active":{"prompt_id":"msg_active","status":"running"},"queued":[]}}"#.utf8))
            }
            if path.hasSuffix("/prompts/msg_active"), request.httpMethod == "PUT" {
                promptWrites += 1
                return (200, Data(#"{"code":0,"data":{"prompt_id":"msg_active","status":"running"}}"#.utf8))
            }
            if path.hasSuffix("/agents/main/turns") {
                turnReads += 1
                return (200, Data(#"{"code":0,"data":{"turns":[],"has_more":false}}"#.utf8))
            }
            return (404, Data())
        }
        let auth = KimiAuthStore(
            http: TestKimiAuthHTTP(),
            credentials: TestKimiCredentialStore(testKimiCredential()),
            deviceID: "test-device"
        )
        let transport = FakeKimiTransport()
        let client = KimiBridgeClient(
            server: testKimiServer(), auth: auth, session: MockRemoteServer.session(),
            transport: transport,
            liveConfiguration: KimiLiveConfiguration(
                responseTimeout: 0.5, reconnectBaseDelay: 0.1, reconnectJitterMax: 0
            )
        )
        let cache = RemoteCache(
            root: FileManager.default.temporaryDirectory.appendingPathComponent("k8-outbox-active-\(UUID().uuidString)")
        )
        var item = RemoteOutboxItem(
            id: "msg_active", sessionID: "s1", text: "在途", delivery: nil,
            directory: "/repo", submissionMode: .put, contentData: Data("[]".utf8)
        )
        item.attemptedSubmission = true
        cache.saveOutbox([item])
        let store = RemoteMonitorStore(
            server: testKimiServer(), api: client, cache: cache,
            defaults: UserDefaults(suiteName: "feral.k8.outbox.\(UUID().uuidString)") ?? .standard,
            persistServer: { _ in }, sleep: { _ in }
        )
        defer {
            store.disconnect()
            _Concurrency.Task { await client.stopLive() }
        }
        await store.connect()
        #expect(store.outbox.isEmpty)
        #expect(queueReads >= 1)
        #expect(promptWrites == 0)
        #expect(turnReads == 0)
    }

    @Test("取消错误归一：KimiAuthError.cancelled/URLError.cancelled 均映射 CancellationError")
    func cancellationMappingNormalized() async {
        let client = makeClient()
        #expect(client.mapError(KimiAuthError.cancelled) is CancellationError)
        #expect(client.mapError(CancellationError()) is CancellationError)
        #expect(client.mapError(URLError(.cancelled)) is CancellationError)
        do {
            _ = try await client.bridgeCall { throw KimiAuthError.cancelled }
            Issue.record("KimiAuthError.cancelled 应抛 CancellationError")
        } catch {
            #expect(error is CancellationError)
        }
    }

    @Test("thinking=on 映射模型默认档位：updateProfile（model nil 用会话模型）与 createSessionInWorkspace 都不发 on")
    func thinkingOnMapsDefaultSegment() async throws {
        MockRemoteServer.respond { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/api/v1/models") {
                return (200, Data(#"{"code":0,"data":{"items":[{"provider":"kimi-code","model":"k2","support_efforts":["low","high"],"default_effort":"high","capabilities":["thinking"]}]}}"#.utf8))
            }
            if path.hasSuffix("/api/v1/workspaces") {
                return (200, Data(#"{"code":0,"data":{"items":[]}}"#.utf8))
            }
            if path.hasSuffix("/api/v1/sessions"), request.httpMethod == "GET" {
                return (200, Data(#"{"code":0,"data":{"items":[{"id":"s1","workspace_id":"w1","cwd":"/repo","title":"S","metadata":{"model":"k2"}}],"has_more":false}}"#.utf8))
            }
            if path.hasSuffix("/profile") {
                return (200, Data(#"{"code":0,"data":{"agent":{"profile_revision":1}}}"#.utf8))
            }
            if path.hasSuffix("/api/v1/sessions"), request.httpMethod == "POST" {
                return (200, Data(#"{"code":0,"data":{"id":"s-new","cwd":"/repo","title":"新"}}"#.utf8))
            }
            return (404, Data())
        }
        let client = makeClient()
        let server = testKimiServer()
        _ = try await client.sessions(server: server)
        _ = try await client.updateProfile(
            server: server, sessionID: "s1", model: nil, thinking: "on",
            permissionMode: nil, planMode: nil, swarmMode: nil
        )
        var req = try #require(MockRemoteServer.lastRequest)
        #expect(req.url?.path.hasSuffix("/profile") == true)
        var body = try #require(jsonBody(req))
        var cfg = try #require(body["agent_config"] as? [String: Any])
        #expect(cfg["thinking"] as? String == "high")
        #expect(cfg["thinking"] as? String != "on")
        #expect(cfg["model"] == nil)

        _ = try await client.createSessionInWorkspace(
            server: server, workspaceID: nil, directory: "/repo", title: nil,
            model: "k2", thinking: "on", planMode: nil, swarmMode: nil, worktree: nil
        )
        req = try #require(MockRemoteServer.lastRequest)
        #expect(req.url?.path.hasSuffix("/api/v1/sessions") == true)
        body = try #require(jsonBody(req))
        cfg = try #require(body["agent_config"] as? [String: Any])
        #expect(cfg["thinking"] as? String == "high")
    }
}

private final class ReplyStateBox: @unchecked Sendable {
    var consumed = false
}

@Suite("K8 补充边界契约", .serialized)
struct KimiBridgeExtraContractsTests {
    @Test("共享模型新增 Optional 字段对旧 JSON decodeIfPresent 兼容，applyingKimiGates 正确")
    func legacyCodableAndCapabilities() throws {
        let oldInfo = Data(#"{"version":"2.9.0","product":"kimi-code-cli","kapVersion":"1.0.0"}"#.utf8)
        let info = try JSONDecoder().decode(RemoteServerInfo.self, from: oldInfo)
        #expect(info.version == "2.9.0")
        #expect(info.experimentalFlags == nil)
        #expect(info.homeDir == nil)
        #expect(info.kimiGates.serverVersion != nil)

        let infoWithFlags = Data(#"{"version":"2.10.1","experimentalFlags":{"prompt_prediction":true},"homeDir":"/Users/x/.kimi"}"#.utf8)
        let decodedFlags = try JSONDecoder().decode(RemoteServerInfo.self, from: infoWithFlags)
        #expect(decodedFlags.experimentalFlags?["prompt_prediction"] == true)
        #expect(decodedFlags.kimiGates.canPredictPrompt)

        let oldSession = Data(#"{"id":"s1","projectID":"p","title":"T","directory":"/d","updatedAt":0}"#.utf8)
        let s0 = try JSONDecoder().decode(RemoteSession.self, from: oldSession)
        #expect(s0.activity == nil)
        #expect(s0.isBackgroundBusy == false)
        var bg = s0
        bg.activity = "background"
        #expect(bg.isBackgroundBusy)
        let roundTrip = try JSONDecoder().decode(RemoteSession.self, from: JSONEncoder().encode(bg))
        #expect(roundTrip == bg)

        let oldModel = Data(#"{"providerID":"kimi-code","modelID":"k3","name":"K3"}"#.utf8)
        let m0 = try JSONDecoder().decode(RemoteModelInfo.self, from: oldModel)
        #expect(m0.explicitID == nil)
        #expect(m0.id == "kimi-code/k3")

        #expect(RemoteCapabilities.openCode.localUnread == false)
        #expect(RemoteCapabilities.kimiCode.localUnread == true)
        #expect(RemoteCapabilities.kimiCode.applyingKimiGates(nil).mcpToggle == false)
        let gates = KimiKit.KimiGates(capabilities: nil, serverVersion: "2.10.1")
        let applied = RemoteCapabilities.kimiCode.applyingKimiGates(gates)
        #expect(applied.mcpToggle == true)
        #expect(applied.localUnread)
        #expect(!applied.agentSwitching)

        #expect(RemotePromptReceipt(promptID: "p", userMessageID: nil, status: .running).wasAborted == false)
        let re = RemoteError("x", detailsJSON: "{}", errorDataJSON: #"{"reason":"empty"}"#)
        #expect(re.detailsJSON == "{}" && re.errorDataJSON == #"{"reason":"empty"}"#)
    }

    private func makeClient(transport: FakeKimiTransport = FakeKimiTransport()) -> KimiClient {
        let auth = KimiAuthStore(
            http: TestKimiAuthHTTP(),
            credentials: TestKimiCredentialStore(testKimiCredential()),
            deviceID: "test-device"
        )
        return KimiClient(
            server: testKimiServer(), auth: auth, session: MockRemoteServer.session(),
            transport: transport,
            liveConfiguration: KimiLiveConfiguration(
                responseTimeout: 0.5, reconnectBaseDelay: 0.1, reconnectJitterMax: 0
            )
        )
    }

    @Test("scoped session(server:id:) 返回原 scopedKey、parentID=rootID、cwd 优先与缓存短标题")
    func scopedSessionContract() async throws {
        MockRemoteServer.respond { request in
            #expect(request.url?.path == "/devices/dev-1/api/v1/sessions/s1")
            return (200, Data(#"{"code":0,"data":{"id":"s1","workspace_id":"w1","workspace_root":"/repo","cwd":"/repo/sub","title":"根会话","activity":"turn","updated_at":"2026-12-24T00:00:00Z"}}"#.utf8))
        }
        let transport = FakeKimiTransport()
        let client = makeClient(transport: transport)
        defer { _Concurrency.Task { await client.stopLive() } }

        let scoped = try await client.session(server: testKimiServer(), id: "s1::sub-pay")
        #expect(scoped.id == "s1::sub-pay")
        #expect(scoped.parentID == "s1")
        #expect(scoped.directory == "/repo/sub")
        #expect(scoped.title.contains("子代理"))
        #expect(MockRemoteServer.lastRequest?.url?.path == "/devices/dev-1/api/v1/sessions/s1")

        let root = try await client.session(server: testKimiServer(), id: "s1")
        #expect(root.id == "s1")
        #expect(root.parentID == nil)
        #expect(root.directory == "/repo/sub")

        // 推送主工具发现子代理短标题后，scoped session 标题取缓存短标题
        let recorder = RemoteEventRecorder()
        let consumer = consumeRemoteEvents(client.events(server: testKimiServer()), into: recorder)
        defer { consumer.cancel() }
        await client.focusSession("s1")
        for _ in 0..<100 where transport.openCount < 1 {
            try await Task.sleep(for: .milliseconds(10))
        }
        transport.push(#"""
        {"type":"item.updated","session_id":"s1","agent_id":"main","turn_id":"t1","item_id":"tc-title",
         "set":{"description":"占位"}}
        """#)
        transport.push(#"""
        {"type":"item.started","session_id":"s1","agent_id":"main","turn_id":"t1",
         "item":{"type":"tool_call","item_id":"tc-title","step_index":0,"name":"Agent","status":"running",
           "input":{"description":"调研支付模块","prompt":"完整长 prompt"},
           "agent_refs":[{"agent_id":"sub-pay","role":"child"}]}}
        """#)
        _ = await eventuallySync(timeoutMs: 2_000) {
            transport.sent.contains { $0.contains("sub-pay") && $0.contains("subscribe") }
        }
        let titled = try await client.session(server: testKimiServer(), id: "s1::sub-pay")
        #expect(titled.title == "调研支付模块")
    }

    @Test("停止子代理所属任务使用真实 ownerAgentId 而非 main")
    func stopTaskUsesRealOwnerAgent() async throws {
        let transport = FakeKimiTransport()
        let client = makeClient(transport: transport)
        let recorder = RemoteEventRecorder()
        let consumer = consumeRemoteEvents(client.events(server: testKimiServer()), into: recorder)
        defer {
            consumer.cancel()
            _Concurrency.Task { await client.stopLive() }
        }
        await client.focusSession("s1")
        for _ in 0..<100 where transport.openCount < 1 {
            try await Task.sleep(for: .milliseconds(10))
        }
        try await Task.sleep(for: .milliseconds(30))

        transport.push(#"{"type":"task","session_id":"s1","agent_id":"child-5","task_id":"subsh-1","kind":"shell","status":"running","command":"npm test"}"#)
        try await Task.sleep(for: .milliseconds(50))

        let stop = Task {
            try await client.stopShell(server: testKimiServer(), directory: "/repo", shellID: "subsh-1")
        }
        var frame: String?
        for _ in 0..<200 where frame == nil {
            frame = transport.sent.last { $0.contains(#""type":"task.stop""#) }
            if frame == nil { try await Task.sleep(for: .milliseconds(10)) }
        }
        let raw = try #require(frame)
        let obj = try #require(JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any])
        #expect(obj["agent_id"] as? String == "child-5")
        #expect(obj["session_id"] as? String == "s1")
        let rid = try #require(obj["request_id"] as? String)
        transport.push(#"{"type":"response","request_id":"\#(rid)","code":0}"#)
        try await stop.value
    }

    @Test("订阅 40401 拒绝映射 .sessionDeleted 且外层流不断；全局 session deleted 同步删除")
    func subscription40401AndGlobalDelete() async throws {
        let harness = BridgeLiveHarness()
        defer { _Concurrency.Task { await harness.stop() } }
        #expect(await harness.start(focus: "s1"))

        var mainRID: String?
        for _ in 0..<100 where mainRID == nil {
            mainRID = harness.transport.sent.compactMap { text -> String? in
                guard let data = text.data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      obj["type"] as? String == "subscribe",
                      let ids = obj["agent_ids"] as? [String], ids.contains("main")
                else { return nil }
                return obj["request_id"] as? String
            }.last
            if mainRID == nil { try await Task.sleep(for: .milliseconds(10)) }
        }
        let rid = try #require(mainRID)
        harness.push(#"{"type":"response","request_id":"\#(rid)","code":40401,"msg":"session gone"}"#)

        let gotDeleted = await harness.waitFor {
            harness.recorder.events.contains(.sessionDeleted(sessionID: "s1"))
        }
        #expect(gotDeleted)
        #expect(!harness.recorder.finished)

        harness.push(#"{"type":"session","change":"deleted","session":{"id":"s2","title":"X"}}"#)
        let gotGlobalDeleted = await harness.waitFor {
            harness.recorder.events.contains(.sessionDeleted(sessionID: "s2"))
        }
        #expect(gotGlobalDeleted)
    }

    @MainActor
    @Test("store.kimiLiveStatusSnapshot 通过 kimiFeature 桥读取实时快照")
    func storeKimiLiveStatusSnapshotBridged() async {
        let client = makeClient()
        let store = RemoteMonitorStore(
            server: testKimiServer(), api: client, persistServer: { _ in }, sleep: { _ in }
        )
        let snap = await store.kimiLiveStatusSnapshot()
        #expect(snap != nil)
        #expect(snap?.openRequested == false)
    }
}

