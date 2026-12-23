import Foundation

public struct KimiMCPEntry: Codable, Equatable, Sendable {
    public var name: String
    public var source: String
    public var scope: String
    public var transport: String
    public var summary: String
    public var enabled: Bool
    public var editable: Bool
    public var managed: Bool
    public var configPath: String?
    public var projectId: String?
    public var projectDir: String?

    public init(
        name: String = "",
        source: String = "",
        scope: String = "global",
        transport: String = "",
        summary: String = "",
        enabled: Bool = true,
        editable: Bool = true,
        managed: Bool = false,
        configPath: String? = nil,
        projectId: String? = nil,
        projectDir: String? = nil
    ) {
        self.name = name
        self.source = source
        self.scope = scope
        self.transport = transport
        self.summary = summary
        self.enabled = enabled
        self.editable = editable
        self.managed = managed
        self.configPath = configPath
        self.projectId = projectId
        self.projectDir = projectDir
    }

    public var projectID: String? { projectId }

    /// 可直接传给 `setMCPEntryEnabled(target:...)` 的目标字典。
    public var editTarget: [String: String] {
        if scope == "project", let projectId, !projectId.isEmpty {
            return ["scope": "project", "project_id": projectId]
        }
        return ["scope": "global"]
    }

    private enum CodingKeys: String, CodingKey {
        case name, source, scope, transport, summary, enabled, editable, managed
        case configPath = "config_path"
        case projectId = "project_id"
        case projectDir = "project_dir"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            name: c.decodeStrictString(forKey: .name) ?? "",
            source: c.decodeStrictString(forKey: .source) ?? "",
            scope: c.decodeStrictString(forKey: .scope) ?? "global",
            transport: c.decodeStrictString(forKey: .transport) ?? "",
            summary: c.decodeStrictString(forKey: .summary) ?? "",
            enabled: c.decodeLenientBool(forKey: .enabled) ?? true,
            editable: c.decodeLenientBool(forKey: .editable) ?? false,
            managed: c.decodeLenientBool(forKey: .managed) ?? false,
            configPath: c.decodeStrictString(forKey: .configPath),
            projectId: c.decodeStrictString(forKey: .projectId),
            projectDir: c.decodeStrictString(forKey: .projectDir)
        )
    }
}

/// `GET /mcp/servers` 配置项（`enabled` 来自 `config.enabled`——表示配置启用，绝不表示运行时 connected）。
public struct KimiMCPServerInfo: Codable, Equatable, Sendable {
    public var name: String
    public var enabled: Bool?
    public var source: String?
    public var mutable: Bool?
    public var transport: String?
    public var origin: String?
    public var raw: JSONValue?

    public init(
        name: String = "",
        enabled: Bool? = nil,
        source: String? = nil,
        mutable: Bool? = nil,
        transport: String? = nil,
        origin: String? = nil,
        raw: JSONValue? = nil
    ) {
        self.name = name
        self.enabled = enabled
        self.source = source
        self.mutable = mutable
        self.transport = transport
        self.origin = origin
        self.raw = raw
    }

    private enum CodingKeys: String, CodingKey {
        case name, enabled, source, mutable, transport, origin, config
    }

    private struct ConfigFields: Codable {
        var enabled: Bool?
        var transport: String?
        private enum CodingKeys: String, CodingKey {
            case enabled, transport
        }
        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            enabled = c.decodeLenientBool(forKey: .enabled)
            transport = c.decodeStrictString(forKey: .transport)
        }
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let config = try? c.decode(ConfigFields.self, forKey: .config)
        self.init(
            name: c.decodeStrictString(forKey: .name) ?? "",
            enabled: config?.enabled ?? c.decodeLenientBool(forKey: .enabled),
            source: c.decodeStrictString(forKey: .source),
            mutable: c.decodeLenientBool(forKey: .mutable),
            transport: config?.transport ?? c.decodeStrictString(forKey: .transport),
            origin: c.decodeStrictString(forKey: .origin),
            raw: try? JSONValue(from: decoder)
        )
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encodeIfPresent(enabled, forKey: .enabled)
        try c.encodeIfPresent(source, forKey: .source)
        try c.encodeIfPresent(mutable, forKey: .mutable)
        try c.encodeIfPresent(transport, forKey: .transport)
        try c.encodeIfPresent(origin, forKey: .origin)
    }
}

