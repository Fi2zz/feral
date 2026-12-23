import Foundation

/// 一条正文命中的搜索结果：一行对应一条消息。
struct ConversationSearchResult: Identifiable, Equatable {
    let messageID: UUID
    let conversationID: UUID
    let conversationTitle: String
    let role: ChatRole
    let snippet: String
    let createdAt: Date

    var id: UUID { messageID }
}

/// 跨会话搜索消息正文。纯函数，不碰存储，方便单测。
enum ConversationSearch {
    /// 按关键词过滤所有消息；结果按消息时间倒序，最多 `limit` 条。
    static func results(
        for query: String,
        in messages: [KimiChatMessage],
        titles: [UUID: String] = [:],
        limit: Int = 50,
        generatedTitles: [UUID: String] = [:]
    ) -> [ConversationSearchResult] {
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { return [] }

        // 只为搜索结果准备兜底标题：与列表一致走「手动 titles → generatedTitles → 首条摘要」。
        let autoTitles = Dictionary(
            uniqueKeysWithValues: ConversationLog
                .summaries(from: messages, limit: .max)
                .map { ($0.id, $0.title) }
        )

        let matches = messages
            .filter { $0.content.localizedStandardContains(keyword) }
            .map { message in
                ConversationSearchResult(
                    messageID: message.id,
                    conversationID: message.conversationID,
                    conversationTitle: titles[message.conversationID]
                        ?? generatedTitles[message.conversationID]
                        ?? autoTitles[message.conversationID]
                        ?? "（只有回答）",
                    role: message.role,
                    snippet: snippet(of: message.content, matching: keyword),
                    createdAt: message.createdAt
                )
            }
            .sorted { $0.createdAt > $1.createdAt }

        return Array(matches.prefix(limit))
    }

    /// 截一条围绕命中词的片段；长内容两侧补省略号。
    private static func snippet(of content: String, matching query: String) -> String {
        let lines = content.components(separatedBy: .newlines)
        let line = lines.first { $0.localizedStandardContains(query) }
            ?? lines.first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            ?? content
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        guard let range = trimmed.range(
            of: query,
            options: [.caseInsensitive, .diacriticInsensitive]
        ) else {
            return trimmed.count <= 80 ? trimmed : String(trimmed.prefix(80)) + "…"
        }

        let start = trimmed.index(
            range.lowerBound,
            offsetBy: -24,
            limitedBy: trimmed.startIndex
        ) ?? trimmed.startIndex
        let end = trimmed.index(
            range.upperBound,
            offsetBy: 56,
            limitedBy: trimmed.endIndex
        ) ?? trimmed.endIndex

        var result = String(trimmed[start..<end])
        if start > trimmed.startIndex { result = "…" + result }
        if end < trimmed.endIndex { result += "…" }
        return result
    }
}
