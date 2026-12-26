import Foundation
import KimiKit
import Testing

@testable import Feral

// MARK: - Shared K9 test helpers

@MainActor
private func k9Session(
    _ id: String,
    title: String = "A",
    directory: String = "/repo",
    updatedAt: Date = Date(timeIntervalSince1970: 1),
    activity: String? = nil,
    parentID: String? = nil
) -> RemoteSession {
    RemoteSession(
        id: id, projectID: "p", title: title, directory: directory,
        updatedAt: updatedAt, idleMilliseconds: nil, viewedMilliseconds: nil,
        model: nil, parentID: parentID, activity: activity
    )
}

@MainActor
private func k9TempCache(_ name: String) -> RemoteCache {
    RemoteCache(root: FileManager.default.temporaryDirectory
        .appendingPathComponent("feral-k9-\(name)-\(UUID().uuidString)"))
}

@MainActor
private func k9Defaults() -> UserDefaults {
    UserDefaults(suiteName: "feral.k9.\(UUID().uuidString)") ?? .standard
}

@MainActor
private func k9BaseAPI(sessions: [RemoteSession]? = nil) -> FakeRemoteAPI {
    let list = sessions ?? [k9Session("s1")]
    let api = FakeRemoteAPI()
    api.infoHandler = { _, _ in
        RemoteServerInfo(
            version: "2.10.1", pid: nil, urls: nil,
            product: "kimi-code-cli", kapVersion: "1.0.0"
        )
    }
    api.sessionsHandler = { _ in list }
    api.sessionHandler = { _, id in
        list.first(where: { $0.id == id }) ?? k9Session(id)
    }
    api.eventsHandler = { _ in AsyncThrowingStream { _ in } }
    api.messagesHandler = { _, _, _ in RemoteMessagesPage(messages: []) }
    api.inboxHandler = { _, _ in [] }
    api.pendingHandler = { _, _, _ in RemotePendingRequests() }
    return api
}

@MainActor
private func k9Store(
    api: FakeRemoteAPI,
    server: RemoteServer = testKimiServer(),
    cache: RemoteCache? = nil,
    defaults: UserDefaults? = nil,
    stopTimeout: TimeInterval = 20,
    outboxRetryDelays: [TimeInterval] = [1, 2, 4, 8, 15]
) -> RemoteMonitorStore {
    RemoteMonitorStore(
        server: server, api: api, cache: cache ?? k9TempCache("store"),
        defaults: defaults ?? k9Defaults(),
        persistServer: { _ in }, sleep: { _ in },
        stopTimeout: stopTimeout, outboxRetryDelays: outboxRetryDelays
    )
}

private final class K9LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var valueStorage = 0
    private var activeStorage = 0
    private var maxActiveStorage = 0

    func increment() -> Int {
        lock.lock(); defer { lock.unlock() }
        valueStorage += 1
        return valueStorage
    }

    var value: Int {
        lock.lock(); defer { lock.unlock() }
        return valueStorage
    }

    func enter() {
        lock.lock(); defer { lock.unlock() }
        activeStorage += 1
        maxActiveStorage = max(maxActiveStorage, activeStorage)
    }

    func leave() {
        lock.lock(); defer { lock.unlock() }
        activeStorage -= 1
    }

    var maxActive: Int {
        lock.lock(); defer { lock.unlock() }
        return maxActiveStorage
    }
}

// MARK: - 消息合并 / turnsRemoved

