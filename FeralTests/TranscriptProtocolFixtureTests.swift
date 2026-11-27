import Foundation
import Testing

@testable import Feral

@Suite("共享协议 fixture")
struct TranscriptProtocolFixtureTests {

    /// 与 `Fixtures/transcript-protocol.json` 同一份输入，
    /// 经生产发送用的编码器（sortedKeys + 不转义斜杠）编码后逐字符比对。
    /// Swift 与 web/test/protocol.test.ts 读同一文件，字段改名会在至少一侧失败。
    @Test("reset 编码与共享 fixture 逐字符一致")
    func resetMatchesFixture() throws {
        let user = TranscriptSnapshot.MessagePayload(
            id: UUID(uuidString: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA")!,
            role: "user",
            content: "看看这个",
            reasoning: "",
            createdAt: 1_700_000_000_000,
            searchHits: [
                TranscriptSnapshot.SearchHitPayload(
                    title: "标题",
                    url: "https://example.com",
                    snippet: "摘要"
                )
            ],
            attachments: [
                TranscriptSnapshot.AttachmentPayload(
                    id: UUID(uuidString: "11111111-1111-1111-1111-111111111111")!,
                    kind: "textFile",
                    fileName: "note.txt",
                    url: nil
                )
            ]
        )

        let assistant = TranscriptSnapshot.MessagePayload(
            id: UUID(uuidString: "BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB")!,
            role: "assistant",
            content: "结论如下。",
            reasoning: "先想一下。",
            createdAt: 1_700_000_001_000,
            searchHits: [],
            attachments: []
        )

        let snapshot = TranscriptSnapshot(
            messages: [user, assistant],
            theme: "light",
            fontScale: 1.0
        )

        let actual = try TranscriptCommand.reset(snapshot).jsonString()

        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appending(path: "Fixtures/transcript-protocol.json")
        let expected = try String(contentsOf: url, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        #expect(actual == expected)
    }
}