public struct KimiGitBranch: Codable, Equatable, Sendable {
    public var name: String
    public var committedAt: Date?
    public var remoteRef: String?
    public var remote: String?

    public init(
        name: String = "",
        committedAt: Date? = nil,
        remoteRef: String? = nil,
        remote: String? = nil
    ) {
        self.name = name
        self.committedAt = committedAt
        self.remoteRef = remoteRef
        self.remote = remote
    }

    private enum CodingKeys: String, CodingKey {
        case name, remote
        case committedAt = "committed_at"
        case remoteRef = "remote_ref"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            name: c.decodeStrictString(forKey: .name) ?? "",
            committedAt: c.decodeLenientDate(forKey: .committedAt),
            remoteRef: c.decodeStrictString(forKey: .remoteRef),
            remote: c.decodeStrictString(forKey: .remote)
        )
    }
}

public struct KimiGitBranches: Codable, Equatable, Sendable {
    public var isRepo: Bool
    public var headBranch: String?
    public var dirty: Bool
    public var remotes: [String]
    public var branches: [KimiGitBranch]
    public var unavailableReason: String?

    public init(
        isRepo: Bool = false,
        headBranch: String? = nil,
        dirty: Bool = false,
        remotes: [String] = [],
        branches: [KimiGitBranch] = [],
        unavailableReason: String? = nil
    ) {
        self.isRepo = isRepo
        self.headBranch = headBranch
        self.dirty = dirty
        self.remotes = remotes
        self.branches = branches
        self.unavailableReason = unavailableReason
    }

    public var worktreeUnavailableReason: String? { unavailableReason }
    public var isWorktreeAvailable: Bool { isRepo && unavailableReason == nil }

    private enum CodingKeys: String, CodingKey {
        case isRepo = "is_repo"
        case headBranch = "head_branch"
        case dirty, remotes, branches
        case unavailableReason = "worktree_unavailable_reason"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            isRepo: c.decodeLenientBool(forKey: .isRepo) ?? false,
            headBranch: c.decodeStrictString(forKey: .headBranch),
            dirty: c.decodeLenientBool(forKey: .dirty) ?? false,
            remotes: c.decodeLenientStringArray(forKey: .remotes) ?? [],
            branches: c.decodeLossyArray(KimiGitBranch.self, forKey: .branches),
            unavailableReason: c.decodeStrictString(forKey: .unavailableReason)
        )
    }
}

public struct KimiWorktreeSessionRef: Codable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var archived: Bool
    public var busy: Bool

    public init(id: String = "", title: String = "", archived: Bool = false, busy: Bool = false) {
        self.id = id
        self.title = title
        self.archived = archived
        self.busy = busy
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: c.decodeStrictString(forKey: .id) ?? "",
            title: c.decodeStrictString(forKey: .title) ?? "",
            archived: c.decodeLenientBool(forKey: .archived) ?? false,
            busy: c.decodeLenientBool(forKey: .busy) ?? false
        )
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, archived, busy
    }
}

public struct KimiWorktreeInspection: Codable, Equatable, Sendable {
    public var path: String
    public var branch: String?
    public var uncommittedFiles: Int
    public var unpushedCommits: Int
    public var sessions: [KimiWorktreeSessionRef]

    public init(
        path: String = "",
        branch: String? = nil,
        uncommittedFiles: Int = 0,
        unpushedCommits: Int = 0,
        sessions: [KimiWorktreeSessionRef] = []
    ) {
        self.path = path
        self.branch = branch
        self.uncommittedFiles = uncommittedFiles
        self.unpushedCommits = unpushedCommits
        self.sessions = sessions
    }

