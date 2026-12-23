import Foundation

extension KimiRESTClient {
    // MARK: - 模型与会话列表

    public func models() async throws -> [KimiModel] {
        let page: ItemsPage<KimiModel> = try await httpClient.envelope(
            ItemsPage<KimiModel>.self,
            "/api/v1/models"
        )
        return page.items
    }

    public func sessions(
        archived: Bool = false,
        includeGit: Bool = false,
        pageSize: Int = 100,
        maxPages: Int = 50
    ) async throws -> [KimiSession] {
        let clampedMaxPages = max(1, maxPages)
        var collected: [KimiSession] = []
        var token: String? = nil
        var pages = 0
        var retriedTokenMismatch = false

        while pages < clampedMaxPages {
            do {
                let page = try await sessionsPage(
                    archived: archived,
                    includeGit: includeGit,
                    pageSize: pageSize,
                    cursor: token,
                    query: nil
                )
                pages += 1
                collected.append(contentsOf: page.items)
                guard let next = Self.nonBlank(page.nextPageToken), next != token else { break }
                token = next
            } catch let error as KimiError where error.code == 40922 && !retriedTokenMismatch {
                retriedTokenMismatch = true
                token = nil
                pages = 0
                collected = []
            }
        }
        return collected
    }

    public func sessionsPage(
        archived: Bool = false,
        includeGit: Bool = false,
        pageSize: Int = 100,
        cursor: String? = nil,
        query: String? = nil
    ) async throws -> (items: [KimiSession], nextPageToken: String?) {
        var queryItems = [
            URLQueryItem(name: "archived", value: archived ? "true" : "false"),
            URLQueryItem(name: "sort", value: "updated_at_desc"),
            URLQueryItem(name: "page_size", value: String(min(100, max(1, pageSize)))),
        ]
        if includeGit {
            queryItems.append(URLQueryItem(name: "include", value: "git"))
        }
        if let cursor = Self.nonBlank(cursor) {
            queryItems.append(URLQueryItem(name: "page_token", value: cursor))
        }
        if let q = Self.nonBlank(query) {
            queryItems.append(URLQueryItem(name: "query", value: q))
        }
        let page: SessionPagePayload = try await httpClient.envelope(
            SessionPagePayload.self,
            "/api/v1/sessions",
            query: queryItems
        )
        return (page.items, Self.nonBlank(page.nextPageToken))
    }

    public func session(id: String) async throws -> KimiSession {
        let rootID = Self.splitSessionScope(id).sessionID
        let session: KimiSession = try await httpClient.envelope(
            KimiSession.self,
            "/api/v1/sessions/\(Self.encodePathSegment(rootID))"
        )
        if let cwd = Self.nonBlank(session.cwd), cwd.hasPrefix("/") {
            sessionCWDCache[rootID] = Self.normalizedDirectoryPath(cwd)
        }
        return session
    }

    public func searchSessions(query: String) async throws -> [KimiSession] {
        if gates.canUseServerQuery {
            var items: [KimiSession] = []
            var token: String? = nil
            var pages = 0
            var retriedTokenMismatch = false
            while pages < 50 {
                var queryItems = [
                    URLQueryItem(name: "query", value: query),
                    URLQueryItem(name: "sort", value: "updated_at_desc"),
                    URLQueryItem(name: "page_size", value: "100"),
                ]
                if let token { queryItems.append(URLQueryItem(name: "page_token", value: token)) }
                do {
                    let page: SessionPagePayload = try await httpClient.envelope(
                        SessionPagePayload.self,
                        "/api/v1/sessions",
                        query: queryItems
                    )
                    pages += 1
                    items.append(contentsOf: page.items)
                    guard let next = Self.nonBlank(page.nextPageToken), next != token else { break }
                    token = next
                } catch let error as KimiError where error.code == 40922 && !retriedTokenMismatch {
                    retriedTokenMismatch = true
                    token = nil
                    pages = 0
                    items = []
                }
            }
            return items
        }

        // 2.7 服务端会静默忽略 query：必须拉列表后本地过滤 title / lastPrompt / 精确 id
        let all = try await sessions(archived: false, includeGit: false)
        let needle = query
        return all.filter { s in
            s.title.range(of: needle, options: .caseInsensitive) != nil
                || (s.lastPrompt?.range(of: needle, options: .caseInsensitive) != nil)
                || s.id == needle
        }
    }

