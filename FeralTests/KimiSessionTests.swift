import Foundation
import Testing

@testable import Feral

@Suite("Kimi 会话与模型", .serialized)
struct KimiSessionTests {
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

    private var sessionJSON: String {
        #"""
        {"id":"s1","workspace_id":"wd_1","workspace_root":"/repo","cwd":"/repo/sub",
         "title":"修复登录","created_at":"2026-12-09T01:00:00.000Z","updated_at":"2026-12-09T02:00:00.000Z",
         "activity":"turn","pending_interaction":"none","archived":false,"last_prompt":"继续"}
        """#
    }

    @Test("会话映射：目录取 environment_cwd，activity 进运行集合")
    func mapsSession() async throws {
        MockRemoteServer.respond { _ in
            (200, Data((#"{"code":0,"msg":"success","data":{"items":["# + sessionJSON + #"],"has_more":false}}"#).utf8))
        }

        let sessions = try await client().sessions(server: testKimiServer())
        let session = try #require(sessions.first)
        #expect(session.id == "s1")
        #expect(session.projectID == "wd_1")
        #expect(session.directory == "/repo/sub")
        #expect(session.title == "修复登录")
        #expect(session.updatedAt > Date(timeIntervalSince1970: 1_700_000_000))

        let active = try await client().activeSessionIDs(server: testKimiServer())
        #expect(active == ["s1"])
    }

    @Test("分页沿 next_page_token 拉完")
    func paginates() async throws {
        MockRemoteServer.respond { request in
            let token = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "page_token" })?.value
            if token == nil {
                return (200, Data((#"{"code":0,"msg":"success","data":{"items":["# + sessionJSON + #"],"has_more":true,"next_page_token":"p2"}}"#).utf8))
            }
            let second = sessionJSON.replacingOccurrences(of: "\"s1\"", with: "\"s2\"")
            return (200, Data((#"{"code":0,"msg":"success","data":{"items":["# + second + #"],"has_more":false}}"#).utf8))
        }

        let sessions = try await client().sessions(server: testKimiServer())
        #expect(sessions.map(\.id) == ["s1", "s2"])
    }

    @Test("新建会话命中 workspace root 时传 workspace_id 与 workspace_root，子目录只传 workspace_root")
    func createsInWorkspace() async throws {
        MockRemoteServer.respond { request in
            if request.url?.path.hasSuffix("/workspaces") == true {
                return (200, Data(#"{"code":0,"msg":"success","data":{"items":[{"id":"wd_1","root":"/repo","name":"repo"}]}}"#.utf8))
            }
            return (200, Data((#"{"code":0,"msg":"success","data":"# + sessionJSON + "}").utf8))
        }

        let client = client()
        await client.setMeta(testKimiMeta(version: "2.10.1"))
        let created = try await client.createSession(server: testKimiServer(), directory: "/repo")
        #expect(created.id == "s1")
        let rootBodyData = try #require(body(of: MockRemoteServer.lastRequest))
        let json = try #require(JSONSerialization.jsonObject(with: rootBodyData) as? [String: Any])
        #expect(json["workspace_id"] as? String == "wd_1")
        #expect(json["workspace_root"] as? String == "/repo")

        // K4-fix I1：workspace 子目录不自动误配祖先 workspace_id，只传 workspace_root
        _ = try await client.createSession(server: testKimiServer(), directory: "/repo/subdir")
        let subBody = try #require(body(of: MockRemoteServer.lastRequest))
        let subJSON = try #require(JSONSerialization.jsonObject(with: subBody) as? [String: Any])
        #expect(subJSON["workspace_root"] as? String == "/repo/subdir")
        #expect(subJSON["workspace_id"] == nil)
    }

    @Test("未命中 workspace 时传 workspace_root")
    func createsOutsideWorkspace() async throws {
        MockRemoteServer.respond { request in
            if request.url?.path.hasSuffix("/workspaces") == true {
                return (200, Data(#"{"code":0,"msg":"success","data":{"items":[]}}"#.utf8))
            }
            return (200, Data((#"{"code":0,"msg":"success","data":"# + sessionJSON + "}").utf8))
        }

        let client = client()
        await client.setMeta(testKimiMeta(version: "2.10.1"))
        _ = try await client.createSession(server: testKimiServer(), directory: "/tmp/new")
        let body = try #require(body(of: MockRemoteServer.lastRequest))
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(json["workspace_root"] as? String == "/tmp/new")
        #expect(json["workspace_id"] == nil)
    }

    @Test("模型映射与匹配")
    func mapsModels() async throws {
        MockRemoteServer.json(#"""
        {"code":0,"msg":"success","data":{"items":[
          {"provider":"kimi-code","model":"kimi-code/k3.1-pro","display_name":"Kimi K3.1 Pro",
           "max_context_size":1048576,"support_efforts":["low","high","max"],"capabilities":["thinking"]}
        ]}}
        """#)

        let models = try await client().models(server: testKimiServer(), directory: nil)
        let model = try #require(models.first)
        #expect(model.providerID == "kimi-code")
        #expect(model.modelID == "kimi-code/k3.1-pro")
        #expect(model.name == "Kimi K3.1 Pro")
        #expect(model.contextLimit == 1_048_576)
        #expect(model.matches("kimi-code/k3.1-pro"))
        #expect(model.id == "kimi-code/k3.1-pro")
        #expect(model.explicitID == "kimi-code/k3.1-pro")
        #expect(model.variants == ["off", "low", "high", "max"])
    }

    @Test("切模型写 agent_config")
    func switchesModel() async throws {
        MockRemoteServer.json(#"{"code":0,"msg":"success","data":{}}"#)
        let model = RemoteModelInfo(
            providerID: "kimi-code", modelID: "kimi-code/k3.1-pro", name: "K3"
        )

        try await client().switchModel(server: testKimiServer(), sessionID: "s1", model: model)

        let body = try #require(body(of: MockRemoteServer.lastRequest))
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let config = try #require(json["agent_config"] as? [String: Any])
        #expect(config["model"] as? String == "kimi-code/k3.1-pro")
    }

    @Test("2.8+ 搜索走 query，内置斜杠命令非空且 agent 为空")
    func searches() async throws {
        MockRemoteServer.json(#"{"code":0,"msg":"success","data":{"items":[],"has_more":false}}"#)
        let client = client()
        await client.setMeta(testKimiMeta(version: "2.9.1"))
        _ = try await client.searchSessions(server: testKimiServer(), query: "离线")
        let query = URLComponents(url: try #require(MockRemoteServer.lastRequest?.url), resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "query" })?.value
        #expect(query == "离线")
        let commands = try await client.commands(server: testKimiServer())
        #expect(commands.contains(where: { $0.name == "/compact" }))
        #expect(commands.contains(where: { $0.name == "/plan" }))
        #expect(commands.contains(where: { $0.name == "/tower" }) == false)
        #expect(try await client.agents(server: testKimiServer()).isEmpty)
    }

    @Test("搜索沿 next_page_token 拉完")
    func searchPaginates() async throws {
        MockRemoteServer.respond { request in
            let token = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "page_token" })?.value
            if token == nil {
                return (200, Data((#"{"code":0,"msg":"success","data":{"items":["# + sessionJSON + #"],"has_more":true,"next_page_token":"p2"}}"#).utf8))
            }
            let second = sessionJSON.replacingOccurrences(of: "\"s1\"", with: "\"s2\"")
            return (200, Data((#"{"code":0,"msg":"success","data":{"items":["# + second + #"],"has_more":false}}"#).utf8))
        }

        let client = client()
        await client.setMeta(testKimiMeta(version: "2.9.1"))
        let sessions = try await client.searchSessions(server: testKimiServer(), query: "离线")
        #expect(sessions.map(\.id) == ["s1", "s2"])
    }

    @Test("MCP 只映射配置状态（disabled/configured），绝不冒充 connected")
    func mapsMCPStatus() async throws {
        MockRemoteServer.json(#"""
        {"code":0,"msg":"success","data":[
          {"name":"on","config":{"enabled":true}},
          {"name":"off","config":{"enabled":false}}
        ]}
        """#)
        let servers = try await client().mcpServers(server: testKimiServer())
        #expect(servers.map(\.name) == ["on", "off"])
        #expect(servers.map(\.status) == ["configured", "disabled"])
        #expect(servers.allSatisfy { !$0.isConnected })
    }
}
