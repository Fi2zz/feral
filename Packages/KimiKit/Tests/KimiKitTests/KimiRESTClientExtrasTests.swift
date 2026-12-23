import Foundation
import Testing
@testable import KimiKit

@Suite("K4 REST Extras / MCP / Worktree / Devices / Usage / Feedback")
struct KimiRESTClientExtrasTests {
    private func makeClient(
        version: String? = "2.11.0",
        capabilities: KimiCapabilities? = nil,
        transport: FakeKimiHTTPTransport
    ) -> KimiRESTClient {
        let http = KimiHTTPClient(endpoint: FakeKimiHTTP.directEndpoint, transport: transport)
        return KimiRESTClient(
            http: http,
            initialMeta: FakeKimiHTTP.meta(version: version, capabilities: capabilities)
        )
    }

    @Test("urlMetadata 2.11 门、8s 超时与 endpointUnavailable per-client 负缓存")
    func urlMetadataRules() async throws {
        let tOld = FakeKimiHTTPTransport()
        let cOld = makeClient(version: "2.10.2", transport: tOld)
        let gateErr = await captureK4Error { _ = try await cOld.urlMetadata(url: "https://a.com") }
        #expect((gateErr as? KimiError)?.kind == .unsupportedCapability)
        #expect(await tOld.requests().isEmpty)

        let transport = FakeKimiHTTPTransport()
        await transport.setHandler { req in
            #expect(req.url.path == "/api/v1/url-metadata")
            #expect(req.queryValue("url") == "https://example.com/post")
            #expect(req.timeout == 8.0)
            return FakeKimiHTTP.ok(["url": "https://example.com/post", "title": "标题", "site_name": "Example"])
        }
        let client = makeClient(version: "2.11.0", transport: transport)
        let r = try await client.urlMetadata(url: "https://example.com/post")
        #expect(r.title == "标题")
        #expect(r.siteName == "Example")
        #expect(r.url == "https://example.com/post")

        // endpointUnavailable 负缓存
        let t404 = FakeKimiHTTPTransport()
        await t404.setHandler { _ in FakeKimiHTTP.routeNotFound(method: "GET", route: "/api/v1/url-metadata") }
        let c404 = makeClient(version: "2.11.0", transport: t404)
        _ = await captureK4Error { _ = try await c404.urlMetadata(url: "https://a.com") }
        _ = await captureK4Error { _ = try await c404.urlMetadata(url: "https://b.com") }
        #expect(await t404.requests().count == 1)
    }

    @Test("uiPreferences / patch / :import / setSessionPinned add-remove 裸 ID 与门控")
    func uiPreferencesRules() async throws {
        let tOld = FakeKimiHTTPTransport()
        let cOld = makeClient(version: "2.8.5", transport: tOld)
        let gateErr = await captureK4Error { _ = try await cOld.uiPreferences() }
        #expect((gateErr as? KimiError)?.kind == .unsupportedCapability)
        #expect(await tOld.requests().isEmpty)

        let transport = FakeKimiHTTPTransport()
        await transport.setHandler { req in
            #expect(req.percentEncodedPathOnly.contains("::") == false)
            #expect(req.percentEncodedPathOnly.contains("%3A") == false)
            switch (req.method, req.url.path) {
            case ("GET", "/api/v1/ui-preferences"):
                return FakeKimiHTTP.ok(["revision": 7, "values": ["sidebar.pinned_sessions": ["a"]]])
            case ("PATCH", "/api/v1/ui-preferences"):
                if req.bodyDict?["client_id"] as? String == "reject" {
                    return KimiHTTPResponse(statusCode: 405, headers: [:], body: Data())
                }
                #expect(req.bodyDict?["client_id"] as? String == "client-1")
                return FakeKimiHTTP.ok(["revision": 8, "changed": [:]])
            case ("POST", "/api/v1/ui-preferences:import"):
                #expect(req.bodyDict?["client_id"] as? String == "client-1")
                #expect(req.bodyDict?["values"] != nil)
                return FakeKimiHTTP.ok(["revision": 9, "imported": [], "skipped": []])
            default:
                return FakeKimiHTTP.routeNotFound(method: req.method, route: req.url.path)
            }
        }
        let client = makeClient(version: "2.9.0", transport: transport)
        let prefs = try await client.uiPreferences()
        #expect(prefs.revision == 7)
        #expect(prefs.values["sidebar.pinned_sessions"] != nil)

        let rev = try await client.patchUIPreferences(
            ops: [["op": "set", "key": "composer.running_send_mode", "value": "steer"]],
            clientID: "client-1"
        )
        #expect(rev == 8)

        try await client.setSessionPinned(sessionID: "s1", pinned: true, clientID: "client-1")
        let addBody = try #require(await transport.lastRequest()?.bodyDict)
        let addOps = try #require(addBody["ops"] as? [[String: Any]])
        #expect(addOps.first?["op"] as? String == "add")
        #expect(addOps.first?["key"] as? String == "sidebar.pinned_sessions")
        #expect(addOps.first?["value"] as? String == "s1")

        try await client.setSessionPinned(sessionID: "s1", pinned: false, clientID: "client-1")
        let remBody = try #require(await transport.lastRequest()?.bodyDict)
        let remOps = try #require(remBody["ops"] as? [[String: Any]])
        #expect(remOps.first?["op"] as? String == "remove")
        #expect(remOps.first?["value"] as? String == "s1")

        try await client.importUIPreferences(values: ["k": .string("v")], clientID: "client-1")

        // PATCH 被边缘拒绝（405 非信封）原样抛 .endpointUnavailable 不吞
        let patchErr = await captureK4Error {
            try await client.patchUIPreferences(ops: [["op": "remove"]], clientID: "reject")
        }
        #expect((patchErr as? KimiError)?.kind == .endpointUnavailable)
    }

