import Foundation

public struct KimiPendingCompaction: Codable, Equatable, Sendable {
    public var promptId: String
    public var instruction: String?

    public init(promptId: String = "", instruction: String? = nil) {
        self.promptId = promptId
        self.instruction = instruction
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            promptId: c.decodeLenientString(forKey: .promptId) ?? "",
            instruction: c.decodeStrictString(forKey: .instruction)
        )
    }

    private enum CodingKeys: String, CodingKey {
        case promptId = "prompt_id"
        case instruction
    }
}

public struct KimiAgentState: Codable, Equatable, Sendable {
    public var status: String?
    public var compacting: Bool?
    public var compactingStartedAt: Date?
    public var pendingCompaction: KimiPendingCompaction?
    public var model: String?
    public var missingModel: String?
    public var thinking: String?
    public var permissionMode: String?
    public var planMode: Bool?
    public var swarmMode: Bool?
    public var towerMode: Bool?
    public var profileRevision: Int?

    public init(
        status: String? = nil,
        compacting: Bool? = nil,
        compactingStartedAt: Date? = nil,
        pendingCompaction: KimiPendingCompaction? = nil,
        model: String? = nil,
        missingModel: String? = nil,
        thinking: String? = nil,
        permissionMode: String? = nil,
        planMode: Bool? = nil,
        swarmMode: Bool? = nil,
        towerMode: Bool? = nil,
        profileRevision: Int? = nil
    ) {
        self.status = status
        self.compacting = compacting
        self.compactingStartedAt = compactingStartedAt
        self.pendingCompaction = pendingCompaction
        self.model = model
        self.missingModel = missingModel
        self.thinking = thinking
        self.permissionMode = permissionMode
        self.planMode = planMode
        self.swarmMode = swarmMode
        self.towerMode = towerMode
        self.profileRevision = profileRevision
    }

    private enum CodingKeys: String, CodingKey {
        case status, compacting
        case compactingStartedAt = "compacting_started_at"
        case pendingCompaction = "pending_compaction"
        case model
        case missingModel = "missing_model"
        case thinking
        case permissionMode = "permission_mode"
        case planMode = "plan_mode"
        case swarmMode = "swarm_mode"
        case towerMode = "tower_mode"
        case profileRevision = "profile_revision"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            status: c.decodeStrictString(forKey: .status),
            compacting: c.decodeLenientBool(forKey: .compacting),
            compactingStartedAt: c.decodeLenientDate(forKey: .compactingStartedAt),
            pendingCompaction: try? c.decode(KimiPendingCompaction.self, forKey: .pendingCompaction),
            model: c.decodeStrictString(forKey: .model),
            missingModel: c.decodeStrictString(forKey: .missingModel),
            thinking: c.decodeStrictString(forKey: .thinking),
            permissionMode: c.decodeStrictString(forKey: .permissionMode),
            planMode: c.decodeLenientBool(forKey: .planMode),
            swarmMode: c.decodeLenientBool(forKey: .swarmMode),
            towerMode: c.decodeLenientBool(forKey: .towerMode),
            profileRevision: c.decodeLenientInt(forKey: .profileRevision)
        )
    }
}
