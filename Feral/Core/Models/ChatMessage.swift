import Foundation
import SwiftData

/// 对话角色。v1 只读，模型不写库。
/// `failure` 是持久化的系统侧消息：只给界面看，永远不进模型上下文。
enum ChatRole: String, Codable, CaseIterable, Sendable {
    case user
    case assistant
    case failure
}

/// 消息属于哪一套助手。`coach` 是旧教练功能留下的历史值，只为解码老数据保留，
/// 新消息只会写 `chat`。
enum ChatScope: String, Codable, CaseIterable, Sendable {
    case chat
    case coach
}

@Model
final class KimiChatMessage {
    var id: UUID = UUID()
    var role: ChatRole = ChatRole.user
    var content: String = ""
    /// 助手消息的思考过程；空字符串表示模型没返回思考（或这是用户消息）。
    var reasoning: String = ""
    /// 这次思考花了多少秒；0 表示旧消息或没测到。
    var reasoningSeconds: Int = 0
    /// 用户消息对应的搜索结果快照（JSON）。空字符串表示没搜或没搜到。
    var searchSnapshot: String = ""
    /// 子代理工作记录（JSON）。空字符串表示这条消息没走子代理。
    var subagentSnapshot: String = ""
    var createdAt: Date = Date()
    /// 属于哪一次会话。开新会话就是换一个 id：旧消息照样看得见，但不进模型上下文。
    var conversationID: UUID = KimiChatMessage.legacyConversation
    /// 属于哪套助手；老消息没有这个字段时是 nil，按 Chat 处理。
    ///
    /// 必须是可选：给已有库新增非可选枚举字段时，SwiftData 的轻量迁移会留下
    /// `Optional<Any>`，首次读取直接崩溃。
    var scope: ChatScope?
    /// 助手这条回答是否被用户中途停止。停止标记只作状态，不再拼进 `content` 喂回模型。
    var wasStopped: Bool = false
    /// 预留：用户消息使用的技能胶囊标识（C3 技能胶囊写入，旧消息为 nil）。
    var skillBadge: String? = nil

    /// 这条消息携带的附件；删消息时一起删。
    @Relationship(deleteRule: .cascade, inverse: \ChatAttachment.message)
    var attachments: [ChatAttachment] = []

    /// 落库的搜索快照解出来的命中项；给界面和测试用，库里只放 JSON 字符串。
    var searchHits: [SearchHit] { SearchSnapshotCodec.decode(searchSnapshot) }

    /// 落库的子代理记录；老消息没有这个字段时是空数组。
    var subagentRuns: [SubAgentRun] { SubAgentSnapshotCodec.decode(subagentSnapshot) }

    /// 这个字段是后加的，早先的消息没有它。给一个固定值，让它们归到同一次会话里，
    /// 而不是每条各自成为一次新会话。
    static let legacyConversation = UUID(uuidString: "00000000-0000-0000-0000-000000000000") ?? UUID()

    init(
        id: UUID = UUID(),
        role: ChatRole,
        content: String,
        reasoning: String = "",
        reasoningSeconds: Int = 0,
        searchSnapshot: String = "",
        subagentSnapshot: String = "",
        createdAt: Date = Date(),
        conversationID: UUID = KimiChatMessage.legacyConversation,
        scope: ChatScope = .chat,
        wasStopped: Bool = false,
        skillBadge: String? = nil
    ) {
        self.id = id
        self.role = role
        self.content = content
        self.reasoning = reasoning
        self.reasoningSeconds = reasoningSeconds
        self.searchSnapshot = searchSnapshot
        self.subagentSnapshot = subagentSnapshot
        self.createdAt = createdAt
        self.conversationID = conversationID
        self.scope = scope
        self.wasStopped = wasStopped
        self.skillBadge = skillBadge
    }
}
