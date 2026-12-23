import Foundation
import Testing
@testable import KimiKit

@Suite("K4 REST Prompts / Queue / Actions / Context")
struct KimiRESTClientPromptsTests {
    private func makeClient(
        version: String? = "2.11.0",
        capabilities: KimiCapabilities? = nil,
        flags: [String: Bool]? = nil,
        endpoint: KimiServerEndpoint = FakeKimiHTTP.directEndpoint,
        transport: FakeKimiHTTPTransport
    ) -> KimiRESTClient {
        let http = KimiHTTPClient(endpoint: endpoint, transport: transport, authTokenProvider: { "tok" })
        return KimiRESTClient(
            http: http,
            initialMeta: FakeKimiHTTP.meta(version: version, capabilities: capabilities, flags: flags)
        )
    }

    @Test("prompt：<2.10.1 直接 POST（steer 走 /steer），不走 PUT；图片 file_id 编成 image 块")
    func promptLegacyPostRouting() async throws {
        let transport = FakeKimiHTTPTransport()
        await transport.setHandler { req in
            if req.method == "PUT" {
                return FakeKimiHTTP.routeNotFound(method: "PUT", route: req.url.path)
            }
            let body = try #require(req.bodyDict)
            #expect(["p-legacy", "p-img"].contains(body["prompt_id"] as? String ?? ""))
            #expect(body["delivery"] == nil)
            let content = try #require(body["content"] as? [[String: Any]])
            if body["prompt_id"] as? String == "p-img" {
                let imageBlocks = content.filter { $0["type"] as? String == "image" }
                #expect(imageBlocks.count == 1)
                let firstImage = imageBlocks.first
                #expect((firstImage?["source"] as? [String: Any])?["file_id"] as? String == "img-1")
            }
            return FakeKimiHTTP.ok([
                "prompt_id": "p-legacy",
                "user_message_id": "u1",
                "status": "running",
                "content": [["type": "text", "text": "hi"]],
                "created_at": "2026-12-24T00:00:00Z",
            ])
        }
        let client = makeClient(version: "2.10.0", transport: transport)
        let r1 = try await client.prompt(KimiPromptSubmission(
            sessionID: "s1",
            promptID: "p-legacy",
            text: "hi",
            delivery: "steer"
        ))
        #expect(r1.promptID == "p-legacy")
        #expect(r1.isQueued == false)
        #expect(await transport.lastRequest()?.method == "POST")
        #expect(await transport.lastRequest()?.url.path == "/api/v1/sessions/s1/steer")

        _ = try await client.prompt(KimiPromptSubmission(
            sessionID: "s1",
            promptID: "p-legacy",
            text: "普通",
            delivery: "queue"
        ))
        #expect(await transport.lastRequest()?.url.path == "/api/v1/sessions/s1/prompts")

        // 显式 .post 在 2.11 也走 POST；image file_id 编成 image 块
        _ = try await client.prompt(KimiPromptSubmission(
            sessionID: "s1",
            promptID: "p-img",
            text: "带图",
            images: [KimiPromptImage(fileID: "img-1", mime: "image/png", name: "a.png")],
            delivery: "steer",
            submissionMode: .post
        ))
        #expect(await transport.lastRequest()?.url.path == "/api/v1/sessions/s1/steer")

        // files 中 mime=image/* 的 file_id 附件同样编成 type:"image" 块（K3 修复点经 HTTP 层验证）
        _ = try await client.prompt(KimiPromptSubmission(
            sessionID: "s1",
            promptID: "p-img",
            text: "图附件",
            files: [KimiPromptFile(fileID: "img-1", name: "a.png", mime: "image/png", byteCount: 99)],
            submissionMode: .post
        ))
    }

    @Test("prompt：PUT 路径、body 无 prompt_id、skills/agent_id/disabled_tools、2.11 ack 解码")
    func promptPutBodyAndReceipt() async throws {
        let transport = FakeKimiHTTPTransport()
        await transport.setHandler { req in
            #expect(req.method == "PUT")
            #expect(req.url.path == "/api/v1/sessions/s1/prompts/p_put_1")
            #expect(req.percentEncodedPathOnly.contains(":") == false)
            let body = try #require(req.bodyDict)
            #expect(body["prompt_id"] == nil)
            #expect(body["delivery"] as? String == "steer")
            #expect(body["agent_id"] as? String == "agent-1")
            #expect(body["disabled_tools"] as? [String] == ["Bash"])
            let skills = try #require(body["skills"] as? [[String: Any]])
            #expect(skills.first?["name"] as? String == "review")
            #expect(skills.first?["args"] as? String == "src")
            let content = try #require(body["content"] as? [[String: Any]])
            #expect(content.contains { ($0["text"] as? String) == "审查这段" })
            return FakeKimiHTTP.ok([
                "prompt_id": "p_put_1",
                "submitted": true,
                "accepted_as": "steer",
            ])
        }
        let client = makeClient(version: "2.11.0", transport: transport)
        let receipt = try await client.prompt(KimiPromptSubmission(
            sessionID: "s1",
            promptID: "p_put_1",
            text: "审查这段",
            skills: [KimiSkillRef(name: "review", args: "src")],
            delivery: "steer",
            agentID: "s1::agent-1",
            submissionMode: .put,
            disabledTools: ["Bash"]
        ))
        #expect(receipt.promptID == "p_put_1")
        #expect(receipt.submitted == true)
        #expect(receipt.acceptedAs == "steer")
        #expect(receipt.wasAborted == false)
    }

