import Foundation

public struct KimiPullRequest: Codable, Equatable, Sendable {
    public var number: Int
    public var state: String
    public var url: String

    public init(number: Int = 0, state: String = "", url: String = "") {
        self.number = number
        self.state = state
        self.url = url
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            number: c.decodeLenientInt(forKey: .number) ?? 0,
            state: c.decodeStrictString(forKey: .state) ?? "",
            url: c.decodeStrictString(forKey: .url) ?? ""
        )
    }

    private enum CodingKeys: String, CodingKey {
        case number, state, url
    }
}

public struct KimiSessionGit: Codable, Equatable, Sendable {
    public var branch: String?
    public var pullRequest: KimiPullRequest?

    public init(branch: String? = nil, pullRequest: KimiPullRequest? = nil) {
        self.branch = branch
        self.pullRequest = pullRequest
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            branch: c.decodeStrictString(forKey: .branch),
            pullRequest: try? c.decode(KimiPullRequest.self, forKey: .pullRequest)
        )
    }

    private enum CodingKeys: String, CodingKey {
        case branch
        case pullRequest = "pull_request"
    }
}

public struct KimiSession: Codable, Equatable, Sendable {
    public var id: String
    public var workspaceId: String?
    public var workspaceRoot: String?
    public var cwd: String?
    public var title: String
    public var createdAt: Date?
    public var updatedAt: Date?
    public var activity: String?
    public var pendingInteraction: String?
    public var lastTurnOutcome: String?
    public var archived: Bool?
    public var archivedAt: Date?
    public var lastPrompt: String?
    public var git: KimiSessionGit?
    public var worktree: KimiWorktreeState?
    public var clientKind: String?
    public var visibility: [String]?
    public var metadata: [String: JSONValue]?

    public init(
        id: String = "",
        workspaceId: String? = nil,
        workspaceRoot: String? = nil,
        cwd: String? = nil,
        title: String = "",
        createdAt: Date? = nil,
        updatedAt: Date? = nil,
        activity: String? = nil,
        pendingInteraction: String? = nil,
        lastTurnOutcome: String? = nil,
        archived: Bool? = nil,
        archivedAt: Date? = nil,
        lastPrompt: String? = nil,
        git: KimiSessionGit? = nil,
        worktree: KimiWorktreeState? = nil,
        clientKind: String? = nil,
        visibility: [String]? = nil,
        metadata: [String: JSONValue]? = nil
    ) {
        self.id = id
        self.workspaceId = workspaceId
        self.workspaceRoot = workspaceRoot
        self.cwd = cwd
        self.title = title
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.activity = activity
        self.pendingInteraction = pendingInteraction
        self.lastTurnOutcome = lastTurnOutcome
        self.archived = archived
        self.archivedAt = archivedAt
        self.lastPrompt = lastPrompt
        self.git = git
        self.worktree = worktree
        self.clientKind = clientKind
        self.visibility = visibility
        self.metadata = metadata
    }

    /// 会话实际运行目录：`cwd`（非空）→ `workspaceRoot`（非空）→ `""`。
    public var directory: String {
        if let cwd, !cwd.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return cwd
        }
        if let workspaceRoot, !workspaceRoot.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return workspaceRoot
        }
        return ""
    }

    public var isBusy: Bool {
        activity == "turn" || activity == "background"
    }

    public var isMainTurnActive: Bool {
        activity == "turn"
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case workspaceId = "workspace_id"
        case workspaceRoot = "workspace_root"
        case cwd, title
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case activity
        case pendingInteraction = "pending_interaction"
        case lastTurnOutcome = "last_turn_outcome"
        case archived
        case archivedAt = "archived_at"
        case lastPrompt = "last_prompt"
        case git, worktree
        case clientKind = "client_kind"
        case visibility, metadata
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: c.decodeLenientString(forKey: .id) ?? "",
            workspaceId: c.decodeStrictString(forKey: .workspaceId),
            workspaceRoot: c.decodeStrictString(forKey: .workspaceRoot),
            cwd: c.decodeStrictString(forKey: .cwd),
            title: c.decodeStrictString(forKey: .title) ?? "",
            createdAt: c.decodeLenientDate(forKey: .createdAt),
            updatedAt: c.decodeLenientDate(forKey: .updatedAt),
            activity: c.decodeStrictString(forKey: .activity),
            pendingInteraction: c.decodeStrictString(forKey: .pendingInteraction),
            lastTurnOutcome: c.decodeStrictString(forKey: .lastTurnOutcome),
            archived: c.decodeLenientBool(forKey: .archived),
            archivedAt: c.decodeLenientDate(forKey: .archivedAt),
            lastPrompt: c.decodeStrictString(forKey: .lastPrompt),
            git: try? c.decode(KimiSessionGit.self, forKey: .git),
            worktree: try? c.decode(KimiWorktreeState.self, forKey: .worktree),
            clientKind: c.decodeStrictString(forKey: .clientKind),
            visibility: try? c.decode([String].self, forKey: .visibility),
            metadata: try? c.decode([String: JSONValue].self, forKey: .metadata)
        )
    }
}
