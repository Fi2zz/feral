import FeralSharedCore
import Foundation
import KimiKit

/// 远程电脑的协议类型。旧钥匙串数据没有这个字段，按 OpenCode 解码。
nonisolated enum RemoteProvider: String, Codable, Sendable {
    case opencode
    case kimiCode = "kimi-code"
}

/// 只放会影响 UI 是否渲染的 provider 差异。
nonisolated struct RemoteCapabilities: Equatable, Sendable {
    var readReceipts: Bool
    var agentSwitching: Bool
    var mcpToggle: Bool
    var globalTextSearch: Bool
    var subagentSessions: Bool
    var localUnread: Bool

    init(
        readReceipts: Bool,
        agentSwitching: Bool,
        mcpToggle: Bool,
        globalTextSearch: Bool,
        subagentSessions: Bool,
        localUnread: Bool = false
    ) {
        self.readReceipts = readReceipts
        self.agentSwitching = agentSwitching
        self.mcpToggle = mcpToggle
        self.globalTextSearch = globalTextSearch
        self.subagentSessions = subagentSessions
        self.localUnread = localUnread
    }

    static let openCode = Self(
        readReceipts: true,
        agentSwitching: true,
        mcpToggle: true,
        globalTextSearch: true,
        subagentSessions: true,
        localUnread: false
    )

    static let kimiCode = Self(
        readReceipts: false,
        agentSwitching: false,
        mcpToggle: false,
        globalTextSearch: false,
        subagentSessions: true,
        localUnread: true
    )

    static func forProvider(_ provider: RemoteProvider) -> Self {
        switch provider {
        case .opencode: .openCode
        case .kimiCode: .kimiCode
        }
    }

    func applyingKimiGates(_ gates: KimiKit.KimiGates?) -> RemoteCapabilities {
        var copy = self
        copy.mcpToggle = gates?.canUseMCPEntries ?? false
        copy.localUnread = true
        copy.agentSwitching = false
        return copy
    }
}

/// 远程历史游标的合并规则。Kimi 的游标是轮次 ordinal（数字字符串），OpenCode 是不透明字符串。
nonisolated enum RemoteCursor {
    static func min(_ current: String?, _ next: String?, numeric: Bool) -> String? {
        guard numeric else { return current ?? next }
        guard let next else { return nil }
        guard let current, let lhs = Int(current), let rhs = Int(next) else { return next }
        return String(Swift.min(lhs, rhs))
    }
}

/// 一台已配对的电脑。地址与 token 只在 Keychain 里，远程消息不落在本地数据库。
nonisolated struct RemoteServer: Codable, Equatable, Hashable, Identifiable, Sendable {
    var id: String
    var name: String
    /// 当前使用的地址；每次连接或重连都会重新探测候选地址。
    var url: String
    var token: String
    /// 同一台电脑的其他可达地址（LAN、Tailscale、--remote 隧道）。
    var alternateURLs: [String]
    /// Kimi 走官方 relay；OpenCode 保持原有直连。
    var provider: RemoteProvider
    /// Kimi relay 上的设备 id；OpenCode 为 nil。
    var deviceID: String?

    init(
        id: String = UUID().uuidString,
        name: String,
        url: String,
        token: String,
        alternateURLs: [String] = [],
        provider: RemoteProvider = .opencode,
        deviceID: String? = nil
    ) {
        self.id = id
        self.name = name
        self.url = url
        self.token = token
        self.alternateURLs = alternateURLs
        self.provider = provider
        self.deviceID = deviceID
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, url, token, alternateURLs, provider, deviceID
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        url = try container.decode(String.self, forKey: .url)
        token = try container.decode(String.self, forKey: .token)
        alternateURLs = try container.decodeIfPresent([String].self, forKey: .alternateURLs) ?? []
        provider = try container.decodeIfPresent(RemoteProvider.self, forKey: .provider) ?? .opencode
        deviceID = try container.decodeIfPresent(String.self, forKey: .deviceID)
    }

    var displayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        return Self.normalizedOrigin(url).flatMap { URL(string: $0)?.host } ?? "电脑"
    }

    /// 不带 deviceID 的 Kimi server 直连自定义 origin（如隧道后的 KAP），其余走官方 relay。
    var isKimiDirect: Bool {
        provider == .kimiCode && (deviceID?.isEmpty ?? true)
    }

    /// 依赖 Kimi 账号 OAuth 登录的 relay 设备；登出 Kimi 账号时随账号清理，直连服务器保留。
    var requiresKimiAccount: Bool {
        provider == .kimiCode && !isKimiDirect
    }

    /// 去重后的候选地址，保留首选地址在前。
    var candidateURLs: [String] {
        var seen: Set<String> = []
        return ([url] + alternateURLs).compactMap(Self.normalizedOrigin).filter {
            seen.insert($0).inserted
        }
    }

    func choosing(_ address: String) -> RemoteServer {
        var copy = self
        copy.url = Self.normalizedOrigin(address) ?? address
        return copy
    }

    /// HTTP(S)、带 host、无凭据/查询/片段，路径只能是空或 `/`。
    static func normalizedOrigin(_ raw: String) -> String? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var components = URLComponents(string: text),
              let scheme = components.scheme?.lowercased(),
              ["http", "https"].contains(scheme),
              let host = components.host, !host.isEmpty,
              components.user == nil,
              components.password == nil,
              components.query == nil,
              components.fragment == nil,
              components.path.isEmpty || components.path == "/",
              components.port.map({ (1...65535).contains($0) }) ?? true
        else { return nil }
        components.scheme = scheme
        components.host = host.lowercased()
        components.path = ""
        if (scheme == "http" && components.port == 80) || (scheme == "https" && components.port == 443) {
            components.port = nil
        }
        return components.url?.absoluteString
    }
}

