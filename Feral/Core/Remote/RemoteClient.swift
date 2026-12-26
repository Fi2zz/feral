import Foundation

/// 远程 OpenCode server 的 V2 REST + SSE 客户端。
protocol RemoteAPI: Sendable {
    func info(server: RemoteServer, url: String) async throws -> RemoteServerInfo
    func redeemPairing(_ link: OpenCodePairingLink) async throws -> RemoteServer
    func sessions(server: RemoteServer) async throws -> [RemoteSession]
    func sessionsPage(
        server: RemoteServer, cursor: String?, pageSize: Int
    ) async throws -> (items: [RemoteSession], nextCursor: String?)
    func childSessions(server: RemoteServer, parentID: String) async throws -> [RemoteSession]
    func archivedSessions(server: RemoteServer) async throws -> [RemoteSession]
    func searchSessions(server: RemoteServer, query: String) async throws -> [RemoteSession]
    func projects(server: RemoteServer) async throws -> [RemoteProject]
    func createSession(server: RemoteServer, directory: String) async throws -> RemoteSession
    func renameSession(server: RemoteServer, sessionID: String, title: String) async throws
    func deleteSession(server: RemoteServer, sessionID: String) async throws
    func setArchived(server: RemoteServer, sessionID: String, archived: Bool) async throws
    func forkSession(server: RemoteServer, sessionID: String) async throws -> RemoteSession
    func exportSession(server: RemoteServer, sessionID: String) async throws -> Data
    func commands(server: RemoteServer) async throws -> [RemoteCommand]
    func models(server: RemoteServer, directory: String?) async throws -> [RemoteModelInfo]
    func agents(server: RemoteServer) async throws -> [RemoteAgentInfo]
    func switchModel(
        server: RemoteServer, sessionID: String, model: RemoteModelInfo, variant: String?
    ) async throws
    func switchAgent(server: RemoteServer, sessionID: String, agent: String) async throws
    func setSwarmMode(server: RemoteServer, sessionID: String, enabled: Bool) async throws -> RemoteSwarmModeState?
    func mcpServers(server: RemoteServer) async throws -> [RemoteMCPServer]
    func setMCPConnected(server: RemoteServer, name: String, connected: Bool) async throws
    func listDirectory(server: RemoteServer, directory: String, path: String?) async throws -> RemoteFileListing
    func browseDirectories(server: RemoteServer, path: String?) async throws -> RemoteDirectoryPage
    func createDirectory(server: RemoteServer, path: String) async throws -> String
    func registerProject(server: RemoteServer, root: String, name: String?) async throws -> RemoteProject
    func readFile(server: RemoteServer, directory: String, path: String) async throws -> String
    var supportsFileFind: Bool { get }
    var supportsRawDownload: Bool { get }
    func findFiles(
        server: RemoteServer, directory: String, query: String, limit: Int
    ) async throws -> [RemoteFileEntry]
    func fileSize(server: RemoteServer, directory: String, path: String) async throws -> Int64?
    func readFileData(server: RemoteServer, directory: String, path: String) async throws -> Data
    func uploadFile(
        server: RemoteServer, directory: String, sourceURL: URL, name: String,
        tmp: String, progress: @escaping (Int64) -> Void
    ) async throws -> String
    func uploadPromptAttachment(
        server: RemoteServer, sourceURL: URL, name: String, mime: String
    ) async throws -> RemoteUploadedFile
    func runningShells(server: RemoteServer, directory: String) async throws -> [RemoteShell]
    func shellOutput(server: RemoteServer, directory: String, shellID: String) async throws -> String
    func stopShell(server: RemoteServer, directory: String, shellID: String) async throws
    func runningJobs(server: RemoteServer, sessionID: String) async throws -> [RemoteJob]
    func cancelJob(server: RemoteServer, jobID: String) async throws
    func session(server: RemoteServer, id: String) async throws -> RemoteSession
    func activeSessionIDs(server: RemoteServer) async throws -> Set<String>
    func messagesPage(server: RemoteServer, sessionID: String, cursor: String?) async throws -> RemoteMessagesPage
    var supportsTurnDiff: Bool { get }
    func sessionDiffFiles(
        server: RemoteServer, sessionID: String, from userMessageID: String
    ) async throws -> [String]
    func inbox(server: RemoteServer, sessionID: String) async throws -> [RemoteInboxItem]
    func cancelInbox(server: RemoteServer, sessionID: String, inputID: String) async throws
    func message(
        server: RemoteServer, sessionID: String, messageID: String
    ) async throws -> RemoteMessage?
    func prompt(
        server: RemoteServer, sessionID: String, text: String,
        images: [RemoteImage], files: [RemoteFileReference],
        delivery: RemoteDelivery?, messageID: String
    ) async throws -> RemotePromptReceipt
    func prompt(_ request: RemotePromptRequest) async throws -> RemotePromptReceipt
    func media(server: RemoteServer, sessionID: String, fileID: String) async throws -> Data
    func interrupt(server: RemoteServer, sessionID: String) async throws
    func markViewed(server: RemoteServer, sessionID: String, idle: Int64) async throws
    func pendingRequests(server: RemoteServer, sessionID: String, directory: String) async throws -> RemotePendingRequests
    func replyPermission(
        server: RemoteServer, sessionID: String, requestID: String,
        decision: RemotePermissionDecision, message: String?
    ) async throws
    func replyForm(
        server: RemoteServer, sessionID: String, formID: String,
        answer: [String: RemoteFormValue]
    ) async throws
    func cancelForm(server: RemoteServer, sessionID: String, formID: String) async throws
    func focusSession(_ sessionID: String?) async
    func events(server: RemoteServer) -> AsyncThrowingStream<RemoteEvent, Error>
    /// 停止实时连接（Kimi WS）；OpenCode 等无持久连接的 provider 默认 no-op。
    func stopLive() async
}

extension RemoteAPI {
    var kimiFeature: (any KimiFeatureAPI)? { self as? (any KimiFeatureAPI) }

    func sessionsPage(
        server: RemoteServer, cursor: String?, pageSize: Int
    ) async throws -> (items: [RemoteSession], nextCursor: String?) {
        (try await sessions(server: server), nil)
    }

    func message(
        server: RemoteServer, sessionID: String, messageID: String
    ) async throws -> RemoteMessage? {
        try await messagesPage(server: server, sessionID: sessionID, cursor: nil)
            .messages.first { $0.id == messageID }
    }

    func prompt(_ request: RemotePromptRequest) async throws -> RemotePromptReceipt {
        try await prompt(
            server: request.server, sessionID: request.sessionID, text: request.text,
            images: request.images, files: request.files,
            delivery: request.delivery, messageID: request.messageID
        )
    }

