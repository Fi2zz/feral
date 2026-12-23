import Foundation
import Testing
@testable import KimiKit

@Suite("K4 审查后增量修复（C1/I1/I2 + M1-M5）")
struct K4ReviewFixTests {
    private func makeClient(
        version: String? = "2.11.0",
        capabilities: KimiCapabilities? = KimiCapabilities(fsQuery: true),
        homeDir: String? = "/Users/dev",
        transport: FakeKimiHTTPTransport
    ) -> KimiRESTClient {
        let http = KimiHTTPClient(endpoint: FakeKimiHTTP.directEndpoint, transport: transport)
        return KimiRESTClient(
            http: http,
            initialMeta: FakeKimiHTTP.meta(
                version: version,
                capabilities: capabilities,
                homeDir: homeDir
            )
        )
    }

    /// 模拟服务端 application/x-www-form-urlencoded query 解码：`+` → 空格，再 percent decode。
    private func decodeFormUrlEncodedQuery(_ url: URL) -> [String: String] {
        guard let raw = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedQuery else {
            return [:]
        }
        var result: [String: String] = [:]
        for pair in raw.split(separator: "&", omittingEmptySubsequences: false) {
            let kv = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let rawName = String(kv[0])
            let rawValue = kv.count > 1 ? String(kv[1]) : ""
            let name = rawName.replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? rawName
            let value = rawValue.replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? rawValue
            result[name] = value
        }
        return result
    }

    // MARK: - C1: listFiles basePath / absolutePath / fileStat / search paths

    @Test("C1 listFiles basePath 锚定会话 cwd（含缓存）或包含外部目录的 root，absolutePath 不双拼不去重")
    func listFilesAnchorBasePathRules() async throws {
        let transport = FakeKimiHTTPTransport()
        await transport.setHandler { req in
            if req.method == "GET", req.url.path == "/api/v1/sessions/s1" {
                return FakeKimiHTTP.ok(FakeKimiHTTP.sessionJSON(id: "s1", workspaceId: "wd_1", cwd: "/repo"))
            }
            if req.method == "GET", req.url.path == "/api/v1/workspaces" {
                return FakeKimiHTTP.ok([
                    "items": [[
                        "id": "wd_1", "root": "/repo", "kind": "managed",
                        "additional_dirs": ["/extra"],
                    ]],
                ])
            }
            if req.method == "POST", req.url.path == "/api/v1/sessions/s1/fs:list" {
                let body = try #require(req.bodyDict)
                let target = body["path"] as? String ?? "?"
                switch target {
                case ".":
                    return FakeKimiHTTP.ok([
                        "items": [
                            ["path": "a.swift", "name": "a.swift", "kind": "file"],
                            ["path": "./b.swift", "name": "b.swift", "kind": "file"],
                        ],
                        "truncated": false,
                    ])
                case "/repo/sub", "sub":
                    // 真实 KAP wire：item.path 相对会话 cwd（含子目录前缀 sub/）
                    return FakeKimiHTTP.ok([
                        "items": [["path": "sub/a.swift", "name": "a.swift", "kind": "file"]],
                        "truncated": false,
                    ])
                case "/extra":
                    // additionalDir root 下目标：item.path 相对包含它的 root（/extra）
                    return FakeKimiHTTP.ok([
                        "items": [["path": "sub/deep.txt", "name": "deep.txt", "kind": "file"]],
                        "truncated": false,
                    ])
                case "/outside":
                    return FakeKimiHTTP.ok([
                        "items": [["path": "/outside/x.txt", "name": "x.txt", "kind": "file"]],
                        "truncated": false,
                    ])
                default:
                    return FakeKimiHTTP.routeNotFound(method: req.method, route: req.url.path)
                }
            }
            return FakeKimiHTTP.routeNotFound(method: req.method, route: req.url.path)
        }

        let client = makeClient(transport: transport)

        let rootPage = try await client.listFiles(sessionID: "s1")
        #expect(rootPage.basePath == "/repo")
        #expect(rootPage.absolutePath(for: rootPage.items[0].path) == "/repo/a.swift")
        #expect(rootPage.absolutePath(for: rootPage.items[1].path) == "/repo/b.swift")
        #expect(!rootPage.absolutePath(for: "./b.swift").contains("./"))
        #expect(rootPage.absolutePath(for: "sub//a.swift") == "/repo/sub/a.swift")
        #expect(rootPage.absolutePath(for: "/already/abs.txt") == "/already/abs.txt")

        let absSubPage = try await client.listFiles(sessionID: "s1", path: "/repo/sub")
        #expect(absSubPage.basePath == "/repo")
        #expect(absSubPage.absolutePath(for: absSubPage.items[0].path) == "/repo/sub/a.swift")
        #expect(!absSubPage.absolutePath(for: absSubPage.items[0].path).contains("/sub/sub/"))

        let relSubPage = try await client.listFiles(sessionID: "s1", directory: "sub")
        #expect(relSubPage.basePath == "/repo")
        #expect(relSubPage.absolutePath(for: relSubPage.items[0].path) == "/repo/sub/a.swift")

        let extraPage = try await client.listFiles(sessionID: "s1", path: "/extra")
        #expect(extraPage.basePath == "/extra")
        #expect(extraPage.absolutePath(for: extraPage.items[0].path) == "/extra/sub/deep.txt")

        let outsidePage = try await client.listFiles(sessionID: "s1", path: "/outside")
        #expect(outsidePage.absolutePath(for: outsidePage.items[0].path) == "/outside/x.txt")

        // session cwd 只拉取一次（actor 内缓存）
        let requests = await transport.requests()
        let sessionGets = requests.filter { $0.method == "GET" && $0.url.path == "/api/v1/sessions/s1" }
        #expect(sessionGets.count == 1)
    }

