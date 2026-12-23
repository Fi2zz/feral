import Foundation

public struct KimiWorktreeStep: Codable, Equatable, Sendable {
    public var kind: String
    public var state: String
    public var ref: String?
    public var command: String?
    public var output: String?
    public var timedOut: Bool?

    public init(
        kind: String = "",
        state: String = "",
        ref: String? = nil,
        command: String? = nil,
        output: String? = nil,
        timedOut: Bool? = nil
    ) {
        self.kind = kind
        self.state = state
        self.ref = ref
        self.command = command
        self.output = output
        self.timedOut = timedOut
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            kind: c.decodeStrictString(forKey: .kind) ?? "",
            state: c.decodeStrictString(forKey: .state) ?? "",
            ref: c.decodeStrictString(forKey: .ref),
            command: c.decodeStrictString(forKey: .command),
            output: c.decodeStrictString(forKey: .output),
            timedOut: c.decodeLenientBool(forKey: .timedOut)
        )
    }

    private enum CodingKeys: String, CodingKey {
        case kind, state, ref, command, output
        case timedOut = "timed_out"
    }
}

public struct KimiWorktreeFailure: Codable, Equatable, Sendable {
    public var kind: String
    public var conflictFiles: [String]?
    public var remoteRef: String?
    public var timeoutSeconds: Int?

    public init(
        kind: String = "",
        conflictFiles: [String]? = nil,
        remoteRef: String? = nil,
        timeoutSeconds: Int? = nil
    ) {
        self.kind = kind
        self.conflictFiles = conflictFiles
        self.remoteRef = remoteRef
        self.timeoutSeconds = timeoutSeconds
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            kind: c.decodeStrictString(forKey: .kind) ?? "",
            conflictFiles: try? c.decode([String].self, forKey: .conflictFiles),
            remoteRef: c.decodeStrictString(forKey: .remoteRef),
            timeoutSeconds: c.decodeLenientInt(forKey: .timeoutSeconds)
        )
    }

    private enum CodingKeys: String, CodingKey {
        case kind
        case conflictFiles = "conflict_files"
        case remoteRef = "remote_ref"
        case timeoutSeconds = "timeout_seconds"
    }
}

public struct KimiWorktreeSetup: Codable, Equatable, Sendable {
    public var status: String
    public var purpose: String?
    public var steps: [KimiWorktreeStep]?
    public var failure: KimiWorktreeFailure?
    public var startedAt: Date?
    public var endedAt: Date?

    public init(
        status: String = "",
        purpose: String? = nil,
        steps: [KimiWorktreeStep]? = nil,
        failure: KimiWorktreeFailure? = nil,
        startedAt: Date? = nil,
        endedAt: Date? = nil
    ) {
        self.status = status
        self.purpose = purpose
        self.steps = steps
        self.failure = failure
        self.startedAt = startedAt
        self.endedAt = endedAt
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            status: c.decodeStrictString(forKey: .status) ?? "",
            purpose: c.decodeStrictString(forKey: .purpose),
            steps: c.decodeLenientArray(KimiWorktreeStep.self, forKey: .steps),
            failure: try? c.decode(KimiWorktreeFailure.self, forKey: .failure),
            startedAt: c.decodeLenientDate(forKey: .startedAt),
            endedAt: c.decodeLenientDate(forKey: .endedAt)
        )
    }

    private enum CodingKeys: String, CodingKey {
        case status, purpose, steps, failure
        case startedAt = "started_at"
        case endedAt = "ended_at"
    }
}

public struct KimiWorktreeHeldFailure: Codable, Equatable, Sendable {
    public var code: Int?
    public var msg: String?

    public init(code: Int? = nil, msg: String? = nil) {
        self.code = code
        self.msg = msg
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            code: c.decodeLenientInt(forKey: .code),
            msg: c.decodeStrictString(forKey: .msg)
        )
    }

    private enum CodingKeys: String, CodingKey {
        case code, msg
    }
}

public struct KimiWorktreeHeldPrompt: Codable, Equatable, Sendable {
    public var promptId: String
    public var kind: String?
    public var failure: KimiWorktreeHeldFailure?
    public var createdAt: Date?
    public var content: [JSONValue]?
    public var skills: [KimiSkillRef]?
    public var skill: KimiSkillRef?

    public init(
        promptId: String = "",
        kind: String? = nil,
        failure: KimiWorktreeHeldFailure? = nil,
        createdAt: Date? = nil,
        content: [JSONValue]? = nil,
        skills: [KimiSkillRef]? = nil,
        skill: KimiSkillRef? = nil
    ) {
        self.promptId = promptId
        self.kind = kind
        self.failure = failure
        self.createdAt = createdAt
        self.content = content
        self.skills = skills
        self.skill = skill
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            promptId: c.decodeLenientString(forKey: .promptId) ?? "",
            kind: c.decodeStrictString(forKey: .kind),
            failure: try? c.decode(KimiWorktreeHeldFailure.self, forKey: .failure),
            createdAt: c.decodeLenientDate(forKey: .createdAt),
            content: c.decodeLenientArray(JSONValue.self, forKey: .content),
            skills: c.decodeLenientArray(KimiSkillRef.self, forKey: .skills),
            skill: try? c.decode(KimiSkillRef.self, forKey: .skill)
        )
    }

    private enum CodingKeys: String, CodingKey {
        case promptId = "prompt_id"
        case kind, failure
        case createdAt = "created_at"
        case content, skills, skill
    }
}

public struct KimiWorktreeState: Codable, Equatable, Sendable {
    public var path: String?
    public var branch: String?
    public var missing: Bool?
    public var branchMissing: Bool?
    public var setup: KimiWorktreeSetup?
    public var heldPrompt: KimiWorktreeHeldPrompt?
    public var includedLocalChanges: Bool?

    public init(
        path: String? = nil,
        branch: String? = nil,
        missing: Bool? = nil,
        branchMissing: Bool? = nil,
        setup: KimiWorktreeSetup? = nil,
        heldPrompt: KimiWorktreeHeldPrompt? = nil,
        includedLocalChanges: Bool? = nil
    ) {
        self.path = path
        self.branch = branch
        self.missing = missing
        self.branchMissing = branchMissing
        self.setup = setup
        self.heldPrompt = heldPrompt
        self.includedLocalChanges = includedLocalChanges
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            path: c.decodeStrictString(forKey: .path),
            branch: c.decodeStrictString(forKey: .branch),
            missing: c.decodeLenientBool(forKey: .missing),
            branchMissing: c.decodeLenientBool(forKey: .branchMissing),
            setup: try? c.decode(KimiWorktreeSetup.self, forKey: .setup),
            heldPrompt: try? c.decode(KimiWorktreeHeldPrompt.self, forKey: .heldPrompt),
            includedLocalChanges: c.decodeLenientBool(forKey: .includedLocalChanges)
        )
    }

    private enum CodingKeys: String, CodingKey {
        case path, branch, missing
        case branchMissing = "branch_missing"
        case setup
        case heldPrompt = "held_prompt"
        case includedLocalChanges = "included_local_changes"
    }
}
