import Foundation
import KimiKit
import Testing

@testable import Feral

// MARK: - K15 shared helpers (preferences / session / feedback)

private func k15BDefaults() -> UserDefaults {
    UserDefaults(suiteName: "feral.k15b.\(UUID().uuidString)")!
}

private func k15BAuth() -> KimiAuthStore {
    KimiAuthStore(
        http: TestKimiAuthHTTP(),
        credentials: TestKimiCredentialStore(testKimiCredential()),
        deviceID: "test-device",
        userDefaults: k15BDefaults()
    )
}

private func k15BClient(
    server: RemoteServer = testKimiServer(),
    transport: (any KimiTransport)? = nil,
    defaults: UserDefaults? = nil
) -> KimiBridgeClient {
    KimiBridgeClient(
        server: server,
        auth: k15BAuth(),
        session: MockRemoteServer.session(),
        transport: transport ?? FakeKimiTransport(),
        defaults: defaults ?? k15BDefaults()
    )
}

private func k15BMeta(
    version: String = "2.11.0",
    product: String = "kimi-code-cli",
    feedback: Bool = true
) -> Data {
    Data(#"""
    {"code":0,"data":{"product":"\#(product)","server_version":"\#(version)","kimi_agent_protocol_version":"1.0.0","capabilities":{"feedback":\#(feedback),"mcp":true,"fs_query":true}}}
    """#.utf8)
}

private func k15BSessionsPayload(_ items: String) -> Data {
    Data(#"{"code":0,"data":{"items":[\#(items)]}}"#.utf8)
}

private func k15BBody(_ request: URLRequest?) -> [String: Any]? {
    guard let data = MockRemoteServer.body(of: request) else { return nil }
    return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
}

private func k15BQuery(_ request: URLRequest?, _ name: String) -> String? {
    guard let url = request?.url else { return nil }
    return URLComponents(url: url, resolvingAgainstBaseURL: false)?
        .queryItems?.first(where: { $0.name == name })?.value
}

private final class K15BCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var valueStorage = 0
    func increment() -> Int {
        lock.lock(); defer { lock.unlock() }
        valueStorage += 1
        return valueStorage
    }
    var value: Int {
        lock.lock(); defer { lock.unlock() }
        return valueStorage
    }
}

@MainActor
private func k15BMockKimiServer(
    version: String = "2.11.0",
    product: String = "kimi-code-cli",
    sessionsJSON: String = #"{"id":"s1","title":"A","cwd":"/repo","updated_at":"2026-12-24T00:00:00Z"},{"id":"s2","title":"B","cwd":"/repo","updated_at":"2026-12-23T00:00:00Z"}"#,
    metaFeedback: Bool = true,
    extra: @escaping @Sendable (URLRequest) -> (Int, Data)? = { _ in nil }
) {
    MockRemoteServer.respond { request in
        if let handled = extra(request) { return handled }
        let path = request.url?.path ?? ""
        if path.hasSuffix("/api/v1/meta") {
            return (200, k15BMeta(version: version, product: product, feedback: metaFeedback))
        }
        if path.hasSuffix("/api/v1/workspaces") {
            return (200, Data(#"{"code":0,"data":{"items":[]}}"#.utf8))
        }
        if path.hasSuffix("/api/v1/models") {
            return (200, Data(#"{"code":0,"data":{"items":[]}}"#.utf8))
        }
        if path.hasSuffix("/api/v1/sessions") {
            return (200, k15BSessionsPayload(sessionsJSON))
        }
        if path.hasSuffix("/api/v1/sessions/s1") || path.hasSuffix("/api/v1/sessions/s2") {
            let id = path.hasSuffix("/s2") ? "s2" : "s1"
            return (200, k15BSessionsPayload(#"{"id":"\#(id)","title":"\#(id)","cwd":"/repo","updated_at":"2026-12-24T00:00:00Z"}"#))
        }
        if path.hasSuffix("/prompts") || path.hasSuffix("/interactions") {
            return (200, Data(#"{"code":0,"data":{"active":null,"queued":[],"items":[]}}"#.utf8))
        }
        if path.contains("/turns") {
            return (200, Data(#"{"code":0,"data":{"turns":[],"has_more":false}}"#.utf8))
        }
        return (200, Data(#"{"code":0,"data":{}}"#.utf8))
    }
}

// MARK: - Item 5 ui-preferences

@Suite("K15 跨端置顶同步与 revision 合并", .serialized)
@MainActor
struct RemoteKimiPreferencesK15Tests {
    @Test("pinned 提取、并集与原子 op 构造，回显/旧 revision 判断")
    func purePreferenceHelpers() {
        let values: [String: JSONValue] = [
            "sidebar.pinned_sessions": .array([.string("s1"), .string("s2"), .number(3)]),
        ]
        #expect(KimiUIPreferencesSupport.pinnedSessionIDs(from: values) == ["s1", "s2"])
        #expect(KimiUIPreferencesSupport.pinnedSessionIDs(from: [:]) == nil)
        #expect(KimiUIPreferencesSupport.mergedPinned(local: ["a"], remote: ["b"]) == ["a", "b"])

        let ops = KimiUIPreferencesSupport.patchOps(local: ["a", "b"], remote: ["b"])
        #expect(ops.count == 1)
        #expect(ops.first?["op"] as? String == "add")
        #expect(ops.first?["key"] as? String == "sidebar.pinned_sessions")
        #expect(ops.first?["value"] as? String == "a")

        let remove = KimiUIPreferencesSupport.toggleOp(sessionID: "s1", pinned: false)
        #expect(remove["op"] as? String == "remove")
        #expect(remove["key"] as? String == "sidebar.pinned_sessions")
        #expect(remove["value"] as? String == "s1")

        #expect(!KimiUIPreferencesSupport.shouldApply(
            revision: 5, current: 5, clientID: "other", ownClientID: "me"
        ))
        #expect(!KimiUIPreferencesSupport.shouldApply(
            revision: 4, current: 5, clientID: "other", ownClientID: "me"
        ))
        #expect(!KimiUIPreferencesSupport.shouldApply(
            revision: 6, current: 5, clientID: "me", ownClientID: "me"
        ))
        #expect(KimiUIPreferencesSupport.shouldApply(
            revision: 6, current: 5, clientID: "other", ownClientID: "me"
        ))
    }

    @Test("连接后 GET 合并远端并集并 PATCH 本地差异；togglePin 发裸 ID add/remove")
    func connectSyncsAndTogglePatch() async throws {
        let defaults = k15BDefaults()
        let server = testKimiServer()
        defaults.set(["s1"], forKey: "feral.remote.pins.\(server.id)")
        let clientID = KimiDeviceIdentity.current(in: defaults)
        var patchBodies: [[String: Any]] = []
        var getCount = 0
        k15BMockKimiServer { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/api/v1/ui-preferences"), request.httpMethod == "GET" {
                getCount += 1
                return (200, Data(#"""
                {"code":0,"data":{"revision":3,"values":{"sidebar.pinned_sessions":["remote-1"]}}}
                """#.utf8))
            }
            if path.hasSuffix("/api/v1/ui-preferences"), request.httpMethod == "PATCH" {
                if let body = k15BBody(request) { patchBodies.append(body) }
                return (200, Data(#"{"code":0,"data":{"revision":4}}"#.utf8))
            }
            return nil
        }
        let api = k15BClient(server: server, defaults: defaults)
        let store = RemoteMonitorStore(
            server: server, api: api,
            cache: RemoteCache(root: FileManager.default.temporaryDirectory
                .appendingPathComponent("feral-k15-pref-\(UUID().uuidString)")),
            defaults: defaults, persistServer: { _ in }, sleep: { _ in }
        )
        await store.connect()
        if getCount == 0 {
            _ = await eventuallySync { getCount >= 1 }
        }
        #expect(getCount >= 1)
        let synced = await eventuallySync {
            store.pinnedSessionIDs == ["s1", "remote-1"] && !patchBodies.isEmpty
        }
        #expect(synced)
        #expect(store.isPinned("s1"))
        #expect(store.isPinned("remote-1"))
        #expect(patchBodies.first?["client_id"] as? String == clientID)
        let ops = try #require(patchBodies.first?["ops"] as? [[String: Any]])
        #expect(ops.contains {
            ($0["op"] as? String) == "add"
                && ($0["key"] as? String) == "sidebar.pinned_sessions"
                && ($0["value"] as? String) == "s1"
        })

        let before = patchBodies.count
        store.togglePin("remote-1")
        #expect(!store.isPinned("remote-1"))
        let sentRemove = await eventuallySync { patchBodies.count > before }
        #expect(sentRemove)
        let removeOps = try #require(patchBodies.last?["ops"] as? [[String: Any]])
        #expect(removeOps.contains {
            ($0["op"] as? String) == "remove"
                && ($0["key"] as? String) == "sidebar.pinned_sessions"
                && ($0["value"] as? String) == "remote-1"
        })
    }

    @Test("PATCH 失败记负缓存不改本地 pin 不打扰用户")
    func patchFailureNegativeCache() async throws {
        let defaults = k15BDefaults()
        let server = testKimiServer()
        let patchCalls = K15BCounter()
        k15BMockKimiServer { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/api/v1/ui-preferences"), request.httpMethod == "GET" {
                return (200, Data(#"{"code":0,"data":{"revision":1,"values":{}}}"#.utf8))
            }
            if path.hasSuffix("/api/v1/ui-preferences"), request.httpMethod == "PATCH" {
                _ = patchCalls.increment()
                return (405, Data(#"{"code":40501,"msg":"method not allowed"}"#.utf8))
            }
            return nil
        }
        let api = k15BClient(server: server, defaults: defaults)
        let store = RemoteMonitorStore(
            server: server, api: api,
            cache: RemoteCache(root: FileManager.default.temporaryDirectory
                .appendingPathComponent("feral-k15-pref-fail-\(UUID().uuidString)")),
            defaults: defaults, persistServer: { _ in }, sleep: { _ in }
        )
        await store.connect()
        try? await Task.sleep(for: .milliseconds(80))

        store.togglePin("s1")
        #expect(store.isPinned("s1"))
        let firstFailed = await eventuallySync { patchCalls.value >= 1 }
        #expect(firstFailed)
        try? await Task.sleep(for: .milliseconds(60))
        let afterFirst = patchCalls.value
        store.togglePin("s2")
        #expect(store.isPinned("s2"))
        try? await Task.sleep(for: .milliseconds(90))
        #expect(patchCalls.value == afterFirst)
        #expect(store.sendError == nil)
        #expect(store.sessionActionError == nil)
    }

    @Test("WS 回显自己的 client_id 忽略、旧 revision 忽略，新帧更新 pinned 并重排")
    func wsPreferencesApplyAndIgnoreEcho() async throws {
        let defaults = k15BDefaults()
        let own = "own-client"
        defaults.set(own, forKey: KimiDeviceIdentity.defaultsKey)
        let server = testKimiServer()
        let api = FakeRemoteAPI()
        api.infoHandler = { _, _ in
            RemoteServerInfo(
                version: "2.11.0", pid: nil, urls: nil,
                product: "kimi-code-cli", kapVersion: "1.0.0"
            )
        }
        api.sessionsHandler = { _ in
            [
                RemoteSession(
                    id: "s1", projectID: "p", title: "A", directory: "/repo",
                    updatedAt: Date(timeIntervalSince1970: 100), idleMilliseconds: nil,
                    viewedMilliseconds: nil, model: nil, parentID: nil
                ),
                RemoteSession(
                    id: "s2", projectID: "p", title: "B", directory: "/repo",
                    updatedAt: Date(timeIntervalSince1970: 200), idleMilliseconds: nil,
                    viewedMilliseconds: nil, model: nil, parentID: nil
                ),
            ]
        }
        api.eventsHandler = { _ in AsyncThrowingStream { _ in } }
        let store = RemoteMonitorStore(
            server: server, api: api,
            cache: RemoteCache(root: FileManager.default.temporaryDirectory
                .appendingPathComponent("feral-k15-wspref-\(UUID().uuidString)")),
            defaults: defaults, persistServer: { _ in }, sleep: { _ in }
        )
        await store.connect()
        #expect(store.sessions.map(\.id) == ["s2", "s1"])

        store.handle(.uiPreferencesUpdated(revision: 5, pinnedSessionIDs: ["s1"], clientID: "other"))
        #expect(store.pinnedSessionIDs == ["s1"])
        #expect(store.sessions.map(\.id) == ["s1", "s2"])

        store.handle(.uiPreferencesUpdated(revision: 4, pinnedSessionIDs: ["s2"], clientID: "other"))
        #expect(store.pinnedSessionIDs == ["s1"])

        store.handle(.uiPreferencesUpdated(revision: 6, pinnedSessionIDs: ["s2"], clientID: own))
        #expect(store.pinnedSessionIDs == ["s1"])

        store.handle(.uiPreferencesUpdated(revision: 7, pinnedSessionIDs: ["s2"], clientID: "other"))
        #expect(store.pinnedSessionIDs == ["s2"])
        #expect(store.sessions.map(\.id) == ["s2", "s1"])
    }

    @Test("WS ui_preferences 帧由桥接转为 RemoteEvent.uiPreferencesUpdated")
    func bridgeEmitsUIPreferencesEvent() async {
        let harness = BridgeLiveHarness()
        defer { _Concurrency.Task { await harness.stop() } }
        #expect(await harness.start(focus: "s1"))
        harness.push(#"""
        {"type":"ui_preferences","revision":9,"changed":{"sidebar.pinned_sessions":["a","b"]},"client_id":"cid-1"}
        """#)
        let found = await harness.waitFor {
            harness.recorder.events.contains(
                .uiPreferencesUpdated(revision: 9, pinnedSessionIDs: ["a", "b"], clientID: "cid-1")
            )
        }
        #expect(found)
    }
}

// MARK: - Item 5 Local unread

@Suite("K15 Kimi 本地未读", .serialized)
@MainActor
struct RemoteKimiLocalUnreadK15Tests {
    @Test("未打开有新消息时未读，markViewed 后已读，手动标未读强制未读且按 server 隔离")
    func localUnreadLifecycle() async throws {
        let defaults = k15BDefaults()
        let server = testKimiServer(deviceID: "dev-1")
        let deviceA = RemoteServer(
            id: "kimi-dev-1", name: "A", url: KimiRelay.origin, token: "",
            provider: .kimiCode, deviceID: "dev-1"
        )
        let deviceB = RemoteServer(
            id: "kimi-dev-2", name: "B", url: KimiRelay.origin, token: "",
            provider: .kimiCode, deviceID: "dev-2"
        )
        let updated = "2026-12-24T00:00:00Z"
        k15BMockKimiServer(sessionsJSON: #"{"id":"s1","title":"New","cwd":"/repo","updated_at":"\#(updated)"}"#)
        let serverAuth = KimiAuthStore(
            http: TestKimiAuthHTTP(),
            credentials: TestKimiCredentialStore(testKimiCredential()),
            deviceID: "test-device",
            userDefaults: defaults
        )
        let client = KimiBridgeClient(
            server: deviceA, auth: serverAuth,
            session: MockRemoteServer.session(), transport: FakeKimiTransport(),
            defaults: defaults
        )
        let first = try await client.sessions(server: deviceA)
        let session = try #require(first.first)
        let idle = try #require(session.idleMilliseconds)
        #expect(idle > (session.viewedMilliseconds ?? 0))
        #expect(session.isUnread)

        try await client.markViewed(server: deviceA, sessionID: "s1", idle: idle)
        let second = try await client.sessions(server: deviceA)
        let viewed = try #require(second.first)
        #expect((viewed.viewedMilliseconds ?? 0) >= idle)
        #expect(!viewed.isUnread)

        await client.markSessionUnread(server: deviceA, sessionID: "s1")
        let third = try await client.sessions(server: deviceA)
        #expect(third.first?.viewedMilliseconds == 0)
        #expect(third.first?.isUnread == true)

        // 另一台 server 的已读状态互相隔离
        let otherClient = KimiBridgeClient(
            server: deviceB, auth: serverAuth,
            session: MockRemoteServer.session(), transport: FakeKimiTransport(),
            defaults: defaults
        )
        let otherSessions = try await otherClient.sessions(server: deviceB)
        #expect(otherSessions.first?.viewedMilliseconds ?? 0 == 0)
        #expect(otherSessions.first?.isUnread == true)
        #expect(server.id != deviceB.id)
    }
}

// MARK: - Item 5 Import & batch

@Suite("K15 导入隐藏会话与批量归档", .serialized)
@MainActor
struct RemoteKimiImportAndBatchK15Tests {
    @Test("导入 target 按 product 自动推导，importable/import 请求正确")
    func importTargetsAndRequests() async throws {
        #expect(KimiImportTarget.target(product: "kimi-code-desktop") == "desktop")
        #expect(KimiImportTarget.target(product: "kimi-code-cli") == "cli")
        #expect(KimiImportTarget.target(product: nil) == "cli")

        let version = "2.10.2"
        let server = testKimiServer()
        var importBody: [String: Any]?
        var importableTarget: String?
        var sessionsFetches = 0
        k15BMockKimiServer(version: version, product: "kimi-code-desktop", sessionsJSON: "") { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/api/v1/sessions:importable") {
                importableTarget = k15BQuery(request, "target")
                return (200, Data(#"""
                {"code":0,"data":{"total":1,"groups":[{"key":"/repo","cwd":"/repo","workspace_id":"w1","total":1,"items":[{"id":"hidden-1","title":"终端会话","workspace_id":"w1","cwd":"/repo","client_kind":"cli"}]}]}}
                """#.utf8))
            }
            if path.hasSuffix("/api/v1/sessions:import") {
                importBody = k15BBody(request)
                return (200, Data(#"{"code":0,"data":{}}"#.utf8))
            }
            if path.hasSuffix("/api/v1/sessions"), request.httpMethod == "GET" {
                sessionsFetches += 1
            }
            return nil
        }
        let defaults = k15BDefaults()
        let api = k15BClient(server: server, defaults: defaults)
        let store = RemoteMonitorStore(
            server: server, api: api,
            cache: RemoteCache(root: FileManager.default.temporaryDirectory
                .appendingPathComponent("feral-k15-import-\(UUID().uuidString)")),
            defaults: defaults, persistServer: { _ in }, sleep: { _ in }
        )
        await store.connect()
        await store.loadImportableSessions()
        #expect(store.importableSessions.map(\.id) == ["hidden-1"])
        #expect(importableTarget == "desktop")
        #expect(store.importableSessions.first?.title == "终端会话")

        let before = sessionsFetches
        let imported = await store.importSessions(ids: ["hidden-1"])
        #expect(imported == 1)
        #expect(importBody?["target"] as? String == "desktop")
        #expect((importBody?["ids"] as? [String]) == ["hidden-1"])
        #expect(sessionsFetches > before)
        #expect(KimiImportTarget.importSummary(count: 1) == "已导入 1 个会话")
        #expect(KimiImportTarget.target(product: "kimi-code-cli") == "cli")
    }

    @Test("批量 archive/restore 单冒号 URL、body 与计数解析；toast 文案")
    func batchArchiveRestore() async throws {
        let server = testKimiServer()
        var seen: [(path: String, body: [String: Any]?)] = []
        MockRemoteServer.respond { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix(":archive") || path.hasSuffix(":restore") {
                seen.append((path, k15BBody(request)))
                return (200, Data(#"{"code":0,"data":{"results":[{"id":"s1","ok":true},{"id":"s2","ok":true},{"id":"s3","ok":false}],"succeeded":2,"failed":1}}"#.utf8))
            }
            return (500, Data())
        }
        let client = k15BClient(server: server)
        await client.setMeta(testKimiMeta(version: "2.11.0"))
        let archived = try await client.setArchivedBatch(
            server: server, ids: ["s1", "s2", "s3"], archived: true
        )
        #expect(archived.succeeded == 2)
        #expect(archived.failed == 1)
        #expect(seen.first?.path.hasSuffix("/api/v1/sessions:archive") == true)
        #expect((seen.first?.body?["ids"] as? [String]) == ["s1", "s2", "s3"])

        let restored = try await client.setArchivedBatch(
            server: server, ids: ["s1", "s2", "s3"], archived: false
        )
        #expect(restored.succeeded == 2)
        #expect(seen.last?.path.hasSuffix("/api/v1/sessions:restore") == true)
        #expect((seen.last?.body?["ids"] as? [String]) == ["s1", "s2", "s3"])

        #expect(KimiImportTarget.batchMessage(archived: true, succeeded: 2, failed: 0) == "已归档 2 个")
        #expect(KimiImportTarget.batchMessage(archived: true, succeeded: 2, failed: 1) == "成功 2 个，失败 1 个")
        #expect(KimiImportTarget.batchMessage(archived: false, succeeded: 3, failed: 0) == "已恢复 3 个")
        #expect(KimiImportTarget.batchMessage(archived: false, succeeded: 3, failed: 2) == "成功 3 个，失败 2 个")
    }
}

// MARK: - Item 7.4 Feedback

@Suite("K15 赞踩反馈编码", .serialized)
@MainActor
struct RemoteKimiFeedbackK15Tests {
    @Test("默认 6 个原因、详情编码与可用门控")
    func feedbackPolicy() {
        #expect(KimiFeedbackSupport.defaultReasons.count == 6)
        #expect(KimiFeedbackSupport.defaultReasons.map(\.id) == [
            "incorrect", "missed_instructions", "off_topic",
            "lost_context", "slow", "other",
        ])
        #expect(KimiFeedbackSupport.defaultReasons.first?.label == "结果不正确或不完整")
        #expect(KimiFeedbackSupport.details(reasons: [], content: "   ") == nil)
        let details = KimiFeedbackSupport.details(
            reasons: ["incorrect", "", "slow"], content: "  太长说明  "
        )
        #expect(details?.reasons == ["incorrect", "slow"])
        #expect(details?.content == "太长说明")
        let long = String(repeating: "字", count: 2500)
        #expect(KimiFeedbackSupport.details(reasons: [], content: long)?.content.count == 2000)

        let gates = KimiGates(
            capabilities: KimiCapabilities(feedback: true), serverVersion: "2.11.0"
        )
        let noFlag = KimiGates(
            capabilities: KimiCapabilities(feedback: false), serverVersion: "2.11.0"
        )
        let auth = KimiAuthServerStatus(
            modelsReady: true, providersCount: 1,
            managedProviderName: "kimi-code", managedProviderStatus: "authenticated"
        )
        let expired = KimiAuthServerStatus(
            modelsReady: true, providersCount: 1,
            managedProviderName: "kimi-code", managedProviderStatus: "expired"
        )
        #expect(KimiFeedbackSupport.isAvailable(gates: gates, authStatus: auth))
        #expect(!KimiFeedbackSupport.isAvailable(gates: noFlag, authStatus: auth))
        #expect(!KimiFeedbackSupport.isAvailable(gates: gates, authStatus: expired))
        #expect(!KimiFeedbackSupport.isAvailable(gates: gates, authStatus: nil))
    }

    @Test("feedback POST/PATCH body 精确（turn/cancel/details，空白 content 省略）")
    func feedbackHTTPEncoding() async throws {
        let server = testKimiServer()
        var requests: [(method: String, path: String, body: [String: Any]?)] = []
        MockRemoteServer.respond { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/api/v1/feedback") {
                requests.append((request.httpMethod ?? "", path, k15BBody(request)))
                return (200, Data(#"{"code":0,"data":{"feedback_id":42}}"#.utf8))
            }
            if path.contains("/api/v1/feedback/") {
                requests.append((request.httpMethod ?? "", path, k15BBody(request)))
                return (200, Data(#"{"code":0,"data":{}}"#.utf8))
            }
            return (500, Data())
        }
        let client = k15BClient(server: server)
        await client.setMeta(testKimiMeta(version: "2.11.0"))
        let id = try await client.feedbackUpDown(
            server: server, sessionID: "s1", turnID: "t1", rating: "up", replyID: "a1"
        )
        #expect(id == 42)
        let create = try #require(requests.first)
        #expect(create.method == "POST")
        #expect(create.path.hasSuffix("/api/v1/feedback"))
        #expect(create.body?["kind"] as? String == "turn")
        #expect(create.body?["session_id"] as? String == "s1")
        #expect(create.body?["turn_id"] as? String == "t1")
        #expect(create.body?["rating"] as? String == "up")
        #expect(create.body?["client"] as? String == "web")
        #expect(create.body?["reply_id"] as? String == "a1")

        try await client.feedbackCancel(server: server, feedbackID: 42)
        let cancel = try #require(requests.last)
        #expect(cancel.method == "PATCH")
        #expect(cancel.path.hasSuffix("/api/v1/feedback/42"))
        #expect(cancel.body?["kind"] as? String == "cancel")

        try await client.feedbackDetails(
            server: server, feedbackID: 42, reasons: ["incorrect"], content: "  说明  "
        )
        let detail = try #require(requests.last)
        #expect(detail.method == "PATCH")
        #expect(detail.path.hasSuffix("/api/v1/feedback/42"))
        #expect(detail.body?["kind"] as? String == "details")
        #expect((detail.body?["reasons"] as? [String]) == ["incorrect"])
        #expect(detail.body?["content"] as? String == "说明")

        try await client.feedbackDetails(
            server: server, feedbackID: 42, reasons: ["slow"], content: "   "
        )
        let detailEmpty = try #require(requests.last)
        #expect(detailEmpty.body?["kind"] as? String == "details")
        #expect(detailEmpty.body?["content"] == nil)
    }

    @Test("Store 赞/踩切换：再点取消，切换评分先取消旧评")
    func storeFeedbackToggle() async throws {
        let server = testKimiServer()
        var calls: [(method: String, path: String, body: [String: Any]?)] = []
        MockRemoteServer.respond { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/api/v1/feedback") {
                calls.append((request.httpMethod ?? "", path, k15BBody(request)))
                return (200, Data(#"{"code":0,"data":{"feedback_id":7}}"#.utf8))
            }
            if path.contains("/api/v1/feedback/") {
                calls.append((request.httpMethod ?? "", path, k15BBody(request)))
                return (200, Data(#"{"code":0,"data":{}}"#.utf8))
            }
            if path.hasSuffix("/api/v1/meta") { return (200, k15BMeta(version: "2.11.0")) }
            return (200, Data(#"{"code":0,"data":{}}"#.utf8))
        }
        let defaults = k15BDefaults()
        let api = k15BClient(server: server, defaults: defaults)
        let store = RemoteMonitorStore(
            server: server, api: api,
            cache: RemoteCache(root: FileManager.default.temporaryDirectory
                .appendingPathComponent("feral-k15-fb-\(UUID().uuidString)")),
            defaults: defaults, persistServer: { _ in }, sleep: { _ in }
        )
        await store.connect()
        let first = await store.toggleKimiFeedbackUp(sessionID: "s1", turnID: "t1", replyID: nil)
        #expect(first == .up(feedbackID: 7))
        #expect(store.kimiFeedbackState(sessionID: "s1", turnID: "t1") == .up(feedbackID: 7))
        let second = await store.toggleKimiFeedbackUp(sessionID: "s1", turnID: "t1", replyID: nil)
        #expect(second == .cancelled)
        #expect(store.kimiFeedbackState(sessionID: "s1", turnID: "t1") == nil)

        let down = await store.toggleKimiFeedbackDown(sessionID: "s1", turnID: "t1", replyID: nil)
        #expect(down == .down(feedbackID: 7))
        let switched = await store.toggleKimiFeedbackUp(sessionID: "s1", turnID: "t1", replyID: nil)
        #expect(switched == .up(feedbackID: 7))
        #expect(calls.contains { $0.method == "PATCH" && ($0.body?["kind"] as? String) == "cancel" })
    }
}

@Suite("K15 扫码深链与 MCP 配置开关", .serialized)
@MainActor
struct RemoteKimiDeepLinkAndMCPK15Tests {
    @Test("pendingSessionID 消费一次：连接后拉取并 select，40401 轻提示停留列表")
    func consumePendingDeepLinkOnce() async {
        let defaults = k15BDefaults()
        let pending = KimiPendingDeepLinkStore(defaults: defaults)
        let server = testKimiServer()
        let api = FakeRemoteAPI()
        api.infoHandler = { _, _ in
            RemoteServerInfo(
                version: "2.11.0", pid: nil, urls: nil,
                product: "kimi-code-cli", kapVersion: "1.0.0"
            )
        }
        api.sessionsHandler = { _ in [] }
        let target = RemoteSession(
            id: "s123", projectID: "w1", title: "目标", directory: "/repo",
            updatedAt: Date(), idleMilliseconds: nil, viewedMilliseconds: nil,
            model: nil, parentID: nil
        )
        api.sessionHandler = { _, id in
            if id == "s123" { return target }
            throw RemoteError("not found", statusCode: 404, code: 40401)
        }
        api.eventsHandler = { _ in AsyncThrowingStream { _ in } }
        api.messagesHandler = { _, _, _ in RemoteMessagesPage(messages: []) }
        api.inboxHandler = { _, _ in [] }
        api.pendingHandler = { _, _, _ in RemotePendingRequests() }
        let store = RemoteMonitorStore(
            server: server, api: api,
            cache: RemoteCache(root: FileManager.default.temporaryDirectory
                .appendingPathComponent("feral-k15-deeplink-\(UUID().uuidString)")),
            defaults: defaults, persistServer: { _ in }, sleep: { _ in },
            pendingDeepLinkStore: pending
        )
        await store.connect()
        pending.set(serverID: server.id, sessionID: "s123")
        let opened = await store.consumePendingDeepLinkIfNeeded()
        #expect(opened?.id == "s123")
        #expect(store.selectedSessionID == "s123")
        #expect(store.sessions.contains { $0.id == "s123" })
        #expect(await store.consumePendingDeepLinkIfNeeded() == nil)

        pending.set(serverID: server.id, sessionID: "missing")
        let missing = await store.consumePendingDeepLinkIfNeeded()
        #expect(missing == nil)
        #expect(store.selectedSessionID == "s123")
        #expect(store.commandNotice == "目标会话不存在或已删除")
        #expect(await store.consumePendingDeepLinkIfNeeded() == nil)
    }

    @Test("MCP 开关使用 scope target，40946 信任后重试成功，40945 只读提示")
    func mcpToggleAndTrustFlow() async throws {
        let defaults = k15BDefaults()
        let server = testKimiServer()
        var setBodies: [[String: Any]] = []
        var trustedWorkspace: String?
        var shouldUntrusted = true
        k15BMockKimiServer(version: "2.10.1") { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/api/v1/mcp/servers") {
                return (200, Data(#"{"code":0,"data":{"servers":[{"name":"exa","config":{"enabled":true}}]}}"#.utf8))
            }
            if path.hasSuffix("/api/v1/mcp/entries") {
                return (200, Data(#"""
                {"code":0,"data":{"servers":[{"name":"exa","source":"project","scope":"project","transport":"http","summary":"","enabled":true,"editable":true,"managed":false,"project_id":"w1"}]}}
                """#.utf8))
            }
            if path.hasSuffix("/api/v1/mcp/entries:set-enabled") {
                if let body = k15BBody(request) { setBodies.append(body) }
                if shouldUntrusted {
                    return (200, Data(#"{"code":40946,"msg":"project not trusted"}"#.utf8))
                }
                return (200, Data(#"{"code":0,"data":{}}"#.utf8))
            }
            if path.hasSuffix("/api/v1/workspaces/w1/trust") {
                trustedWorkspace = request.httpMethod
                shouldUntrusted = false
                return (200, Data(#"{"code":0,"data":{}}"#.utf8))
            }
            if path.hasSuffix("/api/v1/commands") {
                return (200, Data(#"{"code":0,"data":{"items":[]}}"#.utf8))
            }
            if path.hasSuffix("/api/v1/agents") {
                return (200, Data(#"{"code":0,"data":{"items":[]}}"#.utf8))
            }
            return nil
        }
        let api = k15BClient(server: server, defaults: defaults)
        let store = RemoteMonitorStore(
            server: server, api: api,
            cache: RemoteCache(root: FileManager.default.temporaryDirectory
                .appendingPathComponent("feral-k15-mcp-\(UUID().uuidString)")),
            defaults: defaults, persistServer: { _ in }, sleep: { _ in }
        )
        await store.connect()
        await store.loadControlCatalog()
        #expect(store.capabilities.mcpToggle)
        let entry = try #require(store.kimiMCPEntries.first)

        let needsTrust = await store.toggleKimiMCPEntry(entry, enabled: false)
        #expect(needsTrust == .needsTrust(workspaceID: "w1"))
        let firstBody = try #require(setBodies.last)
        let target = try #require(firstBody["target"] as? [String: Any])
        #expect(target["scope"] as? String == "project")
        #expect(target["project_id"] as? String == "w1")
        #expect(firstBody["name"] as? String == "exa")
        #expect(firstBody["enabled"] as? Bool == false)

        let trusted = await store.trustKimiProjectAndEnableMCP(entry, enabled: false)
        #expect(trusted == .updated)
        #expect(trustedWorkspace == "POST")
        #expect(store.kimiMCPEntries.first?.enabled == false)
        #expect(store.commandNotice == KimiMCPSupport.successNotice)
        #expect(KimiMCPSupport.errorMessage(
            for: KimiError(code: 40945, message: "read only", httpStatus: 400), entry: entry
        ) == KimiMCPSupport.readOnlyMessage)
    }
}