    /// Kimi 的 `messagesPage` 游标是轮次 ordinal，可按数字比较；OpenCode 保持不透明。
    var cursorIsNumericOrdinal: Bool { false }

    /// OpenCode 的 SSE 是全局的；Kimi 需要按会话订阅。
    func focusSession(_ sessionID: String?) async {}

    func stopLive() async {}

    func setSwarmMode(server: RemoteServer, sessionID: String, enabled: Bool) async throws -> RemoteSwarmModeState? { nil }

    /// 默认基于 listDirectory 实现目录浏览（OpenCode 直接用）；Kimi 覆盖为 fs::browse 以突破 workspace 限制。
    func browseDirectories(server: RemoteServer, path: String?) async throws -> RemoteDirectoryPage {
        let listing = try await listDirectory(server: server, directory: path ?? "", path: path)
        let current = listing.directory.isEmpty ? (path ?? "") : listing.directory
        let nodes = RemoteFileTree.build(entries: listing.entries, directory: current)
            .filter(\.isDirectory)
        let entries = nodes.map { RemoteFileEntry(path: $0.absolutePath, type: "directory") }
        return RemoteDirectoryPage(
            path: current, parentPath: parentDirectoryPath(of: current), entries: entries
        )
    }

    func createDirectory(server: RemoteServer, path: String) async throws -> String {
        throw RemoteError("这台电脑不支持新建文件夹。")
    }

    func registerProject(server: RemoteServer, root: String, name: String?) async throws -> RemoteProject {
        throw RemoteError("这台电脑不支持预注册项目。")
    }

    private func parentDirectoryPath(of path: String) -> String? {
        guard !path.isEmpty, path != "/" else { return nil }
        let parent = URL(fileURLWithPath: path).deletingLastPathComponent().path
        return parent == path || parent.isEmpty ? nil : parent
    }

    /// 只有 Kimi 的历史图片带 ref；OpenCode 的图片在消息里已经是 Data。
    func media(server: RemoteServer, sessionID: String, fileID: String) async throws -> Data {
        throw RemoteError("这台电脑不支持读取历史图片。")
    }

    /// 最近一页消息，给只关心消息本身的调用方。
    func messages(server: RemoteServer, sessionID: String) async throws -> [RemoteMessage] {
        try await messagesPage(server: server, sessionID: sessionID, cursor: nil).messages
    }

    /// 只有 OpenCode 提供递归文件查找；Kimi 走逐层 list。
    var supportsFileFind: Bool { false }

    /// 默认跟随递归查找能力；Kimi 可单独支持原始文件读取。
    var supportsRawDownload: Bool { supportsFileFind }

    /// 只有新版 OpenCode 提供按轮次查询变更文件；旧服务 404 时由调用方静默降级。
    var supportsTurnDiff: Bool { false }

    func sessionDiffFiles(
        server: RemoteServer, sessionID: String, from userMessageID: String
    ) async throws -> [String] { [] }

    /// Kimi 不暴露子会话；默认没有子代理会话能力。
    func childSessions(server: RemoteServer, parentID: String) async throws -> [RemoteSession] {
        []
    }

    func findFiles(
        server: RemoteServer, directory: String, query: String, limit: Int
    ) async throws -> [RemoteFileEntry] { [] }

    func fileSize(server: RemoteServer, directory: String, path: String) async throws -> Int64? {
        nil
    }

    func readFileData(server: RemoteServer, directory: String, path: String) async throws -> Data {
        throw RemoteError("这台电脑不支持下载文件。")
    }

    func uploadFile(
        server: RemoteServer, directory: String, sourceURL: URL, name: String,
        tmp: String, progress: @escaping (Int64) -> Void
    ) async throws -> String {
        throw RemoteError("这台电脑不支持上传文件。")
    }

    func uploadPromptAttachment(
        server: RemoteServer, sourceURL: URL, name: String, mime: String
    ) async throws -> RemoteUploadedFile {
        throw RemoteError("这台电脑不支持上传提示词附件。")
    }
}

nonisolated enum RemoteAPIFactory {
    static func make(for server: RemoteServer) -> any RemoteAPI {
        switch server.provider {
        case .opencode: RemoteClient()
        case .kimiCode: KimiBridgeClient(server: server)
        }
    }
}

