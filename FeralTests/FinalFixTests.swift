@testable import FeralSharedCore
import Foundation
import KimiKit
import Testing

@testable import Feral

// MARK: - Shared helpers

private func ffDefaults() -> UserDefaults {
    UserDefaults(suiteName: "feral.finalfix.\(UUID().uuidString)") ?? .standard
}

private func ffAuth() -> KimiAuthStore {
    KimiAuthStore(
        http: TestKimiAuthHTTP(),
        credentials: TestKimiCredentialStore(testKimiCredential()),
        deviceID: "test-device",
        userDefaults: ffDefaults()
    )
}

private func ffClient(
    server: RemoteServer = testKimiServer(),
    transport: FakeKimiTransport = FakeKimiTransport(),
    configuration: KimiLiveConfiguration = KimiLiveConfiguration(
        responseTimeout: 0.5, reconnectBaseDelay: 0.05, reconnectMaxDelay: 0.2,
        reconnectJitterMax: 0, subscribeRetryBaseDelay: 0.05,
        subscribeRetryMaxDelay: 0.2, subscribeRetryLongDelay: 0.5
    )
) -> KimiBridgeClient {
    KimiBridgeClient(
        server: server, auth: ffAuth(), session: MockRemoteServer.session(),
        transport: transport, liveConfiguration: configuration, defaults: ffDefaults()
    )
}

@MainActor
private func ffStore(
    client: KimiBridgeClient,
    server: RemoteServer = testKimiServer(),
    cache: RemoteCache? = nil,
    defaults: UserDefaults? = nil,
    draftStore: RemoteDraftStore? = nil,
    promptHistoryStore: PromptHistoryStore? = nil,
    outboxRetryDelays: [TimeInterval] = [1, 2, 4, 8, 15]
) -> RemoteMonitorStore {
    RemoteMonitorStore(
        server: server, api: client,
        cache: cache ?? RemoteCache(
            root: FileManager.default.temporaryDirectory
                .appendingPathComponent("feral-finalfix-cache-\(UUID().uuidString)")
        ),
        defaults: defaults ?? ffDefaults(),
        persistServer: { _ in }, sleep: { _ in },
        outboxRetryDelays: outboxRetryDelays,
        draftStore: draftStore, promptHistoryStore: promptHistoryStore
    )
}

private func ffJSONBody(_ request: URLRequest?) -> [String: Any]? {
    guard let data = MockRemoteServer.body(of: request) else { return nil }
    return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
}

private func ffOK(_ dataJSON: String = "{}") -> (Int, Data) {
    (200, Data("{\"code\":0,\"data\":\(dataJSON)}".utf8))
}

private func ffMetaJSON(version: String = "2.11.0", feedback: Bool = true) -> String {
    #"{"code":0,"data":{"product":"kimi-code-cli","server_version":"\#(version)","kimi_agent_protocol_version":"1.0.0","capabilities":{"feedback":\#(feedback),"mcp":true,"fs_query":true,"session_wait":true}}}"#
}