    @Test("C1 fileStat 将 toRel 相对 path 归一为会话 cwd 下绝对路径，fileSize 与 40409 nil 不变")
    func fileStatAbsolutePathNormalization() async throws {
        let transport = FakeKimiHTTPTransport()
        await transport.setHandler { req in
            if req.method == "GET", req.url.path == "/api/v1/sessions/s1" {
                return FakeKimiHTTP.ok(FakeKimiHTTP.sessionJSON(id: "s1", cwd: "/repo/"))
            }
            if req.url.path == "/api/v1/sessions/s1/fs:stat" {
                let body = try #require(req.bodyDict)
                if body["path"] as? String == "missing.swift" {
                    return FakeKimiHTTP.errEnvelope(40409, "path not found")
                }
                return FakeKimiHTTP.ok([
                    "path": "./sub/a.swift", "name": "a.swift", "kind": "file", "size": 4096,
                ])
            }
            return FakeKimiHTTP.routeNotFound(method: req.method, route: req.url.path)
        }
        let client = makeClient(transport: transport)
        let stat = try await client.fileStat(sessionID: "s1", path: "sub/a.swift")
        #expect(stat?.path == "/repo/sub/a.swift")
        #expect(stat?.size == 4096)
        #expect(try await client.fileSize(sessionID: "s1", path: "sub/a.swift") == 4096)
        #expect(try await client.fileStat(sessionID: "s1", path: "missing.swift") == nil)
    }