/// 已配对电脑的 Keychain 存储。一个 JSON blob，token 跟着 server 一起存。
nonisolated struct RemoteServerStore: Sendable {
    let service: String
    let account: String

    init(
        service: String = "com.fi2zz.feral.remote-servers",
        account: String = "servers"
    ) {
        self.service = service
        self.account = account
    }

    func load() throws -> [RemoteServer] {
        guard let raw = try KeychainStore.read(service: service, account: account),
              let data = raw.data(using: .utf8)
        else { return [] }
        return try JSONDecoder().decode([RemoteServer].self, from: data)
    }

    func save(_ servers: [RemoteServer]) throws {
        let data = try JSONEncoder().encode(servers)
        try KeychainStore.write(
            String(decoding: data, as: UTF8.self),
            service: service,
            account: account
        )
    }

    @discardableResult
    func upsert(_ server: RemoteServer) throws -> [RemoteServer] {
        var servers = try load()
        if let index = servers.firstIndex(where: { $0.id == server.id }) {
            servers[index] = server
        } else {
            servers.append(server)
        }
        try save(servers)
        return servers
    }

    @discardableResult
    func remove(id: String) throws -> [RemoteServer] {
        let servers = try load().filter { $0.id != id }
        try save(servers)
        return servers
    }
}

nonisolated struct RemoteServerInfo: Decodable, Equatable, Sendable {
    nonisolated struct Paths: Decodable, Equatable, Sendable {
        var tmp: String
    }

    var version: String
    var pid: Int?
    var urls: [String]?
    /// OpenCode 的临时目录；没有它就不支持上传。
    var paths: Paths? = nil
    /// Kimi 的 meta 字段；OpenCode 为 nil。
    var product: String? = nil
    var kapVersion: String? = nil
    var capabilities: KimiCapabilities? = nil
    var experimentalFlags: [String: Bool]? = nil
    var homeDir: String? = nil

    var kimiGates: KimiKit.KimiGates {
        KimiKit.KimiGates(
            capabilities: capabilities,
            serverVersion: version,
            experimentalFlags: experimentalFlags ?? [:]
        )
    }

    /// 带 token 的已配对 server 只可能是同一台；无 token 的手动地址要求地址列表有交集。
    func identifies(_ server: RemoteServer) -> Bool {
        if server.provider == .kimiCode { return true }
        guard server.token.isEmpty else { return true }
        guard let urls, !urls.isEmpty else { return false }
        let ours = Set(server.candidateURLs)
        return urls.contains { url in
            RemoteServer.normalizedOrigin(url).map(ours.contains) ?? false
        }
    }
}

/// 发给 agent 的服务端文件引用；走 prompt 的 `metadata.attachments`。
nonisolated struct RemoteUploadedFile: Equatable, Sendable {
    var fileID: String
    var size: Int
    var name: String
    var mime: String
}