    public func createSession(
        workspaceID: String? = nil,
        directory: String,
        title: String? = nil,
        agentConfig: [String: String]? = nil,
        worktree: KimiWorktreeRequest? = nil
    ) async throws -> KimiSession {
        if worktree != nil {
            try requireGate(gates.canUseWorktree, minVersion: "2.9.0", feature: "worktree 建会话")
        }
        let currentGates = gates
        var body: [String: Any] = [:]
        let cleanWorkspaceID = Self.nonBlank(workspaceID)

        if currentGates.canUseWorkspaceRoot {
            let dirNormalized = Self.normalizedDirectoryPath(directory)
            if let cleanWorkspaceID {
                // 显式 workspaceID：仅当 directory 规范化后等于该 ws.root 时才同时传 workspace_root，
                // 否则只传 workspace_id（会话落在 workspace root），避免非 git 子目录/跨仓库触发 40001。
                body["workspace_id"] = cleanWorkspaceID
                if !directory.isEmpty,
                   await isWorkspaceRoot(cleanWorkspaceID, normalizedDirectory: dirNormalized) {
                    body["workspace_root"] = directory
                }
            } else {
                if !directory.isEmpty {
                    body["workspace_root"] = directory
                    // 自动模式只在 ws.root == directory 精确相等时补 workspace_id，不自动补祖先 workspace_id；
                    // 非精确相等只传 workspace_root 让服务端 resolveImplicit 自行归组。
                    if dirNormalized != "/", dirNormalized != "",
                       let matched = await exactWorkspaceID(for: dirNormalized) {
                        body["workspace_id"] = matched
                    }
                }
            }
        } else {
            if let cleanWorkspaceID { body["workspace_id"] = cleanWorkspaceID }
            body["cwd"] = directory
        }

        if let title = Self.nonBlank(title) {
            body["title"] = title
        }

        if let agentConfig, !agentConfig.isEmpty {
            var config: [String: Any] = [:]
            for (key, value) in agentConfig {
                // 创建时禁止 tower_mode（true 会 40001），一律剥离
                if key == "tower_mode" { continue }
                if ["plan_mode", "swarm_mode"].contains(key),
                   let boolValue = boolFromString(value) {
                    config[key] = boolValue
                } else {
                    config[key] = value
                }
            }
            if !config.isEmpty { body["agent_config"] = config }
        }

        if let worktree {
            body["worktree"] = worktree.bodyObject
        }

        let created: KimiSession = try await httpClient.envelope(
            KimiSession.self,
            "/api/v1/sessions",
            method: "POST",
            body: Self.jsonData(body)
        )
        if let cwd = Self.nonBlank(created.cwd), cwd.hasPrefix("/"), !created.id.isEmpty {
            sessionCWDCache[created.id] = Self.normalizedDirectoryPath(cwd)
        }
        return created
    }

    private func isWorkspaceRoot(_ workspaceID: String, normalizedDirectory: String) async -> Bool {
        guard !normalizedDirectory.isEmpty else { return false }
        guard let list = try? await workspaces(),
              let ws = list.first(where: { $0.id == workspaceID }) else { return false }
        let root = Self.normalizedDirectoryPath(ws.root)
        return !root.isEmpty && root == normalizedDirectory
    }

    private func exactWorkspaceID(for normalizedDirectory: String) async -> String? {
        guard !normalizedDirectory.isEmpty else { return nil }
        guard let list = try? await workspaces() else { return nil }
        let candidates = list.filter { ws -> Bool in
            let root = Self.normalizedDirectoryPath(ws.root)
            return !root.isEmpty && root == normalizedDirectory
        }
        let ranked = candidates.sorted { a, b in
            let aManaged = a.kind == "managed" ? 0 : 1
            let bManaged = b.kind == "managed" ? 0 : 1
            if aManaged != bManaged { return aManaged < bManaged }
            return a.id < b.id
        }
        return Self.nonBlank(ranked.first?.id)
    }

