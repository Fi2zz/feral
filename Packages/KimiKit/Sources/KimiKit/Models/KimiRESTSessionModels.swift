import Foundation

/// `GET/POST /workspaces` 工作区模型。
public struct KimiWorkspace: Codable, Equatable, Sendable {
    public var id: String
    public var root: String
    public var name: String?
    public var kind: String?
    public var additionalDirs: [String]?

    public init(
        id: String = "",
        root: String = "",
        name: String? = nil,
        kind: String? = nil,
        additionalDirs: [String]? = nil
    ) {
        self.id = id
        self.root = root
        self.name = name
        self.kind = kind
        self.additionalDirs = additionalDirs
    }

    private enum CodingKeys: String, CodingKey {
        case id, root, name, kind
        case additionalDirs = "additional_dirs"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: c.decodeStrictString(forKey: .id) ?? "",
            root: c.decodeStrictString(forKey: .root) ?? "",
            name: c.decodeStrictString(forKey: .name),
            kind: c.decodeStrictString(forKey: .kind),
            additionalDirs: c.decodeLenientStringArray(forKey: .additionalDirs)
        )
    }
}

/// `POST /sessions` 创建会话时可选的 worktree 设置（2.9.0+）。
public struct KimiWorktreeRequest: Codable, Equatable, Sendable {
    public var sourceBranch: String
    public var includeLocalChanges: Bool?
    public var useRemote: Bool?

    public init(
        sourceBranch: String,
        includeLocalChanges: Bool? = nil,
        useRemote: Bool? = nil
    ) {
        self.sourceBranch = sourceBranch
        self.includeLocalChanges = includeLocalChanges
        self.useRemote = useRemote
    }

    public var bodyObject: [String: Any] {
        var body: [String: Any] = ["source_branch": sourceBranch]
        if let includeLocalChanges { body["include_local_changes"] = includeLocalChanges }
        if let useRemote { body["use_remote"] = useRemote }
        return body
    }

    private enum CodingKeys: String, CodingKey {
        case sourceBranch = "source_branch"
        case includeLocalChanges = "include_local_changes"
        case useRemote = "use_remote"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            sourceBranch: c.decodeStrictString(forKey: .sourceBranch) ?? "",
            includeLocalChanges: c.decodeLenientBool(forKey: .includeLocalChanges),
            useRemote: c.decodeLenientBool(forKey: .useRemote)
        )
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(sourceBranch, forKey: .sourceBranch)
        try c.encodeIfPresent(includeLocalChanges, forKey: .includeLocalChanges)
        try c.encodeIfPresent(useRemote, forKey: .useRemote)
    }
}

public enum KimiPromptSubmissionMode: String, Sendable, Equatable, Codable {
    case put
    case post
}

/// `KimiRESTClient.prompt(_:)` 输入。
public struct KimiPromptSubmission: Sendable, Equatable {
    public typealias Mode = KimiPromptSubmissionMode

    public var sessionID: String
    public var promptID: String
    public var text: String
    public var images: [KimiPromptImage]
    public var files: [KimiPromptFile]
    public var skills: [KimiSkillRef]
    public var delivery: String?
    public var agentID: String?
    public var submissionMode: KimiPromptSubmissionMode?
    public var allowRouteFallback: Bool
    public var disabledTools: [String]?
    public var metadata: [String: JSONValue]?
    /// Outbox 持久化的 KAP `content` 数组 JSON 快照；非 nil 时直接回放原字节内容块，不重新跑 builder。
    public var rawContentBlocksData: Data?

    public init(
        sessionID: String,
        promptID: String = UUID().uuidString.replacingOccurrences(of: "-", with: ""),
        text: String,
        images: [KimiPromptImage] = [],
        files: [KimiPromptFile] = [],
        skills: [KimiSkillRef] = [],
        delivery: String? = nil,
        agentID: String? = nil,
        submissionMode: KimiPromptSubmissionMode? = nil,
        allowRouteFallback: Bool = true,
        disabledTools: [String]? = nil,
        metadata: [String: JSONValue]? = nil,
        rawContentBlocksData: Data? = nil
    ) {
        self.sessionID = sessionID
        self.promptID = promptID
        self.text = text
        self.images = images
        self.files = files
        self.skills = skills
        self.delivery = delivery
        self.agentID = agentID
        self.submissionMode = submissionMode
        self.allowRouteFallback = allowRouteFallback
        self.disabledTools = disabledTools
        self.metadata = metadata
        self.rawContentBlocksData = rawContentBlocksData
    }
}

public struct KimiDeleteSessionResult: Codable, Equatable, Sendable {
    public var deleted: Bool
    public var worktreeOutcome: String?
    public var worktreeBranchDeleted: Bool?
    public var worktreeReason: String?

    public init(
        deleted: Bool = true,
        worktreeOutcome: String? = nil,
        worktreeBranchDeleted: Bool? = nil,
        worktreeReason: String? = nil
    ) {
        self.deleted = deleted
        self.worktreeOutcome = worktreeOutcome
        self.worktreeBranchDeleted = worktreeBranchDeleted
        self.worktreeReason = worktreeReason
    }

