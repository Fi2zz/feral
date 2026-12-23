import Foundation
import Testing
@testable import KimiKit

@Suite("K4 REST Sessions / Meta / Workspaces")
struct KimiRESTClientSessionsTests {
    private func makeClient(
        version: String? = "2.11.0",
        transport: FakeKimiHTTPTransport
    ) -> KimiRESTClient {
        let http = KimiHTTPClient(endpoint: FakeKimiHTTP.directEndpoint, transport: transport)
        return KimiRESTClient(http: http, initialMeta: FakeKimiHTTP.meta(version: version))
    }

    @Test("info 请求 /api/v1/meta、缓存 meta 与 gates 并校验版本门（数值比较 2.10 > 2.7）")
    func infoValidationAndCaching() async throws {
        let transport = FakeKimiHTTPTransport()
        await transport.setHandler { _ in
            FakeKimiHTTP.ok([
                "product": "kimi-code-cli",
                "server_version": "2.10.2",
                "kimi_agent_protocol_version": "1.0.0",
                "home_dir": "/Users/kimi",
                "experimental_flags": ["tower": true],
            ])
        }
        let http = KimiHTTPClient(endpoint: FakeKimiHTTP.directEndpoint, transport: transport)
        let client = KimiRESTClient(http: http)
        #expect(await client.currentMeta() == nil)

        let meta = try await client.info()
        #expect(meta.serverVersion == "2.10.2")
        #expect(await client.currentMeta()?.homeDir == "/Users/kimi")
        let gates = await client.gates
        #expect(gates.canUseWorkspaceRoot)
        #expect(!gates.canUseURLMetadata)
        #expect(gates.canUseTower)

        let requests = await transport.requests()
        #expect(requests.count == 1)
        #expect(requests.first?.method == "GET")
        #expect(requests.first?.url.path == "/api/v1/meta")
        #expect(requests.first?.headerValue("Authorization") == "Bearer direct-tok")
    }

    @Test("info 版本/产品/KAP 门错误枚举与文案")
    func infoGateErrors() async throws {
        let cases: [(KimiMeta, KimiMetaGateError)] = [
            (FakeKimiHTTP.meta(product: nil), .productMissing),
            (FakeKimiHTTP.meta(product: "other"), .unsupportedProduct("other")),
            (FakeKimiHTTP.meta(kap: nil), .kapMissing),
            (FakeKimiHTTP.meta(kap: "2.0.0"), .kapUnsupported("2.0.0")),
            (FakeKimiHTTP.meta(version: nil), .versionMissing),
            (FakeKimiHTTP.meta(version: "abc"), .versionInvalid("abc")),
            (FakeKimiHTTP.meta(version: "2.6.9"), .versionTooOld("2.6.9")),
        ]
        for (meta, expectedError) in cases {
            var mutableDict: [String: Any] = [:]
            if let p = meta.product { mutableDict["product"] = p }
            if let v = meta.serverVersion { mutableDict["server_version"] = v }
            if let k = meta.kimiAgentProtocolVersion { mutableDict["kimi_agent_protocol_version"] = k }
            let dict = mutableDict
            let transport = FakeKimiHTTPTransport()
            await transport.setHandler { _ in FakeKimiHTTP.ok(dict) }
            let http = KimiHTTPClient(endpoint: FakeKimiHTTP.directEndpoint, transport: transport)
            let client = KimiRESTClient(http: http)
            let error = await captureK4Error { try await client.info() }
            #expect(error as? KimiMetaGateError == expectedError)
            #expect(await client.currentMeta() == nil)
        }
        #expect(KimiMetaGateError.versionTooOld("2.6.0").errorDescription?.contains("2.6.0") == true)
    }

    @Test("info(originOverride:) 使用覆盖 origin 请求 meta")
    func infoOriginOverride() async throws {
        let transport = FakeKimiHTTPTransport()
        await transport.setHandler { _ in
            FakeKimiHTTP.ok([
                "product": "kimi-code-cli",
                "server_version": "2.11.0",
                "kimi_agent_protocol_version": "1.0.0",
            ])
        }
        let http = KimiHTTPClient(endpoint: FakeKimiHTTP.directEndpoint, transport: transport)
        let client = KimiRESTClient(http: http)
        _ = try await client.info(originOverride: "https://other-kimi.example.com")
        let req = try #require(await transport.lastRequest())
        #expect(req.url.host == "other-kimi.example.com")
        #expect(req.url.path == "/api/v1/meta")
    }

