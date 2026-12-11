import UIKit

/// Mermaid 渲染结果缓存：同一份源码和深浅色只跑一次 Pele。
///
/// 聊天流和电脑页面共用这一份缓存，翻历史或来回切换时命中同一张图。
@MainActor
final class MermaidCache {
    /// 只留最近用过的图；一张 PDF/位图不重，但缓存无限长会顶住内存。
    static let maxEntries = 64

    static let shared = MermaidCache()

    private struct Key: Hashable {
        let source: String
        let isDark: Bool
    }

    private let render: @MainActor (String, Bool) async -> UIImage?
    private var storage: [Key: UIImage] = [:]
    private var order: [Key] = []
    private var memoryObserver: NSObjectProtocol?

    init(
        render: @escaping @MainActor (String, Bool) async -> UIImage?
            = MermaidWebViewRenderer.render(source:isDark:)
    ) {
        self.render = render
        memoryObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.removeAll() }
        }
    }

    deinit {
        if let memoryObserver {
            NotificationCenter.default.removeObserver(memoryObserver)
        }
    }

    /// 内存警告时整份丢掉；需要时重新渲染。
    func removeAll() {
        storage.removeAll()
        order.removeAll()
    }

    /// 已经在缓存里的图，不会触发渲染。
    func cached(source: String, isDark: Bool) -> UIImage? {
        let key = Key(source: source, isDark: isDark)
        guard let image = storage[key] else { return nil }
        touch(key)
        return image
    }

    /// 渲染并缓存；渲染失败返回 nil，且不缓存，下次出现时重新尝试。
    func image(source: String, isDark: Bool) async -> UIImage? {
        let key = Key(source: source, isDark: isDark)
        if let cached = storage[key] {
            touch(key)
            return cached
        }
        guard let image = await render(source, isDark) else { return nil }
        storage[key] = image
        touch(key)
        while order.count > Self.maxEntries {
            storage[order.removeFirst()] = nil
        }
        return image
    }

    private func touch(_ key: Key) {
        order.removeAll { $0 == key }
        order.append(key)
    }
}