nonisolated struct RemoteFileReference: Codable, Equatable, Identifiable, Sendable {
    var name: String
    var mime: String
    var path: String
    var fileID: String? = nil
    var byteCount: Int? = nil

    var id: String { fileID ?? path }

    /// 桌面端一致的模型可见引用行；展示时会被剥掉。
    static func referenceLine(_ file: RemoteFileReference) -> String {
        "Attached file: `\(file.path)`"
    }

    static func modelText(_ text: String, files: [RemoteFileReference]) -> String {
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? [] : [text]
        return (typed + files.map(referenceLine)).joined(separator: "\n")
    }

    static func strippingReferenceLines(
        _ text: String, files: [RemoteFileReference]
    ) -> String {
        guard !files.isEmpty else { return text }
        let references = Set(files.map(referenceLine))
        return text
            .components(separatedBy: "\n")
            .filter { !references.contains($0) }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Kimi 会把附件路径放进 `type: "file"` 内容块；正文里重复的 `@<path>`/`@<name>`
    /// 只在转成附件引用时清一次，避免模型看到两份一样的文件提示。
    static func cleanedTextRemovingReferences(
        _ text: String, files: [RemoteFileReference]
    ) -> String {
        guard !files.isEmpty else { return text }
        var result = text
        for file in files {
            var tokens: [String] = []
            if !file.path.isEmpty { tokens.append("@\(file.path)") }
            if !file.name.isEmpty { tokens.append("@\(file.name)") }
            for token in tokens {
                result = result.replacingOccurrences(of: token, with: "")
            }
        }
        return result
            .components(separatedBy: "\n")
            .map { line in
                line.split(whereSeparator: { $0 == " " || $0 == "\t" }).joined(separator: " ")
            }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }
}

nonisolated struct RemoteSession: Hashable, Identifiable, Sendable, Codable {
    var id: String
    var projectID: String
    var title: String
    var directory: String
    var updatedAt: Date
    var idleMilliseconds: Int64?
    var viewedMilliseconds: Int64?
    var model: String?
    /// 当前会话的思考强度（模型 variant）；nil 是模型默认。
    var modelVariant: String? = nil
    var agent: String? = nil
    var cost: Double? = nil
    var parentID: String?
    var activity: String? = nil
    var pendingInteraction: String? = nil
    var lastTurnOutcome: String? = nil
    var lastPrompt: String? = nil
    var worktreeStatus: String? = nil
    var worktreeBranch: String? = nil
    var worktreePath: String? = nil
    var worktreeFailureSummary: String? = nil
    var worktreeDetail: KimiWorktreeState? = nil

    var isBackgroundBusy: Bool { activity == "background" }

    var displayTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "未命名会话" : trimmed
    }

    var isUnread: Bool {
        guard let idleMilliseconds else { return false }
        return idleMilliseconds > (viewedMilliseconds ?? 0)
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}

nonisolated struct RemoteCommand: Equatable, Identifiable, Sendable {
    var name: String
    var description: String?
    var id: String { name }
}

nonisolated struct RemoteJob: Equatable, Identifiable, Sendable {
    var id: String
    var kind: String
    var sessionID: String
    var status: String
}

nonisolated struct RemoteFileEntry: Equatable, Identifiable, Sendable, Decodable {
    var path: String
    var type: String
    /// Kimi 会话级 `fs:list` 返回的 Git 状态；OpenCode / 旧缓存为 nil。
    var gitStatus: String? = nil
    var id: String { path }
    var isDirectory: Bool { type == "directory" }

    init(path: String, type: String, gitStatus: String? = nil) {
        self.path = path
        self.type = type
        self.gitStatus = gitStatus
    }

    private enum CodingKeys: String, CodingKey {
        case path, type, gitStatus, git_status
    }

    /// 旧 JSON 没有 `gitStatus`，两种 key（camelCase / snake_case）都安全解码。
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        path = try container.decode(String.self, forKey: .path)
        type = try container.decode(String.self, forKey: .type)
        gitStatus = try container.decodeIfPresent(String.self, forKey: .gitStatus)
            ?? container.decodeIfPresent(String.self, forKey: .git_status)
    }
}

nonisolated struct RemoteFileListing: Equatable, Sendable {
    var directory: String
    var entries: [RemoteFileEntry]
}

nonisolated struct RemoteDirectoryPage: Equatable, Sendable {
    var path: String
    var parentPath: String?
    var entries: [RemoteFileEntry]
}

nonisolated struct RemoteShell: Equatable, Identifiable, Sendable {
    var id: String
    var command: String
    var status: String
    var output: String = ""
}

nonisolated struct RemoteModelInfo: Codable, Equatable, Identifiable, Sendable {
    var providerID: String
    var modelID: String
    var name: String
    /// 目录键；消息里的 model ref 用的是它，可能和 modelID 不同。
    var catalogID: String? = nil
    var contextLimit: Int? = nil
    /// 这台电脑给该模型提供的思考强度（OpenCode 的 reasoning variants）。
    /// 空数组表示该模型不支持调节。
    var variants: [String] = []
    var explicitID: String? = nil
    /// Kimi 目录的 `default_effort`（切模型时若当前思考档不被新模型支持则兜底带它）。
    var defaultEffort: String? = nil

    var id: String { explicitID ?? "\(providerID)/\(modelID)" }

    /// 会话里的 model ref 可能带 provider 前缀，和 `id` / `modelID` 不一致。
    func matches(_ ref: String?) -> Bool {
        guard let ref, !ref.isEmpty else { return false }
        return ref == modelID || ref == id || ref == catalogID || ref == explicitID
    }

    private enum CodingKeys: String, CodingKey {
        case providerID, modelID, name, catalogID, contextLimit, variants, explicitID
        case defaultEffort
    }

    init(
        providerID: String,
        modelID: String,
        name: String,
        catalogID: String? = nil,
        contextLimit: Int? = nil,
        variants: [String] = [],
        explicitID: String? = nil,
        defaultEffort: String? = nil
    ) {
        self.providerID = providerID
        self.modelID = modelID
        self.name = name
        self.catalogID = catalogID
        self.contextLimit = contextLimit
        self.variants = variants
        self.explicitID = explicitID
        self.defaultEffort = defaultEffort
    }

    /// 旧缓存没有 variants/defaultEffort 字段，按空/ nil 读，避免整份目录解码失败。
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        providerID = try container.decode(String.self, forKey: .providerID)
        modelID = try container.decode(String.self, forKey: .modelID)
        name = try container.decode(String.self, forKey: .name)
        catalogID = try container.decodeIfPresent(String.self, forKey: .catalogID)
        contextLimit = try container.decodeIfPresent(Int.self, forKey: .contextLimit)
        variants = try container.decodeIfPresent([String].self, forKey: .variants) ?? []
        explicitID = try container.decodeIfPresent(String.self, forKey: .explicitID)
        defaultEffort = try container.decodeIfPresent(String.self, forKey: .defaultEffort)
    }
}