    @Test("models 拉取 /api/v1/models 的 items")
    func modelsEndpoint() async throws {
        let transport = FakeKimiHTTPTransport()
        await transport.setHandler { req in
            #expect(req.url.path == "/api/v1/models")
            return FakeKimiHTTP.ok([
                "items": [
                    ["provider": "kimi", "model": "kimi-for-coding", "display_name": "Kimi", "support_efforts": ["low", "high"]],
                ],
            ])
        }
        let client = makeClient(transport: transport)
        let models = try await client.models()
        #expect(models.count == 1)
        #expect(models.first?.model == "kimi-for-coding")
        #expect(models.first?.supportEfforts == ["low", "high"])
    }

    @Test("sessions 分页拼页、query 参数与空转保护")
    func sessionsPagination() async throws {
        let transport = FakeKimiHTTPTransport()
        await transport.setHandler { req in
            #expect(req.url.path == "/api/v1/sessions")
            let token = req.queryValue("page_token")
            if token == nil {
                return FakeKimiHTTP.ok([
                    "items": [FakeKimiHTTP.sessionJSON(id: "s1")],
                    "next_page_token": "tok2",
                    "has_more": true,
                ])
            }
            #expect(token == "tok2")
            return FakeKimiHTTP.ok([
                "items": [FakeKimiHTTP.sessionJSON(id: "s2")],
                "has_more": false,
            ])
        }
        let client = makeClient(transport: transport)
        let list = try await client.sessions(archived: true, includeGit: true, pageSize: 50)
        #expect(list.map(\.id) == ["s1", "s2"])
        let requests = await transport.requests()
        #expect(requests.count == 2)
        #expect(requests[0].queryValue("archived") == "true")
        #expect(requests[0].queryValue("include") == "git")
        #expect(requests[0].queryValue("page_size") == "50")
        #expect(requests[0].queryValue("page_token") == nil)
        #expect(requests[1].queryValue("page_token") == "tok2")

        let spinTransport = FakeKimiHTTPTransport()
        await spinTransport.setHandler { _ in
            FakeKimiHTTP.ok([
                "items": [FakeKimiHTTP.sessionJSON(id: "x")],
                "next_page_token": "same",
            ])
        }
        let spinClient = makeClient(transport: spinTransport)
        _ = try await spinClient.sessions()
        // 第 1 页 nil -> "same" 是首次取得游标，第 2 页带 page_token="same" 仍回 "same" 判定未前进并停止（不会拉满 50 页）
        #expect(await spinTransport.requests().count == 2)
        #expect(await spinTransport.requests().last?.queryValue("page_token") == "same")

        let pageTransport = FakeKimiHTTPTransport()
        await pageTransport.setHandler { req in
            #expect(req.queryValue("page_token") == "cur-0")
            return FakeKimiHTTP.ok([
                "items": [FakeKimiHTTP.sessionJSON(id: "p1")],
                "next_page_token": "cur-1",
            ])
        }
        let pageClient = makeClient(transport: pageTransport)
        let page = try await pageClient.sessionsPage(pageSize: 10, cursor: "cur-0")
        #expect(page.items.map(\.id) == ["p1"])
        #expect(page.nextPageToken == "cur-1")
        #expect(await pageTransport.requests().count == 1)
    }

    @Test("sessions 遇 40922 PAGE_TOKEN_MISMATCH 清 token 从第一页重试一次")
    func sessionsTokenMismatchRetry() async throws {
        let counter = CounterBox()
        let transport = FakeKimiHTTPTransport()
        await transport.setHandler { req in
            let call = await counter.increment()
            let token = req.queryValue("page_token")
            if token == nil {
                if call <= 2 {
                    return FakeKimiHTTP.ok([
                        "items": [FakeKimiHTTP.sessionJSON(id: "old")],
                        "next_page_token": "stale-token",
                    ])
                }
                return FakeKimiHTTP.ok([
                    "items": [FakeKimiHTTP.sessionJSON(id: "new1")],
                    "next_page_token": "fresh-token",
                ])
            }
            if token == "stale-token" {
                return FakeKimiHTTP.errEnvelope(40922, "mismatch")
            }
            #expect(token == "fresh-token")
            return FakeKimiHTTP.ok(["items": [FakeKimiHTTP.sessionJSON(id: "new2")]])
        }
        let client = makeClient(transport: transport)
        let list = try await client.sessions()
        #expect(list.map(\.id) == ["new1", "new2"])
        #expect(await counter.value == 4)
    }