    private nonisolated func boolFromString(_ value: String) -> Bool? {
        switch value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "true": return true
        case "false": return false
        default: return nil
        }
    }

    public func workspaces() async throws -> [KimiWorkspace] {
        let page: ItemsPage<KimiWorkspace> = try await httpClient.envelope(
            ItemsPage<KimiWorkspace>.self,
            "/api/v1/workspaces"
        )
        return page.items
    }

    public func registerWorkspace(root: String, name: String? = nil) async throws -> KimiWorkspace {
        var payload: [String: Any] = [
            "root": root,
            "idempotency_key": UUID().uuidString,
        ]
        if let name = Self.nonBlank(name) { payload["name"] = name }
        return try await httpClient.envelope(
            KimiWorkspace.self,
            "/api/v1/workspaces",
            method: "POST",
            body: Self.jsonData(payload)
        )
    }

    public func renameSession(id: String, title: String) async throws {
        _ = try await updateProfile(sessionID: id, title: title, agentConfig: nil)
    }

    @discardableResult
    public func updateProfile(
        sessionID: String,
        title: String? = nil,
        agentConfig: [String: Any]? = nil
    ) async throws -> KimiProfileResult {
        let rootID = Self.splitSessionScope(sessionID).sessionID
        var body: [String: Any] = [:]
        if let title = Self.nonBlank(title) { body["title"] = title }
        if let agentConfig, !agentConfig.isEmpty { body["agent_config"] = agentConfig }
        return try await httpClient.envelope(
            KimiProfileResult.self,
            "/api/v1/sessions/\(Self.encodePathSegment(rootID))/profile",
            method: "POST",
            body: Self.jsonData(body)
        )
    }

    @discardableResult
    public func createGoalProfile(sessionID: String, objective: String) async throws -> KimiProfileResult {
        let body = try KimiGoalLogic.createProfileBody(objective: objective)
        return try await updateProfile(
            sessionID: sessionID,
            agentConfig: body["agent_config"] as? [String: Any]
        )
    }

    @discardableResult
    public func editGoalProfile(sessionID: String, objective: String) async throws -> KimiProfileResult {
        let body = try KimiGoalLogic.editProfileBody(objective: objective)
        return try await updateProfile(
            sessionID: sessionID,
            agentConfig: body["agent_config"] as? [String: Any]
        )
    }

    @discardableResult
    public func controlGoal(sessionID: String, control: String) async throws -> KimiProfileResult {
        let body = KimiGoalLogic.controlProfileBody(control)
        return try await updateProfile(
            sessionID: sessionID,
            agentConfig: body["agent_config"] as? [String: Any]
        )
    }

    public func setArchived(id: String, archived: Bool) async throws {
        let rootID = Self.splitSessionScope(id).sessionID
        let suffix = archived ? ":archive" : ":restore"
        try await httpClient.send(
            "/api/v1/sessions/\(Self.encodePathSegment(rootID))\(suffix)",
            method: "POST"
        )
    }

    @discardableResult
    public func deleteSession(
        id: String,
        removeWorktree: Bool = false,
        deleteBranch: Bool = false
    ) async throws -> String? {
        try await deleteSessionDetailed(
            id: id,
            removeWorktree: removeWorktree,
            deleteBranch: deleteBranch
        ).worktreeOutcome
    }

    public func deleteSessionDetailed(
        id: String,
        removeWorktree: Bool = false,
        deleteBranch: Bool = false
    ) async throws -> KimiDeleteSessionResult {
        let rootID = Self.splitSessionScope(id).sessionID
        let body: [String: Any] = [
            "remove_worktree": removeWorktree,
            "delete_branch": deleteBranch,
        ]
        return try await httpClient.envelope(
            KimiDeleteSessionResult.self,
            "/api/v1/sessions/\(Self.encodePathSegment(rootID)):delete",
            method: "POST",
            body: Self.jsonData(body)
        )
    }

    public func forkSession(
        id: String,
        title: String? = nil,
        turnIndex: Int? = nil
    ) async throws -> KimiSession {
        let rootID = Self.splitSessionScope(id).sessionID
        var body: [String: Any] = [:]
        if let title = Self.nonBlank(title) { body["title"] = title }
        if let turnIndex, turnIndex >= 0 { body["turn_index"] = turnIndex }
        return try await httpClient.envelope(
            KimiSession.self,
            "/api/v1/sessions/\(Self.encodePathSegment(rootID)):fork",
            method: "POST",
            body: Self.jsonData(body)
        )
    }

    public func archiveBatch(ids: [String]) async throws -> (succeeded: Int, failed: Int) {
        try await batchSessionAction("archive", ids: ids)
    }

    public func restoreBatch(ids: [String]) async throws -> (succeeded: Int, failed: Int) {
        try await batchSessionAction("restore", ids: ids)
    }

    private func batchSessionAction(_ action: String, ids: [String]) async throws -> (succeeded: Int, failed: Int) {
        guard !ids.isEmpty else { return (0, 0) }
        let chunks = stride(from: 0, to: ids.count, by: 5000).map {
            Array(ids[$0..<min($0 + 5000, ids.count)])
        }
        var succeeded = 0
        var failed = 0
        for chunk in chunks {
            let payload: BatchActionPayload = try await httpClient.envelope(
                BatchActionPayload.self,
                "/api/v1/sessions:\(action)",
                method: "POST",
                body: Self.jsonData(["ids": chunk])
            )
            succeeded += payload.succeeded
            failed += payload.failed
        }
        return (succeeded, failed)
    }

    public func reloadSession(id: String) async throws -> KimiSession {
        let rootID = Self.splitSessionScope(id).sessionID
        return try await httpClient.envelope(
            KimiSession.self,
            "/api/v1/sessions/\(Self.encodePathSegment(rootID)):reload",
            method: "POST",
            body: Self.emptyBodyData
        )
    }

    public func generateTitle(
        id: String,
        force: Bool = true,
        source: String = "digest"
    ) async throws -> String {
        let rootID = Self.splitSessionScope(id).sessionID
        let payload: TitlePayload = try await httpClient.envelope(
            TitlePayload.self,
            "/api/v1/sessions/\(Self.encodePathSegment(rootID))/title/generate",
            method: "POST",
            body: Self.jsonData(["force": force, "source": source])
        )
        return payload.title
    }

    public func importableSessions(
        target: String,
        query: String? = nil,
        pageSize: Int = 50,
        maxPages: Int = 5
    ) async throws -> KimiImportableSessionsResult {
        try requireGate(gates.canUseSessionImport, minVersion: "2.10.0", feature: "会话导入")
        let limitPages = max(1, maxPages)
        let limitSize = min(100, max(1, pageSize))
        var groups: [KimiImportableSessionGroup] = []
        var total = 0
        var cursor: String? = nil
        var lastNext: String? = nil

        for _ in 0..<limitPages {
            var queryItems = [
                URLQueryItem(name: "target", value: target),
                URLQueryItem(name: "limit", value: String(limitSize)),
            ]
            if let q = Self.nonBlank(query) { queryItems.append(URLQueryItem(name: "q", value: q)) }
            if let cursor { queryItems.append(URLQueryItem(name: "cursor", value: cursor)) }

            let page: KimiImportableSessionsResult = try await httpClient.envelope(
                KimiImportableSessionsResult.self,
                "/api/v1/sessions:importable",
                query: queryItems
            )
            groups.append(contentsOf: page.groups)
            total = page.total
            lastNext = Self.nonBlank(page.nextCursor)
            guard let next = lastNext, next != cursor else { break }
            cursor = next
        }
        return KimiImportableSessionsResult(total: total, groups: groups, nextCursor: lastNext)
    }

    public func importSessions(ids: [String], target: String) async throws {
        try requireGate(gates.canUseSessionImport, minVersion: "2.10.0", feature: "会话导入")
        guard !ids.isEmpty else { return }
        try await httpClient.send(
            "/api/v1/sessions:import",
            method: "POST",
            body: Self.jsonData(["ids": ids, "target": target])
        )
    }

    public func turns(
        sessionID: String,
        agentID: String = "main",
        beforeOrdinal: Int? = nil,
        pageSize: Int = 20
    ) async throws -> (turns: [KimiTurn], hasMore: Bool) {
        let scope = Self.splitSessionScope(sessionID, fallbackAgentID: agentID)
        let queryItems: [URLQueryItem] = {
            var items = [URLQueryItem(name: "page_size", value: String(min(200, max(1, pageSize))))]
            if let beforeOrdinal, beforeOrdinal >= 0 {
                items.append(URLQueryItem(name: "before_ordinal", value: String(beforeOrdinal)))
            }
            return items
        }()
        let path = "/api/v1/sessions/\(Self.encodePathSegment(scope.sessionID))"
            + "/agents/\(Self.encodePathSegment(scope.agentID))/turns"
        let page: TurnsPagePayload = try await httpClient.envelope(
            TurnsPagePayload.self,
            path,
            query: queryItems
        )
        return (page.turns.sorted { $0.ordinal < $1.ordinal }, page.hasMore)
    }
}

