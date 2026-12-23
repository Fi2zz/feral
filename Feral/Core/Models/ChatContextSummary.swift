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

    init(
        conversationID: UUID,
        summaryText: String,
        summarizedThroughDate: Date,
        tokensBefore: Int = 0,
        tokensAfter: Int = 0,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.conversationID = conversationID
        self.summaryText = summaryText
        self.summarizedThroughDate = summarizedThroughDate
        self.tokensBefore = tokensBefore
        self.tokensAfter = tokensAfter
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}