    @Test("session(id:) data 直接是 session，scoped sessionID 拆根 id")
    func sessionByID() async throws {
        let transport = FakeKimiHTTPTransport()
        await transport.setHandler { req in
            #expect(req.url.path == "/api/v1/sessions/s1")
            return FakeKimiHTTP.ok(FakeKimiHTTP.sessionJSON(id: "s1", title: "详情"))
        }
        let client = makeClient(transport: transport)
        let s = try await client.session(id: "s1::main")
        #expect(s.id == "s1")
        #expect(s.title == "详情")
    }

    @Test("searchSessions：2.8+ 传 query，2.7 本地过滤 title/lastPrompt/id")
    func searchSessionsGating() async throws {
        let items = [
            FakeKimiHTTP.sessionJSON(id: "s-alpha", title: "Hello World", lastPrompt: "nothing"),
            FakeKimiHTTP.sessionJSON(id: "s-beta", title: "Other", lastPrompt: "Fix HELLO bug"),
            FakeKimiHTTP.sessionJSON(id: "hello", title: "Third", lastPrompt: "Third prompt"),
        ]
        let t28 = FakeKimiHTTPTransport()
        await t28.setHandler { req in
            #expect(req.url.path == "/api/v1/sessions")
            #expect(req.queryValue("query") == "hello")
            return FakeKimiHTTP.ok(["items": [items[0]], "has_more": false])
        }
        let c28 = makeClient(version: "2.8.0", transport: t28)
        let r28 = try await c28.searchSessions(query: "hello")
        #expect(r28.count == 1)

        let t27 = FakeKimiHTTPTransport()
        await t27.setHandler { req in
            #expect(req.url.path == "/api/v1/sessions")
            #expect(req.queryValue("query") == nil)
            return FakeKimiHTTP.ok(["items": items, "has_more": false])
        }
        let c27 = makeClient(version: "2.7.5", transport: t27)
        let byTitle = try await c27.searchSessions(query: "hello")
        #expect(byTitle.map(\.id) == ["s-alpha", "s-beta", "hello"])
        let onlyTitle = try await c27.searchSessions(query: "Third")
        #expect(onlyTitle.map(\.id) == ["hello"])
        let byLastPrompt = try await c27.searchSessions(query: "HELLO BUG")
        #expect(byLastPrompt.map(\.id) == ["s-beta"])
        let byExactID = try await c27.searchSessions(query: "s-beta")
        #expect(byExactID.map(\.id) == ["s-beta"])
        let none = try await c27.searchSessions(query: "not-matching-at-all")
        #expect(none.isEmpty)
    }

    @Test("createSession <2.8 传 cwd 不传 workspace_root")
    func createSession27() async throws {
        let transport = FakeKimiHTTPTransport()
        await transport.setHandler { req in
            #expect(req.method == "POST")
            #expect(req.url.path == "/api/v1/sessions")
            let body = try #require(req.bodyDict)
            #expect(body["cwd"] as? String == "/work/dir")
            #expect(body["workspace_root"] == nil)
            #expect(body["workspace_id"] as? String == "wd_1")
            #expect(body["title"] == nil)
            return FakeKimiHTTP.ok(FakeKimiHTTP.sessionJSON(id: "new", cwd: "/work/dir"))
        }
        let client = makeClient(version: "2.7.9", transport: transport)
        let s = try await client.createSession(workspaceID: "wd_1", directory: "/work/dir")
        #expect(s.id == "new")

        let t2 = FakeKimiHTTPTransport()
        await t2.setHandler { req in
            let body = try #require(req.bodyDict)
            #expect(body["cwd"] as? String == "/work/dir2")
            #expect(body["workspace_id"] == nil)
            #expect(body["workspace_root"] == nil)
            return FakeKimiHTTP.ok(FakeKimiHTTP.sessionJSON(id: "new2", cwd: "/work/dir2"))
        }
        let c2 = makeClient(version: "2.7.0", transport: t2)
        _ = try await c2.createSession(directory: "/work/dir2")
    }