    @Test("mcpEntries 与 setMCPEntryEnabled 门控及 servers 配置 enabled（不叫 connected）")
    func mcpRules() async throws {
        let tOld = FakeKimiHTTPTransport()
        let cOld = makeClient(version: "2.10.0", transport: tOld)
        let gateErr = await captureK4Error { try await cOld.setMCPEntryEnabled(target: ["scope": "global"], name: "m", enabled: false) }
        #expect((gateErr as? KimiError)?.kind == .unsupportedCapability)
        #expect(await tOld.requests().isEmpty)

        let transport = FakeKimiHTTPTransport()
        await transport.setHandler { req in
            switch req.url.path {
            case "/api/v1/mcp/entries":
                return FakeKimiHTTP.ok([
                    "servers": [
                        [
                            "name": "m1", "source": "custom", "scope": "global", "transport": "stdio",
                            "summary": "cmd", "enabled": true, "editable": true, "managed": false,
                        ],
                        [
                            "name": "m2", "source": "custom", "scope": "project", "project_id": "wd_1",
                            "transport": "http", "summary": "url", "enabled": false, "editable": true, "managed": false,
                        ],
                    ],
                ])
            case "/api/v1/mcp/entries:set-enabled":
                #expect(req.method == "POST")
                #expect(req.percentEncodedPathOnly == "/api/v1/mcp/entries:set-enabled")
                let body = try #require(req.bodyDict)
                #expect(body["name"] as? String == "m1")
                #expect(body["enabled"] as? Bool == false)
                #expect(body["target"] as? [String: String] == ["scope": "global"])
                return FakeKimiHTTP.ok([
                    "name": "m1", "source": "custom", "scope": "global", "transport": "stdio",
                    "summary": "cmd", "enabled": false, "editable": true, "managed": false,
                ])
            case "/api/v1/mcp/servers":
                return FakeKimiHTTP.ok([
                    [
                        "name": "srv-a",
                        "config": ["transport": "stdio", "command": "cmd", "enabled": false],
                        "source": "global",
                        "origin": "user",
                        "mutable": true,
                    ],
                    [
                        "name": "srv-b",
                        "config": ["transport": "http", "url": "https://x", "enabled": true],
                        "source": "plugin",
                        "origin": "plugin",
                        "mutable": false,
                    ],
                ])
            default:
                return FakeKimiHTTP.routeNotFound(route: req.url.path)
            }
        }
        let client = makeClient(version: "2.10.1", transport: transport)
        let entries = try await client.mcpEntries()
        #expect(entries.count == 2)
        #expect(entries.first?.editTarget == ["scope": "global"])
        #expect(entries.last?.editTarget == ["scope": "project", "project_id": "wd_1"])

        try await client.setMCPEntryEnabled(target: ["scope": "global"], name: "m1", enabled: false)

        let servers = try await client.mcpServersConfig()
        #expect(servers.map(\.name) == ["srv-a", "srv-b"])
        #expect(servers[0].enabled == false)
        #expect(servers[1].enabled == true)
        #expect(servers[0].mutable == true)
        #expect(servers[0].source == "global")
    }