    @Test("C1 searchFiles / suggestFiles 返回 path 为 / 开头绝对路径且子目录前缀不重复")
    func searchAndSuggestPathsAbsolute() async throws {
        let transport = FakeKimiHTTPTransport()
        await transport.setHandler { req in
            if req.method == "GET", req.url.path == "/api/v1/sessions/s1" {
                return FakeKimiHTTP.ok(FakeKimiHTTP.sessionJSON(id: "s1", workspaceId: "wd_1", cwd: "/repo"))
            }
            if req.method == "GET", req.url.path == "/api/v1/workspaces" {
                return FakeKimiHTTP.ok([
                    "items": [["id": "wd_1", "root": "/ws-root", "kind": "managed"]],
                ])
            }
            if req.url.path == "/api/v1/sessions/s1/fs:search" {
                return FakeKimiHTTP.ok([
                    "items": [
                        ["path": "./src/Foo.swift", "name": "Foo.swift", "kind": "file"],
                        ["path": "sub/bar.swift", "name": "bar.swift", "kind": "file"],
                        ["path": "/already/abs.swift", "name": "abs.swift", "kind": "file"],
                    ],
                    "truncated": false,
                ])
            }
            if req.url.path == "/api/v1/workspace/fs:search" {
                let ws = req.bodyDict?["workspace"] as? String
                if ws == "/abs/ws" {
                    return FakeKimiHTTP.ok([
                        "items": [["path": "./lib/w.swift", "name": "w.swift", "kind": "file"]],
                        "truncated": false,
                    ])
                }
                #expect(ws == "wd_1")
                return FakeKimiHTTP.ok([
                    "items": [["path": "./lib/id.swift", "name": "id.swift", "kind": "file"]],
                    "truncated": false,
                ])
            }
            if req.url.path == "/api/v1/workspace/fs:suggest" {
                let ws = req.bodyDict?["workspace"] as? String
                if ws == "wd_1" {
                    return FakeKimiHTTP.ok([
                        "items": [["path": "src/sug.swift", "name": "sug.swift", "kind": "file"]],
                        "truncated": false,
                    ])
                }
                #expect(ws == "/abs/ws")
                return FakeKimiHTTP.ok([
                    "items": [["path": "./src/sug2.swift", "name": "sug2.swift", "kind": "file"]],
                    "truncated": false,
                ])
            }
            return FakeKimiHTTP.routeNotFound(method: req.method, route: req.url.path)
        }
        let client = makeClient(transport: transport)

        let sessionHits = try await client.searchFiles(sessionID: "s1", query: "foo")
        #expect(sessionHits.map(\.path) == ["/repo/src/Foo.swift", "/repo/sub/bar.swift", "/already/abs.swift"])

        let wsAbsHits = try await client.searchFiles(workspace: "/abs/ws", query: "w")
        #expect(wsAbsHits.map(\.path) == ["/abs/ws/lib/w.swift"])

        let wsIdHits = try await client.searchFiles(workspace: "wd_1", query: "id")
        #expect(wsIdHits.map(\.path) == ["/ws-root/lib/id.swift"])

        let sugSessionHits = try await client.suggestFiles(sessionID: "s1", query: "sug")
        #expect(sugSessionHits.map(\.path) == ["/ws-root/src/sug.swift"])

        let sugWsHits = try await client.suggestFiles(workspace: "/abs/ws", query: "sug2")
        #expect(sugWsHits.map(\.path) == ["/abs/ws/src/sug2.swift"])
    }

    @Test("C1 KimiFileSearchHit absolutePath 非 Codable 字段：填充且不进入编码 JSON、解码默认 nil")
    func searchHitAbsolutePathCodableCompat() async throws {
        let transport = FakeKimiHTTPTransport()
        await transport.setHandler { req in
            if req.method == "GET", req.url.path == "/api/v1/sessions/s1" {
                return FakeKimiHTTP.ok(FakeKimiHTTP.sessionJSON(id: "s1", cwd: "/repo"))
            }
            return FakeKimiHTTP.ok([
                "items": [[
                    "path": "./sub/a.swift", "name": "a.swift", "kind": "file",
                    "score": 1.0, "match_positions": [0],
                ]],
                "truncated": false,
            ])
        }
        let client = makeClient(transport: transport)
        let hits = try await client.searchFiles(sessionID: "s1", query: "a")
        let hit = try #require(hits.first)
        #expect(hit.path == "/repo/sub/a.swift")
        #expect(hit.absolutePath == "/repo/sub/a.swift")

        let encoded = try JSONEncoder().encode(hit)
        let obj = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(obj["absolutePath"] == nil)
        #expect(obj["path"] as? String == "/repo/sub/a.swift")
        let decoded = try JSONDecoder().decode(KimiFileSearchHit.self, from: encoded)
        #expect(decoded.path == "/repo/sub/a.swift")
        #expect(decoded.absolutePath == nil)

        let manual = KimiFileSearchHit(path: "a.swift", name: "a.swift")
        #expect(manual.absolutePath == nil)
    }

    // MARK: - I1: createSession workspace_id 误配