    @Test("createSession >=2.8 workspace_root 规则、精确 root 匹配 workspace_id 与 tower_mode 剥离")
    func createSession28AndWorktree() async throws {
        let transport = FakeKimiHTTPTransport()
        await transport.setHandler { req in
            if req.url.path == "/api/v1/workspaces" {
                return FakeKimiHTTP.ok([
                    "items": [
                        ["id": "wd_imp", "root": "/proj", "kind": "implicit"],
                        ["id": "wd_man", "root": "/proj", "kind": "managed"],
                        ["id": "wd_other", "root": "/elsewhere", "kind": "managed"],
                    ],
                ])
            }
            #expect(req.url.path == "/api/v1/sessions")
            #expect(req.method == "POST")
            let body = try #require(req.bodyDict)
            let dir = body["workspace_root"] as? String
            if dir == "/proj/sub" {
                // 子目录非精确 root：只传 workspace_root，不自动补祖先 workspace_id
                #expect(body["workspace_id"] == nil)
                #expect(body["cwd"] == nil)
                let agentConfig = try #require(body["agent_config"] as? [String: Any])
                #expect(agentConfig["model"] as? String == "kimi-k2")
                #expect(agentConfig["plan_mode"] as? Bool == true)
                #expect(agentConfig["tower_mode"] == nil)
                let wt = try #require(body["worktree"] as? [String: Any])
                #expect(wt["source_branch"] as? String == "main")
                #expect(wt["include_local_changes"] as? Bool == true)
                #expect(wt["use_remote"] as? Bool == false)
                return FakeKimiHTTP.ok(FakeKimiHTTP.sessionJSON(id: "wt-s"))
            }
            #expect(dir == "/proj")
            // 精确相等 ws.root == "/proj" 时自动补 workspace_id，同 root 优先 managed
            #expect(body["workspace_id"] as? String == "wd_man")
            return FakeKimiHTTP.ok(FakeKimiHTTP.sessionJSON(id: "exact-s"))
        }
        let client = makeClient(version: "2.9.0", transport: transport)
        let s = try await client.createSession(
            directory: "/proj/sub",
            title: nil,
            agentConfig: ["model": "kimi-k2", "plan_mode": "true", "tower_mode": "true"],
            worktree: KimiWorktreeRequest(sourceBranch: "main", includeLocalChanges: true, useRemote: false)
        )
        #expect(s.id == "wt-s")
        _ = try await client.createSession(directory: "/proj")
        #expect(await transport.requests().count == 4) // 两次 GET /workspaces + 两次 POST /sessions

        let t2 = FakeKimiHTTPTransport()
        await t2.setHandler { req in
            if req.url.path == "/api/v1/workspaces" {
                return FakeKimiHTTP.ok([
                    "items": [["id": "wd_given", "root": "/dir", "kind": "managed"]],
                ])
            }
            #expect(req.url.path == "/api/v1/sessions")
            let body = try #require(req.bodyDict)
            #expect(body["workspace_id"] as? String == "wd_given")
            #expect(body["workspace_root"] as? String == "/dir")
            return FakeKimiHTTP.ok(FakeKimiHTTP.sessionJSON(id: "s-given"))
        }
        let c2 = makeClient(version: "2.11.0", transport: t2)
        _ = try await c2.createSession(workspaceID: "wd_given", directory: "/dir")
        #expect(await t2.requests().count == 2)

        let t3 = FakeKimiHTTPTransport()
        let c3 = makeClient(version: "2.8.5", transport: t3)
        let error = await captureK4Error {
            try await c3.createSession(directory: "/dir", worktree: KimiWorktreeRequest(sourceBranch: "main"))
        }
        #expect((error as? KimiError)?.kind == .unsupportedCapability)
        #expect(error?.localizedDescription.contains("请升级到 2.9.0") == true)
        #expect(await t3.requests().isEmpty)
    }

    @Test("createSession 尽力匹配 workspace 失败不阻塞创建")
    func createSessionWorkspaceLookupFailure() async throws {
        let transport = FakeKimiHTTPTransport()
        await transport.setHandler { req in
            if req.url.path == "/api/v1/workspaces" {
                return FakeKimiHTTP.errEnvelope(50001, "boom", httpStatus: 500)
            }
            let body = try #require(req.bodyDict)
            #expect(body["workspace_root"] as? String == "/solo")
            #expect(body["workspace_id"] == nil)
            return FakeKimiHTTP.ok(FakeKimiHTTP.sessionJSON(id: "solo-s"))
        }
        let client = makeClient(version: "2.10.0", transport: transport)
        let s = try await client.createSession(directory: "/solo")
        #expect(s.id == "solo-s")
    }

