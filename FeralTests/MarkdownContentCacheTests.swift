import MarkdownUI
import Testing

@testable import Feral

@Suite("Markdown 解析缓存")
@MainActor
struct MarkdownContentCacheTests {
    @Test("同一条消息只解析一次")
    func parsesOncePerID() {
        var parsed: [String] = []
        let cache = MarkdownContentCache { text in
            parsed.append(text)
            return MarkdownContent(text)
        }
        let message = KimiChatMessage(role: .assistant, content: "**你好**")

        let first = cache.content(for: message)
        let second = cache.content(for: message)

        #expect(first == second)
        #expect(parsed.count == 1)
        #expect(cache.count == 1)
    }

    @Test("不同 id 即使内容相同也各自解析")
    func differentIDsParseSeparately() {
        var parsed = 0
        let cache = MarkdownContentCache { text in
            parsed += 1
            return MarkdownContent(text)
        }
        _ = cache.content(for: KimiChatMessage(role: .assistant, content: "同一段"))
        _ = cache.content(for: KimiChatMessage(role: .assistant, content: "同一段"))

        #expect(parsed == 2)
    }

    @Test("retain 丢掉不在当前会话里的缓存")
    func retainDropsStaleEntries() {
        let cache = MarkdownContentCache()
        let kept = KimiChatMessage(role: .assistant, content: "留下")
        let dropped = KimiChatMessage(role: .assistant, content: "丢掉")
        _ = cache.content(for: kept)
        _ = cache.content(for: dropped)

        cache.retain(ids: [kept.id])

        #expect(cache.count == 1)
    }
}
