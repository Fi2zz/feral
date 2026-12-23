import Foundation

extension KimiRESTClient {
    // MARK: - URL 元数据（2.11+）

    public func urlMetadata(url: String) async throws -> (url: String, title: String?, siteName: String?) {
        try requireGate(gates.canUseURLMetadata, minVersion: "2.11.0", feature: "链接标题卡片")
        if urlMetadataEndpointMissing {
            throw KimiError(
                code: nil,
                message: "当前服务端没有 /url-metadata 端点。",
                httpStatus: 404,
                kind: .endpointUnavailable
            )
        }
        do {
            let payload: URLMetadataPayload = try await httpClient.envelope(
                URLMetadataPayload.self,
                "/api/v1/url-metadata",
                query: [URLQueryItem(name: "url", value: url)],
                timeout: 8
            )
            return (payload.url.isEmpty ? url : payload.url, payload.title, payload.siteName)
        } catch let error as KimiError where error.kind == .endpointUnavailable {
            urlMetadataEndpointMissing = true
            await httpClient.markRouteUnavailable(KimiHTTPClient.routeKey(method: "GET", path: "/api/v1/url-metadata"))
            throw error
        }
    }

    // MARK: - UI Preferences（2.9+）

    public func uiPreferences() async throws -> (revision: Int, values: [String: JSONValue]) {
        try requireGate(gates.canUseUIPreferences, minVersion: "2.9.0", feature: "云端 UI 偏好同步")
        let payload: UIPreferencesPayload = try await httpClient.envelope(
            UIPreferencesPayload.self,
            "/api/v1/ui-preferences"
        )
        return (payload.revision, payload.values)
    }

    public func patchUIPreferences(ops: [[String: Any]], clientID: String) async throws -> Int {
        try requireGate(gates.canUseUIPreferences, minVersion: "2.9.0", feature: "云端 UI 偏好修改")
        var body: [String: Any] = ["ops": ops]
        if let cid = Self.nonBlank(clientID) { body["client_id"] = cid }
        let payload: UIPreferencesPatchPayload = try await httpClient.envelope(
            UIPreferencesPatchPayload.self,
            "/api/v1/ui-preferences",
            method: "PATCH",
            body: Self.jsonData(body)
        )
        return payload.revision
    }

    public func importUIPreferences(values: [String: JSONValue], clientID: String) async throws {
        try requireGate(gates.canUseUIPreferences, minVersion: "2.9.0", feature: "云端 UI 偏好导入")
        var body: [String: Any] = ["values": values.mapValues { $0.toAny() }]
        if let cid = Self.nonBlank(clientID) { body["client_id"] = cid }
        try await httpClient.send(
            "/api/v1/ui-preferences:import",
            method: "POST",
            body: Self.jsonData(body)
        )
    }

    public func setSessionPinned(sessionID: String, pinned: Bool, clientID: String) async throws {
        let op: [String: Any] = [
            "op": pinned ? "add" : "remove",
            "key": "sidebar.pinned_sessions",
            "value": sessionID,
        ]
        _ = try await patchUIPreferences(ops: [op], clientID: clientID)
    }

    public func setWorkspacePinned(workspaceID: String, pinned: Bool, clientID: String) async throws {
        let op: [String: Any] = [
            "op": pinned ? "add" : "remove",
            "key": "sidebar.pinned_workspaces",
            "value": workspaceID,
        ]
        _ = try await patchUIPreferences(ops: [op], clientID: clientID)
    }

    // MARK: - MCP 配置与开关

    public func mcpEntries() async throws -> [KimiMCPEntry] {
        try requireGate(gates.canUseMCPEntries, minVersion: "2.10.1", feature: "MCP 配置条目")
        let payload: MCPEntriesPayload = try await httpClient.envelope(
            MCPEntriesPayload.self,
            "/api/v1/mcp/entries"
        )
        return payload.servers
    }

    public func setMCPEntryEnabled(target: [String: Any], name: String, enabled: Bool) async throws {
        try requireGate(gates.canUseMCPEntries, minVersion: "2.10.1", feature: "MCP 配置开关")
        let body: [String: Any] = [
            "target": target,
            "name": name,
            "enabled": enabled,
        ]
        try await httpClient.send(
            "/api/v1/mcp/entries:set-enabled",
            method: "POST",
            body: Self.jsonData(body)
        )
    }

    public func mcpServersConfig() async throws -> [KimiMCPServerInfo] {
        let payload: MCPServersListPayload = try await httpClient.envelope(
            MCPServersListPayload.self,
            "/api/v1/mcp/servers"
        )
        return payload.servers
    }