    @Test("workspaces 与 registerWorkspace 端点与字段")
    func workspacesAndRegister() async throws {
        let transport = FakeKimiHTTPTransport()
        await transport.setHandler { req in
            #expect(req.url.path == "/api/v1/workspaces")
            if req.method == "GET" {
                return FakeKimiHTTP.ok([
                    "items": [
                        ["id": "wd_1", "root": "/a", "name": "A", "kind": "managed", "additional_dirs": ["/a/sub"]],
                    ],
                ])
            }
            #expect(req.method == "POST")
            let body = try #require(req.bodyDict)
            #expect(body["root"] as? String == "/b")
            #expect(body["name"] as? String == "B")
            #expect((body["idempotency_key"] as? String)?.isEmpty == false)
            return FakeKimiHTTP.ok([
                "id": "wd_2", "root": "/b", "name": "B", "kind": "managed", "additional_dirs": [],
            ])
        }
        let client = makeClient(transport: transport)
        let list = try await client.workspaces()
        #expect(list.first?.additionalDirs == ["/a/sub"])
        let created = try await client.registerWorkspace(root: "/b", name: "B")
        #expect(created.id == "wd_2")
        #expect(created.root == "/b")
    }

    @Test("renameSession / updateProfile / Goal profile helpers")
    func renameAndProfile() async throws {
        let transport = FakeKimiHTTPTransport()
        await transport.setHandler { req in
            #expect(req.method == "POST")
            #expect(req.url.path == "/api/v1/sessions/s1/profile")
            let body = try #require(req.bodyDict)
            if body["title"] as? String == "新标题" {
                #expect(body["agent_config"] == nil)
            }
            return FakeKimiHTTP.ok([
                "session": FakeKimiHTTP.sessionJSON(id: "s1", title: "新标题"),
                "agent": ["status": "idle", "model": "m-x", "swarm_mode": true, "profile_revision": 12],
            ])
        }
        let client = makeClient(transport: transport)
        try await client.renameSession(id: "s1", title: "新标题")

        let profile = try await client.updateProfile(sessionID: "s1", agentConfig: ["model": "m-x"])
        #expect(profile.agent?.model == "m-x")
        #expect(profile.agent?.profileRevision == 12)

        _ = try await client.createGoalProfile(sessionID: "s1", objective: "  完成发布  ")
        let reqs = await transport.requests()
        let goalBody = try #require(reqs[2].bodyDict)
        let goalConfig = try #require(goalBody["agent_config"] as? [String: Any])
        #expect(goalConfig["goal_objective"] as? String == "完成发布")
        #expect(goalConfig["plan_mode"] as? Bool == false)
        #expect(goalConfig["tower_mode"] as? Bool == false)

        _ = try await client.editGoalProfile(sessionID: "s1", objective: "新目标")
        let editBody = try #require(await transport.requests().last?.bodyDict)
        let editConfig = try #require(editBody["agent_config"] as? [String: Any])
        #expect(editConfig["goal_control"] as? String == "edit")

        _ = try await client.controlGoal(sessionID: "s1", control: "pause")
        let ctrlBody = try #require(await transport.requests().last?.bodyDict)
        #expect((ctrlBody["agent_config"] as? [String: Any])?["goal_control"] as? String == "pause")

        let countBefore = await transport.requests().count
        let err = await captureK4Error { try await client.createGoalProfile(sessionID: "s1", objective: "   ") }
        #expect((err as? KimiError)?.code == 40917)
        #expect(await transport.requests().count == countBefore)
    }

