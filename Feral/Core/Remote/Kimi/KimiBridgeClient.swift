import Foundation
import KimiKit

/// 捕获底层 `URLSession` 抛出的原始 `URLError.code`（K2 `KimiHTTPClient` 会把 URLError 包成 KimiError 丢失 code）。
private final class BridgeHTTPErrorCapture: @unchecked Sendable {
    private let lock = NSLock()
    private var codes: [Int] = []

    func record(_ value: Int) {
        lock.lock()
        defer { lock.unlock() }
        codes.append(value)
        if codes.count > 64 { codes.removeFirst(codes.count - 64) }
    }

    func take() -> Int? {
        lock.lock()
        defer { lock.unlock() }
        return codes.isEmpty ? nil : codes.removeLast()
    }
}

private final class BridgeHTTPTransport: KimiHTTPTransport, @unchecked Sendable {
    private let base: URLSessionKimiHTTPTransport
    private let capture: BridgeHTTPErrorCapture

    init(session: URLSession, capture: BridgeHTTPErrorCapture) {
        self.base = URLSessionKimiHTTPTransport(session: session)
        self.capture = capture
    }

    func perform(_ request: KimiHTTPRequest) async throws -> KimiHTTPResponse {
        do {
            return try await base.perform(request)
        } catch let error as URLError {
            capture.record(error.code.rawValue)
            throw error
        }
    }
}

struct KimiInteractionRoute: Sendable {
    var rootSessionID: String
    var interactionID: String
    var kind: String
    var questions: [KimiQuestion]
    var isPlan: Bool
    var isGoalStart: Bool
}

final class KimiBridgeStateBox: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = Storage()

    struct Storage {
        var meta: KimiMeta?
        var focusedSessionID: String?
        var sessionThinking: [String: String] = [:]
        var lastSessions: [KimiSession] = []
        var routes: [String: KimiInteractionRoute] = [:]
        var predictionIDs: [String: String] = [:]
    }

    func read<T>(_ body: (Storage) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body(storage)
    }

    func mutate(_ body: (inout Storage) -> Void) {
        lock.lock()
        defer { lock.unlock() }
        body(&storage)
    }

    func recordRoute(_ requestID: String, route: KimiInteractionRoute) {
        mutate { storage in
            storage.routes[requestID] = route
            if storage.routes.count > 1_000 {
                let keep = storage.routes.suffix(500)
                storage.routes = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
            }
        }
    }
}

/// 薄桥接客户端：每个实例对应一台 Kimi server（持有独立的 `KimiRESTClient` 与 `KimiLiveClient` 状态）。
final class KimiBridgeClient: RemoteAPI, KimiFeatureAPI, @unchecked Sendable {
    let server: RemoteServer
    let auth: KimiAuthStore
    let session: URLSession
    let rest: KimiRESTClient
    let liveBridge: KimiBridgeLive

    /// 兼容旧引用点（`client.live.statusSnapshot()` / `client.live.stop()`）。
    var live: KimiBridgeLive { liveBridge }

    private let httpTransport: BridgeHTTPTransport
    private let capture: BridgeHTTPErrorCapture
    private let httpTokenProvider: @Sendable (Bool) async throws -> String
    let box = KimiBridgeStateBox()
    let usageService: KimiUsageService
    let defaults: UserDefaults
    let unreadStore: KimiLocalUnreadStore

    init(
        server: RemoteServer,
        auth: KimiKit.KimiAuthStore = .shared,
        session: URLSession = .kimi,
        transport: (any KimiKit.KimiTransport)? = nil,
        liveConfiguration: KimiLiveConfiguration = .init(),
        defaults: UserDefaults = .standard
    ) {
        self.server = server
        self.auth = auth
        self.session = session
        self.defaults = defaults
        self.unreadStore = KimiLocalUnreadStore(defaults: defaults, serverID: server.id)

        let tokenProvider: @Sendable (Bool) async throws -> String = { forceRefresh in
            if server.isKimiDirect {
                guard !server.token.isEmpty else {
                    throw RemoteError("隧道 token 无效或已轮换。", statusCode: 401)
                }
                return server.token
            }
            return try await auth.bearerToken(forceRefresh: forceRefresh)
        }
        self.httpTokenProvider = tokenProvider

        let capture = BridgeHTTPErrorCapture()
        self.capture = capture
        let httpTransport = BridgeHTTPTransport(session: session, capture: capture)
        self.httpTransport = httpTransport

        let httpClient = KimiHTTPClient(
            endpoint: Self.makeEndpoint(for: server),
            transport: httpTransport,
            authTokenProvider: nil,
            onUnauthorized: nil,
            refreshingTokenProvider: tokenProvider
        )
        let rest = KimiRESTClient(http: httpClient)
        self.rest = rest

        let liveClient = KimiLiveClient(
            endpoint: Self.makeEndpoint(for: server),
            transport: transport ?? KimiKit.URLSessionKimiTransport(),
            tokenProvider: tokenProvider,
            configuration: liveConfiguration
        )
        self.liveBridge = KimiBridgeLive(liveClient: liveClient, rest: rest)
        self.usageService = KimiUsageService(session: session, auth: auth)
    }

