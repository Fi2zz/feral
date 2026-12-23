import Foundation
import Testing

@testable import Feral

@Suite("Kimi 发送与排队", .serialized)
@MainActor
struct KimiPromptTests {
    private func client() -> KimiClient {
        let auth = KimiAuthStore(
            http: TestKimiAuthHTTP(),
            credentials: TestKimiCredentialStore(testKimiCredential()),
            deviceID: "test-device"
        )
        return KimiClient(
            server: testKimiServer(),
            auth: auth,
            session: MockRemoteServer.session()
        )
    }

    @Test("发送带文本与 base64 图片，返回排队回执")
    func sendsPrompt() async throws {
        MockRemoteServer.json(#"""
        {"code":0,"msg":"success","data":{
          "prompt_id":"msg_1","user_message_id":"u1","status":"queued"
        }}
        """#)

        let client = client()
        await client.setMeta(testKimiMeta(version: "2.10.1"))
        let receipt = try await client.prompt(
            server: testKimiServer(),
            sessionID: "s1",
            text: "看这张图",
            images: [RemoteImage(id: "i1", data: Data([1, 2]), mime: "image/png")],
            files: [],
            delivery: nil,
            messageID: "msg_1"
        )

        #expect(receipt == RemotePromptReceipt(
            promptID: "msg_1", userMessageID: "u1", status: .queued
        ))
        let body = try #require(body(of: MockRemoteServer.lastRequest))
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(json["prompt_id"] == nil)
        #expect(MockRemoteServer.lastRequest?.httpMethod == "PUT")
        #expect(MockRemoteServer.lastRequest?.url?.path.hasSuffix("/prompts/msg_1") == true)
        let content = try #require(json["content"] as? [[String: Any]])
        #expect(content.first?["text"] as? String == "看这张图")
        let image = try #require(content.last)
        #expect(image["type"] as? String == "image")
        let source = try #require(image["source"] as? [String: Any])
        #expect(source["kind"] as? String == "base64")
        #expect(source["data"] as? String == "AQI=")
    }

    @Test("插话走 steer")
    func steers() async throws {
        MockRemoteServer.json(#"{"code":0,"msg":"success","data":{"prompt_id":"msg_2","status":"running"}}"#)
        let client = client()
        await client.setMeta(testKimiMeta(version: "2.10.1"))
        _ = try await client.prompt(
            server: testKimiServer(), sessionID: "s1", text: "补充",
            images: [], files: [], delivery: .steer, messageID: "msg_2"
        )
        #expect(MockRemoteServer.lastRequest?.httpMethod == "PUT")
        #expect(MockRemoteServer.lastRequest?.url?.path.hasSuffix("/prompts/msg_2") == true)
        let body = try #require(self.body(of: MockRemoteServer.lastRequest))
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(json["delivery"] as? String == "steer")
    }

    @Test("排队列表只取 queued，取消走 abort")
    func inboxAndCancel() async throws {
        MockRemoteServer.json(#"""
        {"code":0,"msg":"success","data":{
          "active":null,
          "queued":[{"prompt_id":"p1","user_message_id":"u1","status":"queued",
                     "content":[{"type":"text","text":"排队中"}]}]
        }}
        """#)
        let items = try await client().inbox(server: testKimiServer(), sessionID: "s1")
        #expect(items == [RemoteInboxItem(
            id: "p1", sessionID: "s1", text: "排队中", delivery: .queue, isCompaction: false
        )])

        MockRemoteServer.json(#"{"code":0,"msg":"success","data":{}}"#)
        try await client().cancelInbox(server: testKimiServer(), sessionID: "s1", inputID: "p1")
        #expect(MockRemoteServer.lastRequest?.url?.path.hasSuffix("/prompts/p1:abort") == true)
    }

    @Test("store 收到 queued 回执时进 inbox")
    func storeQueuesInbox() async {
        let api = FakeRemoteAPI()
        api.infoHandler = { _, _ in RemoteServerInfo(version: "1", pid: 1, urls: nil) }
        api.sessionsHandler = { _ in
            [RemoteSession(
                id: "s1", projectID: "p", title: "A", directory: "/a",
                updatedAt: .init(), idleMilliseconds: nil, viewedMilliseconds: nil,
                model: nil, parentID: nil
            )]
        }
        api.messagesHandler = { _, _, _ in RemoteMessagesPage(messages: []) }
        api.eventsHandler = { _ in AsyncThrowingStream { _ in } }
        api.promptHandler = { _, sessionID, _, _, _, _, messageID in
            RemotePromptReceipt(promptID: messageID, userMessageID: "u1", status: .queued)
        }
        let store = RemoteMonitorStore(
            server: RemoteServer(name: "Mac", url: "http://a:4096", token: "t"),
            api: api,
            persistServer: { _ in },
            sleep: { _ in }
        )
        await store.connect()
        await store.select("s1")
        await store.send("排队")

        #expect(store.inbox.map(\.text) == ["排队"])
    }

    @Test("Kimi active 插话不进入展示 inbox，queued 保留")
    func storeHidesActiveInbox() async {
        let api = FakeRemoteAPI()
        api.infoHandler = { _, _ in RemoteServerInfo(
            version: "2.9", pid: nil, urls: nil,
            product: "kimi-code-cli", kapVersion: "1.0.0"
        ) }
        api.sessionsHandler = { _ in [RemoteSession(
            id: "s1", projectID: "p", title: "A", directory: "/a",
            updatedAt: .init(), idleMilliseconds: nil, viewedMilliseconds: nil,
            model: nil, parentID: nil
        )] }
        api.messagesHandler = { _, _, _ in RemoteMessagesPage(messages: [
            RemoteMessage(id: "u1", role: .user, text: "同一条", promptIDs: ["active"])
        ]) }
        api.inboxHandler = { _, _ in [
            RemoteInboxItem(
                id: "active", sessionID: "s1", text: "同一条",
                delivery: .steer, isCompaction: false
            ),
            RemoteInboxItem(
                id: "queued", sessionID: "s1", text: "下一条",
                delivery: .queue, isCompaction: false
            ),
        ] }
        api.eventsHandler = { _ in AsyncThrowingStream { _ in } }
        let cache = RemoteCache(root: FileManager.default.temporaryDirectory
            .appendingPathComponent("feral-active-inbox-\(UUID().uuidString)"))
        let store = RemoteMonitorStore(
            server: testKimiServer(), api: api, cache: cache,
            persistServer: { _ in }, sleep: { _ in }
        )
        await store.connect()
        await store.select("s1")

        #expect(store.inbox.map(\.id) == ["queued"])
        #expect(cache.loadInbox(sessionID: "s1")?.map(\.id) == ["queued"])
    }

    private func body(of request: URLRequest?) -> Data? {
        guard let request else { return nil }
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4_096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            data.append(buffer, count: count)
        }
        return data
    }
}