    @Test("prompt：2.11 submitted=false/aborted=true 按已撤回解码，不标 running")
    func promptAckAborted() async throws {
        let transport = FakeKimiHTTPTransport()
        await transport.setHandler { _ in
            FakeKimiHTTP.ok([
                "prompt_id": "p-abort",
                "submitted": false,
                "aborted": true,
            ])
        }
        let client = makeClient(version: "2.11.0", transport: transport)
        let r = try await client.prompt(KimiPromptSubmission(
            sessionID: "s1", promptID: "p-abort", text: "hi", submissionMode: .put
        ))
        #expect(r.wasAborted)
    }

    @Test("PUT 首次 endpointUnavailable 才降级 POST 一次，之后自动请求直接 POST")
    func putFallbackOnlyOnEndpointUnavailable() async throws {
        let transport = FakeKimiHTTPTransport()
        await transport.setHandler { req in
            if req.method == "PUT" {
                return FakeKimiHTTP.routeNotFound(method: "PUT", route: req.url.path)
            }
            let body = try #require(req.bodyDict)
            let pid = body["prompt_id"] as? String
            #expect(pid == "p-fb" || pid == "p-fb2")
            return FakeKimiHTTP.ok([
                "prompt_id": "p-fb",
                "user_message_id": "u1",
                "status": "running",
                "content": body["content"] as Any? ?? [],
                "created_at": "2026-12-24T00:00:00Z",
            ])
        }
        let http = KimiHTTPClient(endpoint: FakeKimiHTTP.directEndpoint, transport: transport)
        let client = KimiRESTClient(http: http, initialMeta: FakeKimiHTTP.meta(version: "2.11.0"))

        let r1 = try await client.prompt(KimiPromptSubmission(
            sessionID: "s1", promptID: "p-fb", text: "第一次"
        ))
        #expect(r1.promptID == "p-fb")
        var reqs = await transport.requests()
        #expect(reqs.count == 2)
        #expect(reqs[0].method == "PUT")
        #expect(reqs[0].url.path == "/api/v1/sessions/s1/prompts/p-fb")
        #expect(reqs[1].method == "POST")
        #expect(reqs[1].url.path == "/api/v1/sessions/s1/prompts")
        #expect(reqs[1].bodyDict?["prompt_id"] as? String == "p-fb")
        #expect(await http.isRouteUnavailable("PUT /api/v1/sessions/s1/prompts/p-fb"))

        // 第二次自动请求不再尝试 PUT，直接 POST
        _ = try await client.prompt(KimiPromptSubmission(
            sessionID: "s1", promptID: "p-fb2", text: "第二次"
        ))
        reqs = await transport.requests()
        #expect(reqs.count == 3)
        #expect(reqs[2].method == "POST")
    }

    @Test("PUT 超时不降级 POST；allowRouteFallback=false 遇 404 也不重发 POST")
    func putTimeoutNoFallback() async throws {
        let timeoutTransport = FakeKimiHTTPTransport()
        await timeoutTransport.setHandler { _ in
            throw URLError(.timedOut)
        }
        let timeoutClient = makeClient(version: "2.11.0", transport: timeoutTransport)
        let err = await captureK4Error {
            try await timeoutClient.prompt(KimiPromptSubmission(
                sessionID: "s1", promptID: "p-timeout", text: "hi", submissionMode: .put
            ))
        }
        #expect(err is KimiError)
        #expect((err as? KimiError)?.kind != .endpointUnavailable)
        #expect(await timeoutTransport.requests().count == 1)

        let fbFalseTransport = FakeKimiHTTPTransport()
        await fbFalseTransport.setHandler { _ in
            FakeKimiHTTP.routeNotFound(method: "PUT")
        }
        let fbFalseClient = makeClient(version: "2.11.0", transport: fbFalseTransport)
        let fbErr = await captureK4Error {
            try await fbFalseClient.prompt(KimiPromptSubmission(
                sessionID: "s1",
                promptID: "p-no-fb",
                text: "hi",
                submissionMode: .put,
                allowRouteFallback: false
            ))
        }
        #expect((fbErr as? KimiError)?.kind == .endpointUnavailable)
        #expect(await fbFalseTransport.requests().count == 1)
    }

    @Test("PUT 5xx 或 relay 离线不降级 POST")
    func putServerErrorOrOfflineNoFallback() async throws {
        let s5Transport = FakeKimiHTTPTransport()
        await s5Transport.setHandler { _ in
            KimiHTTPResponse(statusCode: 502, headers: [:], body: Data())
        }
        let c5 = makeClient(version: "2.11.0", transport: s5Transport)
        let e5 = await captureK4Error {
            try await c5.prompt(KimiPromptSubmission(sessionID: "s1", promptID: "p5", text: "x", submissionMode: .put))
        }
        #expect(e5 != nil)
        #expect(await s5Transport.requests().count == 1)

        let offlineTransport = FakeKimiHTTPTransport()
        await offlineTransport.setHandler { _ in
            FakeKimiHTTP.json([
                "error": ["message": "device tunnel is offline"],
            ], status: 404)
        }
        let offClient = makeClient(version: "2.11.0", transport: offlineTransport)
        let eOff = await captureK4Error {
            try await offClient.prompt(KimiPromptSubmission(sessionID: "s1", promptID: "po", text: "x", submissionMode: .put))
        }
        #expect((eOff as? KimiError)?.kind == .relayOffline)
        #expect(await offlineTransport.requests().count == 1)
    }

