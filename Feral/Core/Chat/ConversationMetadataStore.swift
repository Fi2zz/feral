import Foundation

/// 会话的置顶、手动自定义标题与模型生成的自动标题。
/// 会话本身仍从消息推导，这里只存少量元数据，不额外建表；删会话时一并清掉。
/// 手动 `titles` 与自动 `generatedTitles` 分开存：自动标题绝不覆盖手动改名，
/// 删掉手动标题后可自然回退到已生成的自动标题，再回退首条消息摘要。
enum ConversationMetadataStore {
    static let pinnedDefaultsKey = "feral.chat.conversation.pinned"
    static let titlesDefaultsKey = "feral.chat.conversation.titles"
    static let generatedTitlesDefaultsKey = "feral.chat.conversation.generatedTitles"

    static func pinnedIDs(in defaults: UserDefaults = .standard) -> Set<UUID> {
        let raw = defaults.stringArray(forKey: pinnedDefaultsKey) ?? []
        return Set(raw.compactMap(UUID.init(uuidString:)))
    }

    static func isPinned(_ id: UUID, in defaults: UserDefaults = .standard) -> Bool {
        pinnedIDs(in: defaults).contains(id)
    }

    static func setPinned(_ pinned: Bool, for id: UUID, in defaults: UserDefaults = .standard) {
        var ids = pinnedIDs(in: defaults)
        if pinned {
            ids.insert(id)
        } else {
            ids.remove(id)
        }
        defaults.set(ids.map(\.uuidString).sorted(), forKey: pinnedDefaultsKey)
    }

    /// 手动自定义标题字典；空字符串或坏键直接忽略。
    static func titles(in defaults: UserDefaults = .standard) -> [UUID: String] {
        titles(in: defaults, key: titlesDefaultsKey)
    }

    /// 模型生成的自动标题字典（独立 key，与手动 titles 完全分开）。
    static func generatedTitles(in defaults: UserDefaults = .standard) -> [UUID: String] {
        titles(in: defaults, key: generatedTitlesDefaultsKey)
    }

    private static func titles(in defaults: UserDefaults, key: String) -> [UUID: String] {
        let raw = defaults.dictionary(forKey: key) as? [String: String] ?? [:]
        var titles: [UUID: String] = [:]
        for (key, value) in raw {
            guard let id = UUID(uuidString: key) else { continue }
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                titles[id] = trimmed
            }
        }
        return titles
    }

    /// 手动自定义标题（不含自动标题）。
    static func manualTitle(for id: UUID, in defaults: UserDefaults = .standard) -> String? {
        titles(in: defaults)[id]
    }

    static func generatedTitle(for id: UUID, in defaults: UserDefaults = .standard) -> String? {
        generatedTitles(in: defaults)[id]
    }

    /// 已存标题解析顺序：手动 `titles` 优先 → `generatedTitles`（首条消息兜底需消息上下文，见 `displayTitle` / `ConversationLog.displayTitle`）。
    static func title(for id: UUID, in defaults: UserDefaults = .standard) -> String? {
        manualTitle(for: id, in: defaults) ?? generatedTitle(for: id, in: defaults)
    }

    /// 统一标题解析：手动 → generatedTitles → 调用方给的首条消息摘要兜底。
    static func displayTitle(for id: UUID, fallback: String? = nil, in defaults: UserDefaults = .standard) -> String? {
        if let title = title(for: id, in: defaults) { return title }
        guard let fallback = fallback?.trimmingCharacters(in: .whitespacesAndNewlines), !fallback.isEmpty else {
            return nil
        }
        return fallback
    }

    /// 传 nil 或空白标题就是清除手动自定义标题，回退到 generatedTitles / 首条摘要。
    static func setTitle(_ title: String?, for id: UUID, in defaults: UserDefaults = .standard) {
        setTitle(title, for: id, in: defaults, key: titlesDefaultsKey)
    }

    /// 写自动标题；只写 `generatedTitles`，绝不触碰手动 `titles`。
    static func setGeneratedTitle(_ title: String?, for id: UUID, in defaults: UserDefaults = .standard) {
        setTitle(title, for: id, in: defaults, key: generatedTitlesDefaultsKey)
    }

    static func removeGeneratedTitle(for id: UUID, in defaults: UserDefaults = .standard) {
        setGeneratedTitle(nil, for: id, in: defaults)
    }

    private static func setTitle(_ title: String?, for id: UUID, in defaults: UserDefaults, key: String) {
        var stored = titles(in: defaults, key: key)
        let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty {
            stored[id] = nil
        } else {
            stored[id] = trimmed
        }
        let raw = stored.reduce(into: [String: String]()) { result, pair in
            result[pair.key.uuidString] = pair.value
        }
        defaults.set(raw, forKey: key)
    }

    static func remove(_ id: UUID, in defaults: UserDefaults = .standard) {
        setPinned(false, for: id, in: defaults)
        setTitle(nil, for: id, in: defaults)
        removeGeneratedTitle(for: id, in: defaults)
    }
}
