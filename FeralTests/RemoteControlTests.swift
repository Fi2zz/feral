import Foundation
import Testing

@testable import Feral

@Suite("远程控制面 API", .serialized)
struct RemoteControlClientTests {
    private let server = RemoteServer(name: "Mac", url: "http://192.168.1.2:4096", token: "tok")

    private func client() -> RemoteClient {
        RemoteClient(session: MockRemoteServer.session())
    }

    private func body(of request: URLRequest?) -> Data? {
        guard let request else { return nil }
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
        defer { buffer.deallocate() }
        while stream.hasBytesAvailable {
            let count = stream.read(buffer, maxLength: 4096)
            guard count > 0 else { break }
            data.append(buffer, count: count)
        }
        return data
    }

    @Test("模型、agent、MCP 解码")
    func decodesCatalog() async throws {
        var payloads: [String: String] = [:]
        MockRemoteServer.respond { request in
            switch request.url?.path {
            case "/api/command":
                return (200, Data(#"{"data":[{"name":"compact","description":"压缩"}]}"#.utf8))
            case "/api/model":
                return (200, Data(#"{"data":[{"modelID":"m1","providerID":"p1","name":"M1","enabled":true,"variants":[{"id":"low"},{"id":"high"},{"id":"default"}]},{"modelID":"m2","providerID":"p1","name":"M2","enabled":false}]}"#.utf8))
            case "/api/agent":
                return (200, Data(#"{"data":[{"name":"build","description":"干活"}]}"#.utf8))
            case "/api/mcp":
                return (200, Data(#"{"data":[{"name":"exa","status":"connected"}]}"#.utf8))
            default:
                return (200, Data())
            }
        }

        let commands = try await client().commands(server: server)
        let models = try await client().models(server: server, directory: nil)
        let agents = try await client().agents(server: server)
        let mcp = try await client().mcpServers(server: server)

        #expect(commands.map(\.name) == ["compact"])
        #expect(models.map(\.id) == ["p1/m1"])
        #expect(models.first?.variants == ["low", "high"])
        #expect(agents.map(\.name) == ["build"])
        #expect(mcp.first?.isConnected == true)
    }

    @Test("切换模型和 agent 走对路径")
    func switches() async throws {
        var seen: [(String, String)] = []
        MockRemoteServer.respond { request in
            seen.append((request.httpMethod ?? "", request.url?.path ?? ""))
            return (204, Data())
        }
        let model = RemoteModelInfo(providerID: "p1", modelID: "m1", name: "M1")

        try await client().switchModel(
            server: server, sessionID: "s1", model: model, variant: "high"
        )
        let modelBody = try #require(body(of: MockRemoteServer.lastRequest))
        #expect(String(decoding: modelBody, as: UTF8.self).contains(#""variant":"high""#))
        try await client().switchAgent(server: server, sessionID: "s1", agent: "build")
        try await client().setMCPConnected(server: server, name: "exa", connected: true)

        #expect(seen.contains { $0 == ("POST", "/api/session/s1/model") })
        #expect(seen.contains { $0 == ("POST", "/api/session/s1/agent") })
        #expect(seen.contains { $0 == ("POST", "/api/experimental/mcp/exa/connect") })
    }
}

@Suite("远程控制面 Store", .serialized)
@MainActor
struct RemoteControlStoreTests {
    private let server = RemoteServer(name: "Mac", url: "http://192.168.1.2:4096", token: "tok")

    private func store(_ api: FakeRemoteAPI) async -> RemoteMonitorStore {
        api.infoHandler = { _, _ in RemoteServerInfo(version: "1", pid: 1, urls: nil) }
        api.sessionsHandler = { _ in
            [RemoteSession(id: "s1", projectID: "p1", title: "A", directory: "/a", updatedAt: .init(), idleMilliseconds: nil, viewedMilliseconds: nil, model: nil, parentID: nil)]
        }
        api.eventsHandler = { _ in AsyncThrowingStream { _ in } }
        let store = RemoteMonitorStore(server: server, api: api, persistServer: { _ in }, sleep: { _ in })
        await store.connect()
        await store.select("s1")
        return store
    }

    @Test("新会话沿用上一次使用的模型")
    func newSessionUsesLastModel() async throws {
        let suiteName = "feral-last-model-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let api = FakeRemoteAPI()
        api.infoHandler = { _, _ in RemoteServerInfo(version: "1", pid: 1, urls: nil) }
        api.sessionsHandler = { _ in
            [
                RemoteSession(
                    id: "old", projectID: "p", title: "Old", directory: "/a",
                    updatedAt: Date(timeIntervalSince1970: 1),
                    idleMilliseconds: nil, viewedMilliseconds: nil,
                    model: "p1/m1", parentID: nil
                ),
                RemoteSession(
                    id: "new", projectID: "p", title: "New", directory: "/a",
                    updatedAt: Date(timeIntervalSince1970: 2),
                    idleMilliseconds: nil, viewedMilliseconds: nil,
                    model: "p1/m2", parentID: nil
                ),
            ]
        }
        api.activeHandler = { _ in [] }
        api.eventsHandler = { _ in AsyncThrowingStream { _ in } }
        api.modelsHandler = { _, _ in
            [
                RemoteModelInfo(providerID: "p1", modelID: "m1", name: "M1", catalogID: "m1"),
                RemoteModelInfo(
                    providerID: "p1", modelID: "m2", name: "M2",
                    catalogID: "m2", variants: ["low", "high"]
                ),
            ]
        }
        var switched: (sessionID: String, modelID: String, variant: String?)?
        api.switchModelHandler = { _, sessionID, model, variant in
            switched = (sessionID, model.modelID, variant)
        }
        api.createSessionHandler = { _, directory in
            RemoteSession(
                id: "s3", projectID: "p", title: "", directory: directory,
                updatedAt: Date(timeIntervalSince1970: 3),
                idleMilliseconds: nil, viewedMilliseconds: nil,
                model: nil, parentID: nil
            )
        }

        let store = RemoteMonitorStore(
            server: server, api: api, defaults: defaults,
            persistServer: { _ in }, sleep: { _ in }
        )
        await store.connect()
        let created = await store.createSession(directory: "/a")

        #expect(switched?.sessionID == "s3")
        #expect(switched?.modelID == "m2")
        #expect(created?.model == "p1/m2")
    }

    @Test("加载控制目录并切换当前会话模型")
    func loadsAndSwitches() async {
        let api = FakeRemoteAPI()
        api.modelsHandler = { _, _ in [RemoteModelInfo(providerID: "p1", modelID: "m1", name: "M1")] }
        api.agentsHandler = { _ in [RemoteAgentInfo(name: "build", description: nil)] }
        api.mcpServersHandler = { _ in [RemoteMCPServer(name: "exa", status: "disconnected")] }
        var switchedModel: String?
        var switchedAgent: String?
        var switchedVariant: String?
        api.switchModelHandler = { _, _, model, variant in
            switchedModel = model.id
            switchedVariant = variant
        }
        api.switchAgentHandler = { _, _, agent in switchedAgent = agent }
        let store = await store(api)

        await store.loadControlCatalog()
        #expect(store.models.map(\.id) == ["p1/m1"])
        #expect(store.mcpServers.map(\.name) == ["exa"])

        await store.switchModel(store.models[0], variant: "high")
        await store.switchAgent(store.agents[0])
        #expect(switchedModel == "p1/m1")
        #expect(switchedVariant == "high")
        #expect(switchedAgent == "build")
        #expect(store.sessions.first?.model == "p1/m1")
        #expect(store.sessions.first?.modelVariant == "high")
        #expect(store.sessions.first?.agent == "build")
    }
}