    @Test("setArchived / delete / fork / reload / generateTitle 单冒号路径与错误码")
    func sessionActionsRoutes() async throws {
        let transport = FakeKimiHTTPTransport()
        await transport.setHandler { req in
            switch req.url.path {
            case "/api/v1/sessions/s1:archive":
                return FakeKimiHTTP.ok(["archived": true])
            case "/api/v1/sessions/s1:restore":
                return FakeKimiHTTP.ok(FakeKimiHTTP.sessionJSON(id: "s1"))
            case "/api/v1/sessions/s1:delete":
                return FakeKimiHTTP.ok([
                    "deleted": true,
                    "worktree": ["outcome": "failed", "reason": "unknown", "output": "x"],
                ])
            case "/api/v1/sessions/s1:fork":
                return FakeKimiHTTP.ok(FakeKimiHTTP.sessionJSON(id: "forked", title: "Forked"))
            case "/api/v1/sessions/s1:reload":
                return FakeKimiHTTP.ok(FakeKimiHTTP.sessionJSON(id: "s1", title: "Reloaded"))
            case "/api/v1/sessions/s1/title/generate":
                let body = req.bodyDict
                if body?["source"] as? String == "fail" {
                    return FakeKimiHTTP.errEnvelope(40923, "unavailable", httpStatus: 200)
                }
                #expect(body?["force"] as? Bool == true)
                #expect(body?["source"] as? String == "digest")
                return FakeKimiHTTP.ok(["title": "AI Title"])
            default:
                return FakeKimiHTTP.routeNotFound(route: req.url.path)
            }
        }
        let client = makeClient(transport: transport)
        try await client.setArchived(id: "s1", archived: true)
        try await client.setArchived(id: "s1", archived: false)

        let outcome = try await client.deleteSessionDetailed(id: "s1", removeWorktree: true, deleteBranch: true)
        #expect(outcome.deleted)
        #expect(outcome.worktreeOutcome == "failed")
        let delReq = try #require(await transport.requests().first { $0.url.path == "/api/v1/sessions/s1:delete" })
        #expect(delReq.bodyDict?["remove_worktree"] as? Bool == true)
        #expect(delReq.bodyDict?["delete_branch"] as? Bool == true)
        try await client.deleteSession(id: "s1")
        let plainDel = await transport.requests().last
        #expect(plainDel?.bodyDict?["remove_worktree"] as? Bool == false)

        let forked = try await client.forkSession(id: "s1", title: "Forked", turnIndex: 3)
        #expect(forked.id == "forked")
        let forkReq = await transport.requests().last { $0.url.path == "/api/v1/sessions/s1:fork" }
        #expect(forkReq?.bodyDict?["title"] as? String == "Forked")
        #expect(forkReq?.bodyDict?["turn_index"] as? Int == 3)

        let reloaded = try await client.reloadSession(id: "s1")
        #expect(reloaded.title == "Reloaded")

        let title = try await client.generateTitle(id: "s1")
        #expect(title == "AI Title")
        let err = await captureK4Error { try await client.generateTitle(id: "s1", force: true, source: "fail") }
        #expect((err as? KimiError)?.code == 40923)
        #expect((err as? KimiError)?.kind == .titleUnavailable)
    }

    @Test("reloadSession 40901 原样抛 sessionBusy")
    func reloadBusyError() async throws {
        let transport = FakeKimiHTTPTransport()
        await transport.setHandler { _ in FakeKimiHTTP.errEnvelope(40901, "Session busy", httpStatus: 409) }
        let client = makeClient(transport: transport)
        let err = await captureK4Error { try await client.reloadSession(id: "s1") }
        #expect((err as? KimiError)?.code == 40901)
        #expect((err as? KimiError)?.kind == .sessionBusy)
    }

    @Test("archiveBatch / restoreBatch 单冒号、数字计数、>5000 分批与空数组")
    func batchArchiveRestore() async throws {
        let transport = FakeKimiHTTPTransport()
        await transport.setHandler { req in
            let ids = req.bodyDict?["ids"] as? [String] ?? []
            if req.url.path == "/api/v1/sessions:archive" {
                return FakeKimiHTTP.ok(["results": [], "succeeded": ids.count, "failed": 0])
            }
            if req.url.path == "/api/v1/sessions:restore" {
                return FakeKimiHTTP.ok(["results": [], "succeeded": max(0, ids.count - 1), "failed": min(1, ids.count)])
            }
            return FakeKimiHTTP.routeNotFound(route: req.url.path)
        }
        let client = makeClient(transport: transport)
        let r = try await client.archiveBatch(ids: ["a", "b", "c"])
        #expect(r.succeeded == 3 && r.failed == 0)
        let rr = try await client.restoreBatch(ids: ["a", "b"])
        #expect(rr.succeeded == 1 && rr.failed == 1)

        let many = (0..<6200).map { "id\($0)" }
        let big = try await client.archiveBatch(ids: many)
        #expect(big.succeeded == 6200)
        let reqs = await transport.requests()
        let archiveReqs = reqs.filter { $0.url.path == "/api/v1/sessions:archive" }
        #expect(archiveReqs.count == 3)
        #expect(archiveReqs[1].bodyDict?["ids"] as? [String] == Array(many.prefix(5000)))
        #expect((archiveReqs[2].bodyDict?["ids"] as? [String])?.count == 1200)

        await transport.reset()
        let empty = try await client.archiveBatch(ids: [])
        #expect(empty.succeeded == 0 && empty.failed == 0)
        #expect(await transport.requests().isEmpty)
    }