    private enum CodingKeys: String, CodingKey {
        case path, branch, sessions
        case uncommittedFiles = "uncommitted_files"
        case unpushedCommits = "unpushed_commits"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            path: c.decodeStrictString(forKey: .path) ?? "",
            branch: c.decodeStrictString(forKey: .branch),
            uncommittedFiles: c.decodeLenientInt(forKey: .uncommittedFiles) ?? 0,
            unpushedCommits: c.decodeLenientInt(forKey: .unpushedCommits) ?? 0,
            sessions: c.decodeLossyArray(KimiWorktreeSessionRef.self, forKey: .sessions)
        )
    }
}

public struct KimiWorktreeInfo: Codable, Equatable, Sendable {
    public var path: String
    public var name: String
    public var repoRoot: String
    public var workspaceId: String?
    public var workspaceName: String?
    public var branch: String?
    public var origin: String?
    public var sizeBytes: Int64?
    public var sessions: [KimiWorktreeSessionRef]

    public init(
        path: String = "",
        name: String = "",
        repoRoot: String = "",
        workspaceId: String? = nil,
        workspaceName: String? = nil,
        branch: String? = nil,
        origin: String? = nil,
        sizeBytes: Int64? = nil,
        sessions: [KimiWorktreeSessionRef] = []
    ) {
        self.path = path
        self.name = name
        self.repoRoot = repoRoot
        self.workspaceId = workspaceId
        self.workspaceName = workspaceName
        self.branch = branch
        self.origin = origin
        self.sizeBytes = sizeBytes
        self.sessions = sessions
    }

    private enum CodingKeys: String, CodingKey {
        case path, name, branch, origin, sessions
        case repoRoot = "repo_root"
        case workspaceId = "workspace_id"
        case workspaceName = "workspace_name"
        case sizeBytes = "size_bytes"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            path: c.decodeStrictString(forKey: .path) ?? "",
            name: c.decodeStrictString(forKey: .name) ?? "",
            repoRoot: c.decodeStrictString(forKey: .repoRoot) ?? "",
            workspaceId: c.decodeStrictString(forKey: .workspaceId),
            workspaceName: c.decodeStrictString(forKey: .workspaceName),
            branch: c.decodeStrictString(forKey: .branch),
            origin: c.decodeStrictString(forKey: .origin),
            sizeBytes: c.decodeLenientInt64(forKey: .sizeBytes),
            sessions: c.decodeLossyArray(KimiWorktreeSessionRef.self, forKey: .sessions)
        )
    }
}

public struct KimiWorktreeRemoveResult: Codable, Equatable, Sendable {
    public var removed: Bool
    public var branchDeleted: Bool

    public init(removed: Bool = true, branchDeleted: Bool = false) {
        self.removed = removed
        self.branchDeleted = branchDeleted
    }

    private enum CodingKeys: String, CodingKey {
        case removed
        case branchDeleted = "branch_deleted"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            removed: c.decodeLenientBool(forKey: .removed) ?? false,
            branchDeleted: c.decodeLenientBool(forKey: .branchDeleted) ?? false
        )
    }
}

public struct KimiAuthServerStatus: Codable, Equatable, Sendable {
    public var modelsReady: Bool
    public var providersCount: Int
    public var managedProviderName: String?
    public var managedProviderStatus: String?

    public init(
        modelsReady: Bool = false,
        providersCount: Int = 0,
        managedProviderName: String? = nil,
        managedProviderStatus: String? = nil
    ) {
        self.modelsReady = modelsReady
        self.providersCount = providersCount
        self.managedProviderName = managedProviderName
        self.managedProviderStatus = managedProviderStatus
    }

    public var isManagedAuthenticated: Bool {
        managedProviderStatus == "authenticated"
    }