    @Test("workspace trust、additional_dirs 与 worktree 全端点")
    func workspaceTrustAndWorktree() async throws {
        let tOld = FakeKimiHTTPTransport()
        let cOld = makeClient(version: "2.8.5", transport: tOld)
        let gateErr = await captureK4Error { _ = try await cOld.worktreeAction(sessionID: "s1", action: "retry") }
        #expect((gateErr as? KimiError)?.kind == .unsupportedCapability)

        let transport = FakeKimiHTTPTransport()
        await transport.setHandler { req in
            #expect(req.percentEncodedPathOnly.contains("::") == false)
            #expect(req.percentEncodedPathOnly.contains("%3A") == false)
            switch (req.method, req.url.path) {
            case ("POST", "/api/v1/workspaces/wd_1/trust"):
                return FakeKimiHTTP.ok(["trusted": true])
            case ("GET", "/api/v1/workspaces/wd_1/trust"):
                return FakeKimiHTTP.ok(["trusted": true])
            case ("PATCH", "/api/v1/workspaces/wd_1"):
                #expect(req.bodyDict?["additional_dirs"] as? [String] == ["/extra"])
                return FakeKimiHTTP.ok([
                    "id": "wd_1", "root": "/p", "additional_dirs": ["/extra"], "kind": "managed",
                ])
            case ("GET", "/api/v1/workspaces/wd_1/git/branches"):
                return FakeKimiHTTP.ok([
                    "is_repo": true, "head_branch": "main", "dirty": true, "remotes": ["origin"],
                    "branches": [["name": "main", "committed_at": "2026-12-24T00:00:00Z", "remote_ref": "origin/main"]],
                ])
            case ("POST", "/api/v1/sessions/s1/worktree:retry"):
                #expect(req.bodyDict?["use_remote"] as? Bool == true)
                return FakeKimiHTTP.ok(FakeKimiHTTP.sessionJSON(id: "s1"))
            case ("POST", "/api/v1/sessions/s1/worktree:cancel"),
                 ("POST", "/api/v1/sessions/s1/worktree:use_local"),
                 ("POST", "/api/v1/sessions/s1/worktree:recreate"):
                return FakeKimiHTTP.ok(FakeKimiHTTP.sessionJSON(id: "s1"))
            case ("POST", "/api/v1/worktrees:inspect"):
                return FakeKimiHTTP.ok([
                    "items": [[
                        "path": "/wt/1", "branch": "kimi/x", "uncommitted_files": 2, "unpushed_commits": 1,
                        "sessions": [["id": "s1", "title": "S1", "archived": false, "busy": false]],
                    ]],
                    "errors": [:],
                ])
            case ("GET", "/api/v1/worktrees"):
                return FakeKimiHTTP.ok([
                    "items": [[
                        "path": "/wt/1", "name": "wt1", "repo_root": "/repo", "origin": "product",
                        "size_bytes": 2048, "branch": "kimi/x",
                        "sessions": [["id": "s1", "title": "S1", "archived": false, "busy": true]],
                    ]],
                    "total_size_bytes": 2048,
                ])
            case ("POST", "/api/v1/worktrees:remove"):
                #expect(req.bodyDict?["path"] as? String == "/wt/1")
                #expect(req.bodyDict?["delete_branch"] as? Bool == true)
                return FakeKimiHTTP.ok(["removed": true, "branch_deleted": true])
            default:
                return FakeKimiHTTP.routeNotFound(method: req.method, route: req.url.path)
            }
        }
        let client = makeClient(version: "2.10.0", transport: transport)
        try await client.trustWorkspace(id: "wd_1")
        #expect(try await client.workspaceTrust(id: "wd_1"))
        let ws = try await client.updateWorkspaceAdditionalDirs(id: "wd_1", dirs: ["/extra"])
        #expect(ws.additionalDirs == ["/extra"])

        let branches = try await client.worktreeBranches(workspaceID: "wd_1")
        #expect(branches.isRepo && branches.headBranch == "main" && branches.dirty)
        #expect(branches.branches.first?.name == "main")

        _ = try await client.worktreeAction(sessionID: "s1", action: "retry", body: ["use_remote": true])
        _ = try await client.worktreeAction(sessionID: "s1", action: "cancel")
        _ = try await client.worktreeAction(sessionID: "s1", action: "use_local")
        _ = try await client.worktreeAction(sessionID: "s1", action: "recreate")

        // 非法 action 本地拒绝不发请求
        let beforeBad = await transport.requests().count
        let badActionErr = await captureK4Error {
            _ = try await client.worktreeAction(sessionID: "s1", action: "bad/action")
        }
        #expect(badActionErr != nil)
        #expect(await transport.requests().count == beforeBad)

        let inspected = try await client.worktreeInspect(paths: ["/wt/1"])
        #expect(inspected.first?.uncommittedFiles == 2)
        #expect(inspected.first?.unpushedCommits == 1)
        #expect(try await client.worktreeInspect(paths: []).isEmpty)

        let list = try await client.worktreeList()
        #expect(list.first?.repoRoot == "/repo")
        #expect(list.first?.sizeBytes == 2048)

        let removed = try await client.worktreeRemove(path: "/wt/1", deleteBranch: true)
        #expect(removed.removed && removed.branchDeleted)
    }

    @Test("authStatus 解析 modelsReady 与 managedProvider")
    func authStatusRules() async throws {
        let transport = FakeKimiHTTPTransport()
        let authenticated = LockedBox(true)
        await transport.setHandler { req in
            #expect(req.url.path == "/api/v1/auth")
            let auth = await authenticated.value
            return FakeKimiHTTP.ok([
                "models_ready": auth,
                "providers_count": 1,
                "managed_provider": auth ? ["name": "kimi", "status": "authenticated"] : NSNull(),
            ])
        }
        let client = makeClient(transport: transport)
        let s1 = try await client.authStatus()
        #expect(s1.modelsReady && s1.isManagedAuthenticated)
        #expect(s1.managedProviderName == "kimi")
        await authenticated.set(false)
        let s2 = try await client.authStatus()
        #expect(!s2.modelsReady && !s2.isManagedAuthenticated)
        #expect(s2.managedProviderName == nil)
    }

    @Test("remoteControl 设备 KAP 代理四个端点（PATCH/DELETE/POST 返回 {ok:true}）")
    func remoteControlDevicesRoutes() async throws {
        let transport = FakeKimiHTTPTransport()
        await transport.setHandler { req in
            #expect(req.percentEncodedPathOnly.contains("%3A") == false)
            switch (req.method, req.url.path) {
            case ("GET", "/api/v1/remote-control/devices"):
                return FakeKimiHTTP.ok([
                    "devices": [[
                        "device_id": "dev-1", "alias": "MacBook", "status": "online", "platform": "darwin",
                        "client_version": "2.11.0", "local_base_url": "http://127.0.0.1:1234",
                        "created_at": "2026-12-24T00:00:00Z", "updated_at": "2026-12-24T00:00:00Z",
                        "last_remote_access_at": "2026-12-24T00:00:00Z",
                    ]],
                    "max_devices": 3,
                ])
            case ("PATCH", "/api/v1/remote-control/devices/dev-1"):
                #expect(req.bodyDict?["alias"] as? String == "新别名")
                return FakeKimiHTTP.ok(["ok": true])
            case ("POST", "/api/v1/remote-control/devices/dev-2/deactivate"):
                return FakeKimiHTTP.ok(["ok": true])
            case ("DELETE", "/api/v1/remote-control/devices/dev-2"):
                return FakeKimiHTTP.ok(["ok": true])
            default:
                return FakeKimiHTTP.routeNotFound(method: req.method, route: req.url.path)
            }
        }
        let client = makeClient(transport: transport)
        let list = try await client.remoteControlDevices()
        #expect(list.maxDevices == 3)
        #expect(list.devices.first?.id == "dev-1")
        #expect(list.devices.first?.isOnline == true)

        try await client.renameRemoteControlDevice(id: "dev-1", alias: "新别名")
        try await client.deactivateRemoteControlDevice(id: "dev-2")
        try await client.deleteRemoteControlDevice(id: "dev-2")
    }

