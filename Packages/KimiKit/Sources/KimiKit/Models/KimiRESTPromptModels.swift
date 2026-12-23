import Foundation

/// `GET /prompts` 与队列里的 prompt 条目（区别于 `KimiPromptReceipt` 提交回执）。
public struct KimiPromptItem: Codable, Equatable, Sendable {
    public var promptID: String
    public var userMessageID: String?
    public var status: String?
    public var content: [JSONValue]?
    public var skills: [KimiSkillRef]?
    public var createdAt: Date?

    public init(
        promptID: String = "",
        userMessageID: String? = nil,
        status: String? = nil,
        content: [JSONValue]? = nil,
        skills: [KimiSkillRef]? = nil,
        createdAt: Date? = nil
    ) {
        self.promptID = promptID
        self.userMessageID = userMessageID
        self.status = status
        self.content = content
        self.skills = skills
        self.createdAt = createdAt
    }

    public var promptId: String {
        get { promptID }
        set { promptID = newValue }
    }

    /// 拼接 `content` 中非空文本块（字符串元素或 `{"text": ...}` 的 `text` 字段）。
    public var text: String {
        guard let content else { return "" }
        let pieces = content.compactMap { block -> String? in
            switch block {
            case let .string(text):
                return text.isEmpty ? nil : text
            case .object:
                guard let text = block["text"]?.stringValue, !text.isEmpty else { return nil }
                return text
            default:
                return nil
            }
        }
        return pieces.joined()
    }

    private enum CodingKeys: String, CodingKey {
        case promptID = "prompt_id"
        case userMessageID = "user_message_id"
        case status, content, skills
        case createdAt = "created_at"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let content: [JSONValue]?
        if let array = c.decodeLenientArray(JSONValue.self, forKey: .content) {
            content = array
        } else if let string = c.decodeStrictString(forKey: .content) {
            content = [.string(string)]
        } else {
            content = nil
        }
        self.init(
            promptID: c.decodeLenientString(forKey: .promptID) ?? "",
            userMessageID: c.decodeStrictString(forKey: .userMessageID),
            status: c.decodeStrictString(forKey: .status),
            content: content,
            skills: c.decodeLenientArray(KimiSkillRef.self, forKey: .skills),
            createdAt: c.decodeLenientDate(forKey: .createdAt)
        )
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(promptID, forKey: .promptID)
        try c.encodeIfPresent(userMessageID, forKey: .userMessageID)
        try c.encodeIfPresent(status, forKey: .status)
        try c.encodeIfPresent(content, forKey: .content)
        try c.encodeIfPresent(skills, forKey: .skills)
        try c.encodeIfPresent(createdAt, forKey: .createdAt)
    }
}

public struct KimiWaitResult: Codable, Equatable, Sendable {
    public var session: KimiSession
    public var pendingInteractions: [KimiInteraction]
    public var timedOut: Bool

    public init(
        session: KimiSession,
        pendingInteractions: [KimiInteraction] = [],
        timedOut: Bool = false
    ) {
        self.session = session
        self.pendingInteractions = pendingInteractions
        self.timedOut = timedOut
    }

    public var isTimedOut: Bool { timedOut }

    private enum CodingKeys: String, CodingKey {
        case session
        case pendingInteractions = "pending_interactions"
        case timedOut = "timed_out"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            session: try c.decode(KimiSession.self, forKey: .session),
            pendingInteractions: c.decodeLossyArray(KimiInteraction.self, forKey: .pendingInteractions),
            timedOut: c.decodeLenientBool(forKey: .timedOut) ?? false
        )
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(session, forKey: .session)
        try c.encode(pendingInteractions, forKey: .pendingInteractions)
        try c.encode(timedOut, forKey: .timedOut)
    }
}

public struct KimiSessionWarning: Codable, Equatable, Sendable {
    public var code: String
    public var message: String
    public var severity: String?

    public init(code: String = "", message: String = "", severity: String? = nil) {
        self.code = code
        self.message = message
        self.severity = severity
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            code: c.decodeStrictString(forKey: .code) ?? "",
            message: c.decodeStrictString(forKey: .message) ?? "",
            severity: c.decodeStrictString(forKey: .severity)
        )
    }

    private enum CodingKeys: String, CodingKey {
        case code, message, severity
    }
}

public struct KimiContextItemsPage: Codable, Equatable, Sendable {
    public var summary: KimiContextSummary?
    public var tools: [KimiContextItemSummary]
    public var items: [KimiContextItemSummary]
    public var total: Int
    public var hasMore: Bool

    public init(
        summary: KimiContextSummary? = nil,
        tools: [KimiContextItemSummary] = [],
        items: [KimiContextItemSummary] = [],
        total: Int = 0,
        hasMore: Bool = false
    ) {
        self.summary = summary
        self.tools = tools
        self.items = items
        self.total = total
        self.hasMore = hasMore
    }

    /// 合并 `items` 与顶层 `tools` 并按 `id` 去重（`items` 优先，空 `id` 项按序保留一次不合并其它）。
    public var dedupedItems: [KimiContextItemSummary] {
        var seen = Set<String>()
        var result: [KimiContextItemSummary] = []
        var anonymousIndex = 0
        for item in items + tools {
            let key: String
            if item.id.isEmpty {
                key = "__anon_\(anonymousIndex)"
                anonymousIndex += 1
            } else {
                key = item.id
            }
            if seen.insert(key).inserted {
                result.append(item)
            }
        }
        return result
    }

    private enum CodingKeys: String, CodingKey {
        case summary, tools, items, total
        case hasMore = "has_more"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            summary: try? c.decode(KimiContextSummary.self, forKey: .summary),
            tools: c.decodeLossyArray(KimiContextItemSummary.self, forKey: .tools),
            items: c.decodeLossyArray(KimiContextItemSummary.self, forKey: .items),
            total: c.decodeLenientInt(forKey: .total) ?? 0,
            hasMore: c.decodeLenientBool(forKey: .hasMore) ?? false
        )
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(summary, forKey: .summary)
        try c.encode(tools, forKey: .tools)
        try c.encode(items, forKey: .items)
        try c.encode(total, forKey: .total)
        try c.encode(hasMore, forKey: .hasMore)
    }
}

public struct KimiSkillActivation: Codable, Equatable, Sendable {
    public var activated: Bool
    public var skillName: String
    public var promptID: String
    public var held: Bool?

    public init(
        activated: Bool = true,
        skillName: String = "",
        promptID: String = "",
        held: Bool? = nil
    ) {
        self.activated = activated
        self.skillName = skillName
        self.promptID = promptID
        self.held = held
    }

    public var promptId: String { promptID }

    private enum CodingKeys: String, CodingKey {
        case activated
        case skillName = "skill_name"
        case promptID = "prompt_id"
        case held
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            activated: c.decodeLenientBool(forKey: .activated) ?? false,
            skillName: c.decodeStrictString(forKey: .skillName) ?? "",
            promptID: c.decodeStrictString(forKey: .promptID) ?? "",
            held: c.decodeLenientBool(forKey: .held)
        )
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(activated, forKey: .activated)
        try c.encode(skillName, forKey: .skillName)
        try c.encode(promptID, forKey: .promptID)
        try c.encodeIfPresent(held, forKey: .held)
    }
}