    @Test("relay 前缀保留且单冒号路径精确")
    func relayPathPrefixSingleColon() async throws {
        let transport = FakeKimiHTTPTransport()
        await transport.setHandler { _ in
            FakeKimiHTTP.ok(["steered": true, "prompt_ids": ["q1"]])
        }
        let endpoint = KimiServerEndpoint(origin: "https://code-rc.kimi.com", deviceID: "dev-1")
        let client = makeClient(version: "2.11.0", endpoint: endpoint, transport: transport)
        try await client.steerQueuedPrompts(sessionID: "s1", promptIDs: ["q1"])
        let req = try #require(await transport.lastRequest())
        #expect(req.url.path == "/devices/dev-1/api/v1/sessions/s1/prompts:steer")
        #expect(req.percentEncodedPathOnly.contains("::") == false)
        #expect(req.percentEncodedPathOnly.contains("%3A") == false)
        #expect(req.percentEncodedPathOnly.contains("%3a") == false)
    }

    @Test("queueInfo 与 queuedPrompts 绝不把 active 塞进 queued；text 提取")
    func queueInfoAndQueuedPrompts() async throws {
        let transport = FakeKimiHTTPTransport()
        await transport.setHandler { req in
            #expect(req.url.path == "/api/v1/sessions/s1/prompts")
            return FakeKimiHTTP.ok([
                "active": [
                    "prompt_id": "active-p",
                    "status": "running",
                    "content": [["type": "text", "text": "正在执行"]],
                ],
                "queued": [
                    [
                        "prompt_id": "q1",
                        "user_message_id": "u-q1",
                        "status": "queued",
                        "content": [["type": "text", "text": "排队1"], ["type": "text", "text": "补充"]],
                        "skills": [["name": "review"]],
                    ],
                    ["prompt_id": "q2", "content": [["type": "text", "text": "排队2"]]],
                ],
            ])
        }
        let client = makeClient(transport: transport)
        let info = try await client.queueInfo(sessionID: "s1")
        #expect(info.active?.promptID == "active-p")
        #expect(info.active?.text == "正在执行")
        #expect(info.queued.map(\.promptID) == ["q1", "q2"])
        #expect(info.queued.first?.text == "排队1补充")
        #expect(info.queued.first?.skills?.first?.name == "review")

        let queued = try await client.queuedPrompts(sessionID: "s1")
        #expect(queued.map(\.promptID) == ["q1", "q2"])
        #expect(!queued.contains { $0.promptID == "active-p" })
    }

    @Test("moveQueueItem 门控、单冒号路径与 before_prompt_id 省略")
    func moveQueueItemRules() async throws {
        let tOld = FakeKimiHTTPTransport()
        let cOld = makeClient(version: "2.10.0", transport: tOld)
        let gateErr = await captureK4Error {
            try await cOld.moveQueueItem(sessionID: "s1", promptID: "q1")
        }
        #expect((gateErr as? KimiError)?.kind == .unsupportedCapability)
        #expect(await tOld.requests().isEmpty)

        let transport = FakeKimiHTTPTransport()
        await transport.setHandler { req in
            #expect(req.method == "POST")
            #expect(req.url.path == "/api/v1/sessions/s1/agents/main/queue/q1:move")
            let body = try #require(req.bodyDict)
            #expect(body.count <= 1)
            #expect(!(body["before_prompt_id"] is NSNull))
            if let before = body["before_prompt_id"] {
                #expect(before as? String == "q0")
            }
            return FakeKimiHTTP.ok(["moved": true])
        }
        let client = makeClient(version: "2.10.1", transport: transport)
        try await client.moveQueueItem(sessionID: "s1", agentID: "main", promptID: "q1", beforePromptID: "q0")
        try await client.moveQueueItem(sessionID: "s1", agentID: "main", promptID: "q1", beforePromptID: nil)
        try await client.moveQueueItem(sessionID: "s1", agentID: "main", promptID: "q1", beforePromptID: "")
        #expect(await transport.requests().count == 3)
    }

    @Test("steerQueuedPrompts 单冒号与 40402 幂等")
    func steerQueuedPromptsRules() async throws {
        let transport = FakeKimiHTTPTransport()
        await transport.setHandler { req in
            #expect(req.url.path == "/api/v1/sessions/s1/prompts:steer")
            #expect(req.bodyDict?["prompt_ids"] as? [String] == ["q1", "q2"])
            return FakeKimiHTTP.errEnvelope(40402, "prompt not found", httpStatus: 404)
        }
        let client = makeClient(version: "2.11.0", transport: transport)
        // 默认 ignoreMissing: true 吞 40402
        try await client.steerQueuedPrompts(sessionID: "s1", promptIDs: ["q1", "q2"])
        let strictErr = await captureK4Error {
            try await client.steerQueuedPrompts(sessionID: "s1", promptIDs: ["q1", "q2"], ignoreMissing: false)
        }
        #expect((strictErr as? KimiError)?.code == 40402)
    }

