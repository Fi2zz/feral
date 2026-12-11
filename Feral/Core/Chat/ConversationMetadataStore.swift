import Foundation

/// 会话的置顶与自定义标题。会话本身仍从消息推导，这里只存用户改过的少量元数据，
/// 不额外建表；删会话时一并清掉。
enum ConversationMetadataStore {
    static let pinnedDefaultsKey = "feral.chat.conversation.pinned"
    static let titlesDefaultsKey = "feral.chat.conversation.titles"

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

    /// 自定义标题；空字符串或坏键直接忽略，界面回退到自动标题。
    static func titles(in defaults: UserDefaults = .standard) -> [UUID: String] {
        let raw = defaults.dictionary(forKey: titlesDefaultsKey) as? [String: String] ?? [:]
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

    static func title(for id: UUID, in defaults: UserDefaults = .standard) -> String? {
        titles(in: defaults)[id]
    }

    /// 传 nil 或空白标题就是恢复自动标题。
    static func setTitle(_ title: String?, for id: UUID, in defaults: UserDefaults = .standard) {
        var titles = titles(in: defaults)
        let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty {
            titles[id] = nil
        } else {
            titles[id] = trimmed
        }
        let raw = titles.reduce(into: [String: String]()) { result, pair in
            result[pair.key.uuidString] = pair.value
        }
        defaults.set(raw, forKey: titlesDefaultsKey)
    }

    static func remove(_ id: UUID, in defaults: UserDefaults = .standard) {
        setPinned(false, for: id, in: defaults)
        setTitle(nil, for: id, in: defaults)
    }
}