/// 最新一条 assistant 消息实际占用的上下文，以及产出它的模型。
nonisolated struct RemoteContextUsage: Equatable, Sendable {
    var tokens: Int
    var modelProviderID: String?
    var modelID: String?
    var maxTokens: Int? = nil

    init(
        tokens: Int,
        modelProviderID: String? = nil,
        modelID: String? = nil,
        maxTokens: Int? = nil
    ) {
        self.tokens = tokens
        self.modelProviderID = modelProviderID
        self.modelID = modelID
        self.maxTokens = maxTokens
    }
}

nonisolated struct RemoteMessagesPage: Equatable, Sendable {
    var messages: [RemoteMessage]
    var nextCursor: String? = nil
    var contextUsage: RemoteContextUsage? = nil
}

nonisolated struct RemoteAgentInfo: Equatable, Identifiable, Sendable {
    var name: String
    var description: String?
    var id: String { name }
}

nonisolated struct RemoteMCPServer: Equatable, Identifiable, Sendable {
    var name: String
    var status: String
    var id: String { name }

    var isConnected: Bool { status == "connected" }
}

nonisolated struct RemoteProject: Equatable, Identifiable, Sendable {
    var id: String
    var name: String
    var directory: String

    var displayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        return URL(fileURLWithPath: directory).lastPathComponent
    }
}

nonisolated enum RemoteRole: String, Equatable, Sendable {
    case user
    case assistant
    case shell
    case system
}

nonisolated enum RemoteMessageStatus: Equatable, Sendable {
    case sending
    case sent
    case failed(String)
}

nonisolated struct RemoteSwarmModeState: Equatable, Sendable {
    var enabled: Bool
    var revision: Int?
}

nonisolated struct RemoteSubagentToolInfo: Equatable, Sendable {
    var sessionID: String?
    var agent: String?
    var description: String?
    var sessionIDs: [String]?
    var itemSummaries: [String]?

    init(
        sessionID: String? = nil,
        agent: String? = nil,
        description: String? = nil,
        sessionIDs: [String]? = nil,
        itemSummaries: [String]? = nil
    ) {
        self.sessionID = sessionID
        self.agent = agent
        self.description = description
        self.sessionIDs = sessionIDs
        self.itemSummaries = itemSummaries
    }
}

nonisolated struct RemoteTool: Equatable, Identifiable, Sendable {
    enum Status: String, Equatable, Sendable {
        case running
        case succeeded
        case failed
    }

    var id: String
    var name: String
    var status: Status
    var input: String?
    var output: String?
    var diff: String? = nil
    var files: [String] = []
    var subagentSessionID: String? = nil
    var subagentAgent: String? = nil
    var subagentDescription: String? = nil
    var subagentSessionIDs: [String] = []
    var subagentItemSummaries: [String] = []
    /// 本轮实际写入/修改的文件；只读工具不填，用于文档卡片识别。
    var changedFiles: [String] = []
    var errorText: String? = nil
    var stage: String? = nil
    var media: [KimiToolMediaItem] = []
    var note: String? = nil
    var mcpOAuthURL: String? = nil
    var displayKind: String? = nil
    var writeContent: String? = nil
    var skillName: String? = nil
    var skillArgs: String? = nil
    var todoItems: [KimiTodoItem]? = nil
    var planMarkdown: String? = nil
    var planReviewState: String? = nil
    var progressTitle: String? = nil
    var fieldsJSON: String? = nil
    /// `status == "interrupted"` 映射而来：UI 显示「已中断」而不是普通红错/绿勾。
    var isInterrupted: Bool = false
    /// Edit/Write 工具的前后文本（用于工具记录兜底 Turn Diff）。
    var beforeText: String? = nil
    var afterText: String? = nil

    var isSubagentCall: Bool {
        let name = name.lowercased()
        return name == "subagent" || name == "task" || name == "agent" || name == "agentswarm"
    }

    mutating func mergeSubagent(_ info: RemoteSubagentToolInfo) {
        if subagentSessionID == nil, let sessionID = info.sessionID, !sessionID.isEmpty {
            subagentSessionID = sessionID
        }
        if subagentAgent == nil, let agent = info.agent, !agent.isEmpty {
            subagentAgent = agent
        }
        if subagentDescription == nil, let description = info.description, !description.isEmpty {
            subagentDescription = description
        }
        if let sessionIDs = info.sessionIDs, !sessionIDs.isEmpty {
            subagentSessionIDs = sessionIDs
        }
        if let itemSummaries = info.itemSummaries, !itemSummaries.isEmpty {
            subagentItemSummaries = itemSummaries
        }
    }
}