    private enum CodingKeys: String, CodingKey {
        case deleted, worktree
    }

    private struct WorktreePayload: Codable {
        var outcome: String?
        var branchDeleted: Bool?
        var reason: String?

        private enum CodingKeys: String, CodingKey {
            case outcome
            case branchDeleted = "branch_deleted"
            case reason
        }

        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            outcome = c.decodeStrictString(forKey: .outcome)
            branchDeleted = c.decodeLenientBool(forKey: .branchDeleted)
            reason = c.decodeStrictString(forKey: .reason)
        }
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let wt = try? c.decode(WorktreePayload.self, forKey: .worktree)
        self.init(
            deleted: c.decodeLenientBool(forKey: .deleted) ?? false,
            worktreeOutcome: wt?.outcome,
            worktreeBranchDeleted: wt?.branchDeleted,
            worktreeReason: wt?.reason
        )
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(deleted, forKey: .deleted)
    }
}

/// `POST /profile` 响应 `{session, agent}`。
public struct KimiProfileResult: Codable, Equatable, Sendable {
    public var session: KimiSession?
    public var agent: KimiAgentState?

    public init(session: KimiSession? = nil, agent: KimiAgentState? = nil) {
        self.session = session
        self.agent = agent
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            session: try? c.decode(KimiSession.self, forKey: .session),
            agent: try? c.decode(KimiAgentState.self, forKey: .agent)
        )
    }

    private enum CodingKeys: String, CodingKey {
        case session, agent
    }
}

public struct KimiImportableSession: Codable, Equatable, Sendable {
    public var id: String
    public var title: String?
    public var clientKind: String?
    public var workspaceId: String
    public var cwd: String?
    public var updatedAt: Date?
    public var archived: Bool

    public init(
        id: String = "",
        title: String? = nil,
        clientKind: String? = nil,
        workspaceId: String = "",
        cwd: String? = nil,
        updatedAt: Date? = nil,
        archived: Bool = false
    ) {
        self.id = id
        self.title = title
        self.clientKind = clientKind
        self.workspaceId = workspaceId
        self.cwd = cwd
        self.updatedAt = updatedAt
        self.archived = archived
    }

    public var workspaceID: String { workspaceId }

    public var asSession: KimiSession {
        KimiSession(
            id: id,
            workspaceId: workspaceId.isEmpty ? nil : workspaceId,
            cwd: cwd,
            title: title ?? "",
            updatedAt: updatedAt,
            archived: archived,
            clientKind: clientKind
        )
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, cwd, archived
        case clientKind = "client_kind"
        case workspaceId = "workspace_id"
        case updatedAt = "updated_at"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: c.decodeStrictString(forKey: .id) ?? "",
            title: c.decodeStrictString(forKey: .title),
            clientKind: c.decodeStrictString(forKey: .clientKind),
            workspaceId: c.decodeStrictString(forKey: .workspaceId) ?? "",
            cwd: c.decodeStrictString(forKey: .cwd),
            updatedAt: c.decodeLenientDate(forKey: .updatedAt),
            archived: c.decodeLenientBool(forKey: .archived) ?? false
        )
    }
}

public struct KimiImportableSessionGroup: Codable, Equatable, Sendable {
    public var key: String
    public var cwd: String?
    public var workspaceId: String
    public var total: Int
    public var items: [KimiImportableSession]

    public init(
        key: String = "",
        cwd: String? = nil,
        workspaceId: String = "",
        total: Int = 0,
        items: [KimiImportableSession] = []
    ) {
        self.key = key
        self.cwd = cwd
        self.workspaceId = workspaceId
        self.total = total
        self.items = items
    }

    private enum CodingKeys: String, CodingKey {
        case key, cwd, total, items
        case workspaceId = "workspace_id"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            key: c.decodeStrictString(forKey: .key) ?? "",
            cwd: c.decodeStrictString(forKey: .cwd),
            workspaceId: c.decodeStrictString(forKey: .workspaceId) ?? "",
            total: c.decodeLenientInt(forKey: .total) ?? 0,
            items: c.decodeLossyArray(KimiImportableSession.self, forKey: .items)
        )
    }
}

public struct KimiImportableSessionsResult: Codable, Equatable, Sendable {
    public var total: Int
    public var groups: [KimiImportableSessionGroup]
    public var nextCursor: String?

    public init(
        total: Int = 0,
        groups: [KimiImportableSessionGroup] = [],
        nextCursor: String? = nil
    ) {
        self.total = total
        self.groups = groups
        self.nextCursor = nextCursor
    }

    /// 拍平所有分组的条目（跨页合并后按服务端返回顺序）。
    public var items: [KimiImportableSession] {
        groups.flatMap(\.items)
    }

    private enum CodingKeys: String, CodingKey {
        case total, groups
        case nextCursor = "next_cursor"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            total: c.decodeLenientInt(forKey: .total) ?? 0,
            groups: c.decodeLossyArray(KimiImportableSessionGroup.self, forKey: .groups),
            nextCursor: c.decodeStrictString(forKey: .nextCursor)
        )
    }
}
