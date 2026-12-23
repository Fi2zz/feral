import Foundation
import MarkdownUI

/// 远程转录 Markdown 解析缓存：按条目 id 存最近 64 条，流式/重渲染时不重复解析。
@MainActor
final class RemoteMarkdownContentCache {
    private struct Entry {
        let source: String
        let content: MarkdownContent
    }

    nonisolated static let maxEntries = 64

    private let maxEntries: Int
    private let parse: (String) -> MarkdownContent
    private var storage: [String: Entry] = [:]
    private var order: [String] = []

    init(
        maxEntries: Int = RemoteMarkdownContentCache.maxEntries,
        parse: @escaping (String) -> MarkdownContent = {
            MarkdownContent(MarkdownImagePreprocessor.process($0))
        }
    ) {
        self.maxEntries = max(1, maxEntries)
        self.parse = parse
    }

    var count: Int { storage.count }

    func content(id: String, source: String) -> MarkdownContent {
        if let cached = storage[id], cached.source == source {
            touch(id)
            return cached.content
        }
        let parsed = parse(source)
        storage[id] = Entry(source: source, content: parsed)
        touch(id)
        while order.count > maxEntries {
            storage[order.removeFirst()] = nil
        }
        return parsed
    }

    func retain(ids: Set<String>) {
        storage = storage.filter { ids.contains($0.key) }
        order.removeAll { !ids.contains($0) }
    }

    private func touch(_ id: String) {
        order.removeAll { $0 == id }
        order.append(id)
    }
}