nonisolated struct RemoteImageRef: Codable, Equatable, Sendable {
    var sessionID: String
    var fileID: String
    var mime: String
    var name: String?
}

nonisolated struct RemoteImage: Codable, Equatable, Identifiable, Sendable {
    var id: String
    /// 发送中或已加载的历史图片有值；只有 ref 时为空。
    var data: Data?
    var mime: String
    var name: String?
    /// 历史消息里的图片引用；加载后回填 data。
    var remote: RemoteImageRef?

    init(id: String, data: Data, mime: String, name: String? = nil) {
        self.id = id
        self.data = data
        self.mime = mime
        self.name = name
        self.remote = nil
    }

    init(id: String, remote: RemoteImageRef) {
        self.id = id
        self.data = nil
        self.mime = remote.mime
        self.name = remote.name
        self.remote = remote
    }
}

/// 产出这一轮回答的模型。
nonisolated struct RemoteMessageModel: Equatable, Sendable {
    var providerID: String?
    var modelID: String
    var catalogID: String? = nil
    var variant: String? = nil
}

nonisolated struct RemoteMessage: Equatable, Identifiable, Sendable {
    var id: String
    var role: RemoteRole
    var text: String
    var reasoning: String
    var tools: [RemoteTool]
    var status: RemoteMessageStatus
    var images: [RemoteImage]
    var files: [RemoteFileReference] = []
    var promptIDs: [String] = []
    /// assistant 这一步用的模型、agent 和耗时；其他角色为 nil。
    var model: RemoteMessageModel? = nil
    var agent: String? = nil
    var durationMilliseconds: Int64? = nil
    /// 服务端时间戳（毫秒）。一轮回答由多条 assistant 消息组成，用它们算总耗时。
    var createdMilliseconds: Double? = nil
    var completedMilliseconds: Double? = nil
    var sourceTurnID: String? = nil
    var turnNumber: Int? = nil
    var ordinal: Int? = nil
    var kindHint: String? = nil
    var badges: [String] = []
    var skillBadge: String? = nil
    var progressTitle: String? = nil
    var severity: String? = nil
    var previewText: String? = nil
    var summaryMarkdown: String? = nil
    var tokenUsageText: String? = nil
    var canUndo: Bool = false
    /// assistant 消息所在 step 的 reasoning 耗时（毫秒），用于折叠标题「思考过程（思考了 N 秒）」。
    var reasoningDurationMilliseconds: Int64? = nil

    init(
        id: String,
        role: RemoteRole,
        text: String = "",
        reasoning: String = "",
        tools: [RemoteTool] = [],
        status: RemoteMessageStatus = .sent,
        images: [RemoteImage] = [],
        files: [RemoteFileReference] = [],
        model: RemoteMessageModel? = nil,
        agent: String? = nil,
        durationMilliseconds: Int64? = nil,
        createdMilliseconds: Double? = nil,
        completedMilliseconds: Double? = nil,
        promptIDs: [String] = [],
        sourceTurnID: String? = nil,
        turnNumber: Int? = nil,
        ordinal: Int? = nil,
        kindHint: String? = nil,
        badges: [String] = [],
        skillBadge: String? = nil,
        progressTitle: String? = nil,
        severity: String? = nil,
        previewText: String? = nil,
        summaryMarkdown: String? = nil,
        tokenUsageText: String? = nil,
        canUndo: Bool = false,
        reasoningDurationMilliseconds: Int64? = nil
    ) {
        self.id = id
        self.role = role
        self.text = text
        self.reasoning = reasoning
        self.tools = tools
        self.status = status
        self.images = images
        self.files = files
        self.model = model
        self.agent = agent
        self.durationMilliseconds = durationMilliseconds
        self.createdMilliseconds = createdMilliseconds
        self.completedMilliseconds = completedMilliseconds
        self.promptIDs = promptIDs
        self.sourceTurnID = sourceTurnID
        self.turnNumber = turnNumber
        self.ordinal = ordinal
        self.kindHint = kindHint
        self.badges = badges
        self.skillBadge = skillBadge
        self.progressTitle = progressTitle
        self.severity = severity
        self.previewText = previewText
        self.summaryMarkdown = summaryMarkdown
        self.tokenUsageText = tokenUsageText
        self.canUndo = canUndo
        self.reasoningDurationMilliseconds = reasoningDurationMilliseconds
    }
}