    @Test("I1 createSession >=2.8 只在 root 精确相等时带 workspace_id，避免非 git 子目录/嵌套仓库 40001")
    func createSessionWorkspaceIDMatchingRules() async throws {
        let transport = FakeKimiHTTPTransport()
        let workspaces: [[String: Any]] = [
            ["id": "ws_nongit", "root": "/foo", "kind": "managed"],
            ["id": "ws_proj", "root": "/proj", "kind": "managed"],
            ["id": "ws_nested", "root": "/proj/subgit", "kind": "managed"],
        ]
        await transport.setHandler { req in
            if req.method == "GET", req.url.path == "/api/v1/workspaces" {
                return FakeKimiHTTP.ok(["items": workspaces])
            }
            if req.method == "POST", req.url.path == "/api/v1/sessions" {
                let body = try #require(req.bodyDict)
                // 模拟 KAP registry.acceptsWorkDir：同时传 id+root 时强制校验 dir 合法性
                if let wid = body["workspace_id"] as? String, let wroot = body["workspace_root"] as? String {
                    let wsRoot = (workspaces.first { $0["id"] as? String == wid }?["root"] as? String) ?? ""
                    let cleanRoot = wroot.hasSuffix("/") ? String(wroot.dropLast()) : wroot
                    if cleanRoot != wsRoot {
                        return FakeKimiHTTP.errEnvelope(40001, "workDir not accepted by workspace", httpStatus: 400)
                    }
                }
                return FakeKimiHTTP.ok(FakeKimiHTTP.sessionJSON(id: "created", cwd: "/ok"))
            }
            return FakeKimiHTTP.routeNotFound(method: req.method, route: req.url.path)
        }
        let client = makeClient(version: "2.9.0", transport: transport)

        // 1. 非 git 祖先 workspace /foo 下建 /foo/bar（自动模式）：不带祖先 workspace_id
        _ = try await client.createSession(directory: "/foo/bar")
        var body = try #require(await transport.lastRequest()?.bodyDict)
        #expect(body["workspace_id"] == nil)
        #expect(body["workspace_root"] as? String == "/foo/bar")

        // 2. 普通 workspace 子目录（自动模式）同样不误配
        _ = try await client.createSession(directory: "/proj/sub")
        body = try #require(await transport.lastRequest()?.bodyDict)
        #expect(body["workspace_id"] == nil)
        #expect(body["workspace_root"] as? String == "/proj/sub")

        // 3. 嵌套独立 git 子目录不误配外层或祖先 ID
        _ = try await client.createSession(directory: "/proj/subgit/deeper")
        body = try #require(await transport.lastRequest()?.bodyDict)
        #expect(body["workspace_id"] == nil)
        #expect(body["workspace_root"] as? String == "/proj/subgit/deeper")

        // 4. ws.root == directory 精确匹配（含尾斜杠规范化）时自动带 workspace_id
        _ = try await client.createSession(directory: "/foo")
        body = try #require(await transport.lastRequest()?.bodyDict)
        #expect(body["workspace_id"] as? String == "ws_nongit")
        #expect(body["workspace_root"] as? String == "/foo")

        _ = try await client.createSession(directory: "/foo/")
        body = try #require(await transport.lastRequest()?.bodyDict)
        #expect(body["workspace_id"] as? String == "ws_nongit")

        _ = try await client.createSession(directory: "/proj/subgit")
        body = try #require(await transport.lastRequest()?.bodyDict)
        #expect(body["workspace_id"] as? String == "ws_nested")

        // 5. 显式 workspaceID：directory == ws.root 两者都传；directory != ws.root 只传 workspace_id 避免 40001
        _ = try await client.createSession(workspaceID: "ws_nongit", directory: "/foo")
        body = try #require(await transport.lastRequest()?.bodyDict)
        #expect(body["workspace_id"] as? String == "ws_nongit")
        #expect(body["workspace_root"] as? String == "/foo")

        _ = try await client.createSession(workspaceID: "ws_nongit", directory: "/foo/bar")
        body = try #require(await transport.lastRequest()?.bodyDict)
        #expect(body["workspace_id"] as? String == "ws_nongit")
        #expect(body["workspace_root"] == nil)
    }

    // MARK: - I2: query `+` 编码

