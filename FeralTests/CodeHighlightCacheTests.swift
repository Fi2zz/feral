import Foundation
import Testing

@testable import Feral

@Suite("代码高亮缓存")
@MainActor
struct CodeHighlightCacheTests {
    @Test("同一组语言、内容、主题只高亮一次")
    func cachesByKey() async {
        var calls = 0
        let cache = CodeHighlightCache { _, _, _ in
            calls += 1
            return AttributedString("x")
        }

        _ = await cache.highlighted(code: "let a = 1", language: "swift", isDark: false)
        _ = await cache.highlighted(code: "let a = 1", language: "swift", isDark: false)

        #expect(calls == 1)
        #expect(cache.cached(code: "let a = 1", language: "swift", isDark: false) != nil)
    }

    @Test("换深浅色重新高亮")
    func themeIsPartOfKey() async {
        var calls = 0
        let cache = CodeHighlightCache { _, _, _ in
            calls += 1
            return AttributedString("x")
        }

        _ = await cache.highlighted(code: "let a = 1", language: "swift", isDark: false)
        _ = await cache.highlighted(code: "let a = 1", language: "swift", isDark: true)

        #expect(calls == 2)
    }

    @Test("超长代码直接跳过")
    func longCodeIsSkipped() async {
        var calls = 0
        let cache = CodeHighlightCache { _, _, _ in
            calls += 1
            return AttributedString("x")
        }
        let long = String(repeating: "a", count: CodeHighlightCache.maxCodeLength + 1)

        let result = await cache.highlighted(code: long, language: "swift", isDark: false)

        #expect(result == nil)
        #expect(calls == 0)
    }

    @Test("高亮失败返回 nil，不崩")
    func failureReturnsNil() async {
        let cache = CodeHighlightCache { _, _, _ in nil }

        let result = await cache.highlighted(code: "x", language: "swift", isDark: false)

        #expect(result == nil)
    }

    @Test("缓存超过上限后淘汰最旧的条目")
    func evictsOldestEntries() async {
        let cache = CodeHighlightCache { code, _, _ in AttributedString(code) }

        for index in 0...70 {
            _ = await cache.highlighted(
                code: "code\(index)", language: "swift", isDark: false
            )
        }

        #expect(cache.cached(code: "code0", language: "swift", isDark: false) == nil)
        #expect(cache.cached(code: "code70", language: "swift", isDark: false) != nil)
    }
}