/// 一问一答之间的一整轮：中间可能有很多条 assistant 消息（每条一步）。
nonisolated struct RemoteTurn: Identifiable, Equatable, Sendable {
    /// 这一轮第一条 assistant 消息的 id；后续步骤追加时保持不变。
    var id: String
    var assistants: [RemoteMessage]
    /// 触发这一轮的用户消息 id；用于查询本轮 diff。
    var userMessageID: String? = nil

    var text: String {
        assistants
            .map(\.text)
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .joined(separator: "\n\n")
    }

    var reasoning: [String] {
        assistants.map(\.reasoning).filter { !$0.isEmpty }
    }

    var tools: [RemoteTool] {
        assistants.flatMap(\.tools)
    }

    /// 最后一步的模型就是这一轮回答的模型。
    var model: RemoteMessageModel? {
        assistants.last { $0.model != nil }?.model
    }

    var agent: String? {
        assistants.last { $0.agent != nil }?.agent
    }

    /// 这一轮最后一步的非空 token 用量文案。
    var tokenUsageText: String? {
        assistants.last { $0.tokenUsageText != nil }?.tokenUsageText
    }

    /// 这一轮最后一步的非空 reasoning 耗时。
    var reasoningDurationMilliseconds: Int64? {
        assistants.last { $0.reasoningDurationMilliseconds != nil }?.reasoningDurationMilliseconds
    }

    /// 这一轮的引擎数字轮号（file-history / fork turn_index 用）。
    var turnNumber: Int? {
        assistants.last { $0.turnNumber != nil }?.turnNumber
    }

    /// 这一轮任一消息的 sourceTurnID。
    var sourceTurnID: String? {
        assistants.last { $0.sourceTurnID != nil }?.sourceTurnID
    }

    /// 从第一步开始到最后一步结束的总耗时。
    var durationMilliseconds: Int64? {
        if let start = assistants.first?.createdMilliseconds,
           let end = assistants.last?.completedMilliseconds,
           end >= start {
            return Int64(end - start)
        }
        return assistants.compactMap(\.durationMilliseconds).last
    }

    var activitySummary: String? {
        RemoteActivitySummary.text(tools: tools, reasoningCount: reasoning.count)
    }

    /// 最后一步报告完成时间才算这一轮结束；结束时才显示模型和耗时。
    var isFinished: Bool {
        assistants.last?.completedMilliseconds != nil
    }
}

/// 聊天流里的一行：单独的消息，或整轮 assistant 回答。
nonisolated enum RemoteTranscriptEntry: Identifiable, Equatable, Sendable {
    case message(RemoteMessage)
    case turn(RemoteTurn)

    var id: String {
        switch self {
        case let .message(message): message.id
        case let .turn(turn): turn.id
        }
    }

    /// 消息流里最新一轮的 ID；后面已经出现新的用户消息时，上一轮不再算最新。
    static func latestTurnID(in rows: [RemoteTranscriptEntry]) -> String? {
        for entry in rows.reversed() {
            switch entry {
            case let .turn(turn):
                return turn.id
            case let .message(message) where message.role == .user:
                return nil
            case .message:
                continue
            }
        }
        return nil
    }

    /// 连续的 assistant 消息合并成一整轮；其他消息各自一行。
    static func rows(from messages: [RemoteMessage]) -> [RemoteTranscriptEntry] {
        var rows: [RemoteTranscriptEntry] = []
        var turn: RemoteTurn?
        var lastUserMessageID: String?
        for message in messages {
            if message.role == .assistant {
                if turn != nil {
                    turn?.assistants.append(message)
                } else {
                    turn = RemoteTurn(
                        id: message.id,
                        assistants: [message],
                        userMessageID: lastUserMessageID
                    )
                }
                continue
            }
            if let grouped = turn {
                rows.append(.turn(grouped))
                turn = nil
            }
            if message.role == .user {
                lastUserMessageID = message.id
            }
            rows.append(.message(message))
        }
        if let turn { rows.append(.turn(turn)) }
        return rows
    }
}

/// 一轮回答里工具和思考的聚合：「2 个命令，8 处编辑，4 次思考，3 次读取」。
nonisolated enum RemoteActivitySummary {
    enum Kind: String, Equatable, CaseIterable, Sendable {
        case command, edit, read, search, fetch, other, thought

        var label: String {
            switch self {
            case .command: "个命令"
            case .edit: "处编辑"
            case .read: "次读取"
            case .search: "次搜索"
            case .fetch: "次抓取"
            case .other: "个工具"
            case .thought: "次思考"
            }
        }
    }

    struct Count: Equatable, Sendable {
        var kind: Kind
        var count: Int
    }

    /// 按固定顺序给出非零项；思考排在最后，按思考块数计。
    static func counts(tools: [RemoteTool], reasoningCount: Int) -> [Count] {
        var tally: [Kind: Int] = [:]
        for tool in tools {
            tally[kind(for: tool.name), default: 0] += 1
        }
        if reasoningCount > 0 { tally[.thought, default: 0] += reasoningCount }
        return Kind.allCases.compactMap { kind in
            guard let count = tally[kind], count > 0 else { return nil }
            return Count(kind: kind, count: count)
        }
    }

    static func text(tools: [RemoteTool], reasoningCount: Int) -> String? {
        let counts = counts(tools: tools, reasoningCount: reasoningCount)
        guard !counts.isEmpty else { return nil }
        return counts
            .map { "\($0.count) \($0.kind.label)" }
            .joined(separator: "，")
    }

    static func kind(for toolName: String) -> Kind {
        switch toolName.lowercased() {
        case "bash", "shell", "exec", "terminal", "cmd":
            .command
        case "edit", "write", "patch", "multiedit", "apply_patch", "str_replace", "create":
            .edit
        case "read", "view", "cat", "open", "readmediafile", "read_media_file":
            .read
        case "grep", "glob", "list", "ls", "search", "find", "websearch", "web_search":
            .search
        case "webfetch", "fetch", "curl", "http", "fetchurl", "web_fetch", "fetch_url":
            .fetch
        default:
            .other
        }
    }
}