    @Test("abortQueueItem 优先 queue :abort、40402 幂等、老版本回退 prompts/:abort")
    func abortQueueItemRules() async throws {
        // 1. queue :abort 40402 幂等成功且不走 fallback
        let t1 = FakeKimiHTTPTransport()
        await t1.setHandler { req in
            #expect(req.url.path == "/api/v1/sessions/s1/agents/main/queue/q1:abort")
            return FakeKimiHTTP.errEnvelope(40402, "gone", httpStatus: 200)
        }
        let c1 = makeClient(version: "2.10.1", transport: t1)
        try await c1.abortQueueItem(sessionID: "s1", promptID: "q1")
        #expect(await t1.requests().count == 1)

        // 2. queue :abort 非信封 404 -> fallback /prompts/{pid}:abort，后续直接走 fallback
        let t2 = FakeKimiHTTPTransport()
        await t2.setHandler { req in
            if req.url.path.contains("/queue/") {
                return FakeKimiHTTP.routeNotFound(method: "POST", route: req.url.path)
            }
            #expect(req.url.path == "/api/v1/sessions/s1/prompts/q1:abort")
            return FakeKimiHTTP.ok(["aborted": true])
        }
        let c2 = makeClient(version: "2.10.1", transport: t2)
        try await c2.abortQueueItem(sessionID: "s1", promptID: "q1")
        #expect(await t2.requests().count == 2)
        try await c2.abortQueueItem(sessionID: "s1", promptID: "q1")
        #expect(await t2.requests().count == 3)

        // 3. 2.7 老版本直接用 /prompts/{pid}:abort 且 40402 幂等
        let t3 = FakeKimiHTTPTransport()
        await t3.setHandler { req in
            #expect(req.url.path == "/api/v1/sessions/s1/prompts/q1:abort")
            return FakeKimiHTTP.errEnvelope(40402, "gone")
        }
        let c3 = makeClient(version: "2.7.5", transport: t3)
        try await c3.abortQueueItem(sessionID: "s1", promptID: "q1")
        #expect(await t3.requests().count == 1)
    }

    @Test("abortPrompt 单冒号与 40402 处理")
    func abortPromptRules() async throws {
        let transport = FakeKimiHTTPTransport()
        await transport.setHandler { _ in FakeKimiHTTP.errEnvelope(40402, "gone") }
        let client = makeClient(transport: transport)
        try await client.abortPrompt(sessionID: "s1", promptID: "comp-1")
        #expect(await transport.lastRequest()?.url.path == "/api/v1/sessions/s1/prompts/comp-1:abort")
        let err = await captureK4Error {
            try await client.abortPrompt(sessionID: "s1", promptID: "comp-1", ignoreMissing: false)
        }
        #expect((err as? KimiError)?.code == 40402)
    }

    @Test("cancelSession 返回真实 cancelled Bool 与 body 字段规则、scoped 拆解")
    func cancelSessionRules() async throws {
        let transport = FakeKimiHTTPTransport()
        let payloads = ["false", "true", "false"]
        let idx = CallIndex()
        await transport.setHandler { req in
            let i = await idx.next()
            #expect(req.url.path == "/api/v1/sessions/s1:cancel")
            let body = try #require(req.bodyDict)
            if i == 0 {
                #expect(body.isEmpty)
            } else if i == 1 {
                #expect(body["agent_id"] as? String == "main-agent" || body["agent_id"] as? String == "a2")
                #expect(body["include_background"] as? Bool == true)
            }
            return FakeKimiHTTP.ok(["cancelled": payloads[i] == "true"])
        }
        let client = makeClient(transport: transport)
        #expect(try await client.cancelSession(sessionID: "s1") == false)
        #expect(try await client.cancelSession(sessionID: "s1::a2", includeBackground: true) == true)
        #expect(try await client.cancelSession(sessionID: "s1", agentID: "main") == false)
    }

    @Test("continueSession 门控与 40940 错误")
    func continueSessionRules() async throws {
        let tOld = FakeKimiHTTPTransport()
        let cOld = makeClient(version: "2.7.9", transport: tOld)
        let gateErr = await captureK4Error { try await cOld.continueSession(sessionID: "s1") }
        #expect((gateErr as? KimiError)?.kind == .unsupportedCapability)
        #expect(await tOld.requests().isEmpty)

        let transport = FakeKimiHTTPTransport()
        await transport.setHandler { req in
            #expect(req.url.path == "/api/v1/sessions/s1:continue")
            return FakeKimiHTTP.ok(["continued": true])
        }
        let client = makeClient(version: "2.8.0", transport: transport)
        try await client.continueSession(sessionID: "s1")
    }