    deinit {
        let liveBridge = self.liveBridge
        Task { await liveBridge.stop() }
    }

    var cursorIsNumericOrdinal: Bool { true }
    var supportsFileFind: Bool { false }
    var supportsRawDownload: Bool { true }
    var supportsTurnDiff: Bool { true }

    static func makeEndpoint(for server: RemoteServer, origin: String? = nil) -> KimiServerEndpoint {
        let originString = origin ?? server.url
        let region = URL(string: originString)?.host
            .flatMap { KimiRegion.region(forRelayHost: $0) } ?? .mainland
        return KimiServerEndpoint(
            origin: originString,
            deviceID: server.isKimiDirect ? nil : server.deviceID,
            directToken: server.isKimiDirect ? (server.token.isEmpty ? nil : server.token) : nil,
            region: region
        )
    }

    /// 预注入/缓存 meta（等价 `KimiRESTClient.setMeta`），同时桥内同步缓存供门控与命令列表使用。
    func setMeta(_ meta: KimiKit.KimiMeta) async {
        await rest.setMeta(meta)
        box.mutate { $0.meta = meta }
    }

    func mapError(_ error: any Error) -> any Error {
        if let remote = error as? RemoteError { return remote }
        if error is KimiMetaGateError { return error }
        if KimiBridgeError.isCancellation(error) { return CancellationError() }
        return KimiBridgeError.map(
            error,
            isDirect: server.isKimiDirect,
            urlErrorCode: capture.take()
        )
    }

    func bridgeCall<T>(_ operation: () async throws -> T) async throws -> T {
        do {
            return try await operation()
        } catch {
            throw mapError(error)
        }
    }

    func ensureMetaLoaded() async {
        if await rest.currentMeta() != nil { return }
        if let fetched = try? await rest.info() {
            box.mutate { $0.meta = fetched }
        }
    }

    // MARK: - Info & meta

    func info(server: RemoteServer, url: String) async throws -> RemoteServerInfo {
        do {
            let endpoint = Self.makeEndpoint(for: server, origin: url)
            let http = KimiHTTPClient(
                endpoint: endpoint,
                transport: httpTransport,
                authTokenProvider: nil,
                onUnauthorized: nil,
                refreshingTokenProvider: httpTokenProvider
            )
            let meta: KimiMeta = try await http.envelope(
                KimiMeta.self, "/api/v1/meta", timeout: 10
            )
            let validated = try KimiMetaGateError.validate(meta)
            await rest.setMeta(validated)
            box.mutate { $0.meta = validated }
            return RemoteServerInfo(
                version: validated.serverVersion ?? "",
                pid: nil,
                urls: nil,
                paths: nil,
                product: validated.product,
                kapVersion: validated.kimiAgentProtocolVersion,
                capabilities: validated.capabilities,
                experimentalFlags: validated.experimentalFlags,
                homeDir: validated.homeDir
            )
        } catch {
            throw mapError(error)
        }
    }

    /// 诊断专用：保留原始 `KimiMeta` / `KimiError` / `KimiMetaGateError`（包内 `KimiLayerBuilder` 按原始类型分层）。
    func fetchMetaResult() async -> Result<KimiKit.KimiMeta, any Error> {
        do {
            let meta = try await rest.info()
            box.mutate { $0.meta = meta }
            return .success(meta)
        } catch {
            return .failure(error)
        }
    }

    func authStatusResult() async -> Result<KimiAuthServerStatus, any Error> {
        do {
            return .success(try await rest.authStatus())
        } catch {
            return .failure(error)
        }
    }

    // MARK: - 兼容旧 HTTP 入口（perform / envelope / raw / send）

    private func performURL(_ path: String, query: [URLQueryItem], origin: String?) throws -> URL {
        let endpoint = Self.makeEndpoint(for: server, origin: origin)
        let base = try endpoint.apiBaseString()
        let parts = path.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let pathOnly = String(parts[0])
        var inlineItems: [URLQueryItem] = []
        if parts.count > 1 {
            inlineItems = URLComponents(string: "http://kimi.invalid/?" + String(parts[1]))?.queryItems ?? []
        }
        guard var components = URLComponents(string: base) else {
            throw RemoteError("Kimi 请求地址无效。")
        }
        let basePrefix = components.percentEncodedPath
        var relative = pathOnly
        while relative.hasPrefix("/") { relative.removeFirst() }
        let fullPath: String
        if relative == "api/v1" || relative.hasPrefix("api/v1/") {
            fullPath = basePrefix + "/" + relative
        } else {
            fullPath = basePrefix + "/api/v1" + (relative.isEmpty ? "" : "/" + relative)
        }
        components.path = fullPath.removingPercentEncoding ?? fullPath
        let combined = inlineItems + query
        if !combined.isEmpty {
            let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
            components.percentEncodedQuery = combined.map { item -> String in
                let name = item.name.addingPercentEncoding(withAllowedCharacters: allowed) ?? item.name
                guard let value = item.value else { return name }
                let encoded = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
                return name + "=" + encoded
            }.joined(separator: "&")
        }
        guard let url = components.url else { throw RemoteError("Kimi 请求地址无效。") }
        return url
    }

