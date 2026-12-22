import Foundation
import Testing

@testable import Feral

@Suite("远程请求卡与停止", .serialized)
@MainActor
struct RemoteRequestAndStopTests {
    private var server: RemoteServer {
        RemoteServer(name: "Mac", url: "http://127.0.0.1:4096", token: "t")
    }

    private func makeStore(
        _ api: FakeRemoteAPI,
        stopTimeout: TimeInterval = 20
    ) async -> RemoteMonitorStore {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("feral-req-stop-\(UUID().uuidString)")
        api.infoHandler = { _, _ in RemoteServerInfo(version: "1", pid: 1, urls: nil) }
        api.sessionsHandler = { _ in [self.session("s1"), self.session("s2")] }
        api.sessionHandler = { _, id in self.session(id) }
        api.eventsHandler = { _ in AsyncThrowingStream { _ in } }
        let store = RemoteMonitorStore(
            server: server,
            api: api,
            cache: RemoteCache(root: root),
            persistServer: { _ in },
            sleep: { _ in },
            stopTimeout: stopTimeout
        )
        await store.connect()
        await store.select("s1")
        return store
    }

    private func session(_ id: String) -> RemoteSession {
        RemoteSession(
            id: id, projectID: "p", title: id, directory: "/repo",
            updatedAt: .init(), idleMilliseconds: nil, viewedMilliseconds: nil,
            model: nil, parentID: nil
        )
    }

    private func permission(_ id: String = "p1") -> RemotePermissionRequest {
        RemotePermissionRequest(id: id, sessionID: "s1", action: "bash", resources: [], save: nil)
    }

    @Test("Kimi 40902 与 data null 在权限、表单、取消中先移除再刷新且不复活")
    func expiredInteractionsStayRemoved() async {
        for kind in 0..<3 {
            let api = FakeRemoteAPI()
            var failRefresh = false
            api.pendingHandler = { _, _, _ in
                if failRefresh { throw RemoteError("offline") }
                return RemotePendingRequests(
                    permissions: [self.permission()],
                    forms: [RemoteFormRequest(id: "f1", sessionID: "s1", title: "q", fields: [], metadata: nil)]
                )
            }
            api.replyPermissionHandler = { _, _, _, _, _ in
                failRefresh = true
                throw RemoteError("ended", statusCode: 200, code: 40902)
            }
            api.replyFormHandler = { _, _, _, _ in
                failRefresh = true
                throw RemoteError("expired", statusCode: 200, code: 41002)
            }
            api.cancelFormHandler = { _, _, _ in
                failRefresh = true
                throw RemoteError("gone", statusCode: 404, code: 40404)
            }
            let store = await makeStore(api)
            switch kind {
            case 0:
                await store.replyPermission(permission(), decision: .reject, message: "换只读方式")
                #expect(store.pendingPermissions.isEmpty)
            case 1:
                await store.replyForm(store.pendingForms[0], answer: [:])
                #expect(store.pendingForms.isEmpty)
            default:
                await store.cancelForm(store.pendingForms[0])
                #expect(store.pendingForms.isEmpty)
            }
            #expect(store.sendError == "已在别处处理或已过期。")
        }
    }

    @Test("权限反馈经 message 透传，Kimi 空白 feedback 不编码")
    func feedbackEncoding() async throws {
        let ocClient = RemoteClient(session: MockRemoteServer.session())
        MockRemoteServer.json(#"{"data":{}}"#)
        try await ocClient.replyPermission(
            server: server, sessionID: "s1", requestID: "p1",
            decision: .reject, message: "只读排查"
        )
        let ocBody = try #require(MockRemoteServer.body(of: MockRemoteServer.lastRequest))
        let ocJSON = try #require(JSONSerialization.jsonObject(with: ocBody) as? [String: Any])
        #expect(ocJSON["message"] as? String == "只读排查")

        let auth = KimiAuthStore(
            http: TestKimiAuthHTTP(),
            credentials: TestKimiCredentialStore(testKimiCredential()),
            deviceID: "test-device"
        )
        let kimi = KimiClient(server: testKimiServer(), auth: auth, session: MockRemoteServer.session())
        MockRemoteServer.json(#"{"code":0,"data":{}}"#)
        try await kimi.replyPermission(
            server: testKimiServer(), sessionID: "s1", requestID: "i1",
            decision: .reject, message: "   "
        )
        let body = try #require(MockRemoteServer.body(of: MockRemoteServer.lastRequest))
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(json["feedback"] == nil)
    }

    @Test("HTTP 在飞期间不因 20 秒策略提前开放重试，终态只清一次")
    func stopStateMachine() async throws {
        let api = FakeRemoteAPI()
        var continuation: CheckedContinuation<Void, Never>?
        api.interruptHandler = { _, _ in
            await withCheckedContinuation { continuation = $0 }
        }
        let store = await makeStore(api, stopTimeout: 0.03)
        let first = Task { await store.stop() }
        while api.interruptCalls.isEmpty { await Task.yield() }
        await store.stop()

        #expect(api.interruptCalls.count == 1)
        try await Task.sleep(for: .milliseconds(50))
        #expect(store.stoppingSessionIDs.contains("s1"))
        continuation?.resume()
        await first.value
        #expect(store.stoppingSessionIDs.contains("s1"))

        store.handle(.executionStarted(sessionID: "s1"))
        #expect(store.stoppingSessionIDs.contains("s1"))
        store.handle(.executionEnded(sessionID: "s1"))
        #expect(!store.stoppingSessionIDs.contains("s1"))
    }

    @Test("受理后超时只清当前 attempt，切走会话不写全局 toast")
    func stopTimeoutIsSessionScoped() async throws {
        let api = FakeRemoteAPI()
        let store = await makeStore(api, stopTimeout: 0.04)
        await store.stop()
        #expect(store.stoppingSessionIDs.contains("s1"))
        await store.select("s2")
        try await Task.sleep(for: .milliseconds(80))
        #expect(!store.stoppingSessionIDs.contains("s1"))
        #expect(store.sendError == nil)
    }

    @Test("折叠状态保留 answers、otherKeys 与 Deny 草稿且不触发回复")
    func foldingRetainsDraftsWithoutSideEffects() {
        var state = RemoteRequestCollectionState()
        state.answers["f1"] = ["q": .selection([], "自定义")]
        state.otherKeys["f1"] = ["q"]
        state.feedback["p1"] = "替代方案"
        state.toggle("f1")
        state.toggle("p1")
        #expect(state.collapsed == ["f1", "p1"])
        #expect(state.answers["f1"]?["q"] == .selection([], "自定义"))
        #expect(state.otherKeys["f1"] == ["q"])
        #expect(state.feedback["p1"] == "替代方案")
        state.prune(validIDs: ["p1"])
        #expect(state.answers["f1"] == nil)
        #expect(state.feedback["p1"] == "替代方案")
    }

    @Test("isStopping 即使空闲也显示停止")
    func stoppingShowsStopWhenNotSending() {
        let controls = ComposerTrailingControls.resolve(
            isSending: false, isStopping: true, canSend: false, hasDeliveryChoice: false
        )
        #expect(controls.showsStop)
        #expect(!controls.showsSend)
    }
}