    @Test("compactSession 生成合规 prompt_id、兼容新老响应")
    func compactSessionRules() async throws {
        let transport = FakeKimiHTTPTransport()
        await transport.setHandler { req in
            #expect(req.url.path == "/api/v1/sessions/s1:compact")
            let body = try #require(req.bodyDict)
            let pid = try #require(body["prompt_id"] as? String)
            #expect(KimiPromptBuilder.isValidPromptID(pid))
            if body["instruction"] as? String == "empty-response" {
                return FakeKimiHTTP.ok([String: Any]())
            }
            #expect(body["instruction"] == nil || (body["instruction"] as? String) == "聚焦架构")
            return FakeKimiHTTP.ok(["accepted_as": "compact", "prompt_id": "srv-compact-pid"])
        }
        let client = makeClient(version: "2.10.1", transport: transport)
        let r1 = try await client.compactSession(sessionID: "s1", instruction: "聚焦架构")
        #expect(r1.acceptedAs == "compact")
        #expect(r1.promptID == "srv-compact-pid")

        let r2 = try await client.compactSession(sessionID: "s1", instruction: "empty-response", promptID: "client-cid")
        #expect(r2.acceptedAs == nil)
        #expect(r2.promptID == "client-cid")

        let r3 = try await client.compactSession(sessionID: "s1", instruction: "")
        #expect(KimiPromptBuilder.isValidPromptID(r3.promptID))
    }

    @Test("undo 返回 removed_turn_ids 且 40911 保留 dataJSON reason")
    func undoRules() async throws {
        let transport = FakeKimiHTTPTransport()
        await transport.setHandler { req in
            #expect(req.url.path == "/api/v1/sessions/s1:undo")
            if req.bodyDict?["turn_id"] as? String == "t-bad" {
                return FakeKimiHTTP.errEnvelope(40911, "cannot undo", data: [
                    "reason": "compaction_boundary", "requested_count": 1, "undoable_count": 0,
                ])
            }
            #expect(req.bodyDict?["agent_id"] == nil)
            return FakeKimiHTTP.ok(["removed_turn_ids": ["t5", "t6"]])
        }
        let client = makeClient(transport: transport)
        let removed = try await client.undo(sessionID: "s1", turnID: "t5")
        #expect(removed == ["t5", "t6"])
        let err = await captureK4Error { try await client.undo(sessionID: "s1", turnID: "t-bad") }
        #expect((err as? KimiError)?.kind == .undoUnavailable)
        #expect((err as? KimiError)?.undoUnavailableReason == "compaction_boundary")
    }

    @Test("btw / takeoverSession 路径与返回")
    func btwAndTakeover() async throws {
        let transport = FakeKimiHTTPTransport()
        await transport.setHandler { req in
            if req.url.path == "/api/v1/sessions/s1:btw" {
                return FakeKimiHTTP.ok(["agent_id": "btw-99"])
            }
            #expect(req.url.path == "/api/v1/sessions/s1:takeover")
            return FakeKimiHTTP.ok(["taken_over": true])
        }
        let client = makeClient(transport: transport)
        #expect(try await client.btw(sessionID: "s1") == "btw-99")
        try await client.takeoverSession(sessionID: "s1")
    }

    @Test("closeAgent 门控且 40939/40401 视为已关闭不抛错")
    func closeAgentIdempotent() async throws {
        let tOld = FakeKimiHTTPTransport()
        let cOld = makeClient(version: "2.7.5", transport: tOld)
        let gateErr = await captureK4Error { try await cOld.closeAgent(sessionID: "s1", agentID: "a1") }
        #expect((gateErr as? KimiError)?.kind == .unsupportedCapability)
        #expect(await tOld.requests().isEmpty)

        for code in [40939, 40401] {
            let transport = FakeKimiHTTPTransport()
            await transport.setHandler { req in
                #expect(req.url.path == "/api/v1/sessions/s1/agents/a1:close")
                return FakeKimiHTTP.errEnvelope(code, "err")
            }
            let client = makeClient(version: "2.8.0", transport: transport)
            try await client.closeAgent(sessionID: "s1", agentID: "a1")
            #expect(await transport.requests().count == 1)
        }

        let busyTransport = FakeKimiHTTPTransport()
        await busyTransport.setHandler { _ in FakeKimiHTTP.errEnvelope(40901, "busy") }
        let busyClient = makeClient(version: "2.8.0", transport: busyTransport)
        let busyErr = await captureK4Error { try await busyClient.closeAgent(sessionID: "s1", agentID: "a1") }
        #expect((busyErr as? KimiError)?.code == 40901)
    }

