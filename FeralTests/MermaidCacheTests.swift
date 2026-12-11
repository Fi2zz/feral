import Testing
import UIKit

@testable import Feral

@Suite("Mermaid 渲染缓存")
@MainActor
struct MermaidCacheTests {
    @Test("同一源码和主题只渲染一次")
    func rendersOncePerSourceAndTheme() async {
        var calls = 0
        let cache = MermaidCache { _, _ in
            calls += 1
            return UIImage()
        }
        let source = "graph TD\n A-->B"

        _ = await cache.image(source: source, isDark: false)
        _ = await cache.image(source: source, isDark: false)

        #expect(calls == 1)
        #expect(cache.cached(source: source, isDark: false) != nil)
    }

    @Test("深浅色分别是不同的缓存条目")
    func themeIsPartOfKey() async {
        var calls = 0
        let cache = MermaidCache { _, _ in
            calls += 1
            return UIImage()
        }
        let source = "graph TD\n A-->B"

        _ = await cache.image(source: source, isDark: false)
        _ = await cache.image(source: source, isDark: true)

        #expect(calls == 2)
    }

    @Test("渲染失败不缓存，下次重新尝试")
    func failuresAreNotCached() async {
        var calls = 0
        let cache = MermaidCache { _, _ in
            calls += 1
            return nil
        }

        let first = await cache.image(source: "not a diagram", isDark: false)
        let second = await cache.image(source: "not a diagram", isDark: false)

        #expect(first == nil)
        #expect(second == nil)
        #expect(calls == 2)
        #expect(cache.cached(source: "not a diagram", isDark: false) == nil)
    }

    @Test("超过上限后淘汰最旧的条目")
    func evictsOldestEntries() async {
        let cache = MermaidCache { _, _ in UIImage() }

        for index in 0...MermaidCache.maxEntries {
            _ = await cache.image(source: "graph TD\n A\(index)-->B", isDark: false)
        }

        #expect(cache.cached(source: "graph TD\n A0-->B", isDark: false) == nil)
        #expect(
            cache.cached(
                source: "graph TD\n A\(MermaidCache.maxEntries)-->B",
                isDark: false
            ) != nil
        )
    }

    @Test("命中缓存会刷新最近使用顺序")
    func hitsRefreshRecency() async {
        let cache = MermaidCache { _, _ in UIImage() }

        for index in 0..<MermaidCache.maxEntries {
            _ = await cache.image(source: "s\(index)", isDark: false)
        }
        _ = cache.cached(source: "s0", isDark: false)
        _ = await cache.image(source: "new", isDark: false)

        #expect(cache.cached(source: "s0", isDark: false) != nil)
        #expect(cache.cached(source: "s1", isDark: false) == nil)
    }

    @Test("内存警告会清空缓存")
    func memoryWarningClearsCache() async {
        let cache = MermaidCache { _, _ in UIImage() }
        _ = await cache.image(source: "s", isDark: false)

        NotificationCenter.default.post(
            name: UIApplication.didReceiveMemoryWarningNotification,
            object: nil
        )

        #expect(cache.cached(source: "s", isDark: false) == nil)
    }
}