nonisolated struct RemoteClient: RemoteAPI {
    let session: URLSession

    init(session: URLSession = RemoteClient.makeSession()) {
        self.session = session
    }

    static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 15
        return URLSession(configuration: configuration)
    }

    // MARK: - Pairing

    func redeemPairing(_ link: OpenCodePairingLink) async throws -> RemoteServer {
        let origins = link.redeemOrigins
        let outcome = await withTaskGroup(
            of: Result<RemoteServer, RemoteError>.self,
            returning: Result<RemoteServer, RemoteError>.self
        ) { group in
            for origin in origins {
                group.addTask {
                    do {
                        let anonymous = RemoteServer(
                            name: link.name ?? "电脑", url: origin, token: "", alternateURLs: []
                        )
                        let payload: PairingSessionPayload = try await getRaw(
                            "/auth/connect/\(link.code)",
                            server: anonymous,
                            timeout: 15
                        )
                        let name = link.name
                            ?? payload.device?.name?.trimmingCharacters(in: .whitespacesAndNewlines)
                            ?? URL(string: origin)?.host
                            ?? "电脑"
                        var server = RemoteServer(
                            name: name,
                            url: origin,
                            token: payload.token,
                            alternateURLs: link.candidateOrigins
                        )
                        if let info = try? await info(server: server, url: origin),
                           let urls = info.urls {
                            var seen = Set(server.candidateURLs)
                            server.alternateURLs += urls.compactMap(RemoteServer.normalizedOrigin).filter {
                                seen.insert($0).inserted
                            }
                        }
                        return .success(server)
                    } catch let error as RemoteError {
                        return .failure(error)
                    } catch {
                        return .failure(RemoteError(error.localizedDescription))
                    }
                }
            }

            var failures: [RemoteError] = []
            while let result = await group.next() {
                switch result {
                case let .success(server):
                    group.cancelAll()
                    return .success(server)
                case let .failure(error):
                    failures.append(error)
                }
            }
            return .failure(Self.pairingFailure(failures))
        }

        switch outcome {
        case let .success(server): return server
        case let .failure(error): throw error
        }
    }

    private static func pairingFailure(_ failures: [RemoteError]) -> RemoteError {
        if failures.contains(where: { $0.statusCode == 401 }) {
            return RemoteError("这个配对码已过期或已被使用。重新运行 `opencode pair --remote`。", statusCode: 401)
        }
        if failures.contains(where: { $0.statusCode == 404 }) {
            return RemoteError("这台电脑的 OpenCode 不支持配对。更新后重试，或手动填地址。", statusCode: 404)
        }
        return failures.last ?? RemoteError("无法连接这台电脑。")
    }

    // MARK: - Connection

    func info(server: RemoteServer, url: String) async throws -> RemoteServerInfo {
        let info: RemoteServerInfo = try await getRaw("/api/info", server: server.choosing(url), timeout: 3.5)
        guard !info.version.isEmpty else { throw RemoteError("这个地址不是 OpenCode server。") }
        guard info.identifies(server) else {
            throw RemoteError("这个地址上是另一台 OpenCode server。")
        }
        return info
    }

    // MARK: - Sessions

    func sessions(server: RemoteServer) async throws -> [RemoteSession] {
        try await fetchSessions(server: server, archived: false, search: nil)
    }

    func archivedSessions(server: RemoteServer) async throws -> [RemoteSession] {
        try await fetchSessions(server: server, archived: true, search: nil)
    }

    func childSessions(server: RemoteServer, parentID: String) async throws -> [RemoteSession] {
        let query = [
            URLQueryItem(name: "parentID", value: parentID),
            URLQueryItem(name: "order", value: "desc"),
            URLQueryItem(name: "limit", value: "100"),
        ]
        let payload: SessionsPayload = try await getRaw("/api/session", server: server, query: query)
        return payload.data
            .filter { $0.id != parentID }
            .map(Self.session(from:))
    }

    func searchSessions(server: RemoteServer, query: String) async throws -> [RemoteSession] {
        try await fetchSessions(server: server, archived: false, search: query)
    }

    private func fetchSessions(server: RemoteServer, archived: Bool, search: String?) async throws -> [RemoteSession] {
        var query = [
            URLQueryItem(name: "limit", value: "50"),
            URLQueryItem(name: "parentID", value: "null"),
            URLQueryItem(name: "archived", value: archived ? "true" : "false"),
            URLQueryItem(name: "order", value: "desc"),
        ]
        if let search, !search.isEmpty {
            query.append(URLQueryItem(name: "search", value: search))
        }
        let payload: SessionsPayload = try await getRaw("/api/session", server: server, query: query)
        return payload.data.filter { $0.parentID == nil }.map(Self.session(from:))
    }

    func projects(server: RemoteServer) async throws -> [RemoteProject] {
        let payload: [ProjectPayload] = try await getRaw("/api/project", server: server)
        return payload.map {
            RemoteProject(
                id: $0.id,
                name: $0.name ?? $0.repository ?? URL(fileURLWithPath: $0.canonical).lastPathComponent,
                directory: $0.canonical
            )
        }
    }

    func createSession(server: RemoteServer, directory: String) async throws -> RemoteSession {
        struct Body: Encodable {
            struct Location: Encodable { var directory: String }
            var id: String
            var location: Location
        }
        let body = Body(id: "ses_" + UUID().uuidString, location: .init(directory: directory))
        let payload: DataPayload<SessionPayload> = try await sendJSON(
            "/api/session", method: "POST", server: server, body: body
        )
        return Self.session(from: payload.data)
    }

    func renameSession(server: RemoteServer, sessionID: String, title: String) async throws {
        struct Body: Encodable { var title: String }
        try await send(
            "/api/session/\(sessionID)", method: "PATCH", server: server,
            body: try encode(Body(title: title)), timeout: 60
        )
    }

    func deleteSession(server: RemoteServer, sessionID: String) async throws {
        try await send("/api/session/\(sessionID)", method: "DELETE", server: server)
    }

    func setArchived(server: RemoteServer, sessionID: String, archived: Bool) async throws {
        struct Body: Encodable { var archived: Bool }
        try await send(
            "/api/session/\(sessionID)", method: "PATCH", server: server,
            body: try encode(Body(archived: archived))
        )
    }

    func forkSession(server: RemoteServer, sessionID: String) async throws -> RemoteSession {
        let payload: DataPayload<SessionPayload> = try await sendJSON(
            "/api/session/\(sessionID)/fork", method: "POST", server: server, body: EmptyBody()
        )
        return Self.session(from: payload.data)
    }

    func exportSession(server: RemoteServer, sessionID: String) async throws -> Data {
        try await send(
            "/api/experimental/session/\(sessionID)/export",
            method: "GET", server: server, timeout: 60
        )
    }

    func commands(server: RemoteServer) async throws -> [RemoteCommand] {
        let payload: DataPayload<[CommandPayload]> = try await getRaw("/api/command", server: server)
        return payload.data.map { RemoteCommand(name: $0.name, description: $0.description) }
    }

    func models(server: RemoteServer, directory: String?) async throws -> [RemoteModelInfo] {
        let query = directory.map { [URLQueryItem(name: "location[directory]", value: $0)] } ?? []
        let payload: DataPayload<[ModelInfoPayload]> = try await getRaw(
            "/api/model", server: server, query: query
        )
        return payload.data
            .filter { $0.enabled && ($0.status == nil || $0.status == "active") }
            .map {
            RemoteModelInfo(
                providerID: $0.providerID,
                modelID: $0.modelID,
                name: $0.name,
                catalogID: $0.id,
                contextLimit: $0.limit?.context.flatMap { $0 > 0 ? $0 : nil },
                variants: ($0.variants ?? []).map(\.id).filter { $0 != "default" }
            )
        }
    }

    func agents(server: RemoteServer) async throws -> [RemoteAgentInfo] {
        let payload: DataPayload<[AgentPayload]> = try await getRaw("/api/agent", server: server)
        return payload.data.map { RemoteAgentInfo(name: $0.name, description: $0.description) }
    }

    func switchModel(
        server: RemoteServer,
        sessionID: String,
        model: RemoteModelInfo,
        variant: String? = nil
    ) async throws {
        struct Ref: Encodable { var id: String; var providerID: String; var variant: String? }
        struct Body: Encodable { var model: Ref }
        try await send(
            "/api/session/\(sessionID)/model", method: "POST", server: server,
            body: try encode(Body(model: Ref(
                id: model.modelID,
                providerID: model.providerID,
                variant: variant == "default" ? nil : variant
            )))
        )
    }

    func switchAgent(server: RemoteServer, sessionID: String, agent: String) async throws {
        struct Body: Encodable { var agent: String }
        try await send(
            "/api/session/\(sessionID)/agent", method: "POST", server: server,
            body: try encode(Body(agent: agent))
        )
    }

    func mcpServers(server: RemoteServer) async throws -> [RemoteMCPServer] {
        let payload: DataPayload<[MCPPayload]> = try await getRaw("/api/mcp", server: server)
        return payload.data.map { RemoteMCPServer(name: $0.name, status: $0.status ?? "unknown") }
    }

    func setMCPConnected(server: RemoteServer, name: String, connected: Bool) async throws {
        let encoded = name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? name
        try await send(
            "/api/experimental/mcp/\(encoded)/\(connected ? "connect" : "disconnect")",
            method: "POST", server: server, timeout: 30
        )
    }
    func listDirectory(server: RemoteServer, directory: String, path: String?) async throws -> RemoteFileListing {
        var query = [URLQueryItem(name: "location[directory]", value: directory)]
        if let path {
            query.append(URLQueryItem(name: "path", value: path))
        }
        let payload: DirectoryListingPayload = try await getRaw(
            "/api/fs/list", server: server, query: query
        )
        return RemoteFileListing(directory: payload.location.directory, entries: payload.data)
    }

    func readFile(server: RemoteServer, directory: String, path: String) async throws -> String {
        let data = try await readFileData(server: server, directory: directory, path: path)
        return String(decoding: data, as: UTF8.self)
    }

    func readFileData(server: RemoteServer, directory: String, path: String) async throws -> Data {
        // 不要预先 percent-encode：makeRequest 用 URLComponents.path 统一编码一次，
        // 否则中文/空格会变成 %25E8...。
        return try await send(
            "/api/fs/read/\(path)", method: "GET", server: server,
            query: [URLQueryItem(name: "location[directory]", value: directory)],
            timeout: 30
        )
    }

    var supportsFileFind: Bool { true }

    func findFiles(
        server: RemoteServer, directory: String, query: String, limit: Int
    ) async throws -> [RemoteFileEntry] {
        let payload: DirectoryListingPayload = try await getRaw(
            "/api/fs/find", server: server,
            query: [
                URLQueryItem(name: "location[directory]", value: directory),
                URLQueryItem(name: "query", value: query),
                URLQueryItem(name: "limit", value: String(limit)),
            ]
        )
        return payload.data
    }

    func fileSize(server: RemoteServer, directory: String, path: String) async throws -> Int64? {
        var request = try makeRequest(
            path: "/api/fs/read/\(path)", server: server,
            query: [URLQueryItem(name: "location[directory]", value: directory)],
            method: "GET", body: nil, timeout: 15
        )
        request.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        let response: URLResponse
        do {
            // bytes(for:) 先拿到响应头；Range 被忽略时不要为了一个大小把整个文件读进内存。
            (_, response) = try await session.bytes(
                for: request, delegate: RedirectBlocker()
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let error as URLError {
            throw RemoteError(Self.urlMessage(error), urlErrorCode: error.code.rawValue)
        }
        guard let http = response as? HTTPURLResponse else {
            throw RemoteError("这台电脑返回了无法识别的响应。")
        }
        if http.statusCode == 404 {
            throw RemoteError("文件不存在。", statusCode: 404)
        }
        if let range = http.value(forHTTPHeaderField: "Content-Range"),
           let total = Self.totalBytes(inContentRange: range) {
            return total
        }
        if http.statusCode == 200 {
            // 服务端忽略 Range：不读 body，避免大文件进内存。
            return nil
        }
        guard (200..<300).contains(http.statusCode) else {
            throw RemoteError(
                "读取文件大小失败（HTTP \(http.statusCode)）。",
                statusCode: http.statusCode
            )
        }
        return nil
    }

    private static func totalBytes(inContentRange value: String) -> Int64? {
        guard let slash = value.lastIndex(of: "/") else { return nil }
        return Int64(value[value.index(after: slash)...])
    }

    func uploadFile(
        server: RemoteServer, directory: String, sourceURL: URL, name: String,
        tmp: String, progress: @escaping (Int64) -> Void
    ) async throws -> String {
        let target = RemoteFileUpload.targetPath(tmp: tmp, name: name)
        var request = try makeRequest(
            path: "/api/experimental/fs/write", server: server,
            query: [
                URLQueryItem(name: "location[directory]", value: directory),
                URLQueryItem(name: "path", value: target),
            ],
            method: "POST", body: nil, timeout: 120
        )
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.upload(
                for: request, fromFile: sourceURL,
                delegate: UploadProgressDelegate(progress: progress)
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let error as URLError {
            throw RemoteError(Self.urlMessage(error), urlErrorCode: error.code.rawValue)
        }
        guard let http = response as? HTTPURLResponse else {
            throw RemoteError("这台电脑返回了无法识别的响应。")
        }
        if http.statusCode == 404 {
            throw RemoteError("这台电脑的 OpenCode 需要更新后才支持上传。", statusCode: 404)
        }
        guard (200..<300).contains(http.statusCode) else {
            throw RemoteError(
                Self.serverMessage(from: data) ?? "上传失败（HTTP \(http.statusCode)）。",
                statusCode: http.statusCode
            )
        }
        do {
            return try JSONDecoder().decode(DataPayload<WrittenFilePayload>.self, from: data).data.path
        } catch {
            throw RemoteError("无法解析这台电脑的响应。")
        }
    }

    func runningShells(server: RemoteServer, directory: String) async throws -> [RemoteShell] {
        let payload: DataPayload<[ShellPayload]> = try await getRaw(
            "/api/shell", server: server,
            query: [URLQueryItem(name: "location[directory]", value: directory)]
        )
        return payload.data.filter { $0.status == "running" }.map {
            RemoteShell(id: $0.id, command: $0.command, status: $0.status ?? "running")
        }
    }

    func shellOutput(server: RemoteServer, directory: String, shellID: String) async throws -> String {
        let payload: DataPayload<ShellOutputPayload> = try await getRaw(
            "/api/shell/\(shellID)/output", server: server,
            query: [
                URLQueryItem(name: "location[directory]", value: directory),
                URLQueryItem(name: "cursor", value: "0"),
                URLQueryItem(name: "limit", value: "20000"),
            ]
        )
        return payload.data.output
    }

    func stopShell(server: RemoteServer, directory: String, shellID: String) async throws {
        try await send(
            "/api/shell/\(shellID)", method: "DELETE", server: server,
            query: [URLQueryItem(name: "location[directory]", value: directory)]
        )
    }
    func runningJobs(server: RemoteServer, sessionID: String) async throws -> [RemoteJob] {
        let payload: DataPayload<[JobPayload]> = try await getRaw(
            "/api/experimental/job", server: server,
            query: [
                URLQueryItem(name: "sessionID", value: sessionID),
                URLQueryItem(name: "descendants", value: "true"),
                URLQueryItem(name: "status", value: "running"),
            ]
        )
        return payload.data.map {
            RemoteJob(id: $0.id, kind: $0.kind, sessionID: $0.sessionID, status: $0.status)
        }
    }

    func cancelJob(server: RemoteServer, jobID: String) async throws {
        try await send(
            "/api/experimental/job/\(jobID)/cancel", method: "POST", server: server
        )
    }

    func session(server: RemoteServer, id: String) async throws -> RemoteSession {
        let payload: DataPayload<SessionPayload> = try await getRaw("/api/session/\(id)", server: server)
        return Self.session(from: payload.data)
    }

    func activeSessionIDs(server: RemoteServer) async throws -> Set<String> {
        let payload: DataPayload<[String: ActiveSessionPayload]> = try await getRaw(
            "/api/session/active", server: server, timeout: 3.5
        )
        return Set(payload.data.keys)
    }

    var supportsTurnDiff: Bool { true }

    func sessionDiffFiles(
        server: RemoteServer, sessionID: String, from userMessageID: String
    ) async throws -> [String] {
        let payload: DataPayload<[SessionDiffFilePayload]> = try await getRaw(
            "/api/session/\(sessionID)/diff", server: server,
            query: [
                URLQueryItem(name: "from", value: userMessageID),
                URLQueryItem(name: "context", value: "0"),
            ]
        )
        return payload.data
            .filter { $0.status?.lowercased() != "deleted" }
            .map(\.file)
    }

    func messagesPage(
        server: RemoteServer, sessionID: String, cursor: String?
    ) async throws -> RemoteMessagesPage {
        var query = [URLQueryItem(name: "limit", value: "100")]
        if let cursor {
            query.append(URLQueryItem(name: "cursor", value: cursor))
        } else {
            query.append(URLQueryItem(name: "order", value: "desc"))
        }
        let payload: MessagesPayload = try await getRaw(
            "/api/session/\(sessionID)/message", server: server, query: query
        )
        return RemoteMessagesPage(
            messages: payload.data.reversed().compactMap(Self.message(from:)),
            nextCursor: payload.cursor?.next,
            contextUsage: Self.contextUsage(from: payload.data)
        )
    }

    // MARK: - Composer

    func inbox(server: RemoteServer, sessionID: String) async throws -> [RemoteInboxItem] {
        let payload: DataPayload<[InboxItemPayload]> = try await getRaw(
            "/api/session/\(sessionID)/inbox", server: server
        )
        return payload.data.compactMap(Self.inboxItem(from:))
    }

    func cancelInbox(server: RemoteServer, sessionID: String, inputID: String) async throws {
        try await send(
            "/api/session/\(sessionID)/inbox/\(inputID)",
            method: "DELETE", server: server
        )
    }

    func message(
        server: RemoteServer, sessionID: String, messageID: String
    ) async throws -> RemoteMessage? {
        do {
            let payload: DataPayload<MessagePayload> = try await getRaw(
                "/api/session/\(sessionID)/message/\(messageID)", server: server
            )
            return Self.message(from: payload.data)
        } catch let error as RemoteError where error.statusCode == 404 {
            return nil
        }
    }

    func prompt(
        server: RemoteServer, sessionID: String, text: String,
        images: [RemoteImage], files: [RemoteFileReference],
        delivery: RemoteDelivery?, messageID: String
    ) async throws -> RemotePromptReceipt {
        struct Body: Encodable {
            struct File: Encodable {
                var uri: String
                var name: String
            }
            struct Metadata: Encodable {
                var attachments: [RemoteFileReference]?
            }
            var id: String
            var text: String
            var files: [File]?
            var delivery: String?
            var metadata: Metadata?
        }
        let imageFiles = images.enumerated().compactMap { index, image -> Body.File? in
            guard let data = image.data else { return nil }
            return Body.File(
                uri: "data:\(image.mime);base64,\(data.base64EncodedString())",
                name: image.name ?? "image-\(index + 1).jpg"
            )
        }
        let body = Body(
            id: messageID,
            text: RemoteFileReference.modelText(text, files: files),
            files: imageFiles.isEmpty ? nil : imageFiles,
            delivery: delivery?.rawValue,
            metadata: files.isEmpty ? nil : Body.Metadata(attachments: files)
        )
        let data = try await send(
            "/api/session/\(sessionID)/prompt",
            method: "POST", server: server, body: try encode(body), timeout: 30
        )
        return Self.promptReceipt(data: data, messageID: messageID)
    }

    private static func promptReceipt(data: Data, messageID: String) -> RemotePromptReceipt {
        struct Payload: Decodable { var status: String? }
        struct Envelope: Decodable { var data: Payload? }
        let statusText = (try? JSONDecoder().decode(Envelope.self, from: data))?.data?.status
            ?? (try? JSONDecoder().decode(Payload.self, from: data))?.status
        return RemotePromptReceipt(
            promptID: messageID, userMessageID: nil,
            status: RemotePromptStatus(rawValue: statusText ?? "running") ?? .running
        )
    }

    func interrupt(server: RemoteServer, sessionID: String) async throws {
        try await send(
            "/api/session/\(sessionID)/interrupt",
            method: "POST",
            server: server,
            query: [URLQueryItem(name: "resume", value: "true")]
        )
    }

    func markViewed(server: RemoteServer, sessionID: String, idle: Int64) async throws {
        struct Body: Encodable { var idle: Int64 }
        try await send(
            "/api/session/\(sessionID)/view",
            method: "POST", server: server, body: try encode(Body(idle: idle))
        )
    }

    // MARK: - Pending requests

    func pendingRequests(server: RemoteServer, sessionID: String, directory: String) async throws -> RemotePendingRequests {
        let query = [URLQueryItem(name: "location[directory]", value: directory)]
        async let permissions: DataPayload<[PermissionPayload]> = getRaw(
            "/api/permission/request", server: server, query: query, timeout: 60
        )
        async let forms: DataPayload<[FormPayload]> = getRaw(
            "/api/form", server: server, query: query, timeout: 60
        )
        let (permissionPayload, formPayload) = try await (permissions, forms)
        return RemotePendingRequests(
            permissions: permissionPayload.data.map(Self.permission(from:)),
            forms: formPayload.data.map(Self.form(from:))
        )
    }

    func replyPermission(
        server: RemoteServer, sessionID: String, requestID: String,
        decision: RemotePermissionDecision, message: String?
    ) async throws {
        struct Body: Encodable {
            var decision: String
            var message: String?
        }
        try await send(
            "/api/session/\(sessionID)/permission/\(requestID)/reply",
            method: "POST", server: server,
            body: try encode(Body(decision: decision.rawValue, message: message))
        )
    }

    func replyForm(
        server: RemoteServer, sessionID: String, formID: String,
        answer: [String: RemoteFormValue]
    ) async throws {
        struct Body: Encodable { var answer: [String: RemoteFormValue] }
        try await send(
            "/api/session/\(sessionID)/form/\(formID)/reply",
            method: "POST", server: server, body: try encode(Body(answer: answer))
        )
    }

    func cancelForm(server: RemoteServer, sessionID: String, formID: String) async throws {
        try await send(
            "/api/session/\(sessionID)/form/\(formID)",
            method: "DELETE", server: server
        )
    }

    // MARK: - Events

    func events(server: RemoteServer) -> AsyncThrowingStream<RemoteEvent, Error> {
        AsyncThrowingStream { continuation in
            let activity = RemoteStreamActivityBox()
            let task = Task {
                do {
                    var request = try makeRequest(
                        path: "/api/event", server: server, method: "GET", body: nil,
                        timeout: 60 * 60
                    )
                    request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                    let (bytes, response) = try await session.bytes(for: request, delegate: RedirectBlocker())
                    guard let http = response as? HTTPURLResponse else {
                        throw RemoteError("事件流返回了无法识别的响应。")
                    }
                    guard (200..<300).contains(http.statusCode) else {
                        throw RemoteError("事件流连接失败（HTTP \(http.statusCode)）。", statusCode: http.statusCode)
                    }
                    // 服务端每个事件就是一行 `data: {json}`，不保证有空行分隔；
                    // 逐行解码，和官方客户端一致。
                    for try await line in bytes.lines {
                        activity.note()
                        guard line.hasPrefix("data:") else { continue }
                        let payload = String(line.dropFirst(5))
                        if let event = try? RemoteEventDecoder.decode(payload) {
                            continuation.yield(event)
                        }
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish(throwing: CancellationError())
                } catch let error as URLError where error.code == .cancelled {
                    continuation.finish(throwing: CancellationError())
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            let watchdog = Task {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(5))
                    guard !Task.isCancelled else { return }
                    if activity.isStale() {
                        task.cancel()
                        continuation.finish(throwing: RemoteError("事件流长时间没有活动，正在重连。"))
                        return
                    }
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
                watchdog.cancel()
            }
        }
    }

    // MARK: - Transport

    private func encode<T: Encodable>(_ value: T) throws -> Data {
        try JSONEncoder().encode(value)
    }

    private func sendJSON<T: Encodable, R: Decodable>(
        _ path: String, method: String, server: RemoteServer, body: T, timeout: TimeInterval = 15
    ) async throws -> R {
        let data = try await send(
            path, method: method, server: server, body: try encode(body), timeout: timeout
        )
        do { return try JSONDecoder().decode(R.self, from: data) }
        catch { throw RemoteError("无法解析这台电脑的响应。") }
    }

    private struct EmptyBody: Encodable {}

    private func getRaw<T: Decodable>(
        _ path: String,
        server: RemoteServer,
        query: [URLQueryItem] = [],
        timeout: TimeInterval = 10
    ) async throws -> T {
        let data = try await send(
            path, method: "GET", server: server, query: query, body: nil, timeout: timeout
        )
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw RemoteError("无法解析这台电脑的响应。")
        }
    }

    @discardableResult
    private func send(
        _ path: String,
        method: String,
        server: RemoteServer,
        query: [URLQueryItem] = [],
        body: Data? = nil,
        timeout: TimeInterval = 10
    ) async throws -> Data {
        let request = try makeRequest(
            path: path, server: server, query: query, method: method, body: body, timeout: timeout
        )
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request, delegate: RedirectBlocker())
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let error as URLError {
            throw RemoteError(Self.urlMessage(error), urlErrorCode: error.code.rawValue)
        }
        guard let http = response as? HTTPURLResponse else {
            throw RemoteError("这台电脑返回了无法识别的响应。")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw RemoteError(Self.serverMessage(from: data) ?? "请求失败（HTTP \(http.statusCode)）。",
                              statusCode: http.statusCode)
        }
        return data
    }

    private func makeRequest(
        path: String,
        server: RemoteServer,
        query: [URLQueryItem] = [],
        method: String,
        body: Data?,
        timeout: TimeInterval
    ) throws -> URLRequest {
        guard var components = URLComponents(string: server.url) else {
            throw RemoteError("服务器地址无效。")
        }
        components.path = path
        if !query.isEmpty { components.queryItems = query }
        guard let url = components.url else { throw RemoteError("服务器地址无效。") }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Feral/0.1.0", forHTTPHeaderField: "User-Agent")
        if !server.token.isEmpty {
            let credential = Data("opencode:\(server.token)".utf8).base64EncodedString()
            request.setValue("Basic \(credential)", forHTTPHeaderField: "Authorization")
        }
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return request
    }

    private static func urlMessage(_ error: URLError) -> String {
        switch error.code {
        case .cannotConnectToHost: "连不上这台电脑。确认 OpenCode 还在运行，地址也没变。"
        case .cannotFindHost: "找不到这台电脑。检查地址或网络。"
        case .notConnectedToInternet: "手机没有联网。"
        case .timedOut: "连接超时。电脑可能不在线。"
        default: "网络错误：\(error.localizedDescription)"
        }
    }

    private static func serverMessage(from data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            let text = String(decoding: data.prefix(500), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : text
        }
        if let error = object["error"] as? [String: Any],
           let message = error["message"] as? String {
            return message
        }
        return object["message"] as? String
    }

    // MARK: - Wire mapping

    private static func session(from payload: SessionPayload) -> RemoteSession {
        RemoteSession(
            id: payload.id,
            projectID: payload.projectID,
            title: payload.title ?? "",
            directory: payload.location.directory,
            updatedAt: Date(timeIntervalSince1970: payload.time.updated / 1_000),
            idleMilliseconds: payload.time.idle,
            viewedMilliseconds: payload.time.viewed,
            model: payload.model?.display,
            modelVariant: payload.model?.variant.flatMap { $0 == "default" ? nil : $0 },
            agent: payload.agent,
            cost: payload.cost,
            parentID: payload.parentID
        )
    }

    /// 最新一条带用量的 assistant 消息就是当前上下文占用（payload 为新到旧）。
    private static func contextUsage(from messages: [MessagePayload]) -> RemoteContextUsage? {
        for message in messages {
            guard message.type == "assistant",
                  let tokens = message.tokens,
                  let model = message.model
            else { continue }
            let total = tokens.total
            guard total > 0 else { return nil }
            return RemoteContextUsage(
                tokens: total,
                modelProviderID: model.providerID,
                modelID: model.id
            )
        }
        return nil
    }

    private static func message(from payload: MessagePayload) -> RemoteMessage? {
        switch payload.type {
        case "user":
            let images = (payload.files ?? []).enumerated().compactMap { index, file -> RemoteImage? in
                guard let mime = file.mime, mime.lowercased().hasPrefix("image/"),
                      let data = Self.imageData(from: file) else { return nil }
                return RemoteImage(
                    id: "\(payload.id)-img-\(index)",
                    data: data,
                    mime: mime,
                    name: file.name
                )
            }
            let files = payload.metadata?.attachments ?? []
            return RemoteMessage(
                id: payload.id, role: .user,
                text: RemoteFileReference.strippingReferenceLines(
                    payload.text ?? "", files: files
                ),
                images: images,
                files: files
            )
        case "assistant":
            var text = ""
            var reasoning = ""
            var tools: [RemoteTool] = []
            for part in payload.content ?? [] {
                switch part.type {
                case "text":
                    text += part.text ?? ""
                case "reasoning":
                    reasoning += part.text ?? ""
                case "tool":
                    let status: RemoteTool.Status
                    switch part.state?.status {
                    case "completed", "success": status = .succeeded
                    case "error", "failed": status = .failed
                    default: status = .running
                    }
                    let output = (part.state?.content ?? [])
                        .compactMap(\.text)
                        .joined(separator: "\n")
                    let patches = part.state?.metadata?.files ?? []
                    let diff = patches.compactMap(\.patch).first
                    let fileNames = Array(Set(patches.compactMap(\.file))).sorted()
                    let toolName = part.name ?? "工具"
                    let isSubagent = ["task", "subagent"].contains(toolName.lowercased())
                    let subagentSessionID = isSubagent
                        ? Self.nonEmpty(part.state?.metadata?.sessionID) : nil
                    let subagentAgent = isSubagent
                        ? Self.nonEmpty(part.state?.input?.agent ?? part.state?.input?.subagentType) : nil
                    let subagentDescription = isSubagent
                        ? Self.nonEmpty(part.state?.input?.description) : nil
                    tools.append(RemoteTool(
                        id: part.id ?? "\(payload.id)-\(tools.count)",
                        name: toolName,
                        status: status,
                        input: nil,
                        output: output.isEmpty ? nil : String(output.prefix(2_000)),
                        diff: diff.map { String($0.prefix(20_000)) },
                        files: fileNames,
                        subagentSessionID: subagentSessionID,
                        subagentAgent: subagentAgent,
                        subagentDescription: subagentDescription,
                        changedFiles: fileNames
                    ))
                default:
                    break
                }
            }
            if let error = payload.error?.message, !error.isEmpty {
                text = text.isEmpty ? "工具失败：\(error)" : "\(text)\n\n工具失败：\(error)"
            }
            let model = payload.model?.id.map {
                RemoteMessageModel(
                    providerID: payload.model?.providerID,
                    modelID: $0,
                    variant: payload.model?.variant
                )
            }
            let duration: Int64? = if let created = payload.time?.created,
                                      let completed = payload.time?.completed,
                                      completed >= created {
                Int64(completed - created)
            } else {
                nil
            }
            return RemoteMessage(
                id: payload.id, role: .assistant, text: text,
                reasoning: reasoning, tools: tools,
                model: model, agent: payload.agent, durationMilliseconds: duration,
                createdMilliseconds: payload.time?.created,
                completedMilliseconds: payload.time?.completed
            )
        case "shell":
            let command = payload.command ?? ""
            let output = payload.output?.output ?? ""
            let text = [command, output].filter { !$0.isEmpty }.joined(separator: "\n")
            return RemoteMessage(id: payload.id, role: .shell, text: text)
        default:
            return nil
        }
    }

    private static func imageData(from file: UserFilePayload) -> Data? {
        if let encoded = file.data, !encoded.isEmpty,
           let data = Data(base64Encoded: encoded), !data.isEmpty {
            return data
        }
        for uri in [file.uri, file.source?.uri].compactMap({ $0 }) where uri.hasPrefix("data:") {
            guard let comma = uri.firstIndex(of: ",") else { continue }
            let encoded = String(uri[uri.index(after: comma)...])
            if let data = Data(base64Encoded: encoded), !data.isEmpty { return data }
        }
        return nil
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }

    private static func inboxItem(from payload: InboxItemPayload) -> RemoteInboxItem? {
        guard payload.type == "user" || payload.type == "synthetic" else { return nil }
        return RemoteInboxItem(
            id: payload.id,
            text: payload.payload?.text ?? "",
            delivery: RemoteDelivery(rawValue: payload.delivery ?? "") ?? .steer,
            isCompaction: payload.type == "compaction"
        )
    }

    private static func permission(from payload: PermissionPayload) -> RemotePermissionRequest {
        RemotePermissionRequest(
            id: payload.id, sessionID: payload.sessionID,
            action: payload.action, resources: payload.resources,
            save: payload.save,
            diff: payload.metadata?.files?.compactMap(\.patch).first.map { String($0.prefix(20_000)) }
        )
    }

    private static func form(from payload: FormPayload) -> RemoteFormRequest {
        RemoteFormRequest(
            id: payload.id, sessionID: payload.sessionID, title: payload.title,
            fields: payload.fields.map { field in
                RemoteFormField(
                    key: field.key,
                    type: RemoteFormFieldType(rawValue: field.type) ?? .string,
                    title: field.title,
                    description: field.description,
                    required: field.required,
                    options: field.options?.map {
                        RemoteFormOption(value: $0.value, label: $0.label, description: $0.description)
                    },
                    custom: field.custom,
                    defaultValue: field.defaultValue
                )
            },
            metadata: payload.metadata?.compactMapValues(\.string)
        )
    }
}

// MARK: - URLSession no redirects

private final class RedirectBlocker: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

// MARK: - Wire payloads

private struct DataPayload<Value: Decodable>: Decodable {
    var data: Value
}

private struct WrittenFilePayload: Decodable {
    var path: String
}

private final class UploadProgressDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let progress: (Int64) -> Void

    init(progress: @escaping (Int64) -> Void) {
        self.progress = progress
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        didSendBodyData bytesSent: Int64, totalBytesSent: Int64,
        totalBytesExpectedToSend: Int64
    ) {
        progress(totalBytesSent)
    }
}

private struct PairingSessionPayload: Decodable {
    var token: String
    var device: Device?

    struct Device: Decodable { var name: String? }
}

private struct SessionsPayload: Decodable {
    var data: [SessionPayload]
}

private struct DirectoryListingPayload: Decodable {
    struct Location: Decodable { var directory: String }
    var location: Location
    var data: [RemoteFileEntry]
}

private struct ShellPayload: Decodable {
    var id: String
    var command: String
    var status: String?
}

private struct JobPayload: Decodable {
    var id: String
    var kind: String
    var sessionID: String
    var status: String
}

private struct ShellOutputPayload: Decodable {
    var output: String
}

private struct CommandPayload: Decodable {
    var name: String
    var description: String?
}

private struct ModelInfoPayload: Decodable {
    struct Limit: Decodable { var context: Int? }
    struct Variant: Decodable { var id: String }

    var id: String?
    var modelID: String
    var providerID: String
    var name: String
    var enabled: Bool
    var status: String?
    var limit: Limit?
    var variants: [Variant]?
}

private struct AgentPayload: Decodable {
    var name: String
    var description: String?
}

private struct MCPPayload: Decodable {
    var name: String
    var status: String?
}

private struct ProjectPayload: Decodable {
    var id: String
    var canonical: String
    var name: String?
    var repository: String?
}

private struct SessionPayload: Decodable {
    var id: String
    var projectID: String
    var title: String?
    var time: TimePayload
    var location: LocationPayload
    var model: ModelRefPayload?
    var agent: String?
    var cost: Double?
    var parentID: String?
}

private struct TimePayload: Decodable {
    var updated: Double
    var idle: Int64?
    var viewed: Int64?
}

private struct LocationPayload: Decodable {
    var directory: String
}

private struct ModelRefPayload: Decodable {
    var id: String?
    var providerID: String?
    var variant: String?

    var display: String? {
        guard let id else { return nil }
        if let providerID, !providerID.isEmpty { return "\(providerID)/\(id)" }
        return id
    }

    init(from decoder: any Decoder) throws {
        let single = try decoder.singleValueContainer()
        if let text = try? single.decode(String.self) {
            id = text
            providerID = nil
            return
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id)
        providerID = try container.decodeIfPresent(String.self, forKey: .providerID)
        variant = container.contains(.variant)
            ? try container.decodeIfPresent(String.self, forKey: .variant)
            : nil
    }

    private enum CodingKeys: String, CodingKey { case id, providerID, variant }
}

private struct ActiveSessionPayload: Decodable {
    var type: String?
}

private struct MessagesPayload: Decodable {
    struct Cursor: Decodable { var next: String? }

    var data: [MessagePayload]
    var cursor: Cursor?
}

private struct SessionDiffFilePayload: Decodable {
    var file: String
    var status: String?
}

private struct MessagePayload: Decodable {
    var id: String
    var type: String
    var text: String?
    var command: String?
    var output: ShellOutput?
    var content: [ContentPartPayload]?
    var error: ErrorPayload?
    var files: [UserFilePayload]?
    var metadata: MetadataPayload?
    var tokens: TokensPayload?
    var model: ModelRefPayload?
    var agent: String?
    var time: MessageTimePayload?

    struct MetadataPayload: Decodable {
        var attachments: [RemoteFileReference]?
    }
}

private struct MessageTimePayload: Decodable {
    var created: Double?
    var completed: Double?
}

private struct TokensPayload: Decodable {
    struct Cache: Decodable {
        var read: Double
        var write: Double
    }

    var input: Double
    var output: Double
    var reasoning: Double
    var cache: Cache

    var total: Int { Int(input + output + reasoning + cache.read + cache.write) }
}

private struct UserFilePayload: Decodable {
    var mime: String?
    var data: String?
    var uri: String?
    var name: String?
    var source: Source?

    struct Source: Decodable { var uri: String? }
}

private struct ShellOutput: Decodable { var output: String }

private struct ErrorPayload: Decodable { var message: String? }

private struct ContentPartPayload: Decodable {
    var type: String
    var id: String?
    var text: String?
    var name: String?
    var state: ToolStatePayload?
}

private struct ToolStatePayload: Decodable {
    var status: String?
    var content: [ToolContentPayload]?
    var metadata: ToolMetadataPayload?
    var input: ToolInputPayload?
}

private struct ToolMetadataPayload: Decodable {
    var files: [ToolFilePatchPayload]?
    var sessionID: String?
}

private struct ToolInputPayload: Decodable {
    var description: String?
    var agent: String?
    var subagentType: String?

    private enum CodingKeys: String, CodingKey {
        case description, agent
        case subagentType = "subagent_type"
    }
}

private struct ToolFilePatchPayload: Decodable {
    var file: String?
    var patch: String?
}

private struct ToolContentPayload: Decodable {
    var type: String
    var text: String?
}

private struct InboxItemPayload: Decodable {
    var id: String
    var type: String
    var payload: InboxInputPayload?
    var delivery: String?
}

private struct InboxInputPayload: Decodable {
    var text: String?
}

private struct PermissionPayload: Decodable {
    var id: String
    var sessionID: String
    var action: String
    var resources: [String]
    var save: [String]?
    var metadata: PermissionMetadataPayload?
}

private struct PermissionMetadataPayload: Decodable {
    var files: [ToolFilePatchPayload]?
}

private struct FormPayload: Decodable {
    var id: String
    var sessionID: String
    var title: String
    var fields: [FormFieldPayload]
    var metadata: [String: StringOrNumber]?
}

private struct FormFieldPayload: Decodable {
    var key: String
    var type: String
    var title: String?
    var description: String?
    var required: Bool?
    var options: [FormOptionPayload]?
    var custom: Bool?
    var defaultValue: RemoteFormValue?

    private enum CodingKeys: String, CodingKey {
        case key, type, title, description, required, options, custom
        case defaultValue = "default"
    }
}

private struct FormOptionPayload: Decodable {
    var value: String
    var label: String
    var description: String?
}

/// 表单 metadata 里的值可能是字符串、数字或布尔；只取字符串展示用。
private enum StringOrNumber: Decodable {
    case string(String)
    case other

    init(from decoder: any Decoder) throws {
        let single = try decoder.singleValueContainer()
        if let text = try? single.decode(String.self) { self = .string(text) }
        else { self = .other }
    }

    var string: String? {
        if case let .string(value) = self { return value }
        return nil
    }
}
