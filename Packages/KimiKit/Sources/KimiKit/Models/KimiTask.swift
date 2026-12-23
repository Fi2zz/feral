import Foundation

public struct KimiTask: Codable, Equatable, Sendable {
    public var taskId: String
    public var kind: String
    public var status: String
    public var outcome: String?
    public var phase: String?
    public var detached: Bool?
    public var description: String?
    public var childAgentId: String?
    public var parentToolCallId: String?
    public var swarmIndex: Int?
    public var command: String?
    public var startedAt: Date?
    public var endedAt: Date?
    public var resultSummary: String?
    /// wire 顶层 `error` 字段（通常 String，容错 Object.message）。
    public var errorText: String?
    public var stateReason: String?
    public var model: String?
    public var thinking: String?
    public var sessionId: String?
    /// 外层帧的 `agent_id`（任务所属 agent），不要与 `childAgentId` 混淆。
    public var ownerAgentId: String?

    public init(
        taskId: String = "",
        kind: String = "",
        status: String = "",
        outcome: String? = nil,
        phase: String? = nil,
        detached: Bool? = nil,
        description: String? = nil,
        childAgentId: String? = nil,
        parentToolCallId: String? = nil,
        swarmIndex: Int? = nil,
        command: String? = nil,
        startedAt: Date? = nil,
        endedAt: Date? = nil,
        resultSummary: String? = nil,
        errorText: String? = nil,
        stateReason: String? = nil,
        model: String? = nil,
        thinking: String? = nil,
        sessionId: String? = nil,
        ownerAgentId: String? = nil
    ) {
        self.taskId = taskId
        self.kind = kind
        self.status = status
        self.outcome = outcome
        self.phase = phase
        self.detached = detached
        self.description = description
        self.childAgentId = childAgentId
        self.parentToolCallId = parentToolCallId
        self.swarmIndex = swarmIndex
        self.command = command
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.resultSummary = resultSummary
        self.errorText = errorText
        self.stateReason = stateReason
        self.model = model
        self.thinking = thinking
        self.sessionId = sessionId
        self.ownerAgentId = ownerAgentId
    }

    /// 归属 agent ID（缺省 `"main"`）。
    /// 注意：`task.list` 列表项与 `response.task` 的内层 task JSON 通常不带 `agent_id`，
    /// 必须先用外层帧的 `agent_id` 调 `assigningOwner(_:sessionID:)` 回填后再读取才准确。
    public var effectiveAgentID: String {
        ownerAgentId ?? "main"
    }

    /// 用外层帧的 `agent_id` / `session_id` 回填 task 归属：
    /// 传入非 nil 值覆盖对应字段，传 nil 保留自身已有值；返回自身拷贝，不修改原值。
    public func assigningOwner(_ agentID: String?, sessionID: String? = nil) -> KimiTask {
        var copy = self
        if let agentID { copy.ownerAgentId = agentID }
        if let sessionID { copy.sessionId = sessionID }
        return copy
    }

    private enum CodingKeys: String, CodingKey {
        case taskId = "task_id"
        case kind, status, outcome, phase, detached, description
        case childAgentId = "child_agent_id"
        case parentToolCallId = "parent_tool_call_id"
        case swarmIndex = "swarm_index"
        case command
        case startedAt = "started_at"
        case endedAt = "ended_at"
        case resultSummary = "result_summary"
        case errorText = "error"
        case stateReason = "state_reason"
        case model, thinking
        case sessionId = "session_id"
        case ownerAgentId = "agent_id"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            taskId: c.decodeLenientString(forKey: .taskId) ?? "",
            kind: c.decodeStrictString(forKey: .kind) ?? "",
            status: c.decodeStrictString(forKey: .status) ?? "",
            outcome: c.decodeStrictString(forKey: .outcome),
            phase: c.decodeStrictString(forKey: .phase),
            detached: c.decodeLenientBool(forKey: .detached),
            description: c.decodeStrictString(forKey: .description),
            childAgentId: c.decodeStrictString(forKey: .childAgentId),
            parentToolCallId: c.decodeStrictString(forKey: .parentToolCallId),
            swarmIndex: c.decodeLenientInt(forKey: .swarmIndex),
            command: c.decodeStrictString(forKey: .command),
            startedAt: c.decodeLenientDate(forKey: .startedAt),
            endedAt: c.decodeLenientDate(forKey: .endedAt),
            resultSummary: c.decodeStrictString(forKey: .resultSummary),
            errorText: c.decodeStrictString(forKey: .errorText) ?? c.decodeLenientJSON(forKey: .errorText)?["message"]?.stringValue,
            stateReason: c.decodeStrictString(forKey: .stateReason),
            model: c.decodeStrictString(forKey: .model),
            thinking: c.decodeStrictString(forKey: .thinking),
            sessionId: c.decodeStrictString(forKey: .sessionId),
            ownerAgentId: c.decodeStrictString(forKey: .ownerAgentId)
        )
    }
}