    // MARK: - Workspace 信任与附加目录

    public func trustWorkspace(id: String) async throws {
        try await httpClient.send(
            "/api/v1/workspaces/\(Self.encodePathSegment(id))/trust",
            method: "POST"
        )
    }

    public func workspaceTrust(id: String) async throws -> Bool {
        let payload: TrustPayload = try await httpClient.envelope(
            TrustPayload.self,
            "/api/v1/workspaces/\(Self.encodePathSegment(id))/trust"
        )
        return payload.trusted
    }

    @discardableResult
    public func updateWorkspaceAdditionalDirs(id: String, dirs: [String]) async throws -> KimiWorkspace {
        try await httpClient.envelope(
            KimiWorkspace.self,
            "/api/v1/workspaces/\(Self.encodePathSegment(id))",
            method: "PATCH",
            body: Self.jsonData(["additional_dirs": dirs])
        )
    }

    // MARK: - Worktree

    public func worktreeBranches(workspaceID: String) async throws -> KimiGitBranches {
        try requireGate(gates.canUseWorktree, minVersion: "2.9.0", feature: "worktree 操作")
        return try await httpClient.envelope(
            KimiGitBranches.self,
            "/api/v1/workspaces/\(Self.encodePathSegment(workspaceID))/git/branches"
        )
    }

    public func worktreeAction(
        sessionID: String,
        action: String,
        body: [String: Any] = [:]
    ) async throws -> KimiSession {
        try requireGate(gates.canUseWorktree, minVersion: "2.9.0", feature: "worktree 操作")
        let allowed: Set<String> = ["retry", "cancel", "use_local", "recreate"]
        guard allowed.contains(action) else {
            throw KimiError(
                code: 40001,
                message: "不支持的 worktree 操作：\(action)（仅支持 retry / cancel / use_local / recreate）。",
                httpStatus: 400,
                kind: .other
            )
        }
        let scope = Self.splitSessionScope(sessionID)
        return try await httpClient.envelope(
            KimiSession.self,
            "/api/v1/sessions/\(Self.encodePathSegment(scope.sessionID))/worktree:\(action)",
            method: "POST",
            body: Self.jsonData(body)
        )
    }

    public func worktreeInspect(paths: [String]) async throws -> [KimiWorktreeInspection] {
        try requireGate(gates.canUseWorktree, minVersion: "2.9.0", feature: "worktree 操作")
        guard !paths.isEmpty else { return [] }
        let payload: WorktreeInspectPayload = try await httpClient.envelope(
            WorktreeInspectPayload.self,
            "/api/v1/worktrees:inspect",
            method: "POST",
            body: Self.jsonData(["paths": paths])
        )
        return payload.items
    }

    public func worktreeList() async throws -> [KimiWorktreeInfo] {
        try requireGate(gates.canUseWorktree, minVersion: "2.9.0", feature: "worktree 操作")
        let page: ItemsPage<KimiWorktreeInfo> = try await httpClient.envelope(
            ItemsPage<KimiWorktreeInfo>.self,
            "/api/v1/worktrees"
        )
        return page.items
    }

    @discardableResult
    public func worktreeRemove(path: String, deleteBranch: Bool = false) async throws -> KimiWorktreeRemoveResult {
        try requireGate(gates.canUseWorktree, minVersion: "2.9.0", feature: "worktree 操作")
        return try await httpClient.envelope(
            KimiWorktreeRemoveResult.self,
            "/api/v1/worktrees:remove",
            method: "POST",
            body: Self.jsonData(["path": path, "delete_branch": deleteBranch])
        )
    }

    // MARK: - Auth / 设备管理（KAP 代理）/ Tools

    public func authStatus() async throws -> KimiAuthServerStatus {
        try await httpClient.envelope(KimiAuthServerStatus.self, "/api/v1/auth")
    }

    public func remoteControlDevices() async throws -> (devices: [KimiRemoteControlDevice], maxDevices: Int?) {
        let payload: RemoteControlDevicesPayload = try await httpClient.envelope(
            RemoteControlDevicesPayload.self,
            "/api/v1/remote-control/devices"
        )
        return (payload.devices, payload.maxDevices)
    }

    public func renameRemoteControlDevice(id: String, alias: String) async throws {
        try await httpClient.send(
            "/api/v1/remote-control/devices/\(Self.encodePathSegment(id))",
            method: "PATCH",
            body: Self.jsonData(["alias": alias])
        )
    }

