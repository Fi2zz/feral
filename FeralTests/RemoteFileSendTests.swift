import Foundation
import Testing

@testable import Feral

@Suite("远程文件发送与历史", .serialized)
struct RemoteFileSendTests {
    private let server = RemoteServer(name: "Mac", url: "http://192.168.1.2:4096", token: "tok")
    private let file = RemoteFileReference(name: "a.txt", mime: "text/plain", path: "/tmp/oc/a.txt")

    @Test("reference line 生成与剥离")
    func referenceLines() {
        #expect(RemoteFileReference.referenceLine(file) == "Attached file: `/tmp/oc/a.txt`")
        #expect(
            RemoteFileReference.modelText("hi", files: [file])
                == "hi\nAttached file: `/tmp/oc/a.txt`"
        )
        #expect(
            RemoteFileReference.strippingReferenceLines(
                "hi\nAttached file: `/tmp/oc/a.txt`", files: [file]
            ) == "hi"
        )
    }

    @Test("用户消息从 metadata.attachments 重建文件 chip")
    func decodesHistoryFiles() async throws {
        MockRemoteServer.json(#"""
        {"data":[{"id":"m1","type":"user","text":"hi\nAttached file: `/tmp/oc/a.txt`","metadata":{"attachments":[{"name":"a.txt","mime":"text/plain","path":"/tmp/oc/a.txt"}]}}],"cursor":{}}
        """#)
        let client = RemoteClient(session: MockRemoteServer.session())
        let page = try await client.messagesPage(server: server, sessionID: "s1", cursor: nil)
        #expect(page.messages.first?.text == "hi")
        #expect(page.messages.first?.files == [file])
    }

    @Test("outbox 保留文件引用，旧 JSON 仍可解码")
    func outboxFilesRoundTrip() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("feral-outbox-file-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = RemoteCache(root: root)

        cache.saveOutbox([
            RemoteOutboxItem(
                id: "o1", sessionID: "s1", text: "hi",
                delivery: .queue, files: [file]
            ),
        ])
        #expect(cache.loadOutbox().first?.files == [file])

        try Data(#"[{"id":"o0","sessionID":"s1","text":"旧","delivery":"queue"}]"#.utf8)
            .write(to: root.appendingPathComponent("outbox.json"))
        #expect(cache.loadOutbox().first?.files == [])
    }

    @Test("outbox 里过期文件保留原项并停止自动重试")
    @MainActor
    func outboxExpiry() async {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("feral-outbox-expiry-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = RemoteCache(root: root)
        cache.saveOutbox([
            RemoteOutboxItem(
                id: "o1", sessionID: "s1", text: "", delivery: .queue,
                files: [file], directory: "/repo"
            ),
        ])

        let api = FakeRemoteAPI()
        api.infoHandler = { _, _ in RemoteServerInfo(version: "2", pid: 1, urls: nil) }
        api.sessionsHandler = { _ in [] }
        api.eventsHandler = { _ in AsyncThrowingStream { _ in } }
        api.fileSizeHandler = { _, _, _ in
            throw RemoteError("文件不存在。", statusCode: 404)
        }
        let store = RemoteMonitorStore(
            server: server, api: api, cache: cache,
            persistServer: { _ in }, sleep: { _ in }
        )
        await store.connect()
        await store.flushOutbox()

        #expect(store.outbox.count == 1)
        #expect(store.outbox.first?.state == .attachmentExpired)
        #expect(api.promptCalls.isEmpty)
    }

    @Test("prompt 发送 metadata.attachments 而不是 files")
    func promptBody() async throws {
        MockRemoteServer.json(#"{"data":{"id":"p1","status":"running"}}"#)
        let client = RemoteClient(session: MockRemoteServer.session())

        _ = try await client.prompt(
            server: server, sessionID: "s1", text: "hi",
            images: [], files: [file], delivery: nil, messageID: "m1"
        )

        let body = try #require(MockRemoteServer.body(of: MockRemoteServer.lastRequest))
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let metadata = try #require(json["metadata"] as? [String: Any])
        let attachments = try #require(metadata["attachments"] as? [[String: Any]])
        #expect(attachments.first?["path"] as? String == "/tmp/oc/a.txt")
        #expect(json["files"] == nil)
    }
}
