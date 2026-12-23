import Foundation
import Testing

@testable import Feral

@Suite("Outbox 快照与重试", .serialized)
@MainActor
struct RemoteOutboxCoordinatorTests {
    private let ocServer = RemoteServer(name: "Mac", url: "http://127.0.0.1:4096", token: "t")
    private var kimiServer: RemoteServer { testKimiServer() }

    private func makeStore(
        server: RemoteServer? = nil,
        api: FakeRemoteAPI,
        cache: RemoteCache
    ) async -> RemoteMonitorStore {
        let target = server ?? ocServer
        api.infoHandler = { _, _ in
            if target.provider == .kimiCode {
                return RemoteServerInfo(version: "2.9", pid: nil, urls: nil, product: "kimi-code-cli", kapVersion: "1.0.0")
            }
            return RemoteServerInfo(version: "1", pid: 1, urls: nil)
        }
        api.sessionsHandler = { _ in
            [RemoteSession(id: "s1", projectID: "p", title: "A", directory: "/repo",
                           updatedAt: .init(), idleMilliseconds: nil, viewedMilliseconds: nil,
                           model: nil, parentID: nil)]
        }
        api.eventsHandler = { _ in AsyncThrowingStream { _ in } }
        api.inboxHandler = { _, _ in [] }
        api.messagesHandler = { _, _, _ in RemoteMessagesPage(messages: [], nextCursor: nil) }
        let store = RemoteMonitorStore(
            server: target, api: api, cache: cache, persistServer: { _ in },
            sleep: { _ in }, outboxRetryDelays: [0.01]
        )
        await store.connect()
        await store.select("s1")
        return store
    }

    private func tempCache(_ name: String) -> RemoteCache {
        RemoteCache(root: FileManager.default.temporaryDirectory
            .appendingPathComponent("feral-outbox-\(name)-\(UUID().uuidString)"))
    }

    @Test("首次网络前落盘并保留 nil delivery，成功后移除")
    func snapshotPersistsBeforeNetwork() async throws {
        let api = FakeRemoteAPI()
        var continuation: CheckedContinuation<RemotePromptReceipt, Never>?
        api.promptHandler = { _, _, _, _, _, _, _ in
            let receipt: RemotePromptReceipt = await withCheckedContinuation { continuation = $0 }
            return receipt
        }
        let cache = tempCache("snapshot")
        let store = await makeStore(api: api, cache: cache)
        let sending = Task { await store.send("首条", delivery: nil) }
        for _ in 0..<500 where api.promptCalls.isEmpty || continuation == nil {
            try? await Task.sleep(for: .milliseconds(2))
        }
        #expect(!api.promptCalls.isEmpty)
        guard let continuation else {
            Issue.record("请求未进入 prompt handler")
            return
        }

        let saved = cache.loadOutbox()
        #expect(saved.count == 1)
        #expect(saved.first?.delivery == nil)
        #expect(saved.first?.autoAttemptCount == 1)
        #expect(saved.first?.attemptedSubmission == true)

        continuation.resume(returning: RemotePromptReceipt(
            promptID: "msg", userMessageID: nil, status: .running
        ))
        await sending.value
        #expect(store.outbox.isEmpty)
    }

    @Test("并发单条 retry 只发送目标且 A 在途数为一")
    func retryIsSerialAndTargeted() async {
        let api = FakeRemoteAPI()
        var failing = true
        api.promptHandler = { _, _, _, _, _, _, messageID in
            if failing { throw RemoteError("offline") }
            return RemotePromptReceipt(promptID: messageID, userMessageID: nil, status: .running)
        }
        let store = await makeStore(api: api, cache: tempCache("retry"))
        await store.send("A")
        await store.send("B")
        let ids = store.outbox.map(\.id)
        #expect(ids.count == 2)
        failing = false
        let baseline = api.promptCalls.count

        async let first: Void = store.retryOutbox(ids[0])
        async let second: Void = store.retryOutbox(ids[0])
        _ = await (first, second)
        #expect(api.promptCalls.dropFirst(baseline).map(\.text) == ["A"])
        #expect(store.outbox.map(\.text) == ["B"])
    }