    public func deactivateRemoteControlDevice(id: String) async throws {
        try await httpClient.send(
            "/api/v1/remote-control/devices/\(Self.encodePathSegment(id))/deactivate",
            method: "POST",
            body: Self.emptyBodyData
        )
    }

    public func deleteRemoteControlDevice(id: String) async throws {
        try await httpClient.send(
            "/api/v1/remote-control/devices/\(Self.encodePathSegment(id))",
            method: "DELETE"
        )
    }

    public func tools(sessionID: String) async throws -> [KimiAgentToolInfo] {
        let rootID = Self.splitSessionScope(sessionID).sessionID
        let payload: ToolsPayload = try await httpClient.envelope(
            ToolsPayload.self,
            "/api/v1/tools",
            query: [URLQueryItem(name: "session_id", value: rootID)]
        )
        return payload.tools
    }

    // MARK: - 用量与配额重置卡（返回 JSONValue 供 K7 解 kind）

    public func fetchKAPUsage(provider: String? = nil) async throws -> JSONValue {
        var queryItems: [URLQueryItem] = []
        if let provider = Self.nonBlank(provider) {
            queryItems.append(URLQueryItem(name: "provider", value: provider))
        }
        return try await httpClient.envelope(
            JSONValue.self,
            "/api/v1/oauth/usage",
            query: queryItems
        )
    }

    public func fetchKAPUsageJSON(provider: String? = nil) async throws -> JSONValue {
        try await fetchKAPUsage(provider: provider)
    }

    public func usageKAP(provider: String? = nil) async throws -> JSONValue {
        try await fetchKAPUsage(provider: provider)
    }

    public func quotaResetCards(
        pageSize: Int = 50,
        pageToken: String? = nil,
        language: String? = "zh"
    ) async throws -> JSONValue {
        try requireGate(gates.canUseQuotaResetCards, minVersion: "2.11.0", feature: "配额重置卡")
        var queryItems = [URLQueryItem(name: "page_size", value: String(min(100, max(0, pageSize))))]
        if let token = Self.nonBlank(pageToken) {
            queryItems.append(URLQueryItem(name: "page_token", value: token))
        }
        if let language = Self.nonBlank(language) {
            queryItems.append(URLQueryItem(name: "language", value: language))
        }
        return try await httpClient.envelope(
            JSONValue.self,
            "/api/v1/oauth/quota-reset-cards",
            query: queryItems
        )
    }

    public func quotaResetCardEligibility(
        cardID: String,
        language: String? = "zh"
    ) async throws -> JSONValue {
        try requireGate(gates.canUseQuotaResetCards, minVersion: "2.11.0", feature: "配额重置卡")
        var queryItems: [URLQueryItem] = []
        if let language = Self.nonBlank(language) {
            queryItems.append(URLQueryItem(name: "language", value: language))
        }
        return try await httpClient.envelope(
            JSONValue.self,
            "/api/v1/oauth/quota-reset-cards/\(Self.encodePathSegment(cardID))/eligibility",
            query: queryItems
        )
    }

    public func useQuotaResetCard(
        cardID: String,
        language: String? = "zh"
    ) async throws -> JSONValue {
        try requireGate(gates.canUseQuotaResetCards, minVersion: "2.11.0", feature: "配额重置卡")
        var body: [String: Any] = [:]
        if let language = Self.nonBlank(language) { body["language"] = language }
        return try await httpClient.envelope(
            JSONValue.self,
            "/api/v1/oauth/quota-reset-cards/\(Self.encodePathSegment(cardID))/use",
            method: "POST",
            body: Self.jsonData(body)
        )
    }

    // MARK: - 回答赞踩反馈

    public func feedbackCreateTurn(
        sessionID: String,
        turnID: String,
        replyID: String? = nil,
        rating: String
    ) async throws -> Int {
        let rootID = Self.splitSessionScope(sessionID).sessionID
        var body: [String: Any] = [
            "kind": "turn",
            "session_id": rootID,
            "turn_id": turnID,
            "rating": rating,
            "client": "web",
        ]
        if let replyID = Self.nonBlank(replyID) { body["reply_id"] = replyID }
        let payload: FeedbackCreatePayload = try await httpClient.envelope(
            FeedbackCreatePayload.self,
            "/api/v1/feedback",
            method: "POST",
            body: Self.jsonData(body)
        )
        return payload.feedbackID
    }

    public func feedbackCancel(id: Int) async throws {
        try await httpClient.send(
            "/api/v1/feedback/\(id)",
            method: "PATCH",
            body: Self.jsonData(["kind": "cancel"])
        )
    }

