import Foundation

/// 存储占用（字节）。文字与附件分开，方便只清附件时也能给出明细。
nonisolated struct StorageUsage: Equatable, Sendable {
    var textBytes: Int
    var attachmentBytes: Int

    init(textBytes: Int = 0, attachmentBytes: Int = 0) {
        self.textBytes = textBytes
        self.attachmentBytes = attachmentBytes
    }

    var totalBytes: Int { textBytes + attachmentBytes }

    static let zero = StorageUsage()
}

/// 清理页的一行：一个会话及其占用。
nonisolated struct ConversationStorage: Identifiable, Equatable {
    var id: UUID
    var title: String
    var messageCount: Int
    var lastActiveAt: Date
    var usage: StorageUsage
}

/// 聊天数据的字节统计。纯计算，不碰磁盘，方便单测。
nonisolated enum StorageSizing {
    static func bytes(_ text: String) -> Int { text.utf8.count }

    /// 一条消息的文字部分：正文、思考、搜索与子代理快照。
    static func textBytes(of message: KimiChatMessage) -> Int {
        bytes(message.content)
            + bytes(message.reasoning)
            + bytes(message.searchSnapshot)
            + bytes(message.subagentSnapshot)
    }

    static func attachmentBytes(of attachment: ChatAttachment) -> Int {
        (attachment.textData?.count ?? 0) + (attachment.imageData?.count ?? 0)
    }

    static func usage(of messages: [KimiChatMessage]) -> StorageUsage {
        messages.reduce(into: StorageUsage()) { total, message in
            total.textBytes += textBytes(of: message)
            total.attachmentBytes += message.attachments.reduce(0) {
                $0 + attachmentBytes(of: $1)
            }
        }
    }

    static func byConversation(_ messages: [KimiChatMessage]) -> [UUID: StorageUsage] {
        Dictionary(grouping: messages, by: \.conversationID)
            .mapValues { usage(of: $0) }
    }
}
