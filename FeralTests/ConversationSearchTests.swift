import Foundation
import Testing

@testable import Feral

@Suite("对话内容搜索")
struct ConversationSearchTests {
    @Test("跨会话按正文命中，返回会话标题和片段")
    func matchesAcrossConversations() throws {
        let a = UUID()
        let b = UUID()
        let messages = [
            message(.user, "今天聊聊 SwiftUI 的布局", a, at: 100),
            message(.assistant, "SwiftUI 的布局靠栈", a, at: 200),
            message(.user, "完全无关", b, at: 300),
        ]

        let results = ConversationSearch.results(for: "布局", in: messages)

        #expect(results.count == 2)
        #expect(results.map(\.conversationID) == [a, a])
        #expect(results[0].createdAt > results[1].createdAt)
        #expect(results.allSatisfy { $0.snippet.contains("布局") })
        #expect(results[0].conversationTitle == "今天聊聊 SwiftUI 的布局")
    }

    @Test("匹配忽略大小写，查询词去掉首尾空白")
    func caseInsensitiveAndTrimmed() {
        let id = UUID()
        let messages = [message(.user, "Hello SwiftUI", id, at: 100)]

        #expect(ConversationSearch.results(for: "hello", in: messages).count == 1)
        #expect(ConversationSearch.results(for: "  hello  ", in: messages).count == 1)
    }

    @Test("空查询和纯空白没有结果")
    func emptyQuery() {
        let messages = [message(.user, "有内容", UUID(), at: 100)]

        #expect(ConversationSearch.results(for: "", in: messages).isEmpty)
        #expect(ConversationSearch.results(for: "  \n ", in: messages).isEmpty)
    }

    @Test("没有命中时返回空")
    func noMatch() {
        let messages = [message(.user, "今天天气不错", UUID(), at: 100)]

        #expect(ConversationSearch.results(for: "关键词", in: messages).isEmpty)
    }

    @Test("正则特殊字符按普通文字匹配")
    func specialCharactersAreLiteral() {
        let id = UUID()
        let messages = [message(.user, "数组下标 a[0] 和星号 *", id, at: 100)]

        #expect(ConversationSearch.results(for: "a[0]", in: messages).count == 1)
        #expect(ConversationSearch.results(for: "*", in: messages).count == 1)
        #expect(ConversationSearch.results(for: "a[1]", in: messages).isEmpty)
    }

    @Test("按消息时间倒序并遵守上限")
    func sortedAndLimited() {
        let id = UUID()
        let messages = (0..<4).map { index in
            message(.user, "关键词 \(index)", id, at: TimeInterval(index * 100))
        }

        let results = ConversationSearch.results(for: "关键词", in: messages, limit: 2)

        #expect(results.count == 2)
        #expect(results.map(\.createdAt.timeIntervalSince1970) == [300, 200])
    }

    @Test("自定义标题优先于自动标题")
    func customTitleWins() {
        let id = UUID()
        let messages = [message(.user, "命中关键词的消息", id, at: 100)]

        let results = ConversationSearch.results(
            for: "关键词",
            in: messages,
            titles: [id: "我的会话"]
        )

        #expect(results.first?.conversationTitle == "我的会话")
    }

    @Test("只有助手消息时标题回退")
    func assistantOnlyTitleFallback() {
        let messages = [message(.assistant, "这条回答里有命中词", UUID(), at: 100)]

        let results = ConversationSearch.results(for: "命中词", in: messages)

        #expect(results.first?.conversationTitle == "（只有回答）")
    }

    @Test("长正文片段围绕命中位置截取")
    func snippetCentersMatch() throws {
        let content = String(repeating: "前", count: 60)
            + "关键词"
            + String(repeating: "后", count: 60)
        let messages = [message(.user, content, UUID(), at: 100)]

        let snippet = try #require(
            ConversationSearch.results(for: "关键词", in: messages).first?.snippet
        )

        #expect(snippet.contains("关键词"))
        #expect(snippet.hasPrefix("…"))
        #expect(snippet.hasSuffix("…"))
        #expect(snippet.count < content.count)
    }

    private func message(
        _ role: ChatRole,
        _ content: String,
        _ conversation: UUID,
        at offset: TimeInterval
    ) -> KimiChatMessage {
        KimiChatMessage(
            role: role,
            content: content,
            createdAt: Date(timeIntervalSince1970: offset),
            conversationID: conversation
        )
    }
}