    @Test("I2 makeURL query 中 + 编码为 %2B，模拟服务端 form-urlencoded 解码严格还原")
    func queryPlusRoundTripsThroughFormDecoder() async throws {
        for endpoint in [
            FakeKimiHTTP.directEndpoint,
            KimiServerEndpoint(origin: "https://code-rc.kimi.com", deviceID: "d1"),
        ] {
            let transport = FakeKimiHTTPTransport()
            let http = KimiHTTPClient(
                endpoint: endpoint,
                transport: transport,
                authTokenProvider: { "test-token" }
            )
            let complex = "C++ & Swift=1 中文"
            _ = try await http.raw(
                "/api/v1/fs:content",
                query: [
                    URLQueryItem(name: "query", value: complex),
                    URLQueryItem(name: "tag", value: "a+b"),
                    URLQueryItem(name: "url", value: "https://example.com/a?b=c&d=e#f"),
                ]
            )
            let req = try #require(await transport.lastRequest())
            let comps = URLComponents(url: req.url, resolvingAgainstBaseURL: false)
            let rawQuery = try #require(comps?.percentEncodedQuery)
            #expect(rawQuery.contains("C%2B%2B"))
            #expect(!rawQuery.contains("+"), "query 不应残留字面 +：\(rawQuery)")
            #expect(!rawQuery.contains("C++"))

            let decoded = decodeFormUrlEncodedQuery(req.url)
            #expect(decoded["query"] == complex)
            #expect(decoded["tag"] == "a+b")
            #expect(decoded["url"] == "https://example.com/a?b=c&d=e#f")
            // 兼容既有 URLComponents.queryItems 读取方式
            #expect(req.queryValue("query") == complex)

            // inline query 不二次编码、字面 + 同样修正，path 冒号保持字面 :
            _ = try await http.raw("/api/v1/sessions/s1:compact?path=a%20b&label=C++")
            let req2 = try #require(await transport.lastRequest())
            let decoded2 = decodeFormUrlEncodedQuery(req2.url)
            #expect(decoded2["path"] == "a b")
            #expect(decoded2["label"] == "C++")
            let pep = URLComponents(url: req2.url, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? ""
            #expect(pep.contains("s1:compact"))
            #expect(!pep.contains("%3A"))
            #expect(!pep.contains("%2520"))
        }
    }

    // MARK: - M1: steerQueuedPrompts 空数组

    @Test("M1 steerQueuedPrompts 空 promptIDs 直接返回不发请求")
    func steerQueuedPromptsEmptySkipsRequest() async throws {
        for version in ["2.11.0", "2.10.0"] {
            let transport = FakeKimiHTTPTransport()
            let client = makeClient(version: version, transport: transport)
            try await client.steerQueuedPrompts(sessionID: "s1", promptIDs: [])
            #expect(await transport.requests().isEmpty)
        }
    }

    // MARK: - M2: 显式 .put 尊重负缓存

    @Test("M2 显式 submissionMode .put 在降级负缓存后不再白撞 PUT")
    func explicitPutRespectsRouteNegativeCache() async throws {
        let transport = FakeKimiHTTPTransport()
        await transport.setHandler { req in
            if req.method == "PUT" {
                return FakeKimiHTTP.routeNotFound(method: "PUT", route: req.url.path)
            }
            let body = try #require(req.bodyDict)
            return FakeKimiHTTP.ok([
                "prompt_id": body["prompt_id"] as? String ?? "",
                "submitted": true,
            ])
        }
        let client = makeClient(version: "2.11.0", transport: transport)

        // 第一次 .put 触发 404 降级 POST，并写入负缓存
        _ = try await client.prompt(KimiPromptSubmission(
            sessionID: "s1", promptID: "p1", text: "first", submissionMode: .put
        ))
        var reqs = await transport.requests()
        #expect(reqs.map(\.method) == ["PUT", "POST"])

        // 第二次显式 .put 尊重负缓存直接 POST
        _ = try await client.prompt(KimiPromptSubmission(
            sessionID: "s1", promptID: "p2", text: "second", submissionMode: .put
        ))
        // 第三次 allowRouteFallback: false 也不应绕过负缓存白撞 PUT（PUT 路由已知不存在）
        _ = try await client.prompt(KimiPromptSubmission(
            sessionID: "s1", promptID: "p3", text: "third",
            submissionMode: .put, allowRouteFallback: false
        ))
        reqs = await transport.requests()
        #expect(reqs.filter { $0.method == "PUT" }.count == 1)
        #expect(reqs.filter { $0.method == "POST" }.count == 3)
        #expect(reqs.last?.url.path == "/api/v1/sessions/s1/prompts")
    }

    // MARK: - M3: agentsMDFile 去掉 /fs:home 回退

    @Test("M3 agentsMDFile 在 meta.homeDir 缺失时抛 unsupportedCapability 且不请求 /fs:home")
    func agentsMDMissingHomeDirThrowsUnsupported() async throws {
        for hasInitialMeta in [true, false] {
            let transport = FakeKimiHTTPTransport()
            await transport.setHandler { req in
                if req.url.path == "/api/v1/fs:home" {
                    return FakeKimiHTTP.ok(["home": "/Users/os-home", "recent_roots": []])
                }
                return FakeKimiHTTP.errEnvelope(40302, "forbidden", httpStatus: 403)
            }
            let http = KimiHTTPClient(endpoint: FakeKimiHTTP.directEndpoint, transport: transport)
            let initial: KimiMeta? = hasInitialMeta
                ? FakeKimiHTTP.meta(version: "2.11.0", homeDir: nil)
                : nil
            let client = KimiRESTClient(http: http, initialMeta: initial)
            let err = await captureK4Error { try await client.agentsMDFile() }
            #expect((err as? KimiError)?.kind == .unsupportedCapability)
            #expect((err as? KimiError)?.message == "无法获取服务端 Kimi home 目录，请重连或升级 Kimi Code")
            #expect(await transport.requests().isEmpty)
        }
    }

    // MARK: - M4: readFile 回退 /fs:content 的 200 切片与相对路径

    @Test("M4 readFile 回退 200 全量响应按 offset 切片、超尾返回空串、相对路径先拼 cwd")
    func readFileFallback200OffsetAndRelativePath() async throws {
        let fullText = "0123456789abcdef" // 16 bytes
        let transport = FakeKimiHTTPTransport()
        await transport.setHandler { req in
            if req.url.path == "/api/v1/sessions/s1/fs:read" {
                return FakeKimiHTTP.errEnvelope(41304, "path escapes session", httpStatus: 400)
            }
            if req.method == "GET", req.url.path == "/api/v1/sessions/s1" {
                return FakeKimiHTTP.ok(FakeKimiHTTP.sessionJSON(id: "s1", cwd: "/repo"))
            }
            if req.method == "GET", req.url.path == "/api/v1/fs:content" {
                #expect(req.queryValue("path") == "/repo/docs/a.txt")
                // 服务端忽略 Range 返回 HTTP 200 全量
                return KimiHTTPResponse(
                    statusCode: 200,
                    headers: ["Content-Type": "text/plain"],
                    body: Data(fullText.utf8)
                )
            }
            return FakeKimiHTTP.routeNotFound(method: req.method, route: req.url.path)
        }
        let client = makeClient(transport: transport)

        let mid = try await client.readFile(sessionID: "s1", path: "docs/a.txt", offset: 4, length: 5)
        #expect(mid.content == "45678")
        #expect(mid.size == 16)
        #expect(mid.truncated == true)
        #expect(mid.isBinary == false)

        let beyond = try await client.readFile(sessionID: "s1", path: "docs/a.txt", offset: 100, length: 5)
        #expect(beyond.content == "")
        #expect(beyond.truncated == false)
        #expect(beyond.size == 16)

        let tail = try await client.readFile(sessionID: "s1", path: "docs/a.txt", offset: 12, length: 10)
        #expect(tail.content == "cdef")
        #expect(tail.truncated == false)
        #expect(tail.size == 16)
    }

    @Test("M4 readFile 回退拿不到会话 cwd 拼不出绝对路径时抛原始 error，不请求 /fs:content")
    func readFileFallbackRelativeWithoutCWDKeepsOriginalError() async throws {
        let transport = FakeKimiHTTPTransport()
        await transport.setHandler { req in
            if req.url.path == "/api/v1/sessions/s1/fs:read" {
                return FakeKimiHTTP.errEnvelope(41304, "path escapes session", httpStatus: 400)
            }
            if req.url.path == "/api/v1/fs:content" {
                // 若错误地拿相对 path 请求 /fs:content 会返回 40001 覆盖原错误
                return FakeKimiHTTP.errEnvelope(40001, "invalid absolute path", httpStatus: 400)
            }
            return FakeKimiHTTP.errEnvelope(50001, "session fetch failed", httpStatus: 500)
        }
        let client = makeClient(transport: transport)
        let err = await captureK4Error {
            try await client.readFile(sessionID: "s1", path: "rel/a.txt", offset: 0, length: 10)
        }
        #expect((err as? KimiError)?.code == 41304)
        let contentCalls = await transport.requests().filter { $0.url.path == "/api/v1/fs:content" }
        #expect(contentCalls.isEmpty)
    }

    // MARK: - M5: worktree 门控补齐与上传 FileHandle 关闭

    @Test("M5 worktreeBranches/Inspect/List/Remove 在 <2.9 抛 unsupportedCapability 且不发请求")
    func worktreeMethodsGateOnCanUseWorktree() async throws {
        let oldTransport = FakeKimiHTTPTransport()
        let oldClient = makeClient(version: "2.8.5", transport: oldTransport)

        let e1 = await captureK4Error { try await oldClient.worktreeBranches(workspaceID: "wd_1") }
        let e2 = await captureK4Error { try await oldClient.worktreeInspect(paths: ["/wt/1"]) }
        let e3 = await captureK4Error { try await oldClient.worktreeList() }
        let e4 = await captureK4Error { try await oldClient.worktreeRemove(path: "/wt/1") }
        for e in [e1, e2, e3, e4] {
            #expect((e as? KimiError)?.kind == .unsupportedCapability)
        }
        #expect(await oldTransport.requests().isEmpty)

        // >=2.9 正常放行
        let okTransport = FakeKimiHTTPTransport()
        await okTransport.setHandler { req in
            switch req.url.path {
            case "/api/v1/workspaces/wd_1/git/branches":
                return FakeKimiHTTP.ok([
                    "is_repo": true, "dirty": false, "remotes": [],
                    "branches": [["name": "main", "current": true]],
                    "head_branch": "main",
                ])
            case "/api/v1/worktrees:inspect":
                return FakeKimiHTTP.ok([
                    "items": [[
                        "path": "/wt/1", "repo_root": "/repo", "branch": "kimi/x",
                        "uncommitted_files": 0, "unpushed_commits": 0, "dirty": false,
                    ]],
                ])
            case "/api/v1/worktrees":
                return FakeKimiHTTP.ok(["items": []])
            case "/api/v1/worktrees:remove":
                return FakeKimiHTTP.ok(["removed": true, "branch_deleted": false])
            default:
                return FakeKimiHTTP.routeNotFound(method: req.method, route: req.url.path)
            }
        }
        let okClient = makeClient(version: "2.9.0", transport: okTransport)
        #expect(try await okClient.worktreeBranches(workspaceID: "wd_1").isRepo)
        #expect(try await okClient.worktreeInspect(paths: ["/wt/1"]).count == 1)
        #expect(try await okClient.worktreeList().isEmpty)
        #expect(try await okClient.worktreeRemove(path: "/wt/1").removed)
    }

    @Test("M5 uploadPromptAttachment 源文件读取失败时关闭 FileHandle 且清理临时 multipart 文件")
    func uploadAttachmentClosesHandlesOnReadFailure() async throws {
        UploadTempDirLock.shared.acquire()
        defer { UploadTempDirLock.shared.release() }
        let tempDir = FileManager.default.temporaryDirectory
        func uploadTempNames() -> Set<String> {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: tempDir.path)) ?? []
            return Set(names.filter { $0.hasPrefix("kimi-upload-") && $0.hasSuffix(".multipart") })
        }
        let before = uploadTempNames()
        let missingURL = tempDir.appendingPathComponent("definitely-missing-\(UUID().uuidString).bin")
        let transport = FakeKimiHTTPTransport()
        let client = makeClient(transport: transport)

        let err = await captureK4Error {
            try await client.uploadPromptAttachment(
                fileURL: missingURL, name: "a.bin", mime: "application/octet-stream"
            )
        }
        #expect((err as? KimiError)?.kind == .other)
        #expect(await transport.requests().isEmpty)
        let after = uploadTempNames()
        #expect(after.subtracting(before).isEmpty)
    }
}