    private func sendOnce(url: URL, method: String, body: Data?, contentType: String?, token: String?) async throws -> (Data, Int) {
        var request = URLRequest(url: url)
        request.httpMethod = method
        if let token, !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if let body {
            request.httpBody = body
            request.setValue(contentType ?? "application/json", forHTTPHeaderField: "Content-Type")
        }
        do {
            let (data, response) = try await session.data(for: request)
            return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let error as URLError {
            let message = error.code == .timedOut
                ? (server.isKimiDirect ? "Kimi 请求超时，请检查直连隧道连接。" : "Kimi 请求超时（relay 限制约 30 秒）。")
                : error.localizedDescription
            throw RemoteError(message, urlErrorCode: error.code.rawValue)
        }
    }

    func perform(
        _ path: String,
        method: String = "GET",
        query: [URLQueryItem] = [],
        body: Data? = nil,
        origin: String? = nil,
        contentType: String? = nil
    ) async throws -> (Data, Int) {
        let url = try performURL(path, query: query, origin: origin)
        let token = try await resolveToken(forceRefresh: false)
        var result = try await sendOnce(url: url, method: method, body: body, contentType: contentType, token: token)
        if result.1 == 401, !server.isKimiDirect {
            let refreshed = try await resolveToken(forceRefresh: true)
            result = try await sendOnce(url: url, method: method, body: body, contentType: contentType, token: refreshed)
        }
        return result
    }

    private func resolveToken(forceRefresh: Bool) async throws -> String {
        if server.isKimiDirect {
            guard !server.token.isEmpty else {
                throw RemoteError("隧道 token 无效或已轮换。", statusCode: 401)
            }
            return server.token
        }
        do {
            return try await auth.bearerToken(forceRefresh: forceRefresh)
        } catch {
            throw mapError(error)
        }
    }

    private func mapHTTPFailure(status: Int, data: Data) -> RemoteError {
        KimiBridgeError.map(
            KimiKit.KimiError.fromHTTP(httpStatus: status, body: data, endpoint: nil),
            isDirect: server.isKimiDirect
        )
    }

    func envelope<T: Decodable>(
        _ path: String,
        method: String = "GET",
        query: [URLQueryItem] = [],
        body: Data? = nil,
        origin: String? = nil
    ) async throws -> T {
        let (data, status) = try await perform(path, method: method, query: query, body: body, origin: origin)
        guard status == 200,
              let envelope = try? JSONDecoder().decode(BridgeEnvelope<T>.self, from: data),
              envelope.code == 0,
              let payload = envelope.data
        else { throw mapHTTPFailure(status: status, data: data) }
        return payload
    }

    func raw(
        _ path: String,
        method: String = "GET",
        query: [URLQueryItem] = [],
        body: Data? = nil,
        origin: String? = nil
    ) async throws -> Data {
        let (data, status) = try await perform(path, method: method, query: query, body: body, origin: origin)
        guard status == 200 else { throw mapHTTPFailure(status: status, data: data) }
        return data
    }

    func send(
        _ path: String,
        method: String = "POST",
        body: Data? = nil,
        origin: String? = nil
    ) async throws {
        let (data, status) = try await perform(path, method: method, body: body, origin: origin)
        guard status == 200 else { throw mapHTTPFailure(status: status, data: data) }
        if let code = (try? JSONDecoder().decode(BridgeCodeOnly.self, from: data))?.code, code != 0 {
            throw mapHTTPFailure(status: status, data: data)
        }
    }

    // MARK: - Sessions & projects

    func mapSession(_ s: KimiSession) -> RemoteSession {
        var remote = KimiBridgeMapper.session(s)
        remote.viewedMilliseconds = unreadStore.viewedMilliseconds(for: s.id)
        return remote
    }

    func sessions(server: RemoteServer) async throws -> [RemoteSession] {
        let list = try await bridgeCall { try await rest.sessions(archived: false, includeGit: false) }
        box.mutate { $0.lastSessions = list }
        return list.map { mapSession($0) }
    }

    func sessionsPage(
        server: RemoteServer, cursor: String?, pageSize: Int
    ) async throws -> (items: [RemoteSession], nextCursor: String?) {
        let page = try await bridgeCall {
            try await rest.sessionsPage(
                archived: false, includeGit: false, pageSize: pageSize, cursor: cursor, query: nil
            )
        }
        return (page.items.map { mapSession($0) }, page.nextPageToken)
    }

    func childSessions(server: RemoteServer, parentID: String) async throws -> [RemoteSession] { [] }

    func archivedSessions(server: RemoteServer) async throws -> [RemoteSession] {
        let list = try await bridgeCall { try await rest.sessions(archived: true, includeGit: false) }
        return list.map { mapSession($0) }
    }

    func searchSessions(server: RemoteServer, query: String) async throws -> [RemoteSession] {
        await ensureMetaLoaded()
        let list = try await bridgeCall { try await rest.searchSessions(query: query) }
        return list.map { mapSession($0) }
    }

    func projects(server: RemoteServer) async throws -> [RemoteProject] {
        try await bridgeCall {
            try await rest.workspaces().map(KimiBridgeMapper.project)
        }
    }

    func createSession(server: RemoteServer, directory: String) async throws -> RemoteSession {
        await ensureMetaLoaded()
        let s = try await bridgeCall {
            // 只有目录精确等于某 workspace root 时才显式传 workspaceID；子目录传 nil 走 workspace_root 由服务端归组。
            let target = URL(fileURLWithPath: directory).standardizedFileURL.path
            let workspaces = try? await rest.workspaces()
            let exact = workspaces?.first {
                URL(fileURLWithPath: $0.root).standardizedFileURL.path == target
            }
            return try await rest.createSession(workspaceID: exact?.id, directory: directory)
        }
        return mapSession(s)
    }

    func renameSession(server: RemoteServer, sessionID: String, title: String) async throws {
        try await bridgeCall { try await rest.renameSession(id: KimiScope.root(sessionID), title: title) }
    }

    func deleteSession(server: RemoteServer, sessionID: String) async throws {
        try await bridgeCall {
            _ = try await rest.deleteSession(id: KimiScope.root(sessionID))
        }
    }

    func setArchived(server: RemoteServer, sessionID: String, archived: Bool) async throws {
        try await bridgeCall { try await rest.setArchived(id: KimiScope.root(sessionID), archived: archived) }
    }

    func forkSession(server: RemoteServer, sessionID: String) async throws -> RemoteSession {
        try await bridgeCall {
            mapSession(try await rest.forkSession(id: KimiScope.root(sessionID)))
        }
    }

    func exportSession(server: RemoteServer, sessionID: String) async throws -> Data {
        try await bridgeCall { try await exportDiagnosticZip(server: server, sessionID: sessionID) }
    }

    func session(server: RemoteServer, id: String) async throws -> RemoteSession {
        let scope = KimiScope.split(id)
        if scope.agent != "main" || id != scope.root {
            // scoped key（含 `root::main` 也保持 id 原样返回、parentID 设为纯根 id）
            let root = try await bridgeCall { try await rest.session(id: scope.root) }
            let rootRemote = KimiBridgeMapper.session(root)
            let cachedTitle = await liveBridge.subagentTitle(rootSessionID: scope.root, agentID: scope.agent)
            let title: String
            if scope.agent == "main" {
                title = rootRemote.title
            } else if let cachedTitle, !cachedTitle.isEmpty {
                title = cachedTitle
            } else {
                title = "子代理 · \(scope.agent.prefix(8))"
            }
            var remote = rootRemote
            remote.id = id
            remote.parentID = scope.root
            remote.title = title
            remote.updatedAt = Date()
            return remote
        }
        return try await bridgeCall {
            mapSession(try await rest.session(id: id))
        }
    }

    func activeSessionIDs(server: RemoteServer) async throws -> Set<String> {
        try await bridgeCall {
            Set(try await rest.sessions(archived: false, includeGit: false).filter { $0.activity == "turn" }.map(\.id))
        }
    }

    // MARK: - Models, commands, agents, MCP, swarm

    func models(server: RemoteServer, directory: String?) async throws -> [RemoteModelInfo] {
        try await bridgeCall {
            try await rest.models().map(KimiBridgeMapper.model)
        }
    }

    func switchModel(
        server: RemoteServer, sessionID: String, model: RemoteModelInfo, variant: String? = nil
    ) async throws {
        let rootID = KimiScope.root(sessionID)
        var config: [String: Any] = ["model": model.modelID]
        var effectiveThinking = KimiScope.nonBlank(variant)
        if effectiveThinking == "default" { effectiveThinking = nil }
        if effectiveThinking == nil {
            // 切模型时若旧思考档不被新模型支持，显式带上新模型默认档，避免后续请求报 effort 不支持。
            let current = box.read { $0.sessionThinking[rootID] }
            if let current, !current.isEmpty, !model.variants.isEmpty,
               !model.variants.contains(current),
               let fallback = KimiScope.nonBlank(model.defaultEffort) {
                effectiveThinking = fallback
            }
        }
        if let effectiveThinking {
            config["thinking"] = effectiveThinking
        }
        try await bridgeCall {
            _ = try await rest.updateProfile(sessionID: rootID, agentConfig: config)
        }
        box.mutate { storage in
            if let effectiveThinking {
                storage.sessionThinking[rootID] = effectiveThinking
            } else {
                storage.sessionThinking[rootID] = nil
            }
        }
    }

    func redeemPairing(_ link: OpenCodePairingLink) async throws -> RemoteServer {
        throw RemoteError("Kimi Code 请使用扫码、设备列表或直连方式配对。")
    }

    func switchAgent(server: RemoteServer, sessionID: String, agent: String) async throws {
        throw RemoteError("Kimi Code 不支持切换内置 agent。")
    }

    func setSwarmMode(server: RemoteServer, sessionID: String, enabled: Bool) async throws -> RemoteSwarmModeState? {
        try await bridgeCall {
            var config: [String: Any] = ["swarm_mode": enabled]
            if enabled { config["tower_mode"] = false }
            let result = try await rest.updateProfile(sessionID: KimiScope.root(sessionID), agentConfig: config)
            guard let agent = result.agent else {
                return RemoteSwarmModeState(enabled: enabled, revision: nil)
            }
            return RemoteSwarmModeState(enabled: agent.swarmMode ?? enabled, revision: agent.profileRevision)
        }
    }

    func commands(server: RemoteServer) async throws -> [RemoteCommand] {
        await ensureMetaLoaded()
        let meta = await rest.currentMeta()
        let gates = await rest.gates
        let flags = meta?.experimentalFlags ?? [:]

        var commands: [RemoteCommand] = [
            RemoteCommand(name: "/new", description: "新建会话"),
            RemoteCommand(name: "/plan", description: "开关计划模式（/plan on|off）"),
            RemoteCommand(name: "/swarm", description: "开关 Swarm 多代理模式，或派发并行任务"),
            RemoteCommand(name: "/goal", description: "创建或控制目标（/goal pause|resume|cancel）"),
            RemoteCommand(name: "/btw", description: "开启旁路对话（不影响主会话上下文）"),
            RemoteCommand(name: "/compact", description: "压缩上下文，可附压缩指令"),
            RemoteCommand(name: "/undo", description: "撤销上一轮对话（不回滚代码改动）"),
            RemoteCommand(name: "/fork", description: "从当前会话分叉出新会话"),
            RemoteCommand(name: "/reload", description: "重新加载会话与配置"),
            RemoteCommand(name: "/export", description: "导出会话"),
            RemoteCommand(name: "/feedback", description: "提交使用反馈"),
        ]
        if flags["tower"] == true {
            commands.insert(
                RemoteCommand(name: "/tower", description: "开关 Tower 实验模式（重启后生效）"),
                at: 3
            )
        }

        if gates.canUseSkills {
            let rootSession: String? = box.read { $0.focusedSessionID }
            if let skills = try? await rest.skills(sessionID: rootSession) {
                for skill in skills {
                    let commandName = skill.source == "builtin" ? "/\(skill.name)" : "/skill:\(skill.name)"
                    guard !commands.contains(where: { $0.name == commandName }) else { continue }
                    commands.append(RemoteCommand(
                        name: commandName,
                        description: skill.description.isEmpty ? "技能 · \(skill.name)" : skill.description
                    ))
                }
            }
        }
        return commands
    }

    func agents(server: RemoteServer) async throws -> [RemoteAgentInfo] { [] }

    func mcpServers(server: RemoteServer) async throws -> [RemoteMCPServer] {
        try await bridgeCall {
            let list = try await rest.mcpServersConfig()
            return list.map { RemoteMCPServer(name: $0.name, status: KimiBridgeMapper.mcpStatus(enabled: $0.enabled)) }
        }
    }

    func setMCPConnected(server: RemoteServer, name: String, connected: Bool) async throws {
        try await bridgeCall {
            let entries = try await rest.mcpEntries()
            guard let entry = entries.first(where: { $0.name == name }) else {
                throw KimiKit.KimiError(
                    code: nil, message: "未找到名为 \(name) 的 MCP 配置项。",
                    httpStatus: 404, kind: .other
                )
            }
            try await rest.setMCPEntryEnabled(target: entry.editTarget, name: name, enabled: connected)
        }
    }

    // MARK: - Transcript & messages

    func messagesPage(server: RemoteServer, sessionID: String, cursor: String?) async throws -> RemoteMessagesPage {
        let scope = KimiScope.split(sessionID)
        let before: Int? = {
            guard let cursor, !cursor.isEmpty else { return nil }
            return Int(cursor)
        }()
        let page = try await bridgeCall {
            try await rest.turns(sessionID: scope.root, agentID: scope.agent, beforeOrdinal: before)
        }
        let sorted = page.turns.sorted { $0.ordinal < $1.ordinal }
        let messages = KimiBridgeMapper.messages(from: sorted, rootSessionID: scope.root)
        let next: String? = page.hasMore ? sorted.map(\.ordinal).min().map(String.init) : nil
        // 只把“最新一页”喂给 reducer（绝不喂 before_ordinal 旧分页）
        if cursor == nil {
            await liveBridge.ingestLatestRESTTurns(
                sessionID: scope.root, agentID: scope.agent, turns: sorted, hasMore: page.hasMore
            )
        }
        return RemoteMessagesPage(messages: messages, nextCursor: next)
    }

    func sessionDiffFiles(
        server: RemoteServer, sessionID: String, from userMessageID: String
    ) async throws -> [String] {
        let rootID = KimiScope.root(sessionID)
        do {
            return try await bridgeCall {
                let page = try await rest.turns(sessionID: rootID, agentID: "main", beforeOrdinal: nil, pageSize: 20)
                var targetTurn: KimiTurn?
                for turn in page.turns {
                    let ids = turn.promptIds ?? []
                    if ids.contains(userMessageID) || turn.turnId == userMessageID
                        || turn.items.contains(where: { $0.itemId == userMessageID }) {
                        targetTurn = turn
                    }
                }
                guard let turn = targetTurn else { return [] }
                if let turnNumber = turn.turnNumber {
                    do {
                        let changes = try await rest.fileHistoryChanges(sessionID: rootID, turnNumber: turnNumber)
                        if changes.recorded, !changes.changes.isEmpty {
                            return changes.changes.map(\.path)
                        }
                    } catch {
                        if KimiBridgeError.isCancellation(error) { throw CancellationError() }
                        // 历史变更查询失败时退回工具改动路径兜底。
                    }
                }
                // 工具兜底
                var paths: [String] = []
                var seen: Set<String> = []
                for item in turn.items where item.type == "tool_call" {
                    let vm = KimiToolPresenter.viewModel(from: item)
                    for path in vm.changedFiles where seen.insert(path).inserted {
                        paths.append(path)
                    }
                }
                return paths
            }
        } catch {
            _ = try optionalFileOperationError(error)
            return []
        }
    }

    /// 可选文件能力统一错误处理：取消/401/网络错误上抛，仅 40409/40401/版本门/路由缺失返回 nil。
    private func optionalFileOperationError(_ error: any Error) throws -> RemoteError? {
        if KimiBridgeError.isCancellation(error) { throw CancellationError() }
        if error is KimiMetaGateError { return nil }
        if let kimi = error as? KimiKit.KimiError,
           kimi.kind == .unsupportedCapability || kimi.kind == .endpointUnavailable {
            return nil
        }
        let mappedAny = mapError(error)
        if let remote = mappedAny as? RemoteError {
            if remote.endpointUnavailable { return nil }
            if let code = remote.code, [40409, 40401, 40420, 40422].contains(code) { return nil }
            throw remote
        }
        throw mappedAny
    }

    func media(server: RemoteServer, sessionID: String, fileID: String) async throws -> Data {
        try await bridgeCall {
            try await rest.downloadMedia(sessionID: KimiScope.root(sessionID), fileID: fileID)
        }
    }

    // MARK: - Inbox & prompts & interrupt

    func inbox(server: RemoteServer, sessionID: String) async throws -> [RemoteInboxItem] {
        let rootID = KimiScope.root(sessionID)
        // KAP GET /prompts 固定 main 队列；inbox 只放 queued（绝不把 active 放进 inbox）
        let queued = try await bridgeCall { try await rest.queuedPrompts(sessionID: rootID, agentID: "main") }
        return queued.map { item in
            RemoteInboxItem(
                id: item.promptID, sessionID: rootID, text: item.text,
                delivery: .queue, isCompaction: false
            )
        }
    }

    func cancelInbox(server: RemoteServer, sessionID: String, inputID: String) async throws {
        try await bridgeCall {
            try await rest.abortPrompt(sessionID: KimiScope.root(sessionID), promptID: inputID)
        }
    }

    func prompt(
        server: RemoteServer, sessionID: String, text: String,
        images: [RemoteImage], files: [RemoteFileReference],
        delivery: RemoteDelivery?, messageID: String
    ) async throws -> RemotePromptReceipt {
        try await prompt(RemotePromptRequest(
            server: server, sessionID: sessionID, text: text, images: images,
            files: files, delivery: delivery, messageID: messageID,
            submissionMode: nil, contentData: nil, allowRouteFallback: true
        ))
    }

    func prompt(_ request: RemotePromptRequest) async throws -> RemotePromptReceipt {
        let scope = KimiScope.split(request.sessionID)
        let mode: KimiPromptSubmissionMode?
        switch request.submissionMode {
        case .put: mode = .put
        case .post: mode = .post
        case nil: mode = nil
        }
        let submission = KimiPromptSubmission(
            sessionID: scope.root,
            promptID: request.messageID,
            text: request.text,
            images: request.images.map { image in
                KimiPromptImage(
                    data: image.data,
                    fileID: image.remote?.fileID,
                    mime: image.mime,
                    name: image.name
                )
            },
            files: request.files.map { file in
                KimiPromptFile(
                    fileID: file.fileID,
                    path: file.path.isEmpty ? nil : file.path,
                    name: file.name,
                    mime: file.mime,
                    byteCount: file.byteCount.map(Int64.init)
                )
            },
            skills: request.skills,
            delivery: request.delivery?.rawValue,
            agentID: scope.agent != "main" ? scope.agent : nil,
            submissionMode: mode,
            allowRouteFallback: request.allowRouteFallback,
            metadata: request.metadata,
            rawContentBlocksData: request.contentData
        )
        let receipt = try await bridgeCall { try await rest.prompt(submission) }
        return Self.remoteReceipt(receipt, fallbackID: request.messageID)
    }

    func remotePrompt(
        sessionID: String, promptID: String, text: String, agentID: String?, delivery: String?
    ) async throws -> RemotePromptReceipt {
        let receipt = try await bridgeCall {
            try await rest.prompt(KimiPromptSubmission(
                sessionID: sessionID,
                promptID: promptID,
                text: text,
                delivery: delivery,
                agentID: agentID
            ))
        }
        return Self.remoteReceipt(receipt, fallbackID: promptID)
    }

    static func remoteReceipt(_ receipt: KimiPromptReceipt, fallbackID: String) -> RemotePromptReceipt {
        let status: RemotePromptStatus
        switch receipt.status {
        case "blocked": status = .blocked
        case "failed": status = .failed
        default:
            if receipt.isQueued { status = .queued } else { status = .running }
        }
        return RemotePromptReceipt(
            promptID: receipt.promptID.isEmpty ? fallbackID : receipt.promptID,
            userMessageID: receipt.userMessageId,
            status: status,
            wasAborted: receipt.wasAborted
        )
    }

    func interrupt(server: RemoteServer, sessionID: String) async throws {
        let scope = KimiScope.split(sessionID)
        try await bridgeCall {
            _ = try await rest.cancelSession(
                sessionID: scope.root,
                agentID: scope.agent != "main" ? scope.agent : nil,
                includeBackground: false
            )
        }
    }

    func markViewed(server: RemoteServer, sessionID: String, idle: Int64) async throws {
        let nowMs = Int64(Date().timeIntervalSince1970 * 1_000)
        unreadStore.markViewed(sessionID: KimiScope.root(sessionID), atMillis: max(nowMs, idle))
    }

    func markSessionUnread(server: RemoteServer, sessionID: String) async {
        unreadStore.markUnread(sessionID: KimiScope.root(sessionID))
    }

    // MARK: - Files & shells

    private func resolveFilesystemSessionID(directory: String) -> String? {
        if let focused = box.read({ $0.focusedSessionID }), !focused.isEmpty {
            return focused
        }
        let last = box.read { $0.lastSessions }
        let dir = URL(fileURLWithPath: directory).standardizedFileURL.path
        return last.first { session in
            let cwd = URL(fileURLWithPath: session.directory).standardizedFileURL.path
            return !cwd.isEmpty && (dir == cwd || dir.hasPrefix(cwd + "/"))
        }?.id
    }

    func listDirectory(server: RemoteServer, directory: String, path: String?) async throws -> RemoteFileListing {
        let root = URL(fileURLWithPath: directory).standardizedFileURL.path
        let target = URL(fileURLWithPath: path ?? directory).standardizedFileURL.path
        if let sid = resolveFilesystemSessionID(directory: root) {
            if let listing = try? await bridgeCall({
                let page = try await rest.listFiles(sessionID: sid, path: target)
                let entries = page.items.map { item in
                    RemoteFileEntry(
                        path: page.absolutePath(for: item.path),
                        type: item.isDir ? "directory" : "file",
                        gitStatus: item.gitStatus
                    )
                }
                return RemoteFileListing(directory: target, entries: entries)
            }) {
                return listing
            }
        }
        // 无会话上下文或 fs:list 不可用时回退目录浏览（单冒号 /fs:browse）
        let page = try await browseDirectories(server: server, path: target)
        let entries = page.entries.map { entry in
            RemoteFileEntry(path: entry.path, type: entry.type)
        }
        return RemoteFileListing(directory: page.path.isEmpty ? target : page.path, entries: entries)
    }

    func readFile(server: RemoteServer, directory: String, path: String) async throws -> String {
        let data = try await readFileData(server: server, directory: directory, path: path)
        guard let text = String(data: data, encoding: .utf8) else {
            throw RemoteError("这个文件不是文本。")
        }
        return text
    }

    func readFileData(server: RemoteServer, directory: String, path: String) async throws -> Data {
        let root = RemoteFileTree.normalizedPath(directory)
        let file = RemoteFileTree.normalizedPath(path)
        if !RemoteFileTree.isWithinRoot(file, root: root) {
            // 会话根外只放行系统临时目录（agent 产物 /tmp/...）：回退带鉴权的全局 fs:content。
            guard RemoteFileTree.isTemporaryExternalPath(file) else {
                throw RemoteError("这个文件超出项目目录。")
            }
            let response = try await bridgeCall {
                try await rest.httpClient.raw(
                    "/api/v1/fs:content",
                    query: [URLQueryItem(name: "path", value: file)],
                    allowedStatuses: [200, 206]
                )
            }
            return response.body
        }
        if let sid = resolveFilesystemSessionID(directory: root),
           let result = try? await rest.readFile(sessionID: sid, path: file),
           !result.truncated {
            if result.encoding == "base64" || result.isBinary {
                if let data = Data(base64Encoded: result.content) {
                    return data
                }
            } else {
                return Data(result.content.utf8)
            }
        }
        // truncated 或 base64 解码失败时回退全量原始读取，绝不返回残缺 Data。
        let response = try await bridgeCall {
            try await rest.httpClient.raw(
                "/api/v1/fs:content",
                query: [URLQueryItem(name: "path", value: file)],
                allowedStatuses: [200, 206]
            )
        }
        return response.body
    }

    func fileSize(server: RemoteServer, directory: String, path: String) async throws -> Int64? {
        guard let sid = resolveFilesystemSessionID(directory: directory) else { return nil }
        let target = RemoteFileTree.resolvedReadPath(
            path, directory: directory, provider: .kimiCode
        )
        do {
            return try await rest.fileSize(sessionID: sid, path: target)
        } catch {
            _ = try optionalFileOperationError(error)
            return nil
        }
    }

    func findFiles(server: RemoteServer, directory: String, query: String, limit: Int) async throws -> [RemoteFileEntry] {
        await ensureMetaLoaded()
        return try await bridgeCall {
            let sid = resolveFilesystemSessionID(directory: directory)
            let cleanQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
            let hits = try await rest.searchFiles(
                sessionID: sid,
                workspace: sid == nil ? directory : nil,
                query: cleanQuery,
                limit: min(200, max(1, limit))
            )
            let entries = hits.map { hit -> RemoteFileEntry in
                let path = hit.absolutePath ?? hit.path
                let isDir = hit.kind == "directory" || hit.kind == "dir"
                return RemoteFileEntry(path: path, type: isDir ? "directory" : "file")
            }
            if entries.isEmpty, cleanQuery.isEmpty {
                let root = URL(fileURLWithPath: directory).standardizedFileURL.path
                if let listing = try? await listDirectory(server: server, directory: root, path: root) {
                    return listing.entries
                }
            }
            return entries
        }
    }

    func browseDirectories(server: RemoteServer, path: String?) async throws -> RemoteDirectoryPage {
        try await bridgeCall {
            let page = try await rest.browseDirectories(path: path)
            let entries = page.entries.map { entry in
                RemoteFileEntry(path: entry.path, type: entry.isDir ? "directory" : "file")
            }
            return RemoteDirectoryPage(path: page.path, parentPath: page.parent, entries: entries)
        }
    }

    func createDirectory(server: RemoteServer, path: String) async throws -> String {
        try await bridgeCall { try await rest.createDirectory(path: path) }
    }

    func registerProject(server: RemoteServer, root: String, name: String?) async throws -> RemoteProject {
        try await bridgeCall {
            KimiBridgeMapper.project(try await rest.registerWorkspace(root: root, name: name))
        }
    }

    func uploadPromptAttachment(
        server: RemoteServer, sourceURL: URL, name: String, mime: String
    ) async throws -> RemoteUploadedFile {
        let cleanName = RemoteFileUpload.sanitizedName(name)
        let cleanMime = KimiScope.nonBlank(mime) ?? "application/octet-stream"
        // 构造内存 multipart Data 经 K2 httpClient.envelope 发送（保证 URLSession/测试拦截器都能直接读到 body）。
        let uploaded: KimiUploadedFile = try await bridgeCall {
            let fileData = try Data(contentsOf: sourceURL)
            let boundary = "Feral-\(UUID().uuidString)"
            let safeName = cleanName
                .replacingOccurrences(of: "\"", with: "_")
                .replacingOccurrences(of: "\r", with: "_")
                .replacingOccurrences(of: "\n", with: "_")
            var body = Data()
            body.append(contentsOf: "--\(boundary)\r\n".utf8)
            body.append(contentsOf: "Content-Disposition: form-data; name=\"file\"; filename=\"\(safeName)\"\r\n".utf8)
            body.append(contentsOf: "Content-Type: \(cleanMime)\r\n\r\n".utf8)
            body.append(fileData)
            body.append(contentsOf: "\r\n--\(boundary)--\r\n".utf8)

            return try await rest.httpClient.envelope(
                KimiUploadedFile.self,
                "/api/v1/files",
                method: "POST",
                body: body,
                headers: ["Content-Type": "multipart/form-data; boundary=\(boundary)"]
            )
        }
        return RemoteUploadedFile(
            fileID: uploaded.id,
            size: Int(clamping: uploaded.size),
            name: uploaded.name.isEmpty ? cleanName : uploaded.name,
            mime: uploaded.mediaType.isEmpty ? cleanMime : uploaded.mediaType
        )
    }

    func runningShells(server: RemoteServer, directory: String) async throws -> [RemoteShell] {
        await liveBridge.runningShells(sessionID: box.read { $0.focusedSessionID })
    }

    func shellOutput(server: RemoteServer, directory: String, shellID: String) async throws -> String {
        await liveBridge.shellOutput(taskID: shellID, sessionID: box.read { $0.focusedSessionID })
    }

    func stopShell(server: RemoteServer, directory: String, shellID: String) async throws {
        try await liveBridge.stopTask(taskID: shellID, sessionID: box.read { $0.focusedSessionID })
    }

    func runningJobs(server: RemoteServer, sessionID: String) async throws -> [RemoteJob] {
        await liveBridge.runningJobs(sessionID: sessionID)
    }

    func cancelJob(server: RemoteServer, jobID: String) async throws {
        try await liveBridge.stopTask(taskID: jobID, sessionID: box.read { $0.focusedSessionID })
    }

    // MARK: - Live

    func focusSession(_ sessionID: String?) async {
        box.mutate { $0.focusedSessionID = sessionID.flatMap { KimiScope.nonBlank($0) }.map { KimiScope.root($0) } }
        await liveBridge.setFocus(sessionID)
    }

    func events(server: RemoteServer) -> AsyncThrowingStream<RemoteEvent, Error> {
        liveBridge.events()
    }

    func stopLive() async {
        await liveBridge.stop()
    }
}

private struct BridgeEnvelope<T: Decodable>: Decodable {
    var code: Int
    var data: T?
}

private struct BridgeCodeOnly: Decodable {
    var code: Int?
}