@Suite("K9 快照合并与 turnsRemoved", .serialized)
@MainActor
struct RemoteMonitorStoreKimiK9MergeTests {
    @Test("Kimi 快照删尾部幽灵，保留更早已加载轮与在途 outbox 乐观气泡，缓存同步")
    func snapshotDropsTrailingGhostKeepsOlderAndOutboxBubble() async throws {
        let api = k9BaseAPI()
        api.messagesHandler = { _, _, cursor in
            if cursor == nil {
                return RemoteMessagesPage(messages: [
                    RemoteMessage(id: "uB", role: .user, text: "B", sourceTurnID: "tB", ordinal: 1),
                    RemoteMessage(id: "aB", role: .assistant, text: "B答", sourceTurnID: "tB", ordinal: 1),
                    RemoteMessage(id: "uC", role: .user, text: "C", sourceTurnID: "tC", ordinal: 2),
                ], nextCursor: "1")
            }
            return RemoteMessagesPage(messages: [
                RemoteMessage(id: "uA", role: .user, text: "A", sourceTurnID: "tA", ordinal: 0),
            ])
        }
        let cache = k9TempCache("merge")
        let store = k9Store(api: api, cache: cache)
        await store.connect()
        await store.select("s1")
        await store.loadEarlierMessages()
        #expect(store.messages.map(\.id) == ["uA", "uB", "aB", "uC"])

        store.handle(.snapshot(sessionID: "s1", messages: [
            RemoteMessage(id: "uB", role: .user, text: "B", sourceTurnID: "tB", ordinal: 1),
            RemoteMessage(id: "aB", role: .assistant, text: "B答", sourceTurnID: "tB", ordinal: 1),
        ], hasMore: true))
        #expect(store.messages.map(\.id) == ["uA", "uB", "aB"])
        #expect(cache.loadMessages(sessionID: "s1")?.map(\.id) == ["uA", "uB", "aB"])

        var entered = false
        var continuation: CheckedContinuation<RemotePromptReceipt, Never>?
        api.promptRequestHandler = { _ in
            entered = true
            return await withCheckedContinuation { continuation = $0 }
        }
        let sending = Task { await store.send("还在发") }
        for _ in 0..<200 where !entered {
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(entered)
        let optimisticID = try #require(store.messages.first { $0.status == .sending }?.id)

        store.handle(.snapshot(sessionID: "s1", messages: [
            RemoteMessage(id: "uB", role: .user, text: "B", sourceTurnID: "tB", ordinal: 1),
            RemoteMessage(id: "aB", role: .assistant, text: "B答", sourceTurnID: "tB", ordinal: 1),
        ], hasMore: true))
        #expect(store.messages.map(\.id) == ["uA", "uB", "aB", optimisticID])
        #expect(store.messages.last?.status == .sending)

        continuation?.resume(returning: RemotePromptReceipt(
            promptID: optimisticID, userMessageID: nil, status: .running
        ))
        await sending.value
    }

    @Test("Kimi 子代理最新页 REST 重拉不保留已删尾部幽灵")
    func subagentReloadDropsTrailingGhost() async throws {
        let root = k9Session("s1", title: "Root")
        let api = k9BaseAPI(sessions: [root])
        let childSession = k9Session("c1", title: "Child", parentID: "root")
        api.sessionHandler = { _, id in
            if id == "c1" { return childSession }
            return root
        }
        var childMessages = [
            RemoteMessage(id: "cA", role: .assistant, text: "A", sourceTurnID: "tA", ordinal: 0),
            RemoteMessage(id: "cB", role: .assistant, text: "B", sourceTurnID: "tB", ordinal: 1),
            RemoteMessage(id: "cC", role: .assistant, text: "C", sourceTurnID: "tC", ordinal: 2),
        ]
        api.messagesHandler = { _, sessionID, _ in
            if sessionID == "c1" { return RemoteMessagesPage(messages: childMessages) }
            return RemoteMessagesPage(messages: [])
        }
        let store = k9Store(api: api)
        await store.connect()
        await store.select("s1")
        await store.openSubagent("c1")
        #expect(store.subagentTranscripts["c1"]?.messages.map(\.id) == ["cA", "cB", "cC"])

        childMessages = [
            RemoteMessage(id: "cA", role: .assistant, text: "A", sourceTurnID: "tA", ordinal: 0),
        ]
        await store.reloadSubagentTranscript("c1")
        #expect(store.subagentTranscripts["c1"]?.messages.map(\.id) == ["cA"])
    }

    @Test("turnsRemoved 删消息后写回缓存，并防抖拉一次最新页对齐")
    func turnsRemovedSavesCacheAndDebouncedSync() async throws {
        let api = k9BaseAPI()
        var latest = [
            RemoteMessage(id: "uA", role: .user, text: "A", sourceTurnID: "tA", ordinal: 0),
            RemoteMessage(id: "aA", role: .assistant, text: "A答", sourceTurnID: "tA", ordinal: 0),
            RemoteMessage(id: "uB", role: .user, text: "B", sourceTurnID: "tB", ordinal: 1),
        ]
        api.messagesHandler = { _, _, _ in RemoteMessagesPage(messages: latest) }
        let cache = k9TempCache("turns-removed")
        let store = k9Store(api: api, cache: cache)
        await store.connect()
        await store.select("s1")
        #expect(store.messages.map(\.id) == ["uA", "aA", "uB"])
        let callsBefore = api.messagesCalls.count

        store.handle(.turnsRemoved(sessionID: "s1", turnIDs: ["tA"]))
        #expect(store.messages.map(\.id) == ["uB"])
        #expect(cache.loadMessages(sessionID: "s1")?.map(\.id) == ["uB"])

        latest = [RemoteMessage(id: "uB", role: .user, text: "B", sourceTurnID: "tB", ordinal: 1)]
        var synced = false
        for _ in 0..<80 {
            if api.messagesCalls.count > callsBefore, store.messages.map(\.id) == ["uB"] {
                synced = true
                break
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(synced)
        #expect(cache.loadMessages(sessionID: "s1")?.map(\.id) == ["uB"])
    }
}

// MARK: - 置顶 / 刷新 / 活动态

@Suite("K9 置顶与刷新去重", .serialized)
@MainActor
struct RemoteMonitorStoreKimiK9RefreshTests {
    @Test("touch 保持置顶会话排在活跃会话之前")
    func touchKeepsPinnedOrder() async {
        let pinned = k9Session("pinned", updatedAt: Date(timeIntervalSince1970: 1))
        let active = k9Session("active", updatedAt: Date(timeIntervalSince1970: 2))
        let api = k9BaseAPI(sessions: [pinned, active])
        let defaults = k9Defaults()
        let store = k9Store(api: api, defaults: defaults)
        await store.connect()
        await store.select("pinned")
        store.togglePin("pinned")
        #expect(store.sessions.map(\.id) == ["pinned", "active"])

        store.handle(.executionStarted(sessionID: "active"))
        #expect(store.sessions.map(\.id) == ["pinned", "active"])
    }

    @Test("Kimi 连接/刷新只拉一次 sessions，不调 activeSessionIDs")
    func kimiConnectAndRefreshFetchSessionsOnce() async {
        let api = k9BaseAPI(sessions: [
            k9Session("s1", activity: "turn"),
            k9Session("s2", activity: "background"),
        ])
        var sessionFetches = 0
        api.sessionsHandler = { _ in
            sessionFetches += 1
            return [
                k9Session("s1", activity: "turn"),
                k9Session("s2", activity: "background"),
            ]
        }
        api.activeHandler = { _ in ["s1", "s2"] }
        let store = k9Store(api: api)
        await store.connect()
        await store.select("s1")

        #expect(api.activeCalls.isEmpty)
        #expect(store.activeSessionIDs == ["s1"])
        #expect(sessionFetches == 1)

        await store.refresh()
        #expect(api.activeCalls.isEmpty)
        #expect(sessionFetches == 2)
        #expect(store.activeSessionIDs == ["s1"])
    }

    @Test("被动 sessionUnarchived 刷新 0.3s 内合并为一次")
    func sessionUnarchivedBurstIsDebounced() async throws {
        let api = k9BaseAPI()
        var sessionFetches = 0
        api.sessionsHandler = { _ in
            sessionFetches += 1
            return [k9Session("s1")]
        }
        let store = k9Store(api: api)
        await store.connect()
        await store.select("s1")
        let baseline = sessionFetches
        for _ in 0..<5 {
            store.handle(.sessionUnarchived(sessionID: "s1"))
        }
        try await Task.sleep(for: .milliseconds(80))
        #expect(sessionFetches == baseline)
        try await Task.sleep(for: .milliseconds(420))
        #expect(sessionFetches == baseline + 1)
    }

    @Test("非选中会话 executionEnded 触发防抖刷新")
    func nonSelectedExecutionEndedDebounces() async throws {
        let api = k9BaseAPI(sessions: [k9Session("s1"), k9Session("s2")])
        var sessionFetches = 0
        api.sessionsHandler = { _ in
            sessionFetches += 1
            return [k9Session("s1"), k9Session("s2")]
        }
        let store = k9Store(api: api)
        await store.connect()
        await store.select("s1")
        let baseline = sessionFetches
        for _ in 0..<5 {
            store.handle(.executionEnded(sessionID: "s2"))
        }
        try await Task.sleep(for: .milliseconds(60))
        #expect(sessionFetches == baseline)
        try await Task.sleep(for: .milliseconds(420))
        #expect(sessionFetches == baseline + 1)
    }

    @Test("并发 refresh 单飞不并发堆叠，最多再补一次")
    func concurrentRefreshIsSingleFlight() async throws {
        let api = k9BaseAPI()
        let counter = K9LockedCounter()
        api.sessionsHandler = { _ in
            _ = counter.increment()
            counter.enter()
            try? await Task.sleep(for: .milliseconds(60))
            counter.leave()
            return [k9Session("s1")]
        }
        let store = k9Store(api: api)
        await store.connect()
        let before = counter.value
        let maxBefore = counter.maxActive

        let tasks = (0..<10).map { _ in
            Task { await store.refresh() }
        }
        for task in tasks { await task.value }

        #expect(counter.maxActive <= max(1, maxBefore))
        #expect(counter.maxActive == 1)
        #expect(counter.value - before <= 2)
        let delta = counter.value - before
        #expect(delta >= 1)
    }

    @Test("modelsInvalidated 只节流刷新 models，不拉全量目录")
    func modelsInvalidatedRefreshesOnlyModelsThrottled() async throws {
        let api = k9BaseAPI()
        var modelFetches = 0
        var commandsFetches = 0
        var agentsFetches = 0
        var mcpFetches = 0
        api.modelsHandler = { _, _ in
            modelFetches += 1
            return [RemoteModelInfo(providerID: "kimi", modelID: "k2", name: "K2")]
        }
        api.commandsHandler = { _ in commandsFetches += 1; return [] }
        api.agentsHandler = { _ in agentsFetches += 1; return [] }
        api.mcpServersHandler = { _ in mcpFetches += 1; return [] }
        let store = k9Store(api: api)
        await store.connect()
        await store.select("s1")
        await store.waitForModelsLoad()
        let baseline = modelFetches
        commandsFetches = 0
        agentsFetches = 0
        mcpFetches = 0

        for _ in 0..<5 {
            store.handle(.modelsInvalidated)
        }
        try await Task.sleep(for: .milliseconds(350))

        #expect(modelFetches - baseline == 1)
        #expect(commandsFetches == 0)
        #expect(agentsFetches == 0)
        #expect(mcpFetches == 0)
        #expect(store.models.map(\.modelID) == ["k2"])
    }
}

// MARK: - 权限 / 表单刷新

@Suite("K9 权限表单刷新单飞与墓碑", .serialized)
@MainActor
struct RemoteMonitorStoreKimiK9PendingTests {
    @Test("连续 10 次 scheduleRefreshPending 去抖为 1-2 次请求")
    func pendingBurstIsCoalesced() async throws {
        let api = k9BaseAPI()
        var pendingFetches = 0
        api.pendingHandler = { _, _, _ in
            pendingFetches += 1
            return RemotePendingRequests()
        }
        let store = k9Store(api: api)
        await store.connect()
        await store.select("s1")
        let baseline = pendingFetches

        for _ in 0..<10 {
            store.handle(.permissionAsked(sessionID: "s1"))
        }
        try await Task.sleep(for: .milliseconds(260))
        let delta = pendingFetches - baseline
        #expect(delta >= 1)
        #expect(delta <= 2)
    }

    @Test("已回复权限记墓碑并 scheduleRefreshPending，旧列表不会把卡片加回")
    func repliedPermissionTombstonePreventsResurrection() async throws {
        let api = k9BaseAPI()
        var pendingFetches = 0
        let card = RemotePermissionRequest(
            id: "p1", sessionID: "s1", action: "bash", resources: [], save: nil
        )
        api.pendingHandler = { _, _, _ in
            pendingFetches += 1
            return RemotePendingRequests(permissions: [card])
        }
        let store = k9Store(api: api)
        await store.connect()
        await store.select("s1")
        #expect(store.pendingPermissions.map(\.id) == ["p1"])
        let baseline = pendingFetches

        await store.replyPermission(store.pendingPermissions[0], decision: .once)
        #expect(store.pendingPermissions.isEmpty)
        try await Task.sleep(for: .milliseconds(260))
        #expect(pendingFetches == baseline + 1)
        #expect(store.pendingPermissions.isEmpty)

        store.handle(.permissionAsked(sessionID: "s1"))
        try await Task.sleep(for: .milliseconds(260))
        #expect(pendingFetches == baseline + 2)
        #expect(store.pendingPermissions.isEmpty)
    }

    @Test("迟到的旧 seq 响应不覆盖后发的新结果")
    func latePendingResponseDoesNotOverwriteNewer() async throws {
        let api = k9BaseAPI()
        var pendingCalls = 0
        api.pendingHandler = { _, _, _ in
            pendingCalls += 1
            let call = pendingCalls
            if call == 1 { return RemotePendingRequests() }
            if call == 2 {
                try? await Task.sleep(for: .milliseconds(250))
                return RemotePendingRequests(permissions: [
                    RemotePermissionRequest(id: "old", sessionID: "s1", action: "old", resources: [], save: nil)
                ])
            }
            return RemotePendingRequests(permissions: [
                RemotePermissionRequest(id: "new", sessionID: "s1", action: "new", resources: [], save: nil)
            ])
        }
        let store = k9Store(api: api)
        await store.connect()
        await store.select("s1")

        store.handle(.permissionAsked(sessionID: "s1"))
        try await Task.sleep(for: .milliseconds(170))
        store.handle(.permissionAsked(sessionID: "s1"))
        try await Task.sleep(for: .milliseconds(550))
        #expect(store.pendingPermissions.map(\.id) == ["new"])
    }

    @Test("interactionsChanged 只作用于当前会话作用域，并移除卡片记墓碑")
    func interactionsChangedScopedAndTombstoned() async throws {
        let api = k9BaseAPI()
        let card = RemotePermissionRequest(
            id: "p1", sessionID: "s1", action: "bash", resources: [], save: nil
        )
        api.pendingHandler = { _, _, _ in
            RemotePendingRequests(permissions: [card])
        }
        let store = k9Store(api: api)
        await store.connect()
        await store.select("s1")
        #expect(store.pendingPermissions.map(\.id) == ["p1"])

        store.handle(.interactionsChanged(sessionID: "s2", removedIDs: ["p1"], hasPendingHint: false))
        #expect(store.pendingPermissions.map(\.id) == ["p1"])

        store.handle(.interactionsChanged(sessionID: "s1", removedIDs: ["p1"], hasPendingHint: true))
        #expect(store.pendingPermissions.isEmpty)
        try await Task.sleep(for: .milliseconds(40))
        #expect(store.attentionSessionIDs.contains("s1"))
        try await Task.sleep(for: .milliseconds(240))
        #expect(store.pendingPermissions.isEmpty)
    }

    @Test("权限/表单的 scoped sessionID 直接拆根，不触发布线网络查询")
    func scopedPendingSessionSkipsLineageLookup() async throws {
        let api = k9BaseAPI()
        api.sessionHandler = { _, id in
            throw RemoteError("不应查询 \(id)")
        }
        api.pendingHandler = { _, _, _ in
            RemotePendingRequests(
                permissions: [
                    RemotePermissionRequest(
                        id: "p1", sessionID: "s1::agent-1", action: "bash", resources: [], save: nil
                    )
                ],
                forms: [
                    RemoteFormRequest(
                        id: "f1", sessionID: "s1::agent-2", title: "问", fields: [], metadata: nil
                    )
                ]
            )
        }
        let store = k9Store(api: api)
        await store.connect()
        await store.select("s1")
        #expect(store.pendingPermissions.map(\.id) == ["p1"])
        #expect(store.pendingForms.map(\.id) == ["f1"])
        #expect(api.sessionCalls.isEmpty)
    }
}

// MARK: - Stop

@Suite("K9 Stop 不空等超时", .serialized)
@MainActor
struct RemoteMonitorStoreKimiK9StopTests {
    @Test("Kimi stopSessionWithResult 返回 false 时立即清 stoppingSessionIDs 且无超时错误")
    func kimiStopCancelledFalseFinishesImmediately() async throws {
        var cancelRequests = 0
        MockRemoteServer.respond { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/api/v1/meta") {
                return (200, Data(#"{"code":0,"data":{"product":"kimi-code-cli","server_version":"2.10.1","kimi_agent_protocol_version":"1.0.0"}}"#.utf8))
            }
            if path.hasSuffix("/api/v1/models") {
                return (200, Data(#"{"code":0,"data":{"items":[]}}"#.utf8))
            }
            if path.hasSuffix("/api/v1/sessions"), request.httpMethod == "GET" {
                return (200, Data(#"{"code":0,"data":{"items":[{"id":"s1","workspace_id":"w1","cwd":"/repo","title":"S","activity":"turn","updated_at":"2026-12-24T00:00:00Z"}],"has_more":false}}"#.utf8))
            }
            if path.hasSuffix("/interactions") {
                return (200, Data(#"{"code":0,"data":{"items":[]}}"#.utf8))
            }
            if path.hasSuffix("/prompts"), request.httpMethod == "GET" {
                return (200, Data(#"{"code":0,"data":{"active":null,"queued":[]}}"#.utf8))
            }
            if path.hasSuffix("/agents/main/turns") {
                return (200, Data(#"{"code":0,"data":{"turns":[],"has_more":false}}"#.utf8))
            }
            if path.hasSuffix("/api/v1/sessions/s1:cancel"), request.httpMethod == "POST" {
                cancelRequests += 1
                return (200, Data(#"{"code":0,"data":{"cancelled":false}}"#.utf8))
            }
            return (404, Data())
        }
        let auth = KimiAuthStore(
            http: TestKimiAuthHTTP(),
            credentials: TestKimiCredentialStore(testKimiCredential()),
            deviceID: "test-device"
        )
        let transport = FakeKimiTransport()
        let client = KimiBridgeClient(
            server: testKimiServer(), auth: auth, session: MockRemoteServer.session(),
            transport: transport,
            liveConfiguration: KimiLiveConfiguration(
                responseTimeout: 0.5, reconnectBaseDelay: 0.1, reconnectJitterMax: 0
            )
        )
        let store = RemoteMonitorStore(
            server: testKimiServer(), api: client,
            cache: k9TempCache("stop"), defaults: k9Defaults(),
            persistServer: { _ in }, sleep: { _ in }, stopTimeout: 0.05
        )
        defer { store.disconnect() }
        await store.connect()
        await store.select("s1")

        await store.stop()
        #expect(store.stoppingSessionIDs.isEmpty)
        try await Task.sleep(for: .milliseconds(140))
        #expect(store.stoppingSessionIDs.isEmpty)
        #expect(store.sendError != "停止结果未知，请确认会话状态后重试。")
        #expect(cancelRequests == 1)
        store.disconnect()
        var stopped = false
        for _ in 0..<200 {
            let open = await client.liveStatusSnapshot().openRequested
            if open == false {
                stopped = true
                break
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(stopped, "disconnect() 应自行停止 live，不再依赖测试手工 stopLive")
        await client.stopLive()
    }
}

// MARK: - Outbox

@Suite("K9 Outbox 对账与业务码", .serialized)
@MainActor
struct RemoteMonitorStoreKimiK9OutboxTests {
    private func outboxItem(
        id: String, sessionID: String = "s1", attempted: Bool = true,
        autoAttemptCount: Int = 0
    ) -> RemoteOutboxItem {
        var item = RemoteOutboxItem(
            id: id, sessionID: sessionID, text: "待发", delivery: nil,
            directory: "/repo", submissionMode: .put, contentData: Data("[]".utf8)
        )
        item.attemptedSubmission = attempted
        item.autoAttemptCount = autoAttemptCount
        return item
    }

    @Test("对账网络失败保持 pending 并按退避重试，不转 uncertain、不发送")
    func reconcileInconclusiveKeepsPendingAndSchedulesRetry() async throws {
        let cache = k9TempCache("reconcile-inconclusive")
        cache.saveOutbox([outboxItem(id: "msg_x")])
        let api = k9BaseAPI()
        api.inboxHandler = { _, _ in throw RemoteError("offline", urlErrorCode: URLError.Code.notConnectedToInternet.rawValue) }
        api.messagesHandler = { _, _, _ in throw RemoteError("offline", urlErrorCode: URLError.Code.notConnectedToInternet.rawValue) }
        var promptRequests = 0
        api.promptRequestHandler = { request in
            promptRequests += 1
            return RemotePromptReceipt(promptID: request.messageID, userMessageID: nil, status: .running)
        }
        let store = k9Store(api: api, cache: cache, outboxRetryDelays: [120])
        await store.connect()
        await store.select("s1")

        let item = try #require(store.outbox.first)
        #expect(item.state == .pending)
        #expect(item.autoAttemptCount == 1)
        #expect(item.nextRetryAt != nil)
        #expect(promptRequests == 0)
        #expect(cache.loadOutbox().first?.state == .pending)
        #expect(cache.loadOutbox().first?.nextRetryAt != nil)
    }

    @Test("对账不确认且自动重试预算耗尽才转 uncertain")
    func reconcileInconclusiveExhaustedBudgetBecomesUncertain() async {
        let cache = k9TempCache("reconcile-budget")
        cache.saveOutbox([outboxItem(id: "msg_x", autoAttemptCount: 4)])
        let api = k9BaseAPI()
        api.inboxHandler = { _, _ in throw RemoteError("offline") }
        api.messagesHandler = { _, _, _ in throw RemoteError("offline") }
        var promptRequests = 0
        api.promptRequestHandler = { request in
            promptRequests += 1
            return RemotePromptReceipt(promptID: request.messageID, userMessageID: nil, status: .running)
        }
        let store = k9Store(api: api, cache: cache, outboxRetryDelays: [120])
        await store.connect()
        await store.select("s1")

        #expect(store.outbox.first?.state == .uncertain)
        #expect(store.outbox.first?.autoAttemptCount == 5)
        #expect(promptRequests == 0)
    }

    @Test("PUT 回执 wasAborted 清 outbox、移除乐观气泡不标 sent、不再重发")
    func wasAbortedClearsOutboxWithoutSentBubble() async throws {
        let api = k9BaseAPI()
        var promptCalls = 0
        var abortedID = ""
        api.promptRequestHandler = { request in
            promptCalls += 1
            abortedID = request.messageID
            return RemotePromptReceipt(
                promptID: request.messageID, userMessageID: nil,
                status: .running, wasAborted: true
            )
        }
        let store = k9Store(api: api)
        await store.connect()
        await store.select("s1")

        await store.send("撤回我")
        #expect(store.outbox.isEmpty)
        #expect(promptCalls == 1)
        #expect(!store.messages.contains { $0.id == abortedID })
        #expect(!store.messages.contains { $0.text == "撤回我" })
        #expect(!store.messages.contains { $0.status == .sent })
        #expect(store.commandNotice == "该条消息已在准备阶段被撤回，未发送给模型")

        await store.retryOutbox(abortedID)
        await store.flushOutbox()
        #expect(promptCalls == 1)
        #expect(store.outbox.isEmpty)
    }

    @Test("40931/40932 业务码标 conflict，不标 uncertain")
    func businessConflictCodesBecomeConflict() async throws {
        for (code, expectedFragment) in [(40931, "占用"), (40932, "刷新")] {
            let api = k9BaseAPI()
            var requests = 0
            api.promptRequestHandler = { _ in
                requests += 1
                throw RemoteError("业务冲突", statusCode: 409, code: code)
            }
            let store = k9Store(api: api, outboxRetryDelays: [0.01])
            await store.connect()
            await store.select("s1")

            await store.send("冲突消息")
            let item = try #require(store.outbox.first)
            #expect(item.state == .conflict)
            #expect(item.lastError?.contains(expectedFragment) == true)

            await store.flushOutbox()
            try await Task.sleep(for: .milliseconds(30))
            #expect(requests == 1)
            #expect(store.outbox.first?.state == .conflict)
        }
    }

    @Test("41307 明确 4xx 参数错误不自动重试")
    func parameterErrorDoesNotAutoRetry() async throws {
        let api = k9BaseAPI()
        var requests = 0
        api.promptRequestHandler = { _ in
            requests += 1
            throw RemoteError("参数错误", statusCode: 400, code: 41307)
        }
        let store = k9Store(api: api, outboxRetryDelays: [0.01])
        await store.connect()
        await store.select("s1")

        await store.send("参数不合法")
        #expect(store.outbox.first?.state == .uncertain)
        try await Task.sleep(for: .milliseconds(40))
        await store.flushOutbox()
        #expect(requests == 1)
    }

    @Test("cancelInbox 遇 40402 本地删项、不写 sendError 并静默对账 inbox")
    func cancelInbox40402IsIdempotentSuccess() async throws {
        let api = k9BaseAPI()
        var inboxFetches = 0
        api.inboxHandler = { _, _ in
            inboxFetches += 1
            return [RemoteInboxItem(
                id: "i1", sessionID: "s1", text: "排队",
                delivery: .queue, isCompaction: false
            )]
        }
        let store = k9Store(api: api, cache: k9TempCache("cancel-inbox"))
        await store.connect()
        await store.select("s1")
        #expect(store.inbox.map(\.id) == ["i1"])
        let baseline = inboxFetches

        api.inboxHandler = { _, _ in
            inboxFetches += 1
            return []
        }
        api.cancelInboxHandler = { _, _, _ in
            throw RemoteError("gone", statusCode: 404, code: 40402)
        }
        await store.cancelInbox("i1")
        #expect(store.inbox.isEmpty)
        #expect(store.sendError == nil)
        #expect(inboxFetches == baseline + 1)
    }
}

// MARK: - 新事件状态

@Suite("K9 新事件状态接入", .serialized)
@MainActor
struct RemoteMonitorStoreKimiK9EventStateTests {
    @Test("background 会话单独记录；sessionUpserted 原位更新、重排、归属与缓存")
    func backgroundMembershipAndSessionUpserted() async {
        let s1 = k9Session("s1", title: "A", activity: "turn")
        let s2 = k9Session("s2", title: "B", activity: "background")
        let api = k9BaseAPI(sessions: [s1, s2])
        var sessionFetches = 0
        api.sessionsHandler = { _ in
            sessionFetches += 1
            return [s1, s2]
        }
        let cache = k9TempCache("upserted")
        let store = k9Store(api: api, cache: cache)
        await store.connect()
        await store.select("s1")
        #expect(store.activeSessionIDs == ["s1"])
        #expect(store.backgroundSessionIDs == ["s2"])
        let fetchesBefore = sessionFetches

        var updated = s2
        updated.title = "B2"
        updated.activity = "turn"
        updated.updatedAt = Date(timeIntervalSince1970: 99)
        store.handle(.sessionUpserted(updated))
        #expect(store.sessions.first { $0.id == "s2" }?.title == "B2")
        #expect(store.activeSessionIDs == ["s1", "s2"])
        #expect(store.backgroundSessionIDs.isEmpty)
        #expect(sessionFetches == fetchesBefore)
        #expect(cache.loadSessions()?.first { $0.id == "s2" }?.title == "B2")

        var selected = s1
        selected.title = "新标题"
        selected.activity = "background"
        store.handle(.sessionUpserted(selected))
        #expect(store.selectedSession?.title == "新标题")
        #expect(store.selectedSession?.activity == "background")
        #expect(!store.activeSessionIDs.contains("s1"))
        #expect(store.activeSessionIDs.contains("s2"))
        #expect(store.backgroundSessionIDs == ["s1"])
        #expect(sessionFetches == fetchesBefore)
    }

    @Test("todo/goal 按会话存储，子代理 todo 分开，切会话保留")
    func todosAndGoalsPerSession() async {
        let api = k9BaseAPI(sessions: [k9Session("s1"), k9Session("s2")])
        let store = k9Store(api: api)
        await store.connect()
        await store.select("s1")

        let t1 = [KimiTodoItem(title: "查登录", status: "in_progress")]
        let t2 = [KimiTodoItem(title: "子任务", status: "pending")]
        store.handle(.todoUpdated(sessionID: "s1", agentID: "main", items: t1))
        store.handle(.todoUpdated(sessionID: "s1", agentID: "agent-x", items: t2))
        #expect(store.currentTodos == t1)
        #expect(store.todoBySession["s1"] == t1)
        #expect(store.subagentTodos["s1::agent-x"] == t2)

        let goal = KimiGoal(objective: "修完 bug", status: "active", turnsUsed: 1)
        store.handle(.goalUpdated(sessionID: "s1", goal: goal))
        #expect(store.currentGoal == goal)
        #expect(store.goalBySession["s1"] == goal)

        await store.select("s2")
        #expect(store.currentTodos.isEmpty)
        #expect(store.currentGoal == nil)
        let t3 = [KimiTodoItem(title: "另一会话", status: "pending")]
        store.handle(.todoUpdated(sessionID: "s2", agentID: "main", items: t3))
        await store.select("s1")
        #expect(store.currentTodos == t1)
        #expect(store.currentGoal == goal)

        store.handle(.goalUpdated(sessionID: "s1", goal: nil))
        #expect(store.currentGoal == nil)
        #expect(store.goalBySession["s1"] == nil)
    }

    @Test("profile 字典/派生值、revision 防乱序、agentState 不丢 thinking/permission")
    func profileDictionariesAndRevision() async {
        let api = k9BaseAPI()
        let store = k9Store(api: api)
        await store.connect()
        await store.select("s1")

        store.handle(.kimiProfileUpdated(
            sessionID: "s1", model: "k2", thinking: "high", permissionMode: "yolo",
            planMode: true, compacting: false, pendingCompactionPromptID: nil,
            pendingCompactionInstruction: nil, towerMode: false, missingModel: nil,
            profileRevision: 5, agentStatus: "running"
        ))
        #expect(store.thinkingBySession["s1"] == "high")
        #expect(store.permissionModeBySession["s1"] == "yolo")
        #expect(store.planModeBySession["s1"] == true)
        #expect(store.currentThinkingEffort == "high")
        #expect(store.currentPermissionMode == "yolo")
        #expect(store.currentPlanMode == true)
        #expect(store.currentAgentStatus == "running")
        #expect(store.currentTowerMode == false)
        #expect(store.selectedSession?.model == "k2")

        // 旧 revision 不覆盖设置类字段。
        store.handle(.kimiProfileUpdated(
            sessionID: "s1", model: "k3", thinking: "low", permissionMode: "default",
            planMode: false, compacting: true, pendingCompactionPromptID: nil,
            pendingCompactionInstruction: nil, towerMode: true, missingModel: "old",
            profileRevision: 4, agentStatus: "ended"
        ))
        #expect(store.thinkingBySession["s1"] == "high")
        #expect(store.permissionModeBySession["s1"] == "yolo")
        #expect(store.planModeBySession["s1"] == true)
        #expect(store.selectedSession?.model == "k2")

        // 新 revision 全量更新。
        store.handle(.kimiProfileUpdated(
            sessionID: "s1", model: "k4", thinking: "low", permissionMode: "auto",
            planMode: false, compacting: true, pendingCompactionPromptID: "cmp1",
            pendingCompactionInstruction: "压缩一下", towerMode: true,
            missingModel: "k9", profileRevision: 6, agentStatus: "ended"
        ))
        #expect(store.thinkingBySession["s1"] == "low")
        #expect(store.permissionModeBySession["s1"] == "auto")
        #expect(store.planModeBySession["s1"] == false)
        #expect(store.compactingBySession["s1"] == true)
        #expect(store.currentCompacting)
        #expect(store.pendingCompactionBySession["s1"] == PendingCompactionState(
            promptID: "cmp1", instruction: "压缩一下"
        ))
        #expect(store.currentPendingCompactionPromptID == "cmp1")
        #expect(store.missingModelBySession["s1"] == "k9")
        #expect(store.currentMissingModel == "k9")
        #expect(store.selectedSession?.model == "k4")
        #expect(store.currentAgentStatus == "ended")
        #expect(store.currentTowerMode == true)

        // nil 值清除可选字段，model 非 nil 才更新。
        store.handle(.kimiProfileUpdated(
            sessionID: "s1", model: nil, thinking: nil, permissionMode: nil,
            planMode: nil, compacting: false, pendingCompactionPromptID: nil,
            pendingCompactionInstruction: nil, towerMode: nil, missingModel: nil,
            profileRevision: 7, agentStatus: nil
        ))
        #expect(store.currentThinkingEffort == nil)
        #expect(store.currentPermissionMode == nil)
        #expect(store.currentPlanMode == nil)
        #expect(store.currentPendingCompaction == nil)
        #expect(store.currentMissingModel == nil)
        #expect(store.currentAgentStatus == nil)
        #expect(store.currentCompacting == false)
        #expect(store.selectedSession?.model == "k4")

        // 兼容 .agentState 也写入 thinking / permissionMode。
        store.handle(.agentState(
            sessionID: "s1", model: "k5", thinking: "medium", permissionMode: "ask"
        ))
        #expect(store.thinkingBySession["s1"] == "medium")
        #expect(store.permissionModeBySession["s1"] == "ask")
        #expect(store.selectedSession?.model == "k5")

        // 重连 (.connected) 清空 revision 记忆，低 revision 也可接受。
        store.handle(.connected)
        store.handle(.kimiProfileUpdated(
            sessionID: "s1", model: "k6", thinking: "tiny", permissionMode: "auto",
            planMode: true, compacting: false, pendingCompactionPromptID: nil,
            pendingCompactionInstruction: nil, towerMode: nil, missingModel: nil,
            profileRevision: 1, agentStatus: "running"
        ))
        #expect(store.thinkingBySession["s1"] == "tiny")
        #expect(store.planModeBySession["s1"] == true)
    }

    @Test("turnRetryUpdated 格式化文本并在 delta/结束时清除")
    func retryTextFormattingAndClearing() async {
        let api = k9BaseAPI()
        let store = k9Store(api: api)
        await store.connect()
        await store.select("s1")

        store.handle(.turnRetryUpdated(
            sessionID: "s1", attempt: 2, maxAttempts: 3, delayMs: 1000, message: "rate limited"
        ))
        #expect(store.currentRetryText?.contains("第 2/3 次重试中") == true)
        #expect(store.currentRetryText?.contains("rate limited") == true)
        #expect(store.retryBySession["s1"] != nil)

        store.handle(.textDelta(sessionID: "s1", messageID: "m1", ordinal: 0, delta: "恢复"))
        #expect(store.currentRetryText == nil)

        store.handle(.turnRetryUpdated(
            sessionID: "s1", attempt: 1, maxAttempts: nil, delayMs: nil, message: nil
        ))
        #expect(store.currentRetryText?.contains("第 1 次重试中") == true)
        store.handle(.executionEnded(sessionID: "s1"))
        #expect(store.currentRetryText == nil)

        store.handle(.turnRetryUpdated(
            sessionID: "s1", attempt: 1, maxAttempts: 5, delayMs: nil, message: nil
        ))
        store.handle(.turnRetryUpdated(
            sessionID: "s1", attempt: nil, maxAttempts: nil, delayMs: nil, message: nil
        ))
        #expect(store.currentRetryText == nil)

        store.handle(.turnRetryUpdated(
            sessionID: "s1", attempt: 1, maxAttempts: 5, delayMs: nil, message: nil
        ))
        store.handle(.turnOutcome(
            sessionID: "s1", turnID: "t1", outcome: "completed", endReason: nil,
            errorMessage: nil, continuation: nil, kind: "agent"
        ))
        #expect(store.currentRetryText == nil)
    }

    @Test("notice 横幅、dismiss 与 model_not_configured 提示缺失模型")
    func noticeBannerAndMissingModelHint() async {
        let api = k9BaseAPI()
        let store = k9Store(api: api)
        await store.connect()
        await store.select("s1")

        store.handle(.kimiNotice(
            sessionID: "s1", level: "error", title: "模型不可用",
            detail: "未配置模型", code: "model_not_configured"
        ))
        let firstID = store.latestNotice?.id
        #expect(store.latestNotice?.sessionID == "s1")
        #expect(store.latestNotice?.level == "error")
        #expect(store.latestNotice?.title == "模型不可用")
        #expect(store.latestNotice?.detail == "未配置模型")
        #expect(store.latestNotice?.code == "model_not_configured")
        #expect(store.missingModelBySession["s1"] == "未配置模型")
        #expect(store.kimiLastNotice?.contains("模型不可用：未配置模型") == true)

        store.handle(.kimiNotice(
            sessionID: "s1", level: "warning", title: "订阅被拒绝",
            detail: nil, code: "40001"
        ))
        #expect(store.latestNotice?.id != firstID)
        #expect(store.latestNotice?.title == "订阅被拒绝")
        store.dismissNotice()
        #expect(store.latestNotice == nil)
    }

    @Test("turnOutcome 决定 canContinueCurrentSession，system/blocked 排除")
    func turnOutcomeAndContinueFlag() async {
        let api = k9BaseAPI()
        let store = k9Store(api: api)
        await store.connect()
        await store.select("s1")

        store.handle(.turnOutcome(
            sessionID: "s1", turnID: "t1", outcome: "interrupted", endReason: "user",
            errorMessage: nil, continuation: nil, kind: "agent"
        ))
        #expect(store.currentTurnOutcome?.outcome == "interrupted")
        #expect(store.canContinueCurrentSession)
        #expect(store.selectedSession?.lastTurnOutcome == "interrupted")

        store.handle(.turnOutcome(
            sessionID: "s1", turnID: "t2", outcome: "failed", endReason: "blocked",
            errorMessage: "blocked", continuation: nil, kind: "agent"
        ))
        #expect(!store.canContinueCurrentSession)

        store.handle(.turnOutcome(
            sessionID: "s1", turnID: "t3", outcome: "failed", endReason: "error",
            errorMessage: "boom", continuation: nil, kind: "agent"
        ))
        #expect(store.canContinueCurrentSession)

        store.handle(.turnOutcome(
            sessionID: "s1", turnID: "sys", outcome: "interrupted", endReason: "user",
            errorMessage: nil, continuation: nil, kind: "system"
        ))
        // system turn 不覆盖 agent turn 的结局（上面是 failed/error，仍可继续）。
        #expect(store.currentTurnOutcome?.turnID == "t3")
        #expect(store.canContinueCurrentSession)

        store.handle(.executionStarted(sessionID: "s1"))
        #expect(!store.canContinueCurrentSession)
        store.handle(.executionEnded(sessionID: "s1"))
        store.handle(.turnOutcome(
            sessionID: "s1", turnID: "t4", outcome: "interrupted", endReason: "user",
            errorMessage: nil, continuation: nil, kind: "agent"
        ))
        #expect(store.canContinueCurrentSession)
        store.handle(.turnOutcome(
            sessionID: "s1", turnID: "t5", outcome: "completed", endReason: nil,
            errorMessage: nil, continuation: nil, kind: "agent"
        ))
        #expect(!store.canContinueCurrentSession)
    }

    @Test("kimiAgentEnded 清活跃 scoped key 并记录 endedAgentIDs")
    func kimiAgentEndedRecordsEnded() async {
        let api = k9BaseAPI()
        let store = k9Store(api: api)
        await store.connect()
        await store.select("s1")
        let scopedKey = KimiSubagentKey.make(sessionID: "s1", agentID: "agent-1")

        store.handle(.executionStarted(sessionID: scopedKey))
        #expect(store.activeSessionIDs.contains(scopedKey))
        #expect(!store.endedAgentIDs.contains(scopedKey))

        store.handle(.kimiAgentEnded(sessionID: "s1", agentID: "agent-1"))
        #expect(!store.activeSessionIDs.contains(scopedKey))
        #expect(store.endedAgentIDs.contains(scopedKey))

        store.handle(.executionStarted(sessionID: scopedKey))
        #expect(store.activeSessionIDs.contains(scopedKey))
        #expect(!store.endedAgentIDs.contains(scopedKey))
    }

    @Test("contextUsage.maxTokens 作为上下文分母优先")
    func contextLimitUsesMaxTokens() async {
        let api = k9BaseAPI()
        let store = k9Store(api: api)
        await store.connect()
        await store.select("s1")
        store.handle(.contextUsage(RemoteContextUsage(
            tokens: 1_000, modelProviderID: nil, modelID: nil, maxTokens: 512_000
        )))
        #expect(store.contextLimit == 512_000)
    }
}

// MARK: - 权限 code / 桥队列查询 / replied 事件

@Suite("K9 权限错误码与桥队列查询", .serialized)
@MainActor
struct RemoteMonitorStoreKimiK9BridgeGapTests {
    @Test("expiredInteraction 仅指定业务码或 code nil 的 409/410 才删卡")
    func expiredInteractionCodes() {
        #expect(!RemoteMonitorStore.expiredInteraction(
            RemoteError("busy", statusCode: 409, code: 40901)
        ))
        #expect(!RemoteMonitorStore.expiredInteraction(
            RemoteError("occupied", statusCode: 409, code: 40931)
        ))
        #expect(RemoteMonitorStore.expiredInteraction(
            RemoteError("ended", statusCode: 409, code: 40902)
        ))
        #expect(RemoteMonitorStore.expiredInteraction(
            RemoteError("gone", statusCode: 404, code: 40404)
        ))
        #expect(RemoteMonitorStore.expiredInteraction(RemoteError("conflict", statusCode: 409)))
        #expect(RemoteMonitorStore.expiredInteraction(RemoteError("gone", statusCode: 410)))
        #expect(!RemoteMonitorStore.expiredInteraction(RemoteError("bad", statusCode: 400)))
    }

    @Test("permissionReplied/formReplied 本地删卡记墓碑并合并为一次刷新")
    func repliedEventsTombstoneAndCoalesce() async throws {
        let api = k9BaseAPI()
        var pendingFetches = 0
        api.pendingHandler = { _, _, _ in
            pendingFetches += 1
            return RemotePendingRequests(
                permissions: [
                    RemotePermissionRequest(
                        id: "p1", sessionID: "s1", action: "bash", resources: [], save: nil
                    )
                ],
                forms: [
                    RemoteFormRequest(
                        id: "f1", sessionID: "s1", title: "问", fields: [], metadata: nil
                    )
                ]
            )
        }
        let store = k9Store(api: api)
        await store.connect()
        await store.select("s1")
        #expect(store.pendingPermissions.map(\.id) == ["p1"])
        #expect(store.pendingForms.map(\.id) == ["f1"])
        let baseline = pendingFetches

        store.handle(.permissionReplied(sessionID: "s1", requestID: "p1"))
        store.handle(.formReplied(sessionID: "s1", formID: "f1"))
        #expect(store.pendingPermissions.isEmpty)
        #expect(store.pendingForms.isEmpty)
        try await Task.sleep(for: .milliseconds(260))
        #expect(pendingFetches == baseline + 1)
        #expect(store.pendingPermissions.isEmpty)
        #expect(store.pendingForms.isEmpty)
    }

    @Test("桥 queuePromptIDs 查询 active+queued prompt_id，URL 用纯根 sessionID")
    func bridgeQueuePromptIDs() async throws {
        MockRemoteServer.json(#"""
        {"code":0,"data":{
          "active":{"prompt_id":"active-1","status":"running"},
          "queued":[{"prompt_id":"q-1"},{"prompt_id":"q-2"}]
        }}
        """#)
        let auth = KimiAuthStore(
            http: TestKimiAuthHTTP(),
            credentials: TestKimiCredentialStore(testKimiCredential()),
            deviceID: "test-device"
        )
        let client = KimiBridgeClient(
            server: testKimiServer(), auth: auth, session: MockRemoteServer.session()
        )
        let result = try await client.queuePromptIDs(
            server: testKimiServer(), sessionID: "s1::sub"
        )
        #expect(result.activePromptID == "active-1")
        #expect(result.queuedPromptIDs == ["q-1", "q-2"])
        let request = try #require(MockRemoteServer.lastRequest)
        #expect(request.url?.path.hasSuffix("/api/v1/sessions/s1/prompts") == true)
        #expect(request.url?.path.contains("::") == false)
    }
}
