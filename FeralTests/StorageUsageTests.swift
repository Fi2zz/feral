@testable import FeralSharedCore
import Foundation
import Testing

@testable import Feral

@MainActor
@Suite("存储占用统计")
struct StorageUsageTests {
    @Test("文字按 UTF-8 字节累积")
    func textBytes() {
        let message = KimiChatMessage(
            role: .user,
            content: "你好",          // 6 字节
            reasoning: "想",          // 3 字节
            searchSnapshot: "[]",     // 2 字节
            subagentSnapshot: ""
        )

        #expect(StorageSizing.textBytes(of: message) == 11)
    }

    @Test("附件按 textData 与 imageData 计数")
    func attachmentBytes() {
        let file = ChatAttachment(
            kind: .textFile, fileName: "a.txt",
            textData: Data(repeating: 1, count: 40)
        )
        let image = ChatAttachment(
            kind: .image, fileName: "b.jpg",
            imageData: Data(repeating: 2, count: 60)
        )

        #expect(StorageSizing.attachmentBytes(of: file) == 40)
        #expect(StorageSizing.attachmentBytes(of: image) == 60)
    }

    @Test("按会话汇总文字与附件")
    func byConversation() {
        let a = UUID()
        let b = UUID()
        let first = KimiChatMessage(role: .user, content: "aaa", conversationID: a)
        let second = KimiChatMessage(role: .assistant, content: "bb", conversationID: a)
        let attachment = ChatAttachment(
            kind: .image, fileName: "x", imageData: Data(repeating: 0, count: 7)
        )
        second.attachments = [attachment]
        let third = KimiChatMessage(role: .user, content: "c", conversationID: b)

        let usage = StorageSizing.byConversation([first, second, third])

        #expect(usage[a] == StorageUsage(textBytes: 5, attachmentBytes: 7))
        #expect(usage[b] == StorageUsage(textBytes: 1))
    }

    @Test("字节文案")
    func format() {
        #expect(StorageFormat.text(for: 0) == "0 B")
        #expect(StorageFormat.text(for: 512) == "512 B")
        #expect(StorageFormat.text(for: 1024) == "1.0 KB")
        #expect(StorageFormat.text(for: 1536) == "1.5 KB")
        #expect(StorageFormat.text(for: 1_048_576) == "1.0 MB")
    }
}