    @Test("waitSession timeoutMs 钳制 10000...15000、HTTP timeout 与响应解析")
    func waitSessionClamping() async throws {
        let transport = FakeKimiHTTPTransport()
        await transport.setHandler { req in
            #expect(req.url.path == "/api/v1/sessions/s1:wait")
            return FakeKimiHTTP.ok([
                "session": FakeKimiHTTP.sessionJSON(id: "s1", activity: "turn"),
                "pending_interactions": [[
                    "interaction_id": "i1", "session_id": "s1", "agent_id": "main",
                    "created_at": "2026-12-24T00:00:00Z", "kind": "approval",
                    "request": ["tool_name": "Bash", "action": "run", "expires_at": "2026-12-24T00:05:00Z"],
                ]],
                "timed_out": false,
            ])
        }
        let client = makeClient(version: "2.7.0", capabilities: nil, transport: transport)
        // 2.7 无 flag 但版本 >=2.7 允许
        let big = try await client.waitSession(sessionID: "s1", timeoutMs: 60000)
        #expect(big.timedOut == false)
        #expect(big.pendingInteractions.first?.agentId == "main")
        var req = try #require(await transport.lastRequest())
        #expect(req.bodyDict?["timeout_ms"] as? Int == 15000)
        #expect(req.timeout == 25.0)

        _ = try await client.waitSession(sessionID: "s1", timeoutMs: 1000)
        req = try #require(await transport.lastRequest())
        #expect(req.bodyDict?["timeout_ms"] as? Int == 10000)
        #expect(req.timeout == 20.0)
    }

    @Test("predictPrompt flag 关直接 nil 不发请求；开时 25s 超时与取消")
    func promptPredictionRules() async throws {
        let tOff = FakeKimiHTTPTransport()
        let cOff = makeClient(version: "2.11.0", flags: ["prompt_prediction": false], transport: tOff)
        #expect(try await cOff.predictPrompt(sessionID: "s1", predictionID: "pr-1", expectedTurnID: 3) == nil)
        #expect(await tOff.requests().isEmpty)

        let transport = FakeKimiHTTPTransport()
        await transport.setHandler { req in
            let body = try #require(req.bodyDict)
            #expect(body["prediction_id"] as? String == "pr-1")
            if req.url.path == "/api/v1/sessions/s1:predict-prompt" {
                #expect(req.timeout == 25.0)
                #expect(body["expected_turn_id"] as? Int == 3)
                return FakeKimiHTTP.ok(["prediction": "继续优化"])
            }
            #expect(req.url.path == "/api/v1/sessions/s1:cancel-prompt-prediction")
            #expect(body["reason"] as? String == "input")
            return FakeKimiHTTP.ok(["cancelled": true])
        }
        let client = makeClient(version: "2.11.0", flags: ["prompt_prediction": true], transport: transport)
        #expect(try await client.predictPrompt(sessionID: "s1", predictionID: "pr-1", expectedTurnID: 3) == "继续优化")
        try await client.cancelPromptPrediction(sessionID: "s1", predictionID: "pr-1", reason: "input")
    }

    @Test("contextSummary / contextItems 去重 / contextItemDetail / warnings")
    func contextAndWarnings() async throws {
        let tOld = FakeKimiHTTPTransport()
        let cOld = makeClient(version: "2.7.5", transport: tOld)
        let gateErr = await captureK4Error { try await cOld.contextSummary(sessionID: "s1") }
        #expect((gateErr as? KimiError)?.kind == .unsupportedCapability)

        let transport = FakeKimiHTTPTransport()
        await transport.setHandler { req in
            switch req.url.path {
            case "/api/v1/sessions/s1/context/summary":
                #expect(req.queryValue("agent_id") == "main")
                return FakeKimiHTTP.ok([
                    "model": "k2",
                    "tokens": ["used": 1200, "max": 256000],
                    "groups": [["role": "system", "count": 1, "tokens": 300]],
                ])
            case "/api/v1/sessions/s1/context/items":
                #expect(req.queryValues("role") == ["user", "tool"])
                #expect(req.queryValue("limit") == "500")
                return FakeKimiHTTP.ok([
                    "summary": ["tokens": ["used": 10], "groups": []],
                    "tools": [["id": "dup", "role": "tool", "preview": "tool", "tokens": 10, "has_media": false]],
                    "items": [
                        ["id": "dup", "role": "tool", "preview": "tool again", "tokens": 10, "has_media": false],
                        ["id": "u1", "role": "user", "preview": "hi", "tokens": 5, "has_media": false],
                    ],
                    "total": 2,
                    "has_more": true,
                ])
            case "/api/v1/sessions/s1/context/items/it1":
                #expect(req.queryValue("agent_id") == "a1")
                return FakeKimiHTTP.ok([
                    "id": "it1", "role": "user", "tokens": 5, "has_media": false,
                    "parts": [["kind": "text", "text": "完整内容"]],
                    "raw": ["foo": "bar"],
                ])
            case "/api/v1/sessions/s1/warnings":
                return FakeKimiHTTP.ok([
                    "warnings": [["code": "agents-md-oversized", "message": "AGENTS.md 过大", "severity": "warning"]],
                ])
            default:
                return FakeKimiHTTP.routeNotFound(route: req.url.path)
            }
        }
        let client = makeClient(version: "2.8.0", transport: transport)
        let summary = try await client.contextSummary(sessionID: "s1", agentID: "main")
        #expect(summary.tokensUsed == 1200)
        #expect(summary.groups.first?.role == "system")

        let page = try await client.contextItems(
            sessionID: "s1", agentID: nil, roles: ["user", "tool"], offset: 0, limit: 999
        )
        #expect(page.hasMore)
        #expect(page.total == 2)
        let dedup = page.dedupedItems
        #expect(dedup.count == 2)
        #expect(Set(dedup.map(\.id)) == Set(["dup", "u1"]))

        let detail = try await client.contextItemDetail(sessionID: "s1", itemID: "it1", agentID: "a1")
        #expect(detail.parts.first?.text == "完整内容")

        let warnings = try await client.warnings(sessionID: "s1")
        #expect(warnings.first?.code == "agents-md-oversized")
        #expect(warnings.first?.severity == "warning")
    }
}