    private enum CodingKeys: String, CodingKey {
        case modelsReady = "models_ready"
        case providersCount = "providers_count"
        case managedProvider = "managed_provider"
    }

    private struct ManagedProvider: Codable {
        var name: String?
        var status: String?
        private enum CodingKeys: String, CodingKey {
            case name, status
        }
        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            name = c.decodeStrictString(forKey: .name)
            status = c.decodeStrictString(forKey: .status)
        }
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let mp = (try? c.decodeIfPresent(ManagedProvider.self, forKey: .managedProvider)) ?? nil
        self.init(
            modelsReady: c.decodeLenientBool(forKey: .modelsReady) ?? false,
            providersCount: c.decodeLenientInt(forKey: .providersCount) ?? 0,
            managedProviderName: mp?.name,
            managedProviderStatus: mp?.status
        )
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(modelsReady, forKey: .modelsReady)
        try c.encode(providersCount, forKey: .providersCount)
        if managedProviderName != nil || managedProviderStatus != nil {
            try c.encode(ManagedProviderCoding(name: managedProviderName, status: managedProviderStatus), forKey: .managedProvider)
        } else {
            try c.encodeNil(forKey: .managedProvider)
        }
    }

    private struct ManagedProviderCoding: Encodable {
        var name: String?
        var status: String?
        private enum CodingKeys: String, CodingKey {
            case name, status
        }
    }
}

public struct KimiRemoteControlDevice: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var alias: String
    public var status: String
    public var platform: String?
    public var clientVersion: String?
    public var localBaseURL: String?

    public init(
        id: String = "",
        alias: String = "",
        status: String = "",
        platform: String? = nil,
        clientVersion: String? = nil,
        localBaseURL: String? = nil
    ) {
        self.id = id
        self.alias = alias
        self.status = status
        self.platform = platform
        self.clientVersion = clientVersion
        self.localBaseURL = localBaseURL
    }

    public var deviceID: String { id }
    public var isOnline: Bool { status == "online" }

    private enum CodingKeys: String, CodingKey {
        case deviceId = "device_id"
        case fallbackId = "id"
        case alias, status, platform
        case clientVersion = "client_version"
        case localBaseURL = "local_base_url"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: c.decodeStrictString(forKey: .deviceId) ?? c.decodeStrictString(forKey: .fallbackId) ?? "",
            alias: c.decodeStrictString(forKey: .alias) ?? "",
            status: c.decodeStrictString(forKey: .status) ?? "",
            platform: c.decodeStrictString(forKey: .platform),
            clientVersion: c.decodeStrictString(forKey: .clientVersion),
            localBaseURL: c.decodeStrictString(forKey: .localBaseURL)
        )
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .deviceId)
        try c.encode(alias, forKey: .alias)
        try c.encode(status, forKey: .status)
        try c.encodeIfPresent(platform, forKey: .platform)
        try c.encodeIfPresent(clientVersion, forKey: .clientVersion)
        try c.encodeIfPresent(localBaseURL, forKey: .localBaseURL)
    }
}

public struct KimiAgentToolInfo: Codable, Equatable, Sendable {
    public var name: String
    public var description: String
    public var source: String
    public var mcpServerId: String?
    public var active: Bool?

    public init(
        name: String = "",
        description: String = "",
        source: String = "",
        mcpServerId: String? = nil,
        active: Bool? = nil
    ) {
        self.name = name
        self.description = description
        self.source = source
        self.mcpServerId = mcpServerId
        self.active = active
    }

    private enum CodingKeys: String, CodingKey {
        case name, description, source, active
        case mcpServerId = "mcp_server_id"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            name: c.decodeStrictString(forKey: .name) ?? "",
            description: c.decodeStrictString(forKey: .description) ?? "",
            source: c.decodeStrictString(forKey: .source) ?? "",
            mcpServerId: c.decodeStrictString(forKey: .mcpServerId),
            active: c.decodeLenientBool(forKey: .active)
        )
    }
}