@MainActor
private func ffRespond(
    version: String = "2.11.0",
    feedback: Bool = true,
    sessionsJSON: String = #"{"items":[{"id":"s1","workspace_id":"w1","cwd":"/repo","title":"S","activity":"idle","updated_at":"2026-12-24T00:00:00Z","metadata":{"model":"k1"}}],"has_more":false}"#,
    turnsJSON: String = #"{"turns":[],"has_more":false}"#,
    extra: @escaping @Sendable (URLRequest) -> (Int, Data)? = { _ in nil }
) {
    MockRemoteServer.respond { request in
        if let handled = extra(request) { return handled }
        let path = request.url?.path ?? ""
        if path.hasSuffix("/api/v1/meta") {
            return (200, Data(ffMetaJSON(version: version, feedback: feedback).utf8))
        }
        if path.hasSuffix("/api/v1/models") {
            return (200, Data(#"{"code":0,"data":{"items":[]}}"#.utf8))
        }
        if path.hasSuffix("/api/v1/workspaces") {
            return (200, Data(#"{"code":0,"data":{"items":[]}}"#.utf8))
        }
        if path.hasSuffix("/api/v1/sessions"), request.httpMethod == "GET" {
            return (200, Data("{\"code\":0,\"data\":\(sessionsJSON)}".utf8))
        }
        if path.hasSuffix("/api/v1/sessions/s1"), request.httpMethod == "GET" {
            return (200, Data(#"{"code":0,"data":{"id":"s1","workspace_id":"w1","cwd":"/repo","title":"S","activity":"idle","updated_at":"2026-12-24T00:00:00Z","metadata":{"model":"k1"}}}"#.utf8))
        }
        if path.hasSuffix("/agents/main/turns") {
            return (200, Data("{\"code\":0,\"data\":\(turnsJSON)}".utf8))
        }
        if path.hasSuffix("/interactions") {
            return (200, Data(#"{"code":0,"data":{"items":[]}}"#.utf8))
        }
        if path.hasSuffix("/api/v1/auth") {
            return (200, Data(#"{"code":0,"data":{"models_ready":true,"providers_count":1,"managed_provider":{"name":"kimi-code","status":"authenticated"}}}"#.utf8))
        }
        if path.hasSuffix("/skills") {
            return (200, Data(#"{"code":0,"data":{"skills":[]}}"#.utf8))
        }
        if path.hasSuffix("/prompts"), request.httpMethod == "GET" {
            return (200, Data(#"{"code":0,"data":{"active":null,"queued":[]}}"#.utf8))
        }
        return (200, Data(#"{"code":0,"data":{}}"#.utf8))
    }
}

@MainActor
private func ffReady(
    version: String = "2.11.0",
    feedback: Bool = true,
    extra: @escaping @Sendable (URLRequest) -> (Int, Data)? = { _ in nil }
) async throws -> (RemoteMonitorStore, KimiBridgeClient, FakeKimiTransport) {
    ffRespond(version: version, feedback: feedback, extra: extra)
    let transport = FakeKimiTransport()
    let client = ffClient(transport: transport)
    let store = ffStore(client: client)
    await store.connect()
    try #require(store.phase == .connected)
    await store.select("s1")
    return (store, client, transport)
}

@MainActor
private func ffWait(
    timeoutMs: Int = 3_000,
    _ condition: @escaping () async -> Bool
) async -> Bool {
    let deadline = Date().addingTimeInterval(TimeInterval(timeoutMs) / 1_000)
    while Date() < deadline {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return await condition()
}

private final class FFBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: T
    init(_ value: T) { storage = value }
    func with<R>(_ body: (inout T) -> R) -> R {
        lock.lock()
        defer { lock.unlock() }
        return body(&storage)
    }
    var value: T {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
    func set(_ value: T) {
        lock.lock()
        storage = value
        lock.unlock()
    }
}

@MainActor
private final class FFGate {
    private var signaled = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    var signaledForTest: Bool { signaled }
    func signal() {
        signaled = true
        for waiter in waiters { waiter.resume() }
        waiters.removeAll()
    }
    func wait() async {
        if signaled { return }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }
}

private func ffSession(
    _ id: String = "s1",
    title: String = "S",
    activity: String? = "idle",
    model: String? = "k1",
    updatedAt: Date = Date(timeIntervalSince1970: 1)
) -> RemoteSession {
    RemoteSession(
        id: id, projectID: "w1", title: title, directory: "/repo",
        updatedAt: updatedAt, idleMilliseconds: nil, viewedMilliseconds: nil,
        model: model, parentID: nil, activity: activity
    )
}

// MARK: - C1

@Suite("FinalFix C1 实时连接生命周期", .serialized)
@MainActor
struct FinalFixLiveLifecycleTests {
    @Test("store setVisible(false) 停止 live 与 transport，重新激活可重建")
    func storeSuspendsLive() async throws {
        let (store, client, transport) = try await ffReady()
        defer { store.disconnect() }
        let opened = await ffWait { transport.openCount >= 1 }
        #expect(opened)
        let liveOpen = await client.liveStatusSnapshot().openRequested
        #expect(liveOpen)

        await store.setVisible(false)
        #expect(store.phase == .idle)
        let stopped = await ffWait {
            let open = await client.liveStatusSnapshot().openRequested
            return open == false && transport.closeCount > 0
        }
        #expect(stopped, "离开 Computer 模式必须停止 live 并关闭 transport")
        let opensBefore = transport.openCount

        await store.setVisible(true)
        #expect(store.phase == .connected)
        let reopened = await ffWait {
            let open = await client.liveStatusSnapshot().openRequested
            return open && transport.openCount > opensBefore
        }
        #expect(reopened, "再次激活后可重建 live 订阅")
        store.disconnect()
        _ = await ffWait {
            let open = await client.liveStatusSnapshot().openRequested
            return open == false
        }
    }

    @Test("disconnect() 停止 live")
    func disconnectStopsLive() async throws {
        let (store, client, transport) = try await ffReady()
        let opened = await ffWait { transport.openCount >= 1 }
        #expect(opened)
        let liveOpen = await client.liveStatusSnapshot().openRequested
        #expect(liveOpen)
        store.disconnect()
        let stopped = await ffWait {
            let open = await client.liveStatusSnapshot().openRequested
            return open == false && transport.closeCount > 0
        }
        #expect(stopped)
        await client.stopLive()
    }

    @Test("最后一个 events 消费者退出停止上游；新消费者重新订阅")
    func lastConsumerStopsUpstream() async throws {
        ffRespond()
        let transport = FakeKimiTransport()
        let client = ffClient(transport: transport)
        let recorder = RemoteEventRecorder()
        let consumer = consumeRemoteEvents(client.events(server: testKimiServer()), into: recorder)
        await client.focusSession("s1")
        let opened = await ffWait { transport.openCount >= 1 }
        #expect(opened)
        let liveOpen = await client.liveStatusSnapshot().openRequested
        #expect(liveOpen)

        consumer.cancel()
        let stopped = await ffWait {
            let open = await client.liveStatusSnapshot().openRequested
            return open == false && transport.closeCount > 0
        }
        #expect(stopped, "最后一个消费者退出必须停止上游连接")

        let opensBefore = transport.openCount
        let recorder2 = RemoteEventRecorder()
        let consumer2 = consumeRemoteEvents(client.events(server: testKimiServer()), into: recorder2)
        defer { consumer2.cancel() }
        await client.focusSession("s1")
        let reopened = await ffWait {
            guard transport.openCount > opensBefore,
                  recorder2.events.contains(.connected) else { return false }
            let open = await client.liveStatusSnapshot().openRequested
            return open
        }
        #expect(reopened, "再次订阅可重建上游连接")
        await client.stopLive()
    }

    @Test("M5 authFailed/错误路径清理会话态，重启不携带旧 mainModel")
    func authFailureClearsSessionState() async throws {
        ffRespond()
        let server = testKimiServer()
        let transport = FakeKimiTransport()
        let client = ffClient(server: server, transport: transport)
        let recorder = RemoteEventRecorder()
        let consumer = consumeRemoteEvents(client.events(server: server), into: recorder)
        defer {
            consumer.cancel()
            _Concurrency.Task { await client.stopLive() }
        }
        await client.focusSession("s1")
        let opened = await ffWait { transport.openCount >= 1 }
        #expect(opened)
        let connected = await ffWait { recorder.events.contains(.connected) }
        #expect(connected)

        transport.push(#"{"type":"agent","session_id":"s1","model":"kimi-code/k3-old"}"#)
        let sawOldModel = await ffWait {
            recorder.events.contains(.agentState(
                sessionID: "s1", model: "kimi-code/k3-old", thinking: nil, permissionMode: nil
            ))
        }
        #expect(sawOldModel)
        transport.push(#"{"type":"turns","session_id":"s1","agent_id":"main","has_more":false,"turns":[{"turn_id":"t1","ordinal":1,"kind":"agent","status":"running","items":[{"type":"assistant_message","item_id":"a1","step_index":0,"text":"旧内容"}]}]}"#)
        let sawSnapshot = await ffWait {
            recorder.events.contains { event in
                if case let .snapshot(_, messages, _) = event {
                    return messages.contains { $0.id == "t1:step:0" }
                }
                return false
            }
        }
        #expect(sawSnapshot)
        // 1008 鉴权关闭触发 liveClient authFailed → bridge 错误结束并重置会话态
        transport.fail(KimiError(code: 1008, message: "auth closed", httpStatus: 403))
        let failed = await ffWait { recorder.finished && recorder.error != nil }
        #expect(failed)

        let opensBefore = transport.openCount
        let recorder2 = RemoteEventRecorder()
        let consumer2 = consumeRemoteEvents(client.events(server: server), into: recorder2)
        defer { consumer2.cancel() }
        await client.focusSession("s1")
        let restarted = await ffWait {
            transport.openCount > opensBefore && recorder2.events.contains(.connected)
        }
        #expect(restarted)
        recorder2.clearEvents()
        transport.push(#"{"type":"context","session_id":"s1","context_tokens":15,"max_context_tokens":300}"#)
        let noOldModel = await ffWait {
            recorder2.events.contains { event in
                guard case let .contextUsage(usage) = event else { return false }
                return usage.tokens == 15 && usage.modelID == nil && usage.maxTokens == 300
            }
        }
        #expect(noOldModel, "错误/重连后不得残留旧 mainModel")
    }
}

// MARK: - I1 / undo

@Suite("FinalFix I1 /undo 确认与候选", .serialized)
@MainActor
struct FinalFixUndoTests {
    @Test("/undo 不直接发请求；仅选 canUndo=true 的真实用户消息；确认后撤销并回填")
    func undoRequiresConfirmationAndFiltersCandidates() async throws {
        let undoBodies = FFBox<[[String: Any]]>([])
        let (store, client, _) = try await ffReady(extra: { request in
            if request.url?.path.hasSuffix(":undo") == true {
                undoBodies.with { $0.append(ffJSONBody(request) ?? [:]) }
                return ffOK(#"{"removed_turn_ids":["t2"]}"#)
            }
            return nil
        })
        defer { store.disconnect() }
        _ = client

        store.handle(.snapshot(sessionID: "s1", messages: [
            RemoteMessage(id: "u1", role: .user, text: "可撤销原文", sourceTurnID: "t1", ordinal: 0, canUndo: true),
            RemoteMessage(id: "steer", role: .user, text: "插话", sourceTurnID: "t2", ordinal: 1, canUndo: false),
            RemoteMessage(id: "hook", role: .user, text: "hook", sourceTurnID: "t3", ordinal: 2, canUndo: false),
            RemoteMessage(id: "goal", role: .user, text: "目标", sourceTurnID: "t4", ordinal: 3, canUndo: false),
            RemoteMessage(id: "a2", role: .assistant, text: "答", sourceTurnID: "t2", ordinal: 1),
        ], hasMore: false))

        var drafted: String?
        await store.sendDraft(
            RemoteSendDraft(sessionID: "s1", text: "/undo"),
            onDraftText: { drafted = $0 }
        )
        #expect(undoBodies.value.isEmpty, "/undo 必须先确认，不能直接 undoTurn")
        #expect(drafted == nil)
        #expect(store.pendingUndoMessage?.id == "u1")

        let pending = try #require(store.pendingUndoMessage)
        let confirmed = await store.undoFromMessage(pending, onDraftText: { drafted = $0 })
        #expect(confirmed)
        #expect(undoBodies.value.last?["turn_id"] as? String == "t1")
        #expect(drafted == "可撤销原文")
        #expect(!store.messages.contains { $0.id == "u1" || $0.id == "steer" || $0.id == "a2" })
    }

    @Test("/undo 无 canUndo 候选时提示且不发请求；不把 steer/hook 当候选")
    func undoNoCandidate() async throws {
        let undoBodies = FFBox<[[String: Any]]>([])
        let (store, _, _) = try await ffReady(extra: { request in
            if request.url?.path.hasSuffix(":undo") == true {
                undoBodies.with { $0.append(ffJSONBody(request) ?? [:]) }
                return ffOK(#"{"removed_turn_ids":["t2"]}"#)
            }
            return nil
        })
        defer { store.disconnect() }
        store.handle(.snapshot(sessionID: "s1", messages: [
            RemoteMessage(id: "steer", role: .user, text: "插话", sourceTurnID: "t2", ordinal: 0, canUndo: false),
            RemoteMessage(id: "hook", role: .user, text: "hook", sourceTurnID: "t3", ordinal: 1, canUndo: false),
        ], hasMore: false))
        await store.sendDraft(RemoteSendDraft(sessionID: "s1", text: "/undo"))
        #expect(undoBodies.value.isEmpty)
        #expect(store.pendingUndoMessage == nil)
        #expect(store.sendError == "没有可撤销的消息")
    }
}

// MARK: - I3 baseline protection

@Suite("FinalFix I3 WS/HTTP baseline 保护", .serialized)
@MainActor
struct FinalFixBaselineTests {
    @Test("慢 REST loadDetail 晚于 WS 快照返回时不覆盖新消息")
    func slowDetailDoesNotOverwriteWS() async throws {
        let api = FakeRemoteAPI()
        api.infoHandler = { _, _ in RemoteServerInfo(version: "2.11.0", pid: nil, urls: nil) }
        api.sessionsHandler = { _ in [ffSession()] }
        api.eventsHandler = { _ in AsyncThrowingStream { _ in } }
        api.inboxHandler = { _, _ in [] }
        api.pendingHandler = { _, _, _ in RemotePendingRequests() }
        let started = FFGate()
        let release = FFGate()
        api.messagesHandler = { _, _, _ in
            started.signal()
            await release.wait()
            return RemoteMessagesPage(messages: [
                RemoteMessage(id: "u1", role: .user, text: "旧快照", sourceTurnID: "t1", ordinal: 1),
            ])
        }
        let store = RemoteMonitorStore(
            server: testKimiServer(), api: api,
            cache: RemoteCache(root: FileManager.default.temporaryDirectory
                .appendingPathComponent("feral-finalfix-detail-\(UUID().uuidString)")),
            defaults: ffDefaults(), persistServer: { _ in }, sleep: { _ in }
        )
        await store.connect()
        let selectTask = _Concurrency.Task { await store.select("s1") }
        let gateOpen = await ffWait { started.signaledForTest }
        #expect(gateOpen)
        store.handle(.snapshot(sessionID: "s1", messages: [
            RemoteMessage(id: "u1", role: .user, text: "WS 新状态", sourceTurnID: "t1", ordinal: 1),
            RemoteMessage(id: "a1", role: .assistant, text: "WS 新回答", sourceTurnID: "t1", ordinal: 1),
        ], hasMore: false))
        release.signal()
        await selectTask.value
        #expect(store.messages.first { $0.id == "u1" }?.text == "WS 新状态",
                "旧 REST 响应晚到不得覆盖 WS 已更新状态")
        #expect(store.messages.contains { $0.id == "a1" })
        store.disconnect()
    }

    @Test("慢 REST refresh 晚于 WS sessionUpserted 返回时不覆盖 title/model/activity")
    func slowRefreshDoesNotOverwriteWSSession() async throws {
        let api = FakeRemoteAPI()
        api.infoHandler = { _, _ in RemoteServerInfo(version: "2.11.0", pid: nil, urls: nil) }
        let calls = FFBox(0)
        let started = FFGate()
        let release = FFGate()
        api.sessionsHandler = { _ in
            let index = calls.with { count -> Int in
                count += 1
                return count
            }
            if index == 1 {
                return [ffSession(title: "旧标题", activity: "idle", model: "old-model")]
            }
            started.signal()
            await release.wait()
            return [ffSession(title: "旧标题", activity: "idle", model: "old-model")]
        }
        api.eventsHandler = { _ in AsyncThrowingStream { _ in } }
        api.messagesHandler = { _, _, _ in RemoteMessagesPage(messages: []) }
        api.inboxHandler = { _, _ in [] }
        api.pendingHandler = { _, _, _ in RemotePendingRequests() }
        let store = RemoteMonitorStore(
            server: testKimiServer(), api: api,
            cache: RemoteCache(root: FileManager.default.temporaryDirectory
                .appendingPathComponent("feral-finalfix-refresh-\(UUID().uuidString)")),
            defaults: ffDefaults(), persistServer: { _ in }, sleep: { _ in }
        )
        await store.connect()
        await store.select("s1")

        let refreshTask = _Concurrency.Task { await store.refresh() }
        let gateOpen = await ffWait { started.signaledForTest }
        #expect(gateOpen)
        let wsUpdated = ffSession(
            title: "WS 新标题", activity: "turn", model: "new-model",
            updatedAt: Date(timeIntervalSince1970: 99)
        )
        store.handle(.sessionUpserted(wsUpdated))
        release.signal()
        await refreshTask.value

        let row = try #require(store.sessions.first { $0.id == "s1" })
        #expect(row.title == "WS 新标题", "旧 REST 不得覆盖 WS 标题")
        #expect(row.model == "new-model", "旧 REST 不得覆盖 WS model")
        #expect(row.activity == "turn")
        #expect(store.activeSessionIDs.contains("s1"))
        store.disconnect()
    }

    @Test("messagesPage 旧 REST 页不覆盖 reducer 中更新的 WS turns")
    func staleMessagesPageDoesNotOverwriteReducer() async throws {
        let oldTurnJSON = #"{"turn_id":"t1","ordinal":1,"kind":"agent","status":"running","items":[{"type":"assistant_message","item_id":"a1","step_index":0,"text":"旧内容"}]}"#
        ffRespond(turnsJSON: #"{"turns":[\#(oldTurnJSON)],"has_more":false}"#)
        let transport = FakeKimiTransport()
        let client = ffClient(transport: transport)
        let recorder = RemoteEventRecorder()
        let consumer = consumeRemoteEvents(client.events(server: testKimiServer()), into: recorder)
        defer {
            consumer.cancel()
            _Concurrency.Task { await client.stopLive() }
        }
        await client.focusSession("s1")
        let opened = await ffWait { transport.openCount >= 1 }
        #expect(opened)

        let wsTurn = #"{"turn_id":"t1","ordinal":1,"kind":"agent","status":"running","items":[{"type":"assistant_message","item_id":"a1","step_index":0,"text":"WS 新内容完整"}]}"#
        transport.push("{\"type\":\"turns\",\"session_id\":\"s1\",\"agent_id\":\"main\",\"has_more\":false,\"turns\":[\(wsTurn)]}")
        let wsSnapshot = await ffWait {
            recorder.events.contains { event in
                if case let .snapshot(_, messages, _) = event {
                    return messages.contains { $0.text == "WS 新内容完整" }
                }
                return false
            }
        }
        #expect(wsSnapshot)

        // 旧 REST 最新页返回旧内容；不得覆盖 reducer 新状态
        _ = try await client.messagesPage(server: testKimiServer(), sessionID: "s1", cursor: nil)
        recorder.clearEvents()
        transport.push(#"{"type":"item.updated","session_id":"s1","agent_id":"main","turn_id":"t1","item_id":"a1","set":{"output":"x"}}"#)
        let keptWS = await ffWait {
            recorder.events.contains { event in
                if case let .snapshot(_, messages, _) = event {
                    return messages.contains { $0.text == "WS 新内容完整" }
                }
                return false
            }
        }
        #expect(keptWS, "旧 REST 页不得覆盖 reducer 中的新 WS 文本")
    }
}

// MARK: - I6 shareMarkdown

@Suite("FinalFix I6 Markdown 导出分页", .serialized)
@MainActor
struct FinalFixShareMarkdownTests {
    @Test("非选中会话按 nextCursor 分页最多 10 页、去重并提示截断范围")
    func shareMarkdownPaginatesUpToTenPages() async {
        let cursors = FFBox<[String?]>([])
        let api = FakeRemoteAPI()
        api.messagesHandler = { _, _, cursor in
            cursors.with { $0.append(cursor) }
            let pageIndex: Int
            let next: String?
            switch cursor {
            case nil: pageIndex = 0; next = "9"
            case "9": pageIndex = 1; next = "8"
            case "8": pageIndex = 2; next = "7"
            case "7": pageIndex = 3; next = "6"
            case "6": pageIndex = 4; next = "5"
            case "5": pageIndex = 5; next = "4"
            case "4": pageIndex = 6; next = "3"
            case "3": pageIndex = 7; next = "2"
            case "2": pageIndex = 8; next = "1"
            default: pageIndex = 9; next = "0"
            }
            var messages: [RemoteMessage] = []
            if pageIndex == 0 {
                messages.append(RemoteMessage(id: "m-new", role: .assistant, text: "最新回答", ordinal: 12))
                // 同一 id 在旧页也出现：应去重并保留最新页内容
                messages.append(RemoteMessage(id: "dup", role: .user, text: "重复-新", ordinal: 11))
            } else if pageIndex == 1 {
                messages.append(RemoteMessage(id: "dup", role: .user, text: "重复-旧", ordinal: 11))
                messages.append(RemoteMessage(id: "m-9", role: .user, text: "第9页", ordinal: 9))
            } else {
                messages.append(RemoteMessage(id: "m-\(10 - pageIndex)", role: .user, text: "第\(pageIndex)页", ordinal: 10 - pageIndex))
            }
            return RemoteMessagesPage(messages: messages, nextCursor: next)
        }
        let store = RemoteMonitorStore(
            server: testKimiServer(), api: api,
            cache: RemoteCache(root: FileManager.default.temporaryDirectory
                .appendingPathComponent("feral-finalfix-share-\(UUID().uuidString)")),
            defaults: ffDefaults(), persistServer: { _ in }, sleep: { _ in }
        )
        let session = ffSession("s-other", title: "导出会话")
        let markdown = await store.shareMarkdown(for: session)
        #expect(cursors.value.count == 10, "最多翻 10 页")
        #expect(cursors.value.first.map { $0 == nil } == true)
        #expect(markdown.contains("最新回答"))
        #expect(markdown.contains("第9页"))
        #expect(markdown.components(separatedBy: "重复-旧").count == 1)
        #expect(markdown.contains("重复-新"))
        #expect(markdown.contains("仅导出最近 10 页"))
        #expect(markdown.contains("仍有更早历史未包含"))
        // 旧页在前、最新页在后保持时间顺序
        if let oldRange = markdown.range(of: "第9页"),
           let newRange = markdown.range(of: "最新回答") {
            #expect(oldRange.lowerBound < newRange.lowerBound)
        } else {
            Issue.record("页码顺序缺失")
        }
    }

    @Test("单页无更多历史时不显示截断提示")
    func shareMarkdownSinglePageNoNotice() async {
        let api = FakeRemoteAPI()
        api.messagesHandler = { _, _, _ in
            RemoteMessagesPage(messages: [
                RemoteMessage(id: "m1", role: .user, text: "你好", ordinal: 1),
            ], nextCursor: nil)
        }
        let store = RemoteMonitorStore(
            server: testKimiServer(), api: api,
            cache: RemoteCache(root: FileManager.default.temporaryDirectory
                .appendingPathComponent("feral-finalfix-share1-\(UUID().uuidString)")),
            defaults: ffDefaults(), persistServer: { _ in }, sleep: { _ in }
        )
        let markdown = await store.shareMarkdown(for: ffSession())
        #expect(markdown.contains("你好"))
        #expect(!markdown.contains("仍有更早历史未包含"))
    }
}

// MARK: - C2 / I5 / M7 device management

private final class FFDeviceLoader: KimiDeviceLoading, @unchecked Sendable {
    var result: Result<KimiDeviceList, any Error> = .success(KimiDeviceList(devices: []))
    func devices() async throws -> KimiDeviceList { try result.get() }
}

private final class FFServerBox: @unchecked Sendable {
    var servers: [RemoteServer]
    init(_ servers: [RemoteServer] = []) { self.servers = servers }
}

@Suite("FinalFix C2/I5/M7 设备管理", .serialized)
@MainActor
struct FinalFixDeviceManagementTests {
    @Test("canRemove 保护值缺失但存在当前 Kimi 连接时 fail-closed")
    func canRemoveFailClosed() {
        #expect(!KimiDeviceAdminPolicy.canRemove(
            deviceID: "d2", currentDeviceID: nil, hasCurrentKimiConnection: true
        ))
        #expect(!KimiDeviceAdminPolicy.canRemove(
            deviceID: "d2", currentDeviceID: "   ", hasCurrentKimiConnection: true
        ))
        #expect(KimiDeviceAdminPolicy.canRemove(
            deviceID: "d2", currentDeviceID: "d1", hasCurrentKimiConnection: true
        ))
        #expect(!KimiDeviceAdminPolicy.canRemove(
            deviceID: "d1", currentDeviceID: "d1", hasCurrentKimiConnection: true
        ))
        #expect(KimiDeviceAdminPolicy.canRemove(
            deviceID: "d2", currentDeviceID: nil, hasCurrentKimiConnection: false
        ))
        #expect(!KimiDeviceAdminPolicy.canRemove(
            deviceID: "", currentDeviceID: "d1", hasCurrentKimiConnection: false
        ))
    }

    @Test("SettingSheet 当前设备从真实 server 列表解析，不依赖旧快照")
    func resolveCurrentDeviceIDFromServers() {
        let current = RemoteServer(
            id: "kimi-d2", name: "Studio", url: KimiRelay.origin, token: "",
            provider: .kimiCode, deviceID: "d2"
        )
        let staleSnapshot = [RemoteServer(
            id: "opencode-1", name: "OpenCode", url: "http://a:4096", token: "t"
        )]
        #expect(KimiDeviceAdminPolicy.resolvedCurrentDeviceID(
            currentComputerID: current.id, servers: [current]
        ) == "d2")
        #expect(KimiDeviceAdminPolicy.resolvedCurrentDeviceID(
            currentComputerID: current.id, primary: staleSnapshot, fallback: [current]
        ) == "d2")
        #expect(KimiDeviceAdminPolicy.resolvedCurrentDeviceID(
            currentComputerID: "opencode-1", servers: staleSnapshot
        ) == nil)
        #expect(KimiDeviceAdminPolicy.resolvedCurrentDeviceID(
            currentComputerID: nil, servers: [current]
        ) == nil)
    }

    @Test("Store 缺少 currentDeviceID 但上下文有当前 Kimi 连接时拒绝删除/停用")
    func storeFailClosedProtection() async {
        let loader = FFDeviceLoader()
        loader.result = .success(KimiDeviceList(devices: [
            KimiDevice(deviceID: "d1", alias: "Mac", status: "online"),
            KimiDevice(deviceID: "d2", alias: "Studio", status: "online"),
        ]))
        let deleteCalls = FFBox(0)
        let store = KimiDeviceStore(
            client: loader,
            renameDevice: { _, _ in },
            deleteDevice: { _ in deleteCalls.with { $0 += 1 } },
            deactivateDevice: { _ in deleteCalls.with { $0 += 1 } },
            currentDeviceContext: {
                KimiDeviceCurrentContext(deviceID: nil, hasCurrentKimiConnection: true)
            }
        )
        await store.load()
        let removed = await store.removeDevice(deviceID: "d2", currentDeviceID: nil)
        #expect(!removed)
        #expect(deleteCalls.value == 0)
        #expect(store.actionError == KimiDeviceAdminPolicy.currentDeviceProtectedMessage)
        let deactivated = await store.deactivateDevice(deviceID: "d2", currentDeviceID: nil)
        #expect(!deactivated)
        #expect(deleteCalls.value == 0)

        // 上下文能解析出当前设备 ID 时，针对该设备的删除同样拒绝
        let store2 = KimiDeviceStore(
            client: loader,
            renameDevice: { _, _ in },
            deleteDevice: { _ in deleteCalls.with { $0 += 1 } },
            deactivateDevice: { _ in deleteCalls.with { $0 += 1 } },
            currentDeviceContext: {
                KimiDeviceCurrentContext(deviceID: "d1", hasCurrentKimiConnection: true)
            }
        )
        await store2.load()
        let removedCurrent = await store2.removeDevice(deviceID: "d1", currentDeviceID: nil)
        #expect(!removedCurrent)
        #expect(deleteCalls.value == 0)
        let removedOther = await store2.removeDevice(deviceID: "d2", currentDeviceID: nil)
        #expect(removedOther)
        #expect(deleteCalls.value == 1)
    }

    @Test("ComputerHomeModel select/reload 同步 Keychain 的真实电脑列表")
    func computerHomeReloadsFromKeychain() throws {
        let service = "com.fi2zz.feral.remote-servers.finalfix.\(UUID().uuidString)"
        let store = RemoteServerStore(service: service)
        defer { try? KeychainStore.delete(service: service, account: "servers") }
        let defaults = UserDefaults(suiteName: "feral.finalfix.home.\(UUID().uuidString)")!
        let first = RemoteServer(
            id: "kimi-d1", name: "Mac", url: KimiRelay.origin, token: "",
            provider: .kimiCode, deviceID: "d1"
        )
        let second = RemoteServer(
            id: "kimi-d2", name: "Studio", url: KimiRelay.origin, token: "",
            provider: .kimiCode, deviceID: "d2"
        )
        try store.save([first])
        let statusAPI = FakeRemoteAPI()
        let model = ComputerHomeModel(
            serverStore: store, defaults: defaults,
            statusStore: RemoteComputerStatusStore(api: statusAPI)
        )
        model.start()
        #expect(model.computers.map(\.id) == [first.id])

        // 设备管理把新设备写入 Keychain 后调用父级 select：computers 必须立即一致
        try store.upsert(second)
        model.select(second)
        #expect(model.computers.map(\.id).contains(second.id))
        #expect(model.currentComputerID == second.id)
        #expect(model.currentComputer?.deviceID == "d2")

        // 改名后 reloadComputers 同步新名称
        var renamed = second
        renamed.name = "New Studio"
        try store.upsert(renamed)
        model.reloadComputers()
        #expect(model.computers.first { $0.id == second.id }?.name == "New Studio")

        // 移除当前设备后回退到剩余设备
        _ = try store.remove(id: second.id)
        model.reloadComputers()
        #expect(model.computers.map(\.id) == [first.id])
        #expect(model.currentComputerID == first.id)
        model.remove(second)
        #expect(!model.computers.contains { $0.id == second.id })
    }

    @Test("Store 设备管理优先走 KAP 本机代理（/remote-control/devices），传当前设备保护")
    func deviceManagementUsesKAPProxy() async throws {
        let loader = FFDeviceLoader()
        loader.result = .success(KimiDeviceList(devices: [
            KimiDevice(deviceID: "dev-self", alias: "Self", status: "online"),
            KimiDevice(deviceID: "dev-other", alias: "Other", status: "online"),
        ]))
        let saved = FFServerBox([testKimiServer(deviceID: "dev-self")])
        let providerCalls = FFBox(0)
        ffRespond(extra: { request in
            let path = request.url?.path ?? ""
            if path.contains("/api/v1/remote-control/devices"), request.httpMethod == "PATCH" || request.httpMethod == "DELETE" || path.hasSuffix("/deactivate") {
                return ffOK(#"{"ok":true}"#)
            }
            return nil
        })
        let store = KimiDeviceStore(
            client: loader,
            loadServers: { saved.servers },
            saveServers: { saved.servers = $0 },
            currentDeviceContext: {
                KimiDeviceCurrentContext(deviceID: "dev-self", hasCurrentKimiConnection: true)
            },
            activeRelayOriginProvider: { URL(string: KimiRelay.origin) },
            kimiClientProvider: { server in
                providerCalls.with { $0 += 1 }
                return ffClient(server: server)
            }
        )
        await store.load()

        let renamed = await store.renameDevice(deviceID: "dev-other", alias: "Renamed")
        #expect(renamed)
        let renameReq = try #require(MockRemoteServer.lastRequest)
        #expect(renameReq.httpMethod == "PATCH")
        #expect(renameReq.url?.path.hasSuffix("/api/v1/remote-control/devices/dev-other") == true)
        #expect(renameReq.url?.path.contains("/v1/remote/devices") != true)
        #expect(renameReq.url?.path.contains("::") != true)
        #expect(ffJSONBody(renameReq)?["alias"] as? String == "Renamed")

        // 当前连接设备被 Store 与 KAP 两层拦截（零请求）
        let before = MockRemoteServer.requests.count
        let removedSelf = await store.removeDevice(deviceID: "dev-self", currentDeviceID: nil)
        #expect(!removedSelf)
        #expect(MockRemoteServer.requests.count == before)

        let deactivated = await store.deactivateDevice(deviceID: "dev-other", currentDeviceID: "dev-self")
        #expect(deactivated)
        let deactivateReq = try #require(MockRemoteServer.lastRequest)
        #expect(deactivateReq.httpMethod == "POST")
        #expect(deactivateReq.url?.path.hasSuffix("/api/v1/remote-control/devices/dev-other/deactivate") == true)

        let removed = await store.removeDevice(deviceID: "dev-other", currentDeviceID: "dev-self")
        #expect(removed)
        let deleteReq = try #require(MockRemoteServer.lastRequest)
        #expect(deleteReq.httpMethod == "DELETE")
        #expect(deleteReq.url?.path.hasSuffix("/api/v1/remote-control/devices/dev-other") == true)
        #expect(providerCalls.value >= 3)
    }

    @Test("syncSavedServers 保留跨区与当前 Kimi server，仅清理同区非当前失效项")
    func syncPreservesCrossRegionAndCurrent() async {
        let loader = FFDeviceLoader()
        loader.result = .success(KimiDeviceList(devices: [
            KimiDevice(deviceID: "d-live", alias: "Live New", status: "online"),
        ]))
        let saved = FFServerBox([
            RemoteServer(
                id: "kimi-d-global", name: "Global", url: KimiRegion.global.relayOrigin,
                token: "", provider: .kimiCode, deviceID: "d-global"
            ),
            RemoteServer(
                id: "kimi-d-current", name: "Current", url: KimiRegion.mainland.relayOrigin,
                token: "", provider: .kimiCode, deviceID: "d-current"
            ),
            RemoteServer(
                id: "kimi-d-gone", name: "Gone", url: KimiRegion.mainland.relayOrigin,
                token: "", provider: .kimiCode, deviceID: "d-gone"
            ),
            RemoteServer(
                id: "kimi-d-live", name: "Old", url: KimiRegion.mainland.relayOrigin,
                token: "", provider: .kimiCode, deviceID: "d-live"
            ),
            RemoteServer(id: "oc-1", name: "OpenCode", url: "http://a:4096", token: "t"),
        ])
        let store = KimiDeviceStore(
            client: loader,
            loadServers: { saved.servers },
            saveServers: { saved.servers = $0 },
            currentDeviceContext: {
                KimiDeviceCurrentContext(deviceID: "d-current", hasCurrentKimiConnection: true)
            },
            activeRelayOriginProvider: { URL(string: KimiRegion.mainland.relayOrigin) }
        )
        await store.load()
        let ids = saved.servers.map(\.id)
        #expect(ids.contains("kimi-d-global"))
        #expect(ids.contains("kimi-d-current"))
        #expect(ids.contains("kimi-d-live"))
        #expect(ids.contains("oc-1"))
        #expect(!ids.contains("kimi-d-gone"))
        #expect(saved.servers.first { $0.id == "kimi-d-live" }?.name == "Live New")
    }
}

// MARK: - I2 / I7 prompt outbox skills & metadata

private func ffTempDir(_ label: String) -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("feral-finalfix-\(label)-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func ffEnvelope(code: Int, msg: String = "err") -> (Int, Data) {
    (200, Data("{\"code\":\(code),\"msg\":\"\(msg)\",\"data\":{}}".utf8))
}

@Suite("FinalFix I2/I7 技能 outbox 与 path metadata", .serialized)
@MainActor
struct FinalFixSkillOutboxTests {
    @Test("带参数技能发送成功走 outbox：skills+text 请求、清草稿记录历史、乐观气泡")
    func skillWithArgsSuccessUsesOutbox() async throws {
        let captured = FFBox<[(path: String, body: [String: Any]?)]>([])
        ffRespond(extra: { request in
            let path = request.url?.path ?? ""
            if path.contains("/prompts/"), request.httpMethod == "PUT" {
                captured.with { $0.append((path, ffJSONBody(request))) }
                return ffOK(#"{"prompt_id":"p-skill","status":"running"}"#)
            }
            return nil
        })
        let history = PromptHistoryStore(directory: ffTempDir("history-success"))
        let transport = FakeKimiTransport()
        let client = ffClient(transport: transport)
        let store = ffStore(client: client, promptHistoryStore: history)
        await store.connect()
        try #require(store.phase == .connected)
        await store.select("s1")
        defer { store.disconnect() }

        let skill = KimiSkill(
            name: "foo", description: "d", path: "/repo/.kimi/skills/foo/SKILL.md", source: "project"
        )
        let promptID = try await store.activateSkill(
            sessionID: "s1", skill: skill, args: "检查登录"
        )
        #expect(promptID == "p-skill")
        #expect(store.outbox.isEmpty)
        let request = try #require(captured.value.last)
        #expect(request.path.contains("/api/v1/sessions/s1/prompts/"))
        #expect(!request.path.contains("::"))
        let body = try #require(request.body)
        let skills = try #require(body["skills"] as? [[String: Any]])
        #expect(skills.count == 1)
        #expect(skills.first?["name"] as? String == "foo")
        #expect(skills.first?["path"] as? String == "/repo/.kimi/skills/foo/SKILL.md")
        #expect(skills.first?["args"] as? String == "检查登录")
        let content = try #require(body["content"] as? [[String: Any]])
        #expect(content.contains {
            $0["type"] as? String == "text"
                && (($0["text"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines) == "检查登录"
        })
        let bubble = try #require(store.messages.first { $0.role == .user && $0.text == "检查登录" })
        #expect(bubble.skillBadge == "foo")
        #expect(store.messages.contains { $0.role == .user && $0.text == "检查登录" })
        let entries = await history.entries(serverID: testKimiServer().id)
        #expect(entries.map(\.text) == ["检查登录"])
    }

    @Test("带参数技能失败（500/40415/40912）恢复 args、保留 outbox 并同 promptID 重试成功")
    func skillWithArgsFailureRestoresAndRetries() async throws {
        let modes: [(String, (Int, Data), Bool)] = [
            ("network-500", (500, Data(#"{"code":50001,"msg":"boom"}"#.utf8)), true),
            ("40415", ffEnvelope(code: 40415), false),
            ("40912", ffEnvelope(code: 40912), false),
        ]
        for (label, failure, expectPending) in modes {
            let success = FFBox(false)
            let captured = FFBox<[(path: String, body: [String: Any]?)]>([])
            ffRespond(extra: { request in
                let path = request.url?.path ?? ""
                if path.contains("/prompts/"), request.httpMethod == "PUT" {
                    captured.with { $0.append((path, ffJSONBody(request))) }
                    if success.value {
                        return ffOK(#"{"prompt_id":"p-retry","status":"running"}"#)
                    }
                    return failure
                }
                return nil
            })
            let history = PromptHistoryStore(directory: ffTempDir("history-\(label)"))
            let transport = FakeKimiTransport()
            let client = ffClient(transport: transport)
            let store = ffStore(
                client: client, promptHistoryStore: history, outboxRetryDelays: [60]
            )
            await store.connect()
            try #require(store.phase == .connected)
            await store.select("s1")

            let skill = KimiSkill(
                name: "foo", description: "d", path: "/repo/.kimi/skills/foo/SKILL.md",
                source: "project"
            )
            do {
                _ = try await store.activateSkill(
                    sessionID: "s1", skill: skill, args: "检查登录"
                )
                Issue.record("\(label): 失败应抛错")
            } catch {
                #expect(!error.localizedDescription.isEmpty)
            }
            let item = try #require(store.outbox.first)
            #expect(item.text == "检查登录")
            #expect(item.skills.first?.name == "foo")
            #expect(item.skills.first?.args == "检查登录")
            if expectPending {
                #expect(item.state == .pending)
            } else {
                #expect(item.state == .uncertain)
            }
            #expect(store.pendingDraftText?.contains("检查登录") == true)
            let persisted = store.cache.loadOutbox()
            #expect(persisted.first?.skills.first?.name == "foo")
            let first = try #require(captured.value.first)
            #expect(first.path.contains("/api/v1/sessions/s1/prompts/"))
            #expect(!first.path.contains("::"))
            #expect(first.body?["skills"] != nil)
            #expect((first.body?["content"] as? [[String: Any]])?.first?["text"] as? String == "检查登录")

            success.set(true)
            await store.retryOutbox(item.id)
            #expect(store.outbox.isEmpty, "\(label): 重试成功应清空 outbox")
            let last = try #require(captured.value.last)
            #expect(last.path == first.path, "\(label): 重试必须复用固定 promptID")
            #expect(last.body?["skills"] != nil)
            let entries = await history.entries(serverID: testKimiServer().id)
            #expect(entries.map(\.text) == ["检查登录"])
            store.disconnect()
            _ = await ffWait {
            let open = await client.liveStatusSnapshot().openRequested
            return open == false
        }
        }
    }

    @Test("带参数技能 sendDraft 失败通过 onDraftText 恢复草稿且乐观气泡保留")
    func skillDraftFailureRestoresCallback() async throws {
        ffRespond(extra: { request in
            let path = request.url?.path ?? ""
            if path.contains("/prompts/"), request.httpMethod == "PUT" {
                return ffEnvelope(code: 40415)
            }
            return nil
        })
        let transport = FakeKimiTransport()
        let client = ffClient(transport: transport)
        let store = ffStore(client: client, outboxRetryDelays: [60])
        await store.connect()
        try #require(store.phase == .connected)
        await store.select("s1")
        defer { store.disconnect() }

        let ref = KimiSkillRef(name: "foo", path: "/repo/.kimi/skills/foo/SKILL.md", args: "检查登录")
        var drafted: String?
        await store.sendDraft(
            RemoteSendDraft(sessionID: "s1", text: "检查登录", skills: [ref]),
            onDraftText: { drafted = $0 }
        )
        #expect(drafted == "检查登录")
        #expect(store.outbox.count == 1)
        #expect(store.outbox.first?.skills.first?.name == "foo")
        #expect(store.messages.contains { $0.role == .user && $0.skillBadge == "foo" })
    }

    @Test("path 文件引用写入 metadata.feral_file_paths，outbox 持久化重放与历史 mapper 恢复可点路径")
    func pathFileReferenceMetadata() async throws {
        let turnJSON = #"""
        {"turn_id":"t1","ordinal":1,"kind":"agent","status":"ended","items":[
          {"type":"user_message","item_id":"u1","placement":"opener","origin":{"kind":"user"},
           "text":"看文件","attachments":[{"kind":"file","name":"a.swift"}],
           "metadata":{"feral_file_paths":[{"name":"a.swift","path":"/repo/src/a.swift"}]}}
        ]}
        """#
        let turn = try JSONDecoder().decode(KimiTurn.self, from: Data(turnJSON.utf8))
        let mapped = KimiBridgeMapper.messages(from: [turn], rootSessionID: "s1")
        let user = try #require(mapped.first { $0.role == .user })
        #expect(user.files.first?.name == "a.swift")
        #expect(user.files.first?.path == "/repo/src/a.swift")

        let fail = FFBox(true)
        let captured = FFBox<[(path: String, body: [String: Any]?)]>([])
        ffRespond(extra: { request in
            let path = request.url?.path ?? ""
            if path.contains("/prompts/"), request.httpMethod == "PUT" {
                captured.with { $0.append((path, ffJSONBody(request))) }
                if fail.value {
                    return (500, Data(#"{"code":50001,"msg":"boom"}"#.utf8))
                }
                return ffOK(#"{"prompt_id":"p-file","status":"running"}"#)
            }
            return nil
        })
        let transport = FakeKimiTransport()
        let client = ffClient(transport: transport)
        let cache = RemoteCache(root: ffTempDir("path-cache"))
        let store = ffStore(client: client, cache: cache, outboxRetryDelays: [60])
        await store.connect()
        try #require(store.phase == .connected)
        await store.select("s1")
        defer { store.disconnect() }

        let file = RemoteFileReference(
            name: "a.swift", mime: "text/x-swift", path: "/repo/src/a.swift"
        )
        await store.sendDraft(RemoteSendDraft(
            sessionID: "s1", text: "看文件", files: [file]
        ))
        #expect(store.outbox.count == 1)
        let first = try #require(captured.value.first)
        #expect(first.path.contains("/api/v1/sessions/s1/prompts/"))
        #expect(!first.path.contains("::"))
        let metadata = try #require(first.body?["metadata"] as? [String: Any])
        let paths = try #require(metadata["feral_file_paths"] as? [[String: Any]])
        #expect(paths.count == 1)
        #expect(paths.first?["name"] as? String == "a.swift")
        #expect(paths.first?["path"] as? String == "/repo/src/a.swift")

        let persisted = cache.loadOutbox()
        #expect(persisted.count == 1)
        let persistedPaths = try #require(
            persisted.first?.metadata?["feral_file_paths"]?.arrayValue
        )
        #expect(persistedPaths.first?["path"]?.stringValue == "/repo/src/a.swift")
        #expect(persistedPaths.first?["name"]?.stringValue == "a.swift")

        let itemID = try #require(store.outbox.first?.id)
        fail.set(false)
        await store.retryOutbox(itemID)
        #expect(store.outbox.isEmpty)
        let last = try #require(captured.value.last)
        #expect(last.path == first.path)
        let replayMetadata = try #require(last.body?["metadata"] as? [String: Any])
        let replayPaths = try #require(replayMetadata["feral_file_paths"] as? [[String: Any]])
        #expect(replayPaths.first?["path"] as? String == "/repo/src/a.swift")
    }

    @Test("RemoteOutboxItem 旧 JSON 缺 skills/metadata 兼容解码")
    func outboxLegacyDecodeCompatible() throws {
        let old = #"{"id":"m1","sessionID":"s1","text":"hi"}"#
        let item = try JSONDecoder().decode(RemoteOutboxItem.self, from: Data(old.utf8))
        #expect(item.skills.isEmpty)
        #expect(item.metadata == nil)
        var newItem = item
        newItem.skills = [KimiSkillRef(name: "foo", path: "/p", args: "a")]
        newItem.metadata = ["feral_file_paths": .array([.object([
            "name": .string("a.swift"), "path": .string("/repo/a.swift"),
        ])])]
        let roundTrip = try JSONDecoder().decode(
            RemoteOutboxItem.self, from: JSONEncoder().encode(newItem)
        )
        #expect(roundTrip.skills == newItem.skills)
        #expect(roundTrip.metadata == newItem.metadata)
    }
}

// MARK: - I4 feedback slash command

@Suite("FinalFix I4 /feedback 命令", .serialized)
@MainActor
struct FinalFixFeedbackSlashTests {
    @Test("/feedback 解析、菜单与桥命令一致，绝不落入普通 prompt")
    func feedbackParsingAndMenuConsistency() async throws {
        #expect(KimiCommandRouter.parseSlashInput("/feedback")?.action == .feedback)
        #expect(KimiCommandRouter.parseSlashInput("/feedback 理由")?.action == .feedback)
        let sections = KimiCommandRouter.menuSections(skills: [], experimentalTower: false)
        let routerNames = Set(sections[0].items.map(\.title))
        #expect(routerNames.contains("/feedback"))
        ffRespond()
        let client = ffClient()
        let bridgeNames = Set(try await client.commands(server: testKimiServer()).map(\.name))
        #expect(routerNames == bridgeNames)
    }

    @Test("门控关闭/无回答时轻提示；有回答时走反馈入口且不发送字面量")
    func feedbackExecution() async throws {
        let promptCalls = FFBox(0)
        let feedbackPosts = FFBox(0)
        let extra: @Sendable (URLRequest) -> (Int, Data)? = { request in
            let path = request.url?.path ?? ""
            if path.contains("/prompts/") {
                promptCalls.with { $0 += 1 }
                return ffOK(#"{"prompt_id":"p","status":"running"}"#)
            }
            if path.hasSuffix("/api/v1/feedback"), request.httpMethod == "POST" {
                feedbackPosts.with { $0 += 1 }
                return (200, Data(#"{"code":0,"data":{"feedback_id":7}}"#.utf8))
            }
            return nil
        }

        // 门控关闭（capabilities.feedback=false）
        let (offStore, offClient, _) = try await ffReady(feedback: false, extra: extra)
        defer { offStore.disconnect() }
        offStore.handle(.snapshot(sessionID: "s1", messages: [
            RemoteMessage(id: "a1", role: .assistant, text: "回答", sourceTurnID: "t1"),
        ], hasMore: false))
        await offStore.sendDraft(RemoteSendDraft(sessionID: "s1", text: "/feedback"))
        #expect(promptCalls.value == 0)
        #expect(offStore.sendError != nil || offStore.commandNotice != nil)
        #expect(feedbackPosts.value == 0)
        offStore.disconnect()
        _ = await ffWait {
            let open = await offClient.liveStatusSnapshot().openRequested
            return open == false
        }

        // 门控开启但无 assistant 消息
        let (store, client, _) = try await ffReady(feedback: true, extra: extra)
        defer { store.disconnect() }
        let feedbackReady = await ffWait { store.canUseKimiFeedback }
        #expect(feedbackReady)
        await store.sendDraft(RemoteSendDraft(sessionID: "s1", text: "/feedback"))
        #expect(promptCalls.value == 0)
        #expect(store.sendError != nil || store.commandNotice != nil)
        #expect(!store.messages.contains { $0.text == "/feedback" })

        // 有最新 assistant 消息：触发反馈并请求打开详情，不发送普通 prompt
        store.handle(.snapshot(sessionID: "s1", messages: [
            RemoteMessage(id: "a1", role: .assistant, text: "回答", sourceTurnID: "t1"),
        ], hasMore: false))
        await store.sendDraft(RemoteSendDraft(sessionID: "s1", text: "/feedback"))
        #expect(promptCalls.value == 0)
        #expect(feedbackPosts.value == 1)
        #expect(store.kimiFeedbackState(sessionID: "s1", turnID: "t1") == .down(feedbackID: 7))
        #expect(store.pendingFeedbackDetailTurnID == "t1")
        #expect(store.outbox.isEmpty)
        store.disconnect()
        _ = await ffWait {
            let open = await client.liveStatusSnapshot().openRequested
            return open == false
        }
    }
}

// MARK: - M1 NotifyUser / M6 / M7 helpers

@Suite("FinalFix Minor 回归", .serialized)
@MainActor
struct FinalFixMinorTests {
    @Test("M1 NotifyUser 进度卡判定与包内 mapper 一致并跳过 .tool 事件")
    func notifyProgressConsistencyAndSkipTool() async throws {
        func notifyItem(status: String?, outcome: String?, output: String?) -> KimiItem {
            KimiItem(
                type: "tool_call", itemId: "n1", stepIndex: 0, name: "NotifyUser",
                outcome: outcome, status: status,
                input: .object(["message": .string("进展")]), output: output
            )
        }
        let cases: [(String?, String?, String?)] = [
            ("succeeded", nil, "自定义输出"),
            ("completed", nil, "自定义输出"),
            ("ended", nil, "自定义输出"),
            ("succeeded", nil, KimiToolPresenter.notifyUserReceipt),
            ("failed", nil, nil),
            ("interrupted", nil, nil),
            (nil, "interrupted", nil),
            ("running", nil, nil),
        ]
        for (status, outcome, output) in cases {
            let item = notifyItem(status: status, outcome: outcome, output: output)
            let turn = KimiTurn(
                turnId: "t1", ordinal: 1, kind: "agent", status: "running",
                items: [
                    KimiItem(type: "assistant_message", itemId: "a1", stepIndex: 0, text: "答"),
                    item,
                ]
            )
            let messages = KimiBridgeMapper.messages(from: [turn], rootSessionID: "s1")
            let renderedAsProgress = messages.contains { $0.kindHint == "notify_user" }
            #expect(renderedAsProgress == KimiBridgeMapper.isNotifyProgressItem(item),
                    "状态 \(String(describing: status))/\(String(describing: outcome)) 判定需与包 mapper 一致")
        }

        // 多段同 step + NotifyUser 卡：stepMessageID 与 snapshot id 一致
        let turn = KimiTurn(
            turnId: "t1", ordinal: 1, kind: "agent", status: "running",
            items: [
                KimiItem(type: "user_message", itemId: "u1", text: "问", origin: KimiOrigin(kind: "user"), placement: "opener"),
                KimiItem(type: "assistant_message", itemId: "a1", stepIndex: 0, text: "第一段"),
                notifyItem(status: "succeeded", outcome: nil, output: "自定义输出"),
                KimiItem(type: "assistant_message", itemId: "a2", stepIndex: 1, text: "第二段"),
            ]
        )
        let snapshot = KimiBridgeMapper.messages(from: [turn], rootSessionID: "s1")
        let first = try #require(snapshot.first { $0.text.contains("第一段") })
        #expect(KimiBridgeMapper.stepMessageID(turn: turn, itemID: "a1") == first.id)
        let notify = try #require(snapshot.first { $0.kindHint == "notify_user" })
        #expect(!first.tools.contains { $0.id == "n1" })
        #expect(notify.progressTitle == "进展" || notify.text.contains("进展"))

        // Live: NotifyUser 进度卡 tool_call 不广播 .tool
        ffRespond()
        let transport = FakeKimiTransport()
        let client = ffClient(transport: transport)
        let recorder = RemoteEventRecorder()
        let consumer = consumeRemoteEvents(client.events(server: testKimiServer()), into: recorder)
        defer {
            consumer.cancel()
            _Concurrency.Task { await client.stopLive() }
        }
        await client.focusSession("s1")
        let opened = await ffWait { transport.openCount >= 1 }
        #expect(opened)
        let turnsJSON = #"{"type":"turns","session_id":"s1","agent_id":"main","has_more":false,"turns":[{"turn_id":"t1","ordinal":1,"kind":"agent","status":"running","items":[{"type":"assistant_message","item_id":"a1","step_index":0,"text":"处理中"},{"type":"tool_call","item_id":"n1","step_index":0,"name":"NotifyUser","status":"succeeded","outcome":"completed","input":{"message":"进展"},"output":"自定义输出"}]}]}"#
        transport.push(turnsJSON)
        let notifySnapshot = await ffWait {
            recorder.events.contains { event in
                if case let .snapshot(_, messages, _) = event {
                    return messages.contains { $0.kindHint == "notify_user" }
                }
                return false
            }
        }
        #expect(notifySnapshot)
        recorder.clearEvents()
        transport.push(#"{"type":"item.started","session_id":"s1","agent_id":"main","turn_id":"t1","item":{"type":"tool_call","item_id":"n1","step_index":0,"name":"NotifyUser","status":"succeeded","outcome":"completed","input":{"message":"进展"},"output":"自定义输出"}}"#)
        try await Task.sleep(for: .milliseconds(120))
        let emittedTool = recorder.events.contains { event in
            if case let .tool(_, _, toolID, name, _, _, _, _) = event {
                return toolID == "n1" || name == "NotifyUser"
            }
            return false
        }
        #expect(!emittedTool, "NotifyUser 进度卡不应发 .tool 幽灵事件")
    }

    @Test("M6 AGENTS 编辑器失败清空文档并禁用保存")
    func agentsFailureClearsDocument() {
        let doc = KimiAgentsMDDocument.empty
        #expect(doc.path.isEmpty)
        #expect(doc.content.isEmpty)
        #expect(doc.revision.isEmpty)
        #expect(!KimiAgentsMDSupport.canSave(
            content: doc.content, revision: doc.revision, saving: false
        ))
    }
}
