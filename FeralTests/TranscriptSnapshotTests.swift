import Foundation
import Testing

@testable import Feral

/// diff 测试用的便捷构造：只关心 id 与 content，其余字段用固定值。
private func payload(id: UUID, content: String) -> TranscriptSnapshot.MessagePayload {
    TranscriptSnapshotBuilder.payload(
        id: id,
        role: .assistant,
        content: content,
        reasoning: "",
        createdAt: Date(timeIntervalSince1970: 0),
        searchHits: [],
        attachments: []
    )
}

@Suite("对话快照")
struct TranscriptSnapshotTests {
    @Test("角色映射：user / assistant")
    func roleMapping() {
        let user = TranscriptSnapshotBuilder.payload(
            id: UUID(),
            role: .user,
            content: "你好",
            reasoning: "",
            createdAt: Date(timeIntervalSince1970: 1_700_000_000.123),
            searchHits: [],
            attachments: []
        )
        let assistant = TranscriptSnapshotBuilder.payload(
            id: UUID(),
            role: .assistant,
            content: "好",
            reasoning: "",
            createdAt: Date(timeIntervalSince1970: 1_700_000_000.123),
            searchHits: [],
            attachments: []
        )

        #expect(user.role == "user")
        #expect(assistant.role == "assistant")
    }

    @Test("createdAt 转成 epoch 毫秒")
    func createdAtMillis() {
        let payload = TranscriptSnapshotBuilder.payload(
            id: UUID(),
            role: .user,
            content: "你好",
            reasoning: "",
            createdAt: Date(timeIntervalSince1970: 1_700_000_000.123),
            searchHits: [SearchHit(title: "标题", url: "https://example.com", snippet: "摘要")],
            attachments: []
        )

        #expect(payload.createdAt == 1_700_000_000_123)
    }

    @Test("图片附件带 feral-attachment:// URL，文本附件不带")
    func attachmentURL() {
        let imageID = UUID()
        let textID = UUID()

        let image = TranscriptSnapshotBuilder.payload(
            id: UUID(),
            role: .user,
            content: "",
            reasoning: "",
            createdAt: Date(),
            searchHits: [],
            attachments: [(id: imageID, kind: .image, fileName: "photo.jpg")]
        )
        let text = TranscriptSnapshotBuilder.payload(
            id: UUID(),
            role: .user,
            content: "",
            reasoning: "",
            createdAt: Date(),
            searchHits: [],
            attachments: [(id: textID, kind: .textFile, fileName: "note.txt")]
        )

        #expect(image.attachments.first?.url == "feral-attachment://\(imageID.uuidString)")
        #expect(text.attachments.first?.url == nil)
        #expect(image.attachments.first?.kind == "image")
        #expect(text.attachments.first?.kind == "textFile")
    }

    @Test("搜索结果只保留 title/url/snippet")
    func searchHits() {
        let payload = TranscriptSnapshotBuilder.payload(
            id: UUID(),
            role: .user,
            content: "",
            reasoning: "",
            createdAt: Date(),
            searchHits: [SearchHit(title: "标题", url: "https://example.com", snippet: "摘要")],
            attachments: []
        )

        let hit = payload.searchHits.first
        #expect(payload.searchHits.count == 1)
        #expect(hit?.title == "标题")
        #expect(hit?.url == "https://example.com")
        #expect(hit?.snippet == "摘要")
    }

    @Test("message(from:) 映射无附件的消息")
    func messageMapping() {
        let message = KimiChatMessage(
            role: .assistant,
            content: "回答",
            reasoning: "思考",
            createdAt: Date(timeIntervalSince1970: 1_700_000_000.123)
        )

        let payload = TranscriptSnapshotBuilder.message(from: message)

        #expect(payload.id == message.id)
        #expect(payload.role == "assistant")
        #expect(payload.content == "回答")
        #expect(payload.reasoning == "思考")
        #expect(payload.createdAt == 1_700_000_000_123)
        #expect(payload.searchHits.isEmpty)
        #expect(payload.attachments.isEmpty)
    }

    @Test("snapshot 携带 theme 与 fontScale")
    func snapshotShape() {
        let message = KimiChatMessage(role: .user, content: "嗨")

        let snapshot = TranscriptSnapshotBuilder.snapshot(
            messages: [message],
            theme: "dark",
            fontScale: 1.25
        )

        #expect(snapshot.messages.count == 1)
        #expect(snapshot.messages.first?.content == "嗨")
        #expect(snapshot.theme == "dark")
        #expect(snapshot.fontScale == 1.25)
    }

    @Test("快照可编码解码")
    func codableRoundTrip() throws {
        let snapshot = TranscriptSnapshot(
            messages: [payload(id: UUID(), content: "a")],
            theme: "light",
            fontScale: 1.0
        )

        let data = try JSONEncoder().encode(snapshot)
        let decoded = try JSONDecoder().decode(TranscriptSnapshot.self, from: data)

        #expect(decoded == snapshot)
    }

    @Suite("diff")
    struct DiffTests {
        @Test("空发送队列对非空消息是 reset")
        func emptySent() {
            let a = payload(id: UUID(), content: "a")
            #expect(TranscriptDiffing.diff(sentIDs: [], payloads: [a]) == .reset([a]))
        }

        @Test("id 相同是 none")
        func sameIDs() {
            let a = payload(id: UUID(), content: "a")
            #expect(TranscriptDiffing.diff(sentIDs: [a.id], payloads: [a]) == .none)
        }

        @Test("旧 id 是新 id 前缀时 append 后缀")
        func appendSuffix() {
            let a = payload(id: UUID(), content: "a")
            let b = payload(id: UUID(), content: "b")
            #expect(TranscriptDiffing.diff(sentIDs: [a.id], payloads: [a, b]) == .append([b]))
        }

        @Test("id 不匹配是 reset")
        func mismatchedReset() {
            let a = payload(id: UUID(), content: "a")
            let b = payload(id: UUID(), content: "b")
            #expect(TranscriptDiffing.diff(sentIDs: [a.id], payloads: [b]) == .reset([b]))
        }

        @Test("两边都空是 none")
        func bothEmpty() {
            #expect(TranscriptDiffing.diff(sentIDs: [], payloads: []) == .none)
        }
    }
}
