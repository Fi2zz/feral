import Foundation
import SwiftData
import Testing

@testable import Feral

@MainActor
@Suite("聊天数据清理模型", .serialized)
struct ChatDataCleanupModelTests {
    private func makeStore() throws -> (ChatStore, ModelContext) {
        let defaults = try #require(UserDefaults(suiteName: "cleanup-\(UUID().uuidString)"))
        let context = try TestStore.freshContext()
        return (ChatStore(modelContext: context, runtime: RuntimeStore(), defaults: defaults), context)
    }

    private func insert(
        _ context: ModelContext,
        conversation: UUID,
        content: String,
        attachment: PendingAttachment? = nil
    ) {
        let message = KimiChatMessage(role: .user, content: content, conversationID: conversation)
        context.insert(message)
        if let attachment {
            AttachmentStore.persist([attachment], on: message, in: context)
        }
    }

    @Test("全选与取消全选")
    func selectAll() throws {
        let (store, context) = try makeStore()
        insert(context, conversation: UUID(), content: "a")
        insert(context, conversation: UUID(), content: "b")
        try context.save()
        store.reload()
        let model = ChatDataCleanupModel(store: store)
        model.reload()

        model.toggleSelectAll()
        #expect(model.selection == Set(model.rows.map(\.id)))

        model.toggleSelectAll()
        #expect(model.selection.isEmpty)
    }

    @Test("删除所选会话后列表刷新、选择清空")
    func deleteSelected() throws {
        let (store, context) = try makeStore()
        let target = UUID()
        insert(context, conversation: target, content: "删我")
        insert(context, conversation: UUID(), content: "留下")
        try context.save()
        store.reload()
        let model = ChatDataCleanupModel(store: store)
        model.reload()
        model.toggle(target)

        model.deleteSelected()

        #expect(model.selection.isEmpty)
        #expect(model.rows.count == 1)
        #expect(!model.rows.contains { $0.id == target })
    }

    @Test("清附件后附件归零、文字保留")
    func clearAttachments() throws {
        let (store, context) = try makeStore()
        let target = UUID()
        insert(context, conversation: target, content: "正文", attachment: .textFile(name: "a.txt", text: "1234"))
        try context.save()
        store.reload()
        let model = ChatDataCleanupModel(store: store)
        model.reload()
        #expect(model.rows.first?.usage.attachmentBytes == 4)
        model.toggle(target)

        model.clearSelectedAttachments()

        #expect(model.selection.isEmpty)
        #expect(model.rows.first?.usage.attachmentBytes == 0)
        #expect(model.rows.first?.usage.textBytes == "正文".utf8.count)
    }
}
