import Foundation
import SwiftData

/// 本地 Chat 技能胶囊模板。`name` 是稳定英文标识（内置技能为固定 slug），`title` 是用户看到的中文胶囊名。
/// 所有存储字段都有默认值，保证 SwiftData 轻量迁移安全。
@Model
final class ChatSkill {
    var id: UUID = UUID()
    /// 英文标识（如 `write-goal`、`clarify-goal`）；内置种子按它判断缺失，不加数据库唯一约束以免自定义重名崩溃。
    var name: String = ""
    var emoji: String = "✨"
    /// 中文胶囊标题（如「把需求说清楚」），同时写入用户消息的 `skillBadge`。
    var title: String = ""
    /// 一句话说明。
    var summary: String = ""
    /// 技能正文模板，支持 `$ARGUMENTS`、`$0`/`$1`、`$ARGUMENTS[0]` 与 `$<name>` 占位符。
    var bodyTemplate: String = ""
    /// `$<name>` 命名参数对应的参数名列表（按下标对应分词后的位置参数）。
    var argumentNames: [String] = []
    var isBuiltIn: Bool = false
    var enabled: Bool = true
    var sortOrder: Int = 0

    init(
        id: UUID = UUID(),
        name: String = "",
        emoji: String = "✨",
        title: String = "",
        summary: String = "",
        bodyTemplate: String = "",
        argumentNames: [String] = [],
        isBuiltIn: Bool = false,
        enabled: Bool = true,
        sortOrder: Int = 0
    ) {
        self.id = id
        self.name = name
        self.emoji = emoji
        self.title = title
        self.summary = summary
        self.bodyTemplate = bodyTemplate
        self.argumentNames = argumentNames
        self.isBuiltIn = isBuiltIn
        self.enabled = enabled
        self.sortOrder = sortOrder
    }
}