private actor CallIndex {
    private var i = 0
    func next() -> Int {
        defer { i += 1 }
        return i
    }
}

@Suite("K4 REST Interactions & Skills")
struct KimiRESTClientInteractionsSkillsTests {
    private func makeClient(
        version: String? = "2.11.0",
        transport: FakeKimiHTTPTransport
    ) -> KimiRESTClient {
        let http = KimiHTTPClient(endpoint: FakeKimiHTTP.directEndpoint, transport: transport)
        return KimiRESTClient(http: http, initialMeta: FakeKimiHTTP.meta(version: version))
    }

    @Test("interactions 解析 items 保留 agent_id，scoped sessionID 拆根 id")
    func interactionsList() async throws {
        let transport = FakeKimiHTTPTransport()
        await transport.setHandler { req in
            #expect(req.url.path == "/api/v1/sessions/s1/interactions")
            return FakeKimiHTTP.ok([
                "items": [[
                    "interaction_id": "i1", "session_id": "s1", "agent_id": "sub-1",
                    "created_at": "2026-12-24T00:00:00Z", "kind": "approval",
                    "request": ["tool_name": "Bash", "action": "run", "expires_at": "2026-12-24T00:05:00Z"],
                ]],
            ])
        }
        let client = makeClient(transport: transport)
        let items = try await client.interactions(sessionID: "s1::sub-1")
        #expect(items.count == 1)
        #expect(items.first?.agentId == "sub-1")
        #expect(items.first?.interactionId == "i1")
    }

    @Test("replyApproval 补 kind、枚举重载与 goal_start body、root sessionID URL")
    func replyApprovalBodies() async throws {
        let transport = FakeKimiHTTPTransport()
        await transport.setHandler { req in
            #expect(req.url.path == "/api/v1/sessions/s1/interactions/i1")
            let body = try #require(req.bodyDict)
            #expect(body["kind"] as? String == "approval")
            #expect(body["scope"] == nil || body["scope"] as? String == "session")
            return FakeKimiHTTP.ok(["outcome": "approved", "ended_at": "2026-12-24T00:01:00Z"])
        }
        let client = makeClient(transport: transport)
        try await client.replyApproval(sessionID: "s1::sub-1", interactionID: "i1", body: ["decision": "cancelled"])
        let rawBody = try #require(await transport.lastRequest()?.bodyDict)
        #expect(rawBody["kind"] as? String == "approval")
        #expect(rawBody["decision"] as? String == "cancelled")

        try await client.replyApproval(sessionID: "s1", interactionID: "i1", action: .approveOnce())
        let once = try #require(await transport.lastRequest()?.bodyDict)
        #expect(once["decision"] as? String == "approved")
        #expect(once["scope"] == nil)

        try await client.replyApproval(sessionID: "s1", interactionID: "i1", action: .approveSession())
        #expect(await transport.lastRequest()?.bodyDict?["scope"] as? String == "session")

        try await client.replyApproval(sessionID: "s1", interactionID: "i1", planAction: .revise("再想想"))
        let revise = try #require(await transport.lastRequest()?.bodyDict)
        #expect(revise["selected_label"] as? String == "Revise")
        #expect(revise["feedback"] as? String == "再想想")
        #expect(revise["scope"] == nil)

        try await client.replyApproval(
            sessionID: "s1",
            interactionID: "i1",
            body: KimiGoalLogic.goalStartApprovalBody(selectedLabel: "yolo")
        )
        let goalBody = try #require(await transport.lastRequest()?.bodyDict)
        #expect(goalBody["selected_label"] as? String == "yolo")
        #expect(goalBody["scope"] == nil)
    }

    @Test("replyQuestion 用 KimiQuestionLogic body（other_text、dismissed XOR、补 kind）")
    func replyQuestionBodies() async throws {
        let transport = FakeKimiHTTPTransport()
        await transport.setHandler { req in
            #expect(req.url.path == "/api/v1/sessions/s1/interactions/q1")
            let body = try #require(req.bodyDict)
            #expect(body["kind"] as? String == "question")
            if body["dismissed"] as? Bool == true {
                #expect(body["answers"] == nil)
            } else {
                #expect(body["dismissed"] == nil)
                let answers = try #require(body["answers"] as? [String: Any])
                let a1 = try #require(answers["qa"] as? [String: Any])
                #expect(a1["kind"] as? String == "multi_with_other")
                #expect(a1["other_text"] as? String == "补充说明")
                #expect(a1["text"] == nil)
            }
            return FakeKimiHTTP.ok(["outcome": "answered", "ended_at": "2026-12-24T00:01:00Z"])
        }
        let client = makeClient(transport: transport)
        let q = KimiQuestion(
            id: "qa", question: "选哪些？", options: [KimiQuestionOption(id: "o1", label: "A")], allowOther: true
        )
        let body = KimiQuestionLogic.replyBody(questions: [q], answers: ["qa": .optionAndText("o1", "补充说明")])
        try await client.replyQuestion(sessionID: "s1", interactionID: "q1", body: body)
        try await client.replyQuestion(sessionID: "s1", interactionID: "q1", body: KimiQuestionLogic.dismissBody())
        try await client.replyQuestion(sessionID: "s1", interactionID: "q1", body: KimiQuestionLogic.dismissBody())
        #expect(await transport.requests().count == 3)
    }