/// 每轮回答底部那行元信息：「Build · DeepSeek V4.1 Flash 1017 · 6m 15s」。
nonisolated enum RemoteTurnLabel {
    static func text(
        agent: String?,
        model: String?,
        durationMilliseconds: Int64?
    ) -> String? {
        var parts: [String] = []
        if let agent = capitalized(agent) { parts.append(agent) }
        if let model, !model.isEmpty { parts.append(model) }
        if let durationMilliseconds { parts.append(duration(durationMilliseconds)) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// 模型目录里的显示名；ref 用的是目录键，找不到就退回原始 id。
    static func modelName(
        _ model: RemoteMessageModel?,
        models: [RemoteModelInfo]
    ) -> String? {
        guard let model else { return nil }
        let matches: (RemoteModelInfo) -> Bool = {
            $0.modelID == model.modelID || $0.catalogID == model.modelID
        }
        let match = models.first { $0.providerID == model.providerID && matches($0) }
            ?? models.first(where: matches)
        if let name = match?.name, !name.isEmpty { return name }
        return model.modelID
    }

    static func capitalized(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard let first = trimmed.first else { return nil }
        return first.uppercased() + trimmed.dropFirst()
    }

    static func duration(_ milliseconds: Int64) -> String {
        let seconds = max(0, milliseconds / 1000)
        if seconds < 60 { return "\(seconds)s" }
        let minutes = seconds / 60
        if minutes < 60 {
            let rest = seconds % 60
            return rest == 0 ? "\(minutes)m" : "\(minutes)m \(rest)s"
        }
        let hours = minutes / 60
        let rest = minutes % 60
        return rest == 0 ? "\(hours)h" : "\(hours)h \(rest)m"
    }
}

nonisolated enum RemotePromptStatus: String, Equatable, Sendable {
    case running
    case queued
    case blocked
    case failed
}

nonisolated struct RemotePromptReceipt: Equatable, Sendable {
    var promptID: String
    var userMessageID: String?
    var status: RemotePromptStatus
    var wasAborted: Bool = false
}

nonisolated struct RemotePromptRequest {
    var server: RemoteServer
    var sessionID: String
    var text: String
    var images: [RemoteImage]
    var files: [RemoteFileReference]
    var delivery: RemoteDelivery?
    var messageID: String
    var submissionMode: RemoteSubmissionMode?
    var contentData: Data?
    var allowRouteFallback: Bool
    var skills: [KimiSkillRef] = []
    var metadata: [String: KimiKit.JSONValue]? = nil
}

nonisolated enum RemoteDelivery: String, Codable, Equatable, Sendable {
    case steer
    case queue
}

nonisolated enum RemotePermissionDecision: String, Codable, Equatable, Sendable {
    case once
    case always
    case reject
}

nonisolated struct RemoteInboxItem: Equatable, Identifiable, Sendable, Codable {
    var id: String
    var sessionID: String = ""
    var text: String
    var delivery: RemoteDelivery
    var isCompaction: Bool
    var promptID: String? = nil
}

nonisolated struct RemotePlanOption: Equatable, Identifiable, Sendable {
    var label: String
    var detail: String? = nil
    var id: String { label }

    init(label: String, detail: String? = nil) {
        self.label = label
        self.detail = detail
    }
}

/// Kimi 挂起的计划压缩（`agent` 帧 `pending_compaction`）。
nonisolated struct PendingCompactionState: Equatable, Sendable {
    var promptID: String?
    var instruction: String?

    init(promptID: String? = nil, instruction: String? = nil) {
        self.promptID = promptID
        self.instruction = instruction
    }
}

/// Kimi 最新一轮 agent turn 的结局，供「继续」按钮判断。
nonisolated struct KimiTurnOutcomeState: Equatable, Sendable {
    var turnID: String?
    var outcome: String
    var endReason: String?
    var errorMessage: String?
    var continuation: String?
    var kind: String

    init(
        turnID: String? = nil,
        outcome: String,
        endReason: String? = nil,
        errorMessage: String? = nil,
        continuation: String? = nil,
        kind: String = "agent"
    ) {
        self.turnID = turnID
        self.outcome = outcome
        self.endReason = endReason
        self.errorMessage = errorMessage
        self.continuation = continuation
        self.kind = kind
    }

    var isContinuable: Bool {
        outcome == "interrupted" || (outcome == "failed" && endReason != "blocked")
    }
}

/// K12 通知横幅；`id` 每次新通知变化，便于 UI 触发出现动画。
nonisolated struct RemoteNoticeBanner: Equatable, Identifiable, Sendable {
    var id: UUID
    var sessionID: String
    var level: String
    var title: String
    var detail: String?
    var code: String?

    init(
        id: UUID = UUID(),
        sessionID: String,
        level: String,
        title: String,
        detail: String? = nil,
        code: String? = nil
    ) {
        self.id = id
        self.sessionID = sessionID
        self.level = level
        self.title = title
        self.detail = detail
        self.code = code
    }

    var displayText: String {
        let head = title.isEmpty ? level : title
        if let detail, !detail.isEmpty { return "\(head)：\(detail)" }
        return head
    }
}

nonisolated struct RemotePermissionRequest: Equatable, Identifiable, Sendable {
    var id: String
    var sessionID: String
    var action: String
    var resources: [String]
    var save: [String]?
    var diff: String? = nil
    var sourceAgentID: String? = nil
    var displayKind: String? = nil
    var writeContent: String? = nil
    var commandCWD: String? = nil
    var planMarkdown: String? = nil
    var planOptions: [RemotePlanOption]? = nil
    var approvalRisk: String? = nil
    var approvalReason: String? = nil
    var expiresAt: Date? = nil
    var goalObjective: String? = nil
    var goalCriterion: String? = nil
    var isGoalStart: Bool = false
    var supportsSessionScope: Bool = true
    var dangerWarnings: [String] = []
    var originalToolInput: String? = nil
}

nonisolated struct RemoteFormOption: Equatable, Identifiable, Sendable {
    var value: String
    var label: String
    var description: String?
    var id: String { value }
}

nonisolated enum RemoteFormFieldType: String, Equatable, Sendable {
    case string
    case number
    case integer
    case boolean
    case multiselect
    case external
}

nonisolated struct RemoteFormField: Equatable, Identifiable, Sendable {
    var key: String
    var type: RemoteFormFieldType
    var title: String?
    var description: String?
    var required: Bool?
    var options: [RemoteFormOption]?
    var custom: Bool?
    var defaultValue: RemoteFormValue?
    var otherLabel: String? = nil
    var otherDescription: String? = nil
    var id: String { key }
}

nonisolated enum RemoteFormValue: Codable, Equatable, Sendable {
    case string(String)
    case number(Double)
    case boolean(Bool)
    case strings([String])
    /// 选项 + 自由文本；Kimi 的「其他」回答需要同时表达两者。
    case selection([String], String?)

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(Bool.self) { self = .boolean(value) }
        else if let value = try? container.decode(Double.self) { self = .number(value) }
        else if let value = try? container.decode(String.self) { self = .string(value) }
        else { self = .strings(try container.decode([String].self)) }
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case let .string(value):
            try container.encode(value)
        case let .number(value):
            try container.encode(value)
        case let .boolean(value):
            try container.encode(value)
        case let .strings(value):
            try container.encode(value)
        case let .selection(ids, other):
            if ids.count == 1, other == nil {
                try container.encode(ids[0])
            } else if ids.isEmpty {
                try container.encode(other ?? "")
            } else {
                var values = ids
                if let other { values.append(other) }
                try container.encode(values)
            }
        }
    }
}

