import Foundation
import MarkdownUI

/// 已落库消息的 Markdown 解析缓存。
///
/// 消息一旦落库就不再变化，解析一次即可；流式气泡不进这里。
@MainActor
final class MarkdownContentCache {
    private var storage: [UUID: MarkdownContent] = [:]
    private let parse: (String) -> MarkdownContent

    init(
        parse: @escaping (String) -> MarkdownContent = {
            MarkdownContent(MarkdownImagePreprocessor.process($0))
        }
    ) {
        self.parse = parse
    }

    var count: Int { storage.count }

    func content(for message: KimiChatMessage) -> MarkdownContent {
        if let cached = storage[message.id] { return cached }
        let parsed = parse(message.content)
        storage[message.id] = parsed
        return parsed
    }

    /// 只保留当前会话里的消息，切会话时顺手把旧缓存倒掉。
    func retain(ids: Set<UUID>) {
        storage = storage.filter { ids.contains($0.key) }
    }
}
