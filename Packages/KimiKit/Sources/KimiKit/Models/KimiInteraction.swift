import Foundation

public struct KimiApprovalDetail: Codable, Equatable, Sendable {
    public var outcome: String?
    public var risk: String?
    public var reason: String?

    public init(outcome: String? = nil, risk: String? = nil, reason: String? = nil) {
        self.outcome = outcome
        self.risk = risk
        self.reason = reason
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            outcome: c.decodeStrictString(forKey: .outcome),
            risk: c.decodeStrictString(forKey: .risk),
            reason: c.decodeStrictString(forKey: .reason)
        )
    }

    private enum CodingKeys: String, CodingKey {
        case outcome, risk, reason
    }
}

public struct KimiQuestionOption: Codable, Equatable, Sendable {
    public var id: String
    public var label: String
    public var description: String?

    public init(id: String = "", label: String = "", description: String? = nil) {
        self.id = id
        self.label = label
        self.description = description
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: c.decodeStrictString(forKey: .id) ?? "",
            label: c.decodeStrictString(forKey: .label) ?? "",
            description: c.decodeStrictString(forKey: .description)
        )
    }

    private enum CodingKeys: String, CodingKey {
        case id, label, description
    }
}

public struct KimiQuestion: Codable, Equatable, Sendable {
    public var id: String
    public var question: String
    public var header: String?
    public var body: String?
    public var options: [KimiQuestionOption]
    public var multiSelect: Bool?
    public var allowOther: Bool?
    public var otherLabel: String?
    public var otherDescription: String?

    public init(
        id: String = "",
        question: String = "",
        header: String? = nil,
        body: String? = nil,
        options: [KimiQuestionOption] = [],
        multiSelect: Bool? = nil,
        allowOther: Bool? = nil,
        otherLabel: String? = nil,
        otherDescription: String? = nil
    ) {
        self.id = id
        self.question = question
        self.header = header
        self.body = body
        self.options = options
        self.multiSelect = multiSelect
        self.allowOther = allowOther
        self.otherLabel = otherLabel
        self.otherDescription = otherDescription
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: c.decodeStrictString(forKey: .id) ?? "",
            question: c.decodeStrictString(forKey: .question) ?? "",
            header: c.decodeStrictString(forKey: .header),
            body: c.decodeStrictString(forKey: .body),
            options: c.decodeLossyArray(KimiQuestionOption.self, forKey: .options),
            multiSelect: c.decodeLenientBool(forKey: .multiSelect),
            allowOther: c.decodeLenientBool(forKey: .allowOther),
            otherLabel: c.decodeStrictString(forKey: .otherLabel),
            otherDescription: c.decodeStrictString(forKey: .otherDescription)
        )
    }

    private enum CodingKeys: String, CodingKey {
        case id, question, header, body, options
        case multiSelect = "multi_select"
        case allowOther = "allow_other"
        case otherLabel = "other_label"
        case otherDescription = "other_description"
    }
}

/// approval 与 question 共用的请求体（各自字段按 kind 填充，全部 Optional/默认空）。
public struct KimiInteractionRequest: Codable, Equatable, Sendable {
    public var toolName: String?
    public var action: String?
    public var toolInputDisplay: KimiToolDisplay?
    public var approvalDetail: KimiApprovalDetail?
    public var expiresAt: Date?
    public var questions: [KimiQuestion]

    public init(
        toolName: String? = nil,
        action: String? = nil,
        toolInputDisplay: KimiToolDisplay? = nil,
        approvalDetail: KimiApprovalDetail? = nil,
        expiresAt: Date? = nil,
        questions: [KimiQuestion] = []
    ) {
        self.toolName = toolName
        self.action = action
        self.toolInputDisplay = toolInputDisplay
        self.approvalDetail = approvalDetail
        self.expiresAt = expiresAt
        self.questions = questions
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            toolName: c.decodeStrictString(forKey: .toolName),
            action: c.decodeStrictString(forKey: .action),
            toolInputDisplay: try? c.decode(KimiToolDisplay.self, forKey: .toolInputDisplay),
            approvalDetail: try? c.decode(KimiApprovalDetail.self, forKey: .approvalDetail),
            expiresAt: c.decodeLenientDate(forKey: .expiresAt),
            questions: c.decodeLossyArray(KimiQuestion.self, forKey: .questions)
        )
    }

    private enum CodingKeys: String, CodingKey {
        case toolName = "tool_name"
        case action
        case toolInputDisplay = "tool_input_display"
        case approvalDetail = "approval_detail"
        case expiresAt = "expires_at"
        case questions
    }
}

public struct KimiInteraction: Codable, Equatable, Sendable {
    /// 交互 id（回复 URL 路径用 `interaction_id`）。
    public var interactionId: String
    /// 根会话 id（回复 URL 路径必须用这个原始根 sessionId，不要用 scopedSessionKey）。
    public var sessionId: String
    /// 发起者 agent id（`main` 或 nil 表示主会话）。
    public var agentId: String?
    public var toolCallId: String?
    public var kind: String
    public var status: String?
    public var outcome: String?
    public var createdAt: Date?
    public var request: KimiInteractionRequest?
    public var endedAt: Date?

    public init(
        interactionId: String = "",
        sessionId: String = "",
        agentId: String? = nil,
        toolCallId: String? = nil,
        kind: String = "",
        status: String? = nil,
        outcome: String? = nil,
        createdAt: Date? = nil,
        request: KimiInteractionRequest? = nil,
        endedAt: Date? = nil
    ) {
        self.interactionId = interactionId
        self.sessionId = sessionId
        self.agentId = agentId
        self.toolCallId = toolCallId
        self.kind = kind
        self.status = status
        self.outcome = outcome
        self.createdAt = createdAt
        self.request = request
        self.endedAt = endedAt
    }

    /// 本地 UI 归属用 scoped key：`sessionId` 或 `sessionId::agentId`（仅本地使用，不可放进 URL path）。
    public var scopedSessionKey: String {
        KimiSubagentKey.scopeKey(sessionID: sessionId, agentID: agentId)
    }

    public var sourceAgentID: String? {
        agentId
    }

    /// REST pending 列表不带 `status` 时视为 pending；显式 `status == "ended"` 为已结束。
    public var isPending: Bool {
        status != "ended"
    }

    private enum CodingKeys: String, CodingKey {
        case interactionId = "interaction_id"
        case sessionId = "session_id"
        case agentId = "agent_id"
        case toolCallId = "tool_call_id"
        case kind, status, outcome
        case createdAt = "created_at"
        case request
        case endedAt = "ended_at"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            interactionId: c.decodeLenientString(forKey: .interactionId) ?? "",
            sessionId: c.decodeLenientString(forKey: .sessionId) ?? "",
            agentId: c.decodeStrictString(forKey: .agentId),
            toolCallId: c.decodeStrictString(forKey: .toolCallId),
            kind: c.decodeStrictString(forKey: .kind) ?? "",
            status: c.decodeStrictString(forKey: .status),
            outcome: c.decodeStrictString(forKey: .outcome),
            createdAt: c.decodeLenientDate(forKey: .createdAt),
            request: try? c.decode(KimiInteractionRequest.self, forKey: .request),
            endedAt: c.decodeLenientDate(forKey: .endedAt)
        )
    }
}
