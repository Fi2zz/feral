import Foundation

public struct KimiQueueItem: Codable, Equatable, Sendable {
    public var promptId: String
    public var userMessageId: String?
    public var content: [JSONValue]?
    public var skills: [KimiSkillRef]?
    public var createdAt: Date?

    public init(
        promptId: String = "",
        userMessageId: String? = nil,
        content: [JSONValue]? = nil,
        skills: [KimiSkillRef]? = nil,
        createdAt: Date? = nil
    ) {
        self.promptId = promptId
        self.userMessageId = userMessageId
        self.content = content
        self.skills = skills
        self.createdAt = createdAt
    }

    /// 拼接 content blocks 中的纯文本（字符串元素或对象 `text` 字段）；无文本时返回 nil。
    public var text: String? {
        guard let content else { return nil }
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
        return pieces.isEmpty ? nil : pieces.joined()
    }

    private enum CodingKeys: String, CodingKey {
        case promptId = "prompt_id"
        case userMessageId = "user_message_id"
        case content, skills
        case createdAt = "created_at"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let content: [JSONValue]?
        if let array = c.decodeLenientArray(JSONValue.self, forKey: .content) {
            content = array
        } else if let string = try? c.decode(String.self, forKey: .content) {
            content = [.string(string)]
        } else {
            content = nil
        }
        self.init(
            promptId: c.decodeLenientString(forKey: .promptId) ?? "",
            userMessageId: c.decodeStrictString(forKey: .userMessageId),
            content: content,
            skills: c.decodeLenientArray(KimiSkillRef.self, forKey: .skills),
            createdAt: c.decodeLenientDate(forKey: .createdAt)
        )
    }
}


