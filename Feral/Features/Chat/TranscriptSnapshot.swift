import Foundation

/// 一屏对话的可编码快照。交给 Web 侧渲染，Web 端据此按增量 diff 更新 DOM。
struct TranscriptSnapshot: Codable, Equatable, Sendable {
    struct MessagePayload: Codable, Equatable, Sendable {
        let id: UUID
        let role: String
        let content: String
        let reasoning: String
        let createdAt: Int64          // epoch 毫秒
        let searchHits: [SearchHitPayload]
        let attachments: [AttachmentPayload]
    }

    struct SearchHitPayload: Codable, Equatable, Sendable {
        let title: String
        let url: String
        let snippet: String
    }

    struct AttachmentPayload: Codable, Equatable, Sendable {
        let id: UUID
        let kind: String              // "image" / "textFile"
        let fileName: String
        let url: String?              // 仅图片：feral-attachment://<uuid>
    }

    let messages: [MessagePayload]
    let theme: String
    let fontScale: Double
}

/// 从 SwiftData 模型构造快照。`payload` 是纯函数、不碰 SwiftData，方便测试覆盖附件。
enum TranscriptSnapshotBuilder {
    static func payload(
        id: UUID,
        role: ChatRole,
        content: String,
        reasoning: String,
        createdAt: Date,
        searchHits: [SearchHit],
        attachments: [(id: UUID, kind: AttachmentKind, fileName: String)]
    ) -> TranscriptSnapshot.MessagePayload {
        TranscriptSnapshot.MessagePayload(
            id: id,
            role: role.rawValue,
            content: content,
            reasoning: reasoning,
            createdAt: Int64((createdAt.timeIntervalSince1970 * 1000).rounded()),
            searchHits: searchHits.map {
                TranscriptSnapshot.SearchHitPayload(title: $0.title, url: $0.url, snippet: $0.snippet)
            },
            attachments: attachments.map { attachment in
                TranscriptSnapshot.AttachmentPayload(
                    id: attachment.id,
                    kind: attachment.kind.rawValue,
                    fileName: attachment.fileName,
                    url: attachment.kind == .image ? "feral-attachment://\(attachment.id.uuidString)" : nil
                )
            }
        )
    }

    static func message(from message: KimiChatMessage) -> TranscriptSnapshot.MessagePayload {
        payload(
            id: message.id,
            role: message.role,
            content: message.content,
            reasoning: message.reasoning,
            createdAt: message.createdAt,
            searchHits: message.searchHits,
            attachments: message.attachments.map { (id: $0.id, kind: $0.kind, fileName: $0.fileName) }
        )
    }

    static func snapshot(
        messages: [KimiChatMessage],
        theme: String,
        fontScale: Double
    ) -> TranscriptSnapshot {
        TranscriptSnapshot(
            messages: messages.map(message(from:)),
            theme: theme,
            fontScale: fontScale
        )
    }
}

/// 一次发送给 Web 端的增量：全量重置、追加后缀，或无需动作。
enum TranscriptDiff: Equatable {
    case none
    case append([TranscriptSnapshot.MessagePayload])
    case reset([TranscriptSnapshot.MessagePayload])
}

/// 比较「已发送的消息 id」与「当前消息」，得出要发给 Web 端的增量。
enum TranscriptDiffing {
    static func diff(
        sentIDs: [UUID],
        payloads: [TranscriptSnapshot.MessagePayload]
    ) -> TranscriptDiff {
        let payloadIDs = payloads.map(\.id)
        if sentIDs == payloadIDs {
            return .none
        }
        if !sentIDs.isEmpty,
           sentIDs.count < payloadIDs.count,
           Array(payloadIDs.prefix(sentIDs.count)) == sentIDs {
            return .append(Array(payloads.dropFirst(sentIDs.count)))
        }
        return .reset(payloads)
    }
}
