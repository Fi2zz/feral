import Foundation
import SwiftData

/// 一段会话的滚动前情摘要。只替换本表记录，绝不删除 `KimiChatMessage` 里的原文。
@Model
final class ChatContextSummary {
    /// 普通字段，查询时按 UUID filter 取最新一条（不加唯一约束以免轻量迁移受限）。
    var conversationID: UUID = UUID()
    var summaryText: String = ""
    /// 摘要覆盖到哪条消息：组装的未覆盖尾部只取 `createdAt > summarizedThroughDate` 的消息。
    var summarizedThroughDate: Date = Date()
    var tokensBefore: Int = 0
    var tokensAfter: Int = 0
    var createdAt: Date = Date()
    var updatedAt: Date = Date()
    /// 已纳入摘要的消息 id JSON 数组（可选持久化字段，默认 nil 兼容旧库）。
    /// 用来在同毫秒 `createdAt` 并列时精确区分已覆盖/未覆盖消息；nil 时退回纯日期水位比较。
    var summarizedIDsData: Data? = nil

    /// 已纳入摘要的消息 id 字符串列表；nil 表示旧摘要未记录 id。
    var summarizedIDList: [String]? {
        get {
            guard let summarizedIDsData else { return nil }
            return try? JSONDecoder().decode([String].self, from: summarizedIDsData)
        }
        set {
            summarizedIDsData = newValue.flatMap { try? JSONEncoder().encode($0) }
        }
    }

    init(
        conversationID: UUID,
        summaryText: String,
        summarizedThroughDate: Date,
        tokensBefore: Int = 0,
        tokensAfter: Int = 0,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        summarizedIDs: [String]? = nil
    ) {
        self.conversationID = conversationID
        self.summaryText = summaryText
        self.summarizedThroughDate = summarizedThroughDate
        self.tokensBefore = tokensBefore
        self.tokensAfter = tokensAfter
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.summarizedIDList = summarizedIDs
    }
}