nonisolated struct RemoteFormRequest: Equatable, Identifiable, Sendable {
    var id: String
    var sessionID: String
    var title: String
    var fields: [RemoteFormField]
    var metadata: [String: String]?

    var isQuestion: Bool { metadata?["kind"] == "question" }
    var isGlobal: Bool { sessionID == "global" }

    var defaultAnswers: [String: RemoteFormValue] {
        Dictionary(uniqueKeysWithValues: fields.compactMap { field in
            guard let value = field.defaultValue else { return nil }
            return (field.key, value)
        })
    }
}

nonisolated struct RemotePendingRequests: Equatable, Sendable {
    var permissions: [RemotePermissionRequest] = []
    var forms: [RemoteFormRequest] = []

    var isEmpty: Bool { permissions.isEmpty && forms.isEmpty }
}

nonisolated struct RemoteError: LocalizedError, Equatable, Sendable {
    var message: String
    var statusCode: Int?
    var code: Int?
    var urlErrorCode: Int?
    var endpointUnavailable: Bool
    var detailsJSON: String?
    var errorDataJSON: String?

    var errorDescription: String? { message }

    var isInteractionGone: Bool {
        if let code { return [40902, 40404, 41001, 41002].contains(code) }
        return statusCode == 409 || statusCode == 410
    }

    init(
        _ message: String,
        statusCode: Int? = nil,
        code: Int? = nil,
        urlErrorCode: Int? = nil,
        endpointUnavailable: Bool = false,
        detailsJSON: String? = nil,
        errorDataJSON: String? = nil
    ) {
        self.message = message
        self.statusCode = statusCode
        self.code = code
        self.urlErrorCode = urlErrorCode
        self.endpointUnavailable = endpointUnavailable
        self.detailsJSON = detailsJSON
        self.errorDataJSON = errorDataJSON
    }
}
