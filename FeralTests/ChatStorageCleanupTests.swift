import Foundation
import SwiftData
import Testing

@testable import Feral

@MainActor
@Suite("聊天存储清理", .serialized)
struct ChatStorageCleanupTests {
    private func makeStore() throws -> (ChatStore, ModelContext) {
        let defaults = try #require(UserDefaults(suiteName: "storage-\(UUID().uuidString)"))
        let context = try TestStore.freshContext()
        let store = ChatStore(modelContext: context, runtime: RuntimeStore(), defaults: defaults)
        return (store, context)
    }

    private func insert(
        _ context: ModelContext,
        conversation: UUID,
        content: String,
        at date: Date,
        attachment: PendingAttachment? = nil
    ) {
        let message = KimiChatMessage(
            role: .user, content: content,
            createdAt: date, conversationID: conversation
        )
        context.insert(message)
        if let attachment {
            AttachmentStore.persist([attachment], on: message, in: context)
        }
    }

    @Test("会话明细按最近活动排序，带标题与文字/附件拆分")
    func report() throws {
        let (store, context) = try makeStore()
        let older = UUID()
        let newer = UUID()
        insert(context, conversation: older, content: "旧的",
               at: Date(timeIntervalSince1970: 100),
               attachment: .textFile(name: "a.txt", text: "12345"))
        insert(context, conversation: newer, content: "新的", at: Date(timeIntervalSince1970: 200))
        try context.save()
        store.reload()

        let rows = store.conversationStorage()

        #expect(rows.map(\.id) == [newer, older])
        #expect(rows.first?.title == "新的")
        #expect(rows.last?.messageCount == 1)
        #expect(rows.last?.usage.textBytes == "旧的".utf8.count)
        #expect(rows.last?.usage.attachmentBytes == 5)
    }

    @Test("只清所选会话的附件，保留消息文字")
    func clearsAttachmentsOnly() throws {
        let (store, context) = try makeStore()
        let target = UUID()
        let other = UUID()
        insert(context, conversation: target, content: "保留我", at: .init(),
               attachment: .textFile(name: "a.txt", text: "hello"))
        insert(context, conversation: other, content: "别动", at: .init(),
               attachment: .image(data: Data([1, 2]), mimeType: "image/jpeg"))
        try context.save()
        store.reload()

        store.clearAttachments(in: [target])

        let messages = try context.fetch(FetchDescriptor<KimiChatMessage>())
        let kept = try #require(messages.first { $0.conversationID == target })
        #expect(kept.content == "保留我")
        #expect(kept.attachments.isEmpty)
        let untouched = try #require(messages.first { $0.conversationID == other })
        #expect(untouched.attachments.count == 1)
    }

    @Test("删除当前会话后进入新会话")
    func deletesCurrentConversation() throws {
        let (store, context) = try makeStore()
        let current = UUID()
        insert(context, conversation: current, content: "hi", at: .init())
        try context.save()
        store.reload()
        store.switchTo(current)
        #expect(store.conversationID == current)

        store.deleteConversation(current)

        #expect(store.conversationID != current)
        #expect(store.messages.isEmpty)
    }

    @Test("合计等于各会话之和")
    func totalsMatchReport() throws {
        let (store, context) = try makeStore()
        insert(context, conversation: UUID(), content: "abc", at: .init(),
               attachment: .textFile(name: "a.txt", text: "1234"))
        insert(context, conversation: UUID(), content: "de", at: .init())
        try context.save()
        store.reload()

        let total = store.storageUsage()
        let rows = store.conversationStorage()

        #expect(total.textBytes == rows.reduce(0) { $0 + $1.usage.textBytes })
        #expect(total.attachmentBytes == rows.reduce(0) { $0 + $1.usage.attachmentBytes })
    }
}