// MARK: - 内部解码负载

struct ItemsPage<T: Decodable>: Decodable {
    var items: [T]
    private enum CodingKeys: String, CodingKey { case items }
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.items = c.decodeLossyArray(T.self, forKey: .items)
    }
}

private struct SessionPagePayload: Decodable {
    var items: [KimiSession]
    var nextPageToken: String?
    private enum CodingKeys: String, CodingKey {
        case items
        case nextPageToken = "next_page_token"
    }
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.items = c.decodeLossyArray(KimiSession.self, forKey: .items)
        self.nextPageToken = c.decodeStrictString(forKey: .nextPageToken)
    }
}

private struct BatchActionPayload: Decodable {
    var succeeded: Int
    var failed: Int
    private struct ResultItem: Decodable { var ok: Bool? }
    private enum CodingKeys: String, CodingKey {
        case succeeded, failed, results
    }
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let results = (try? c.decode([ResultItem].self, forKey: .results)) ?? []
        self.succeeded = c.decodeLenientInt(forKey: .succeeded) ?? results.filter { $0.ok == true }.count
        self.failed = c.decodeLenientInt(forKey: .failed) ?? results.filter { $0.ok == false }.count
    }
}

private struct TitlePayload: Decodable {
    var title: String
    private enum CodingKeys: String, CodingKey { case title }
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.title = c.decodeStrictString(forKey: .title) ?? ""
    }
}

private struct TurnsPagePayload: Decodable {
    var turns: [KimiTurn]
    var hasMore: Bool
    private enum CodingKeys: String, CodingKey {
        case turns
        case hasMore = "has_more"
    }
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.turns = c.decodeLossyArray(KimiTurn.self, forKey: .turns)
        self.hasMore = c.decodeLenientBool(forKey: .hasMore) ?? false
    }
}