    @Test("tools 一定带 session_id query 并解析 mcp_server_id/active")
    func toolsRoute() async throws {
        let transport = FakeKimiHTTPTransport()
        await transport.setHandler { req in
            #expect(req.url.path == "/api/v1/tools")
            #expect(req.queryValue("session_id") == "s1")
            return FakeKimiHTTP.ok([
                "tools": [
                    ["name": "Bash", "description": "shell", "input_schema": NSNull(), "source": "builtin", "active": true],
                    ["name": "mcp_x", "description": "mcp", "input_schema": NSNull(), "source": "mcp", "mcp_server_id": "srv-1", "active": false],
                ],
            ])
        }
        let client = makeClient(transport: transport)
        let tools = try await client.tools(sessionID: "s1::main")
        #expect(tools.count == 2)
        #expect(tools.last?.mcpServerId == "srv-1")
        #expect(tools.last?.active == false)
    }

    @Test("fetchKAPUsage 与 quota reset-cards 路由、门控及 kind:error 原样 JSONValue 返回")
    func usageAndResetCards() async throws {
        let tOld = FakeKimiHTTPTransport()
        let cOld = makeClient(version: "2.10.5", transport: tOld)
        let gateErr = await captureK4Error { _ = try await cOld.quotaResetCards() }
        #expect((gateErr as? KimiError)?.kind == .unsupportedCapability)
        #expect(await tOld.requests().isEmpty)

        let transport = FakeKimiHTTPTransport()
        await transport.setHandler { req in
            #expect(req.percentEncodedPathOnly.contains("::") == false)
            switch req.url.path {
            case "/api/v1/oauth/usage":
                #expect(req.queryValue("provider") == "kimi" || req.queryValue("provider") == nil)
                return FakeKimiHTTP.ok(["kind": "ok", "quota": ["usages": [:]]])
            case "/api/v1/oauth/quota-reset-cards":
                #expect(req.queryValue("page_size") == "50")
                #expect(req.queryValue("language") == "zh")
                return FakeKimiHTTP.ok(["kind": "ok", "available_cards": [], "history_cards": []])
            case "/api/v1/oauth/quota-reset-cards/c1/eligibility":
                return FakeKimiHTTP.ok(["kind": "ok", "usable": true, "reason": "none"])
            case "/api/v1/oauth/quota-reset-cards/c1/use":
                #expect(req.method == "POST")
                #expect(req.bodyDict?["language"] as? String == "zh")
                return FakeKimiHTTP.ok([
                    "kind": "error", "message": "card used", "error_code": "card_used",
                ])
            default:
                return FakeKimiHTTP.routeNotFound(route: req.url.path)
            }
        }
        let client = makeClient(version: "2.11.0", transport: transport)
        let usage = try await client.fetchKAPUsage(provider: "kimi")
        #expect(usage["kind"]?.stringValue == "ok")
        #expect(try await client.fetchKAPUsageJSON(provider: nil) != .null)

        let cards = try await client.quotaResetCards(pageSize: 50)
        #expect(cards["kind"]?.stringValue == "ok")
        let elig = try await client.quotaResetCardEligibility(cardID: "c1")
        #expect(elig["usable"]?.boolValue == true)

        // kind:error 外层 code=0：K4 原样返回 JSONValue 交给 K7 判 kind 映射错误
        let useResult = try await client.useQuotaResetCard(cardID: "c1")
        #expect(useResult["kind"]?.stringValue == "error")
        #expect(useResult["error_code"]?.stringValue == "card_used")
    }

    @Test("feedback POST/PATCH 字段与 content 空省略、feedback_form config 解包")
    func feedbackRoutes() async throws {
        let transport = FakeKimiHTTPTransport()
        await transport.setHandler { req in
            switch (req.method, req.url.path) {
            case ("POST", "/api/v1/feedback"):
                let body = try #require(req.bodyDict)
                #expect(body["kind"] as? String == "turn")
                #expect(body["session_id"] as? String == "s1")
                #expect(body["turn_id"] as? String == "t-1")
                #expect(body["client"] as? String == "web")
                #expect(body["reply_id"] as? String == "item-1")
                #expect(body["rating"] as? String == "up")
                return FakeKimiHTTP.ok(["feedback_id": 42])
            case ("PATCH", "/api/v1/feedback/42"):
                let body = try #require(req.bodyDict)
                let kind = body["kind"] as? String
                if kind == "cancel" {
                    #expect(body["reasons"] == nil)
                } else {
                    #expect(kind == "details")
                    if let content = body["content"] {
                        #expect(content as? String == "具体内容")
                    } else {
                        #expect(req.bodyDict?["content"] == nil)
                    }
                }
                return FakeKimiHTTP.ok(["feedback_id": 42])
            case ("GET", "/api/v1/client-configs/feedback_form"):
                if req.queryValue("empty") == "1" {
                    return FakeKimiHTTP.ok(["name": "feedback_form", "config": NSNull()])
                }
                return FakeKimiHTTP.ok([
                    "name": "feedback_form",
                    "config": ["reply_reasons": ["negative": []]],
                ])
            default:
                return FakeKimiHTTP.routeNotFound(method: req.method, route: req.url.path)
            }
        }
        let client = makeClient(transport: transport)
        let fid = try await client.feedbackCreateTurn(
            sessionID: "s1::main", turnID: "t-1", replyID: "item-1", rating: "up"
        )
        #expect(fid == 42)
        try await client.feedbackCancel(id: 42)
        try await client.feedbackDetails(id: 42, reasons: ["incorrect"], content: "具体内容")
        try await client.feedbackDetails(id: 42, reasons: ["slow"], content: "")

        let form = try await client.feedbackFormConfig()
        #expect(form?["reply_reasons"] != nil)
    }
}

