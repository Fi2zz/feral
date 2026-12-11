import Foundation
import Observation

/// 聊天数据清理页的状态：会话行、多选与两个清理动作。
@MainActor
@Observable
final class ChatDataCleanupModel {
    private let store: ChatStore

    private(set) var rows: [ConversationStorage] = []
    var selection: Set<UUID> = []

    init(store: ChatStore) {
        self.store = store
    }

    var isAllSelected: Bool {
        !rows.isEmpty && selection.count == rows.count
    }

    /// 刷新行，并把选择收敛到仍存在的会话。
    func reload() {
        rows = store.conversationStorage()
        selection = selection.intersection(rows.map(\.id))
    }

    func toggle(_ id: UUID) {
        if selection.contains(id) {
            selection.remove(id)
        } else {
            selection.insert(id)
        }
    }

    func toggleSelectAll() {
        selection = isAllSelected ? [] : Set(rows.map(\.id))
    }

    /// 整段删除所选会话；按列表顺序处理，删完清空选择并刷新。
    func deleteSelected() {
        for row in rows where selection.contains(row.id) {
            store.deleteConversation(row.id)
        }
        selection = []
        reload()
    }

    /// 只清所选会话的附件，消息文字保留。
    func clearSelectedAttachments() {
        store.clearAttachments(in: selection)
        selection = []
        reload()
    }
}