    @Test("importableSessions 与 importSessions 2.10 门、单冒号与 q/limit/next_cursor 字段")
    func importEndpoints() async throws {
        let tOld = FakeKimiHTTPTransport()
        let cOld = makeClient(version: "2.9.5", transport: tOld)
        let gateErr = await captureK4Error { _ = try await cOld.importableSessions(target: "cli") }
        #expect((gateErr as? KimiError)?.kind == .unsupportedCapability)
        #expect(await tOld.requests().isEmpty)

        let transport = FakeKimiHTTPTransport()
        await transport.setHandler { req in
            if req.method == "GET" {
                #expect(req.url.path == "/api/v1/sessions:importable")
                #expect(req.queryValue("target") == "desktop")
                #expect(req.queryValue("q") == "foo")
                #expect(req.queryValue("query") == nil)
                #expect(req.queryValue("limit") == "50")
                if req.queryValue("cursor") == nil {
                    return FakeKimiHTTP.ok([
                        "total": 2,
                        "groups": [[
                            "key": "/p", "cwd": "/p", "workspace_id": "wd_1", "total": 1,
                            "items": [[
                                "id": "s1", "title": "S1", "workspace_id": "wd_1",
                                "cwd": "/p", "updated_at": "2026-12-24T00:00:00Z", "archived": false,
                            ]],
                        ]],
                        "next_cursor": "c2",
                    ])
                }
                #expect(req.queryValue("cursor") == "c2")
                return FakeKimiHTTP.ok([
                    "total": 2,
                    "groups": [[
                        "key": "/q", "cwd": "/q", "workspace_id": "wd_2", "total": 1,
                        "items": [[
                            "id": "s2", "title": "S2", "workspace_id": "wd_2",
                            "cwd": "/q", "updated_at": "2026-12-24T00:00:00Z", "archived": true,
                        ]],
                    ]],
                ])
            }
            #expect(req.url.path == "/api/v1/sessions:import")
            #expect(req.bodyDict?["target"] as? String == "desktop")
            #expect(req.bodyDict?["ids"] as? [String] == ["s1", "s2"])
            return FakeKimiHTTP.ok(["results": [], "succeeded": 2, "failed": 0])
        }
        let client = makeClient(version: "2.10.0", transport: transport)
        let page = try await client.importableSessions(target: "desktop", query: "foo", pageSize: 50)
        #expect(page.total == 2)
        #expect(page.groups.count == 2)
        #expect(page.items.map(\.id) == ["s1", "s2"])
        #expect(page.nextCursor == nil)
        #expect(page.items.first?.asSession.id == "s1")

        try await client.importSessions(ids: ["s1", "s2"], target: "desktop")
    }

    @Test("turns 分页路径、before_ordinal 与 scoped 拆解")
    func turnsEndpoint() async throws {
        let transport = FakeKimiHTTPTransport()
        await transport.setHandler { req in
            #expect(req.method == "GET")
            #expect(req.queryValue("page_size") == "20")
            return FakeKimiHTTP.ok([
                "turns": [
                    [
                        "turn_id": "t1", "ordinal": 5, "kind": "agent", "status": "completed",
                        "steps": [], "items": [],
                    ],
                ],
                "has_more": true,
            ])
        }
        let client = makeClient(transport: transport)
        let r = try await client.turns(sessionID: "s1", beforeOrdinal: 10)
        #expect(r.turns.count == 1)
        #expect(r.hasMore)
        #expect(await transport.lastRequest()?.url.path == "/api/v1/sessions/s1/agents/main/turns")
        #expect(await transport.lastRequest()?.queryValue("before_ordinal") == "10")

        _ = try await client.turns(sessionID: "s1::agent-2")
        #expect(await transport.lastRequest()?.url.path == "/api/v1/sessions/s1/agents/agent-2/turns")

        _ = try await client.turns(sessionID: "s1::main")
        #expect(await transport.lastRequest()?.url.path == "/api/v1/sessions/s1/agents/main/turns")
    }
}

private actor CounterBox {
    private var n = 0
    var value: Int { n }
    func increment() -> Int {
        n += 1
        return n
    }
}