    @Test("五次自动预算耗尽后 connect 与重启均不再发送，OC serverHas 可清已送达")
    func budgetPersistsAndServerHasClears() async {
        let api = FakeRemoteAPI()
        var deliveredOnServer = false
        api.promptHandler = { _, _, _, _, _, _, _ in throw RemoteError("timeout", urlErrorCode: URLError.Code.timedOut.rawValue) }
        api.messageHandler = { _, _, id in
            guard deliveredOnServer else { return nil }
            return RemoteMessage(id: id, role: .user, text: "原话")
        }
        let cache = tempCache("budget")
        let store = await makeStore(api: api, cache: cache)
        await store.send("原话")
        for _ in 0..<4 {
            try? await Task.sleep(for: .milliseconds(30))
            await store.flushOutbox()
        }
        #expect(api.promptCalls.count == 5)
        #expect(store.outbox.first?.state == .uncertain)

        await store.flushOutbox()
        let rebuilt = await makeStore(api: api, cache: cache)
        await rebuilt.flushOutbox()
        #expect(api.promptCalls.count == 5)

        deliveredOnServer = true
        await rebuilt.retryOutbox(store.outbox.first?.id ?? "missing")
        #expect(rebuilt.outbox.isEmpty)
        #expect(api.promptCalls.count == 5)
    }

    @Test("旧 Kimi outbox 缺快照时迁移为 POST 不确定且不自动发送")
    func legacyKimiOutboxMigration() async throws {
        let cache = tempCache("legacy-kimi")
        var ref = RemoteFileReference(name: "a.txt", mime: "text/plain", path: "/tmp/a.txt")
        ref.fileID = "f_old"
        let legacy = RemoteOutboxItem(
            id: "msg_old", sessionID: "s1", text: "旧消息",
            delivery: .queue, files: [ref], directory: "/repo"
        )
        cache.saveOutbox([legacy])
        let api = FakeRemoteAPI()
        let store = await makeStore(server: kimiServer, api: api, cache: cache)
        #expect(store.outbox.first?.submissionMode == .post)
        #expect(store.outbox.first?.state == .uncertain)
        #expect(api.promptCalls.isEmpty)
    }

    @Test("blocked 与 failed 回执清 outbox、标失败且不自动重试")
    func terminalReceiptClearsOutbox() async {
        for status in [RemotePromptStatus.blocked, .failed] {
            let api = FakeRemoteAPI()
            api.promptHandler = { _, _, _, _, _, _, messageID in
                RemotePromptReceipt(promptID: messageID, userMessageID: nil, status: status)
            }
            let store = await makeStore(api: api, cache: tempCache("terminal"))
            await store.send("执行状态")
            #expect(store.outbox.isEmpty)
            if case .failed = store.messages.last?.status {} else { Issue.record("气泡未标失败") }
            await store.flushOutbox()
            #expect(api.promptCalls.count == 1)
        }
    }

    @Test("对账期间取消后不得继续发送")
    func cancelDuringReconcileStopsSend() async {
        let cache = tempCache("cancel-reconcile")
        var old = RemoteOutboxItem(
            id: "cancel-me", sessionID: "s1", text: "不要发", delivery: nil,
            state: .uncertain
        )
        old.attemptedSubmission = true
        cache.saveOutbox([old])
        let api = FakeRemoteAPI()
        var continuation: CheckedContinuation<RemoteMessage?, Never>?
        var entered = false
        api.messageHandler = { _, _, _ in
            entered = true
            return await withCheckedContinuation { continuation = $0 }
        }
        let store = await makeStore(api: api, cache: cache)
        let retry = Task { await store.retryOutbox("cancel-me") }
        for _ in 0..<100 where !entered { try? await Task.sleep(for: .milliseconds(2)) }
        store.cancelOutbox("cancel-me")
        continuation?.resume(returning: nil)
        await retry.value
        #expect(api.promptCalls.isEmpty)
        #expect(store.outbox.isEmpty)
    }

    @Test("PUT 降级后的 POST 失败不会把 submissionMode 覆盖回 PUT")
    func postFallbackSurvivesFailure() async {
        let api = FakeRemoteAPI()
        var postAttempts = 0
        api.promptRequestHandler = { request in
            if request.submissionMode != .post {
                throw RemoteError("no put", statusCode: 405, endpointUnavailable: true)
            }
            postAttempts += 1
            if postAttempts == 1 { throw RemoteError("post timeout") }
            return RemotePromptReceipt(promptID: request.messageID, userMessageID: nil, status: .running)
        }
        let store = await makeStore(server: kimiServer, api: api, cache: tempCache("route-persist"))
        await store.send("路由")
        #expect(store.outbox.first?.submissionMode == .post)
        try? await Task.sleep(for: .milliseconds(30))
        await store.flushOutbox()
        #expect(store.outbox.isEmpty)
        #expect(postAttempts == 2)
    }