    @Test("skills 过滤与 project > user/extra > plugin > builtin 排序、40401 workspace 回退")
    func skillsFilterSortAndFallback() async throws {
        let transport = FakeKimiHTTPTransport()
        await transport.setHandler { req in
            if req.url.path == "/api/v1/sessions/cold/skills" {
                return FakeKimiHTTP.errEnvelope(40401, "session not activated")
            }
            if req.url.path == "/api/v1/sessions/s1/skills" {
                return FakeKimiHTTP.ok([
                    "skills": [
                        ["name": "b1", "description": "", "path": "/b1", "source": "builtin"],
                        ["name": "tui-only", "description": "", "path": "/tui", "source": "user", "scopes": ["tui"]],
                        ["name": "u1", "description": "", "path": "/u1", "source": "user", "disable_model_invocation": true],
                        ["name": "p1", "description": "", "path": "/p1", "source": "project"],
                        ["name": "bad-type", "description": "", "path": "/bt", "source": "project", "type": "reference"],
                        ["name": "e1", "description": "", "path": "/e1", "source": "extra"],
                    ],
                ])
            }
            if req.url.path == "/api/v1/workspaces/wd_1/skills" {
                return FakeKimiHTTP.ok([
                    "skills": [["name": "ws-skill", "description": "", "path": "/ws", "source": "project"]],
                ])
            }
            return FakeKimiHTTP.routeNotFound(route: req.url.path)
        }
        let client = makeClient(transport: transport)
        let filtered = try await client.skills(sessionID: "s1", workspaceID: nil)
        #expect(filtered.map(\.name) == ["p1", "u1", "e1", "b1"])

        let all = try await client.skills(sessionID: "s1", workspaceID: nil, includeFiltered: true)
        #expect(all.count == 6)

        // 冷会话 40401 回退 workspace skills
        let cold = try await client.skills(sessionID: "cold", workspaceID: "wd_1")
        #expect(cold.map(\.name) == ["ws-skill"])
        let reqs = await transport.requests()
        #expect(reqs.contains { $0.url.path == "/api/v1/sessions/cold/skills" })
        #expect(reqs.last?.url.path == "/api/v1/workspaces/wd_1/skills")

        // 无 workspaceID 时 40401 原样抛
        let coldErr = await captureK4Error { try await client.skills(sessionID: "cold", workspaceID: nil) }
        #expect((coldErr as? KimiError)?.code == 40401)

        // 只有 workspaceID 直接走 workspace
        await transport.reset()
        _ = try await client.skills(sessionID: nil, workspaceID: "wd_1")
        #expect(await transport.requests().map(\.url.path) == ["/api/v1/workspaces/wd_1/skills"])
    }

    @Test("activateSkill URL name 编码、attachments 键名与 prompt_id 回退")
    func activateSkillRules() async throws {
        let transport = FakeKimiHTTPTransport()
        await transport.setHandler { req in
            #expect(req.method == "POST")
            #expect(req.url.path == "/api/v1/sessions/s1/skills/pdf tools:activate")
            #expect(req.percentEncodedPathOnly == "/api/v1/sessions/s1/skills/pdf%20tools:activate")
            #expect(req.percentEncodedPathOnly.contains("::") == false)
            let body = try #require(req.bodyDict)
            #expect(body["attachments"] as? [[String: Any]] != nil)
            #expect(body["content"] == nil)
            #expect(body["args"] as? String == "-m")
            if body["prompt_id"] as? String == "client-pid" {
                #expect(body["path"] as? String == "/skills/pdf/SKILL.md")
            }
            if body["prompt_id"] as? String == "client-pid" {
                // 2.10.2 响应缺 prompt_id 时回退请求 promptID
                return FakeKimiHTTP.ok(["activated": true, "skill_name": "pdf"])
            }
            #expect(KimiPromptBuilder.isValidPromptID(body["prompt_id"] as? String ?? ""))
            return FakeKimiHTTP.ok([
                "activated": true, "skill_name": "pdf", "held": true, "prompt_id": "server-pid",
            ])
        }
        let client = makeClient(version: "2.10.2", transport: transport)
        let attachments: [[String: Any]] = [["type": "text", "text": "附加上下文"]]
        let r1 = try await client.activateSkill(
            sessionID: "s1", name: "pdf tools", path: "/skills/pdf/SKILL.md", args: "-m",
            promptID: "client-pid", attachments: attachments
        )
        #expect(r1.activated)
        #expect(r1.skillName == "pdf")
        #expect(r1.promptID == "client-pid")

        let r2 = try await client.activateSkill(
            sessionID: "s1", name: "pdf tools", args: "-m", attachments: attachments
        )
        #expect(r2.held == true)
        #expect(r2.promptID == "server-pid")
    }
}