    public func feedbackDetails(id: Int, reasons: [String], content: String) async throws {
        var body: [String: Any] = [
            "kind": "details",
            "reasons": Array(reasons.prefix(12)),
        ]
        // 服务端 content schema 为 min(1)：空字符串省略而非传 ""
        if let trimmed = Self.nonBlank(content) {
            body["content"] = trimmed
        }
        try await httpClient.send(
            "/api/v1/feedback/\(id)",
            method: "PATCH",
            body: Self.jsonData(body)
        )
    }

    public func feedbackFormConfig() async throws -> JSONValue? {
        let value: JSONValue = try await httpClient.envelope(
            JSONValue.self,
            "/api/v1/client-configs/feedback_form"
        )
        if value == .null { return nil }
        // 服务端真实形态 data = {name, config}；兼容直接返回 config 的对象/裸 data
        if case let .object(dict) = value, dict.keys.contains("config") {
            let inner = dict["config"] ?? .null
            return inner == .null ? nil : inner
        }
        return value
    }
}

// MARK: - 内部解码负载

private struct URLMetadataPayload: Decodable {
    var url: String
    var title: String?
    var siteName: String?
    private enum CodingKeys: String, CodingKey {
        case url, title
        case siteName = "site_name"
    }
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.url = c.decodeStrictString(forKey: .url) ?? ""
        self.title = c.decodeStrictString(forKey: .title)
        self.siteName = c.decodeStrictString(forKey: .siteName)
    }
}

private struct UIPreferencesPayload: Decodable {
    var revision: Int
    var values: [String: JSONValue]
    private enum CodingKeys: String, CodingKey { case revision, values }
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.revision = c.decodeLenientInt(forKey: .revision) ?? 0
        self.values = (try? c.decode([String: JSONValue].self, forKey: .values)) ?? [:]
    }
}

private struct UIPreferencesPatchPayload: Decodable {
    var revision: Int
    private enum CodingKeys: String, CodingKey { case revision }
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.revision = c.decodeLenientInt(forKey: .revision) ?? 0
    }
}

private struct MCPEntriesPayload: Decodable {
    var servers: [KimiMCPEntry]
    private enum CodingKeys: String, CodingKey { case servers }
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.servers = c.decodeLossyArray(KimiMCPEntry.self, forKey: .servers)
    }
}

private struct MCPServersListPayload: Decodable {
    var servers: [KimiMCPServerInfo]
    private enum CodingKeys: String, CodingKey { case servers, items }
    init(from decoder: any Decoder) throws {
        if var unkeyed = try? decoder.unkeyedContainer() {
            var list: [KimiMCPServerInfo] = []
            while !unkeyed.isAtEnd {
                if let item = try? unkeyed.decode(KimiMCPServerInfo.self) {
                    list.append(item)
                } else {
                    _ = try? unkeyed.decode(JSONValue.self)
                }
            }
            self.servers = list
            return
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.servers = c.decodeLossyArray(KimiMCPServerInfo.self, forKey: .servers)
    }
}

private struct TrustPayload: Decodable {
    var trusted: Bool
    private enum CodingKeys: String, CodingKey { case trusted }
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.trusted = c.decodeLenientBool(forKey: .trusted) ?? false
    }
}

private struct WorktreeInspectPayload: Decodable {
    var items: [KimiWorktreeInspection]
    private enum CodingKeys: String, CodingKey { case items }
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.items = c.decodeLossyArray(KimiWorktreeInspection.self, forKey: .items)
    }
}

private struct RemoteControlDevicesPayload: Decodable {
    var devices: [KimiRemoteControlDevice]
    var maxDevices: Int?
    private enum CodingKeys: String, CodingKey {
        case devices
        case maxDevices = "max_devices"
    }
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.devices = c.decodeLossyArray(KimiRemoteControlDevice.self, forKey: .devices)
        self.maxDevices = c.decodeLenientInt(forKey: .maxDevices)
    }
}

private struct ToolsPayload: Decodable {
    var tools: [KimiAgentToolInfo]
    private enum CodingKeys: String, CodingKey { case tools }
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.tools = c.decodeLossyArray(KimiAgentToolInfo.self, forKey: .tools)
    }
}

private struct FeedbackCreatePayload: Decodable {
    var feedbackID: Int
    private enum CodingKeys: String, CodingKey { case feedbackID = "feedback_id" }
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.feedbackID = c.decodeLenientInt(forKey: .feedbackID) ?? 0
    }
}