    @Test("Kimi active 对账命中后清 outbox 且不重复发送")
    func kimiActiveReconcilesWithoutResend() async {
        let cache = tempCache("active-reconcile")
        var item = RemoteOutboxItem(
            id: "active", sessionID: "s1", text: "已执行", delivery: .steer,
            submissionMode: .put, contentData: Data("[]".utf8)
        )
        item.attemptedSubmission = true
        item.autoAttemptCount = 5
        cache.saveOutbox([item])
        let api = FakeRemoteAPI()
        let store = await makeStore(server: kimiServer, api: api, cache: cache)
        api.inboxHandler = { _, _ in [RemoteInboxItem(
            id: "active", sessionID: "s1", text: "已执行",
            delivery: .steer, isCompaction: false
        )] }

        await store.retryOutbox("active")

        #expect(store.outbox.isEmpty)
        #expect(api.promptCalls.isEmpty)
    }

    @Test("其他会话 outbox 重试 queued 不污染当前 inbox，只写对应缓存")
    func outboxInboxIsSessionScoped() async {
        let cache = tempCache("inbox-scope")
        cache.saveOutbox([RemoteOutboxItem(
            id: "other-queued", sessionID: "s2", text: "B会话", delivery: .queue
        )])
        let api = FakeRemoteAPI()
        api.promptHandler = { _, _, _, _, _, _, id in
            RemotePromptReceipt(promptID: id, userMessageID: nil, status: .queued)
        }
        let store = await makeStore(api: api, cache: cache)
        await store.flushOutbox()
        #expect(store.inbox.isEmpty)
        #expect(cache.loadInbox(sessionID: "s2")?.map(\.id) == ["other-queued"])
    }

    @Test("缓存重载后用持久化 outbox 恢复失败状态与图片")
    func cacheReloadRebuildsOutboxBubble() async {
        let api = FakeRemoteAPI()
        api.promptHandler = { _, _, _, _, _, _, _ in throw RemoteError("断线") }
        let cache = tempCache("restore-bubble")
        let image = RemoteImage(id: "i", data: Data([1]), mime: "image/jpeg")
        let first = await makeStore(api: api, cache: cache)
        await first.send("", images: [image])

        let rebuilt = await makeStore(api: api, cache: cache)
        let bubble = rebuilt.messages.first { $0.id == rebuilt.outbox.first?.id }
        #expect(bubble?.images.count == 1)
        if case .failed = bubble?.status {} else { Issue.record("重启后 outbox 气泡被显示为成功") }
    }

    @Test("Kimi PUT 首请求 405 切 POST，业务 404 与后续超时不再换路由")
    func kimiWireFallbackIsOneTime() async throws {
        let auth = KimiAuthStore(
            http: TestKimiAuthHTTP(),
            credentials: TestKimiCredentialStore(testKimiCredential()),
            deviceID: "test-device"
        )
        let client = KimiClient(server: kimiServer, auth: auth, session: MockRemoteServer.session())
        await client.setMeta(testKimiMeta(version: "2.10.1"))
        MockRemoteServer.respond { request in
            if request.httpMethod == "PUT" {
                return (405, Data("Method Not Allowed".utf8))
            }
            return (200, Data(#"{"code":0,"msg":"ok","data":{"prompt_id":"msg_x","status":"queued"}}"#.utf8))
        }
        let receipt = try await client.prompt(
            server: kimiServer, sessionID: "s1", text: "排队",
            images: [], files: [], delivery: .queue, messageID: "msg_x"
        )
        #expect(receipt.status == .queued)
        #expect(MockRemoteServer.requests.count == 2)
        #expect(MockRemoteServer.requests.first?.httpMethod == "PUT")
        #expect(MockRemoteServer.requests.last?.httpMethod == "POST")
        let body = try #require(MockRemoteServer.body(of: MockRemoteServer.requests.last))
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(json["prompt_id"] as? String == "msg_x")
        #expect(json["delivery"] == nil)
    }
}
