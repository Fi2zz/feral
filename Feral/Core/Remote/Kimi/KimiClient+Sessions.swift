import Foundation

extension KimiClient {
    func sessions(server: RemoteServer) async throws -> [RemoteSession] {
        try await loadSessions(archived: false).map(KimiMapping.session)
    }

    func archivedSessions(server: RemoteServer) async throws -> [RemoteSession] {
        try await loadSessions(archived: true).map(KimiMapping.session)
    }

    func searchSessions(server: RemoteServer, query: String) async throws -> [RemoteSession] {
        var items: [KimiSessionDTO] = []
        var token: String?
        var pages = 0
        repeat {
            var queryItems = [
                URLQueryItem(name: "query", value: query),
                URLQueryItem(name: "sort", value: "updated_at_desc"),
                URLQueryItem(name: "page_size", value: "100"),
            ]
            if let token {
                queryItems.append(URLQueryItem(name: "page_token", value: token))
            }
            let page: KimiSessionPage = try await envelope(
                "/api/v1/sessions", query: queryItems
            )
            items.append(contentsOf: page.items)
            token = page.nextPageToken
            pages += 1
        } while token != nil && pages < 50
        return items.map(KimiMapping.session)
    }

    func projects(server: RemoteServer) async throws -> [RemoteProject] {
        let page: KimiWorkspacePage = try await envelope("/api/v1/workspaces")
        return page.items.map(KimiMapping.project)
    }

    func createSession(server: RemoteServer, directory: String) async throws -> RemoteSession {
        let page: KimiWorkspacePage = try await envelope("/api/v1/workspaces")
        let target = URL(fileURLWithPath: directory).standardizedFileURL.path
        let workspace = page.items.first {
            URL(fileURLWithPath: $0.root).standardizedFileURL.path == target
        }
        let body = try JSONEncoder().encode(CreateSessionBody(
            workspaceID: workspace?.id,
            workspaceRoot: workspace == nil ? directory : nil
        ))
        let dto: KimiSessionDTO = try await envelope(
            "/api/v1/sessions", method: "POST", body: body
        )
        return KimiMapping.session(dto)
    }

    func renameSession(server: RemoteServer, sessionID: String, title: String) async throws {
        let body = try JSONEncoder().encode(TitleBody(title: title))
        try await send("/api/v1/sessions/\(sessionID)/profile", body: body)
    }

    func deleteSession(server: RemoteServer, sessionID: String) async throws {
        try await send("/api/v1/sessions/\(sessionID):delete")
    }

    func setArchived(server: RemoteServer, sessionID: String, archived: Bool) async throws {
        try await send("/api/v1/sessions/\(sessionID):\(archived ? "archive" : "restore")")
    }

    func forkSession(server: RemoteServer, sessionID: String) async throws -> RemoteSession {
        let dto: KimiSessionDTO = try await envelope(
            "/api/v1/sessions/\(sessionID):fork", method: "POST"
        )
        return KimiMapping.session(dto)
    }

    func exportSession(server: RemoteServer, sessionID: String) async throws -> Data {
        let body = try JSONEncoder().encode(ExportBody(webLog: "", desktop: false))
        return try await raw(
            "/api/v1/sessions/\(sessionID)/export", method: "POST", body: body
        )
    }

    func models(server: RemoteServer, directory: String?) async throws -> [RemoteModelInfo] {
        let page: KimiModelPage = try await envelope("/api/v1/models")
        return page.items.map(KimiMapping.model)
    }

    func switchModel(
        server: RemoteServer,
        sessionID: String,
        model: RemoteModelInfo,
        variant: String? = nil
    ) async throws {
        // Kimi 的思考档由电脑侧的 agent 决定，模型目录没有 variant 可切。
        let body = try JSONEncoder().encode(
            ProfileBody(agentConfig: AgentConfig(model: model.modelID))
        )
        try await send("/api/v1/sessions/\(sessionID)/profile", body: body)
    }

    func setSwarmMode(
        server: RemoteServer, sessionID: String, enabled: Bool
    ) async throws -> RemoteSwarmModeState? {
        var config: [String: Any] = ["swarm_mode": enabled]
        if enabled { config["tower_mode"] = false }
        let body = try JSONSerialization.data(withJSONObject: ["agent_config": config])
        let response: KimiSwarmProfileResponse = try await envelope(
            "/api/v1/sessions/\(sessionID)/profile", method: "POST", body: body
        )
        guard let agent = response.agent else { return nil }
        return RemoteSwarmModeState(enabled: agent.swarmMode, revision: agent.profileRevision)
    }

    func mcpServers(server: RemoteServer) async throws -> [RemoteMCPServer] {
        let servers: [KimiMCPServerDTO] = try await envelope("/api/v1/mcp/servers")
        return servers.map(KimiMapping.mcp)
    }

    func commands(server: RemoteServer) async throws -> [RemoteCommand] { [] }

    func agents(server: RemoteServer) async throws -> [RemoteAgentInfo] { [] }

    func session(server: RemoteServer, id: String) async throws -> RemoteSession {
        guard let scoped = KimiSubagentKey.parse(id) else {
            let dto: KimiSessionDTO = try await envelope("/api/v1/sessions/\(id)")
            return KimiMapping.session(dto)
        }
        let dto: KimiSessionDTO = try await envelope("/api/v1/sessions/\(scoped.sessionID)")
        var session = KimiMapping.session(dto)
        session.id = id
        session.title = ""
        session.parentID = nil
        return session
    }

    func activeSessionIDs(server: RemoteServer) async throws -> Set<String> {
        Set(
            try await loadSessions(archived: false)
                .filter { $0.activity == "turn" }
                .map(\.id)
        )
    }

    private func loadSessions(archived: Bool) async throws -> [KimiSessionDTO] {
        var items: [KimiSessionDTO] = []
        var token: String?
        var pages = 0
        repeat {
            var query = [
                URLQueryItem(name: "archived", value: archived ? "true" : "false"),
                URLQueryItem(name: "sort", value: "updated_at_desc"),
                URLQueryItem(name: "page_size", value: "100"),
            ]
            if let token {
                query.append(URLQueryItem(name: "page_token", value: token))
            }
            let page: KimiSessionPage = try await envelope(
                "/api/v1/sessions", query: query
            )
            items.append(contentsOf: page.items)
            token = page.nextPageToken
            pages += 1
        } while token != nil && pages < 50
        return items
    }
}

private nonisolated struct CreateSessionBody: Encodable {
    var workspaceID: String?
    var workspaceRoot: String?

    private enum CodingKeys: String, CodingKey {
        case workspaceID = "workspace_id"
        case workspaceRoot = "workspace_root"
    }
}

private nonisolated struct TitleBody: Encodable {
    var title: String
}

private nonisolated struct ExportBody: Encodable {
    var webLog: String
    var desktop: Bool

    private enum CodingKeys: String, CodingKey {
        case webLog = "web_log"
        case desktop
    }
}

private nonisolated struct KimiSwarmProfileResponse: Decodable {
    var agent: KimiSwarmAgentState?
}

private nonisolated struct KimiSwarmAgentState: Decodable {
    var swarmMode: Bool
    var profileRevision: Int?

    private enum CodingKeys: String, CodingKey {
        case swarmMode = "swarm_mode"
        case profileRevision = "profile_revision"
    }
}

private nonisolated struct ProfileBody: Encodable {
    var agentConfig: AgentConfig

    private enum CodingKeys: String, CodingKey {
        case agentConfig = "agent_config"
    }
}

private nonisolated struct AgentConfig: Encodable {
    var model: String
}