private actor LockedBox<T: Sendable> {
    private var v: T
    init(_ initial: T) { self.v = initial }
    var value: T { v }
    func set(_ newValue: T) { v = newValue }
}

@Suite("K4 REST 全局 URL 安全铁律")
struct KimiRESTClientGlobalSafetyTests {
    @Test("全端点扫荡 + 恶意/含 :: 输入：所有请求 URL 无 ::、无 %3A、无双重 /api/v1")
    func allRoutesHaveCleanSingleColonPaths() async throws {
        // 通用假服务端：按路径后缀/特征给出最小合法 data
        let transport = FakeKimiHTTPTransport()
        await transport.setHandler { req in
            let p = req.url.path
            let m = req.method

            func ok(_ data: Any) -> KimiHTTPResponse { FakeKimiHTTP.ok(data) }

            if p == "/api/v1/meta" {
                return ok([
                    "product": "kimi-code-cli", "server_version": "2.11.0",
                    "kimi_agent_protocol_version": "1.0.0", "home_dir": "/Users/dev",
                    "capabilities": [
                        "fs_query": true, "session_wait": true, "agent_close": true, "session_continue": true,
                    ],
                    "experimental_flags": ["prompt_prediction": true],
                ])
            }
            if p.hasSuffix("/interactions") && m == "GET" { return ok(["items": []]) }
            if p.contains("/interactions/") { return ok(["outcome": "approved"]) }
            if p.hasSuffix("/prompts") && m == "GET" { return ok(["active": NSNull(), "queued": []]) }
            if p.hasSuffix("/prompts") && m == "POST" {
                return ok(["prompt_id": "p", "status": "running", "content": []])
            }
            if p.contains("/prompts/") && m == "PUT" {
                return ok(["prompt_id": "p", "submitted": true])
            }
            if p.hasSuffix(":compact") { return ok(["accepted_as": "compact", "prompt_id": "pc"]) }
            if p.hasSuffix(":undo") { return ok(["removed_turn_ids": []]) }
            if p.hasSuffix(":btw") { return ok(["agent_id": "a-btw"]) }
            if p.hasSuffix(":cancel") { return ok(["cancelled": true]) }
            if p.hasSuffix(":continue") { return ok(["continued": true]) }
            if p.hasSuffix(":wait") {
                return ok(["session": FakeKimiHTTP.sessionJSON(), "pending_interactions": [], "timed_out": false])
            }
            if p.hasSuffix(":predict-prompt") { return ok(["prediction": NSNull()]) }
            if p.hasSuffix(":cancel-prompt-prediction") { return ok(["cancelled": true]) }
            if p.hasSuffix(":takeover") { return ok(["taken_over": true]) }
            if p.hasSuffix(":close") { return ok(["closed": true]) }
            if p.hasSuffix(":abort") { return ok(["aborted": true]) }
            if p.hasSuffix(":move") || p.hasSuffix(":steer") { return ok(["aborted": true, "steered": true, "prompt_ids": ["x"]]) }
            if p.hasSuffix("/context/summary") { return ok(["tokens": ["used": 1], "groups": []]) }
            if p.contains("/context/items") {
                if p.hasSuffix("/it") {
                    return ok(["parts": [], "id": "it"])
                }
                return ok(["tools": [], "items": [], "total": 0, "has_more": false])
            }
            if p.hasSuffix("/warnings") { return ok(["warnings": []]) }
            if p.hasSuffix("/skills") && m == "GET" { return ok(["skills": []]) }
            if p.contains(":activate") { return ok(["activated": true, "skill_name": "sk"]) }
            if p.hasSuffix("fs:list") { return ok(["items": [], "truncated": false]) }
            if p.hasSuffix("fs:read") {
                return ok([
                    "path": ".", "content": "", "encoding": "utf-8", "size": 0,
                    "truncated": false, "etag": "", "mime": "text/plain", "is_binary": false,
                ])
            }
            if p.hasSuffix("fs:search") || p.hasSuffix("fs:suggest") { return ok(["items": [], "truncated": false]) }
            if p.hasSuffix("fs:grep") { return ok(["files": [], "files_scanned": 0, "truncated": false, "elapsed_ms": 0]) }
            if p.hasSuffix("fs:git_status") {
                return ok(["branch": "main", "ahead": 0, "behind": 0, "entries": [:], "additions": 0, "deletions": 0])
            }
            if p.hasSuffix("fs:diff") { return ok(["path": ".", "diff": "", "truncated": false]) }
            if p.hasSuffix("fs:stat") { return ok(["path": "a", "name": "a", "kind": "file", "size": 1]) }
            if p == "/api/v1/fs:browse" { return ok(["path": "/", "parent": NSNull(), "entries": []]) }
            if p == "/api/v1/fs:mkdir" { return ok(["path": "/x"]) }
            if p.hasSuffix("fs:mkdir") { return ok(["path": "x", "name": "x", "kind": "directory"]) }
            if p == "/api/v1/fs:home" { return ok(["home": "/Users/dev", "recent_roots": []]) }
            if p == "/api/v1/fs:content" && m == "GET" {
                return KimiHTTPResponse(statusCode: 200, headers: [:], body: Data("hi".utf8))
            }
            if p == "/api/v1/fs:content" && m == "PUT" {
                return ok(["revision": String(repeating: "0", count: 64)])
            }
            if p.hasSuffix(":download") || p.contains("/media/") || (p.hasPrefix("/api/v1/files/") && m == "GET") {
                return KimiHTTPResponse(statusCode: 200, headers: [:], body: Data([1, 2, 3]))
            }
            if p == "/api/v1/files" && m == "POST" {
                return ok(["id": "f1", "name": "a", "media_type": "text/plain", "size": 1])
            }
            if p.hasPrefix("/api/v1/files/") && m == "DELETE" { return ok(["deleted": true]) }
            if p.hasSuffix("/file-history/changes") { return ok(["changes": [], "recorded": false]) }
            if p.hasSuffix("/file-history/content") { return ok(["content": NSNull()]) }
            if p.hasSuffix("/export") {
                return KimiHTTPResponse(
                    statusCode: 200, headers: ["Content-Type": "application/zip"],
                    body: Data([0x50, 0x4B, 0x03, 0x04, 1])
                )
            }
            if p.hasSuffix("/models") { return ok(["items": []]) }
            if p.hasSuffix("/profile") {
                return ok(["session": FakeKimiHTTP.sessionJSON(), "agent": [:]])
            }
            if p == "/api/v1/sessions" && m == "GET" { return ok(["items": []]) }
            if p == "/api/v1/sessions" && m == "POST" { return ok(FakeKimiHTTP.sessionJSON()) }
            if p == "/api/v1/sessions:archive" || p == "/api/v1/sessions:restore" {
                return ok(["results": [], "succeeded": 1, "failed": 0])
            }
            if p == "/api/v1/sessions:importable" { return ok(["total": 0, "groups": []]) }
            if p == "/api/v1/sessions:import" { return ok(["results": [], "succeeded": 1, "failed": 0]) }
            if p.hasSuffix(":fork") || p.hasSuffix(":reload") { return ok(FakeKimiHTTP.sessionJSON()) }
            if p.hasSuffix("/title/generate") { return ok(["title": "t"]) }
            if p.hasSuffix(":archive") || p.hasSuffix(":restore") || p.hasSuffix(":delete") {
                return ok(["deleted": true])
            }
            if p.hasSuffix("/turns") { return ok(["turns": [], "has_more": false]) }
            if p == "/api/v1/workspaces" && m == "GET" { return ok(["items": []]) }
            if p == "/api/v1/workspaces" && m == "POST" {
                return ok(["id": "wd_x", "root": "/x", "kind": "managed"])
            }
            if p.hasSuffix("/trust") { return ok(["trusted": true]) }
            if p.hasPrefix("/api/v1/workspaces/") && m == "PATCH" {
                return ok(["id": "wd_x", "root": "/x", "kind": "managed"])
            }
            if p.contains("/git/branches") {
                return ok(["is_repo": true, "dirty": false, "remotes": [], "branches": []])
            }
            if p.contains("/worktree:") { return ok(FakeKimiHTTP.sessionJSON()) }
            if p == "/api/v1/worktrees:inspect" { return ok(["items": [], "errors": [:]]) }
            if p == "/api/v1/worktrees:remove" { return ok(["removed": true, "branch_deleted": false]) }
            if p == "/api/v1/worktrees" { return ok(["items": []]) }
            if p.hasSuffix("/agents/\(NSNull())") { return ok([:]) }
            if p == "/api/v1/url-metadata" { return ok(["url": "https://a", "title": NSNull(), "site_name": NSNull()]) }
            if p == "/api/v1/ui-preferences" && m == "GET" { return ok(["revision": 0, "values": [:]]) }
            if p == "/api/v1/ui-preferences" && m == "PATCH" { return ok(["revision": 1, "changed": [:]]) }
            if p == "/api/v1/ui-preferences:import" { return ok(["revision": 1]) }
            if p == "/api/v1/mcp/entries" { return ok(["servers": []]) }
            if p == "/api/v1/mcp/entries:set-enabled" { return ok(["ok": true]) }
            if p == "/api/v1/mcp/servers" { return ok([]) }
            if p == "/api/v1/auth" { return ok(["models_ready": true, "providers_count": 1, "managed_provider": NSNull()]) }
            if p == "/api/v1/remote-control/devices" && m == "GET" { return ok(["devices": [], "max_devices": 3]) }
            if p.contains("/remote-control/devices/") { return ok(["ok": true]) }
            if p == "/api/v1/tools" { return ok(["tools": []]) }
            if p == "/api/v1/oauth/usage" { return ok(["kind": "ok"]) }
            if p.contains("/quota-reset-cards") {
                if p.hasSuffix("/use") { return ok(["kind": "ok"]) }
                if p.hasSuffix("/eligibility") { return ok(["kind": "ok"]) }
                return ok(["kind": "ok"])
            }
            if p == "/api/v1/feedback" && m == "POST" { return ok(["feedback_id": 1]) }
            if p.hasPrefix("/api/v1/feedback/") { return ok(["feedback_id": 1]) }
            if p == "/api/v1/client-configs/feedback_form" { return ok(["name": "feedback_form", "config": NSNull()]) }

            // 其余按 session 详情兜底
            if p.hasPrefix("/api/v1/sessions/") && m == "GET" { return ok(FakeKimiHTTP.sessionJSON()) }
            return FakeKimiHTTP.routeNotFound(method: m, route: p)
        }

        let http = KimiHTTPClient(endpoint: FakeKimiHTTP.directEndpoint, transport: transport)
        let client = KimiRESTClient(
            http: http,
            initialMeta: FakeKimiHTTP.meta(
                version: "2.11.0",
                capabilities: KimiCapabilities(fsQuery: true, sessionWait: true, agentClose: true, sessionContinue: true),
                flags: ["prompt_prediction": true]
            )
        )

        var failures: [String] = []
        func run(_ label: String, _ op: () async throws -> Any?) async {
            do {
                _ = try await op()
            } catch {
                failures.append("\(label): \(error)")
            }
        }

        await run("info") { try await client.info() }
        await run("models") { try await client.models() }
        await run("sessions") { try await client.sessions() }
        await run("sessionsPage") { try await client.sessionsPage() }
        await run("session") { try await client.session(id: "s1") }
        await run("searchSessions") { try await client.searchSessions(query: "q") }
        await run("createSession") { try await client.createSession(directory: "/d") }
        await run("workspaces") { try await client.workspaces() }
        await run("registerWorkspace") { try await client.registerWorkspace(root: "/r", name: nil) }
        await run("renameSession") { try await client.renameSession(id: "s1", title: "t") }
        await run("updateProfile") { try await client.updateProfile(sessionID: "s1", agentConfig: ["model": "m"]) }
        await run("setArchived") { try await client.setArchived(id: "s1", archived: true) }
        await run("deleteSessionDetailed") { try await client.deleteSessionDetailed(id: "s1", removeWorktree: true, deleteBranch: true) }
        await run("deleteSession") { try await client.deleteSession(id: "s1") }
        await run("createGoalProfile") { try await client.createGoalProfile(sessionID: "s1", objective: "obj") }
        await run("editGoalProfile") { try await client.editGoalProfile(sessionID: "s1", objective: "obj2") }
        await run("controlGoal") { try await client.controlGoal(sessionID: "s1", control: "pause") }
        await run("forkSession") { try await client.forkSession(id: "s1", title: "t", turnIndex: 1) }
        await run("archiveBatch") { try await client.archiveBatch(ids: ["s1"]) }
        await run("restoreBatch") { try await client.restoreBatch(ids: ["s1"]) }
        await run("reloadSession") { try await client.reloadSession(id: "s1") }
        await run("generateTitle") { try await client.generateTitle(id: "s1") }
        await run("importableSessions") { try await client.importableSessions(target: "cli", query: "q") }
        await run("importSessions") { try await client.importSessions(ids: ["s1"], target: "cli") }
        await run("turns-scoped") { try await client.turns(sessionID: "s1::agent-x", agentID: "main") }

        await run("prompt-scoped") { try await client.prompt(KimiPromptSubmission(sessionID: "s1::agent-x", text: "hi")) }
        await run("queueInfo") { try await client.queueInfo(sessionID: "s1") }
        await run("queuedPrompts") { try await client.queuedPrompts(sessionID: "s1") }
        await run("moveQueueItem") { try await client.moveQueueItem(sessionID: "s1::agent-x", promptID: "q1", beforePromptID: nil) }
        await run("steerQueuedPrompts") { try await client.steerQueuedPrompts(sessionID: "s1", promptIDs: ["q1"]) }
        await run("abortQueueItem") { try await client.abortQueueItem(sessionID: "s1", promptID: "q1") }
        await run("abortPrompt") { try await client.abortPrompt(sessionID: "s1", promptID: "q1") }
        await run("cancelSession") { try await client.cancelSession(sessionID: "s1::main", includeBackground: true) }
        await run("continueSession") { try await client.continueSession(sessionID: "s1") }
        await run("compactSession") { try await client.compactSession(sessionID: "s1", instruction: nil) }
        await run("undo") { try await client.undo(sessionID: "s1", turnID: "t1") }
        await run("btw") { try await client.btw(sessionID: "s1") }
        await run("closeAgent") { try await client.closeAgent(sessionID: "s1", agentID: "a1") }
        await run("takeoverSession") { try await client.takeoverSession(sessionID: "s1") }
        await run("waitSession") { try await client.waitSession(sessionID: "s1") }
        await run("predictPrompt") { try await client.predictPrompt(sessionID: "s1", predictionID: "pr", expectedTurnID: 1) }
        await run("cancelPromptPrediction") { try await client.cancelPromptPrediction(sessionID: "s1", predictionID: "pr", reason: "input") }
        await run("contextSummary") { try await client.contextSummary(sessionID: "s1::agent-x", agentID: nil) }
        await run("contextItems") { try await client.contextItems(sessionID: "s1", roles: ["tool"]) }
        await run("contextItemDetail") { try await client.contextItemDetail(sessionID: "s1", itemID: "it", agentID: nil) }
        await run("warnings") { try await client.warnings(sessionID: "s1") }

        await run("interactions") { try await client.interactions(sessionID: "s1::sub") }
        await run("replyApproval-action") { try await client.replyApproval(sessionID: "s1::sub", interactionID: "i1", action: .approveOnce()) }
        await run("replyApproval-plan") { try await client.replyApproval(sessionID: "s1", interactionID: "i1", planAction: .approve) }
        await run("replyQuestion") { try await client.replyQuestion(sessionID: "s1", interactionID: "q1", body: KimiQuestionLogic.dismissBody()) }

        await run("skills") { try await client.skills(sessionID: "s1", workspaceID: "wd_1") }
        await run("activateSkill") { try await client.activateSkill(sessionID: "s1", name: "my skill", args: "x") }

        await run("listFiles") { try await client.listFiles(sessionID: "s1") }
        await run("readFile") { try await client.readFile(sessionID: "s1", path: "/a") }
        await run("searchFiles") { try await client.searchFiles(sessionID: "s1", workspace: nil, query: "q") }
        await run("suggestFiles") { try await client.suggestFiles(workspace: "/w", query: "q") }
        await run("grepFiles") { try await client.grepFiles(sessionID: "s1", pattern: "p") }
        await run("gitStatus") { try await client.gitStatus(sessionID: "s1") }
        await run("fileDiff") { try await client.fileDiff(sessionID: "s1", path: "a") }
        await run("fileStat") { try await client.fileStat(sessionID: "s1", path: "a") }
        await run("fileSize") { try await client.fileSize(sessionID: "s1", path: "a") }
        await run("browseDirectories") { try await client.browseDirectories(path: "/") }
        await run("createDirectory") { try await client.createDirectory(path: "/x") }
        await run("mkdirInSession") { try await client.mkdirInSession(sessionID: "s1", path: "x", recursive: true) }
        await run("downloadMedia") { try await client.downloadMedia(sessionID: "s1", fileID: "f1", maxBytes: 10) }
        await run("downloadFile") { try await client.downloadFile(fileID: "f1", range: "bytes=0-1") }
        await run("downloadWorkspaceFile") { try await client.downloadWorkspaceFile(sessionID: "s1", relPath: "a/b.txt") }
        await run("agentsMDFile") { try await client.agentsMDFile() }
        await run("saveAgentsMD") { try await client.saveAgentsMD(path: "/Users/dev/AGENTS.md", content: "hi", expectedRevision: String(repeating: "0", count: 64)) }
        await run("fileHistoryChanges") { try await client.fileHistoryChanges(sessionID: "s1", turnNumber: 1) }
        await run("fileHistoryContent") { try await client.fileHistoryContent(sessionID: "s1", turnNumber: 1, path: "a", phase: "start") }
        await run("exportSessionArchive") { try await client.exportSessionArchive(sessionID: "s1") }

        await run("urlMetadata") { try await client.urlMetadata(url: "https://a") }
        await run("uiPreferences") { try await client.uiPreferences() }
        await run("patchUIPreferences") { try await client.patchUIPreferences(ops: [["op": "unset", "key": "k"]], clientID: "c") }
        await run("importUIPreferences") { try await client.importUIPreferences(values: ["k": .string("v")], clientID: "c") }
        await run("setSessionPinned") { try await client.setSessionPinned(sessionID: "s1", pinned: true, clientID: "c") }
        await run("mcpEntries") { try await client.mcpEntries() }
        await run("setMCPEntryEnabled") { try await client.setMCPEntryEnabled(target: ["scope": "global"], name: "m", enabled: true) }
        await run("mcpServersConfig") { try await client.mcpServersConfig() }
        await run("trustWorkspace") { try await client.trustWorkspace(id: "wd_1") }
        await run("workspaceTrust") { try await client.workspaceTrust(id: "wd_1") }
        await run("updateWorkspaceAdditionalDirs") { try await client.updateWorkspaceAdditionalDirs(id: "wd_1", dirs: ["/a"]) }
        await run("worktreeBranches") { try await client.worktreeBranches(workspaceID: "wd_1") }
        await run("worktreeAction") { try await client.worktreeAction(sessionID: "s1", action: "retry") }
        await run("worktreeInspect") { try await client.worktreeInspect(paths: ["/w"]) }
        await run("worktreeList") { try await client.worktreeList() }
        await run("worktreeRemove") { try await client.worktreeRemove(path: "/w") }
        await run("authStatus") { try await client.authStatus() }
        await run("remoteControlDevices") { try await client.remoteControlDevices() }
        await run("renameRemoteControlDevice") { try await client.renameRemoteControlDevice(id: "d1", alias: "a") }
        await run("deactivateRemoteControlDevice") { try await client.deactivateRemoteControlDevice(id: "d1") }
        await run("deleteRemoteControlDevice") { try await client.deleteRemoteControlDevice(id: "d1") }
        await run("tools") { try await client.tools(sessionID: "s1::main") }
        await run("fetchKAPUsage") { try await client.fetchKAPUsage(provider: nil) }
        await run("quotaResetCards") { try await client.quotaResetCards() }
        await run("quotaResetCardEligibility") { try await client.quotaResetCardEligibility(cardID: "c1") }
        await run("useQuotaResetCard") { try await client.useQuotaResetCard(cardID: "c1") }
        await run("feedbackCreateTurn") { try await client.feedbackCreateTurn(sessionID: "s1", turnID: "t1", replyID: nil, rating: "up") }
        await run("feedbackCancel") { try await client.feedbackCancel(id: 1) }
        await run("feedbackDetails") { try await client.feedbackDetails(id: 1, reasons: ["incorrect"], content: "x") }
        await run("feedbackFormConfig") { try await client.feedbackFormConfig() }

        #expect(failures.isEmpty, "部分端点调用失败：\(failures.joined(separator: "\n"))")
        let requests = await transport.requests()
        #expect(requests.count >= 100, "实际发出 \(requests.count) 个请求")
        for req in requests {
            let encoded = req.percentEncodedPathOnly
            #expect(!encoded.contains("::"), "双冒号 URL: \(encoded)")
            #expect(!encoded.contains("%3A") && !encoded.contains("%3a"), "百分号编码冒号 URL: \(encoded)")
            #expect(!req.url.path.contains("::"), "url.path 含 :: : \(req.url.path)")
            #expect(!encoded.contains("/api/v1/api/v1"), "重复 /api/v1: \(encoded)")
            #expect(!encoded.contains("//"), "双斜杠路径段: \(encoded)")
        }
        // 专门确认带 :: 的调用确实成功发出了请求（而不是本地提前报错跳过）
        let sessionPaths = requests.map(\.url.path).filter { $0.contains("/api/v1/sessions/") }
        #expect(sessionPaths.contains { $0.contains("agent-x") })
    }
}
