import Foundation

/// 「当前会话」的持久化。
///
/// `fallback` 是升级前的固定会话 id：用它让老消息继续算当前会话。
struct ConversationIDStore: Sendable {
    let defaultsKey: String
    let fallback: UUID?

    static let chat = ConversationIDStore(
        defaultsKey: "feral.kimi.conversation",
        fallback: KimiChatMessage.legacyConversation
    )

    func current(in defaults: UserDefaults = .standard) -> UUID {
        if let raw = defaults.string(forKey: defaultsKey),
           let id = UUID(uuidString: raw) {
            return id
        }
        if let fallback {
            return fallback
        }
        return startNew(in: defaults)
    }

    func select(_ id: UUID, in defaults: UserDefaults = .standard) {
        defaults.set(id.uuidString, forKey: defaultsKey)
    }

    @discardableResult
    func startNew(in defaults: UserDefaults = .standard) -> UUID {
        let id = UUID()
        select(id, in: defaults)
        return id
    }
}
