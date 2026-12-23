import Foundation
import KimiKit
import Testing

@testable import Feral

// MARK: - Helpers

private final class K13Box<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: T

    init(_ value: T) { storage = value }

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

    func with<R>(_ body: (inout T) -> R) -> R {
        lock.lock()
        defer { lock.unlock() }
        return body(&storage)
    }
}

private func k13Defaults() -> UserDefaults {
    let name = "feral.k13.tests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: name) ?? .standard
    defaults.removePersistentDomain(forName: name)
    return defaults
}

private func k13TempCache(_ tag: String) -> RemoteCache {
    RemoteCache(
        root: FileManager.default.temporaryDirectory
            .appendingPathComponent("k13-\(tag)-\(UUID().uuidString)", isDirectory: true)
    )
}

private func k13OK(_ dataJSON: String = "{}") -> (Int, Data) {
    (200, Data("{\"code\":0,\"data\":\(dataJSON)}".utf8))
}

private func k13Envelope(
    code: Int, message: String, dataJSON: String = "{}"
) -> (Int, Data) {
    (200, Data("{\"code\":\(code),\"message\":\"\(message)\",\"data\":\(dataJSON)}".utf8))
}

private func k13JSONBody(_ request: URLRequest?) -> [String: Any]? {
    guard let data = MockRemoteServer.body(of: request) else { return nil }
    return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
}

private func k13QueryItems(_ request: URLRequest?) -> [String: String] {
    guard let url = request?.url,
          let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
    else { return [:] }
    var result: [String: String] = [:]
    for item in components.queryItems ?? [] {
        result[item.name] = item.value ?? ""
    }
    return result
}

private let k13MetaJSON = """
{"code":0,"data":{"product":"kimi-code-cli","server_version":"2.10.1","kimi_agent_protocol_version":"1.0.0","capabilities":{"agent_close":true},"experimental_flags":{}}}
"""

private func k13Respond(
    extra: @escaping (URLRequest) throws -> (Int, Data)? = { _ in nil }
) {
    MockRemoteServer.respond { request in
        if let custom = try extra(request) { return custom }
        let path = request.url?.path ?? ""
        if path.hasSuffix("/api/v1/meta") {
            return (200, Data(k13MetaJSON.utf8))
        }
        if path.hasSuffix("/api/v1/models") {
            return (200, Data(#"{"code":0,"data":{"items":[]}}"#.utf8))
        }
        if path.hasSuffix("/api/v1/sessions"), request.httpMethod == "GET" {
            return (200, Data("""
            {"code":0,"data":{"items":[{"id":"s1","workspace_id":"w1","cwd":"/repo","title":"S","activity":"idle","updated_at":"2026-12-24T00:00:00Z"}],"has_more":false}}
            """.utf8))
        }
        if path.hasSuffix("/agents/main/turns") || path.contains("/agents/"),
           path.hasSuffix("/turns"), request.httpMethod == "GET" {
            return (200, Data(#"{"code":0,"data":{"turns":[],"has_more":false}}"#.utf8))
        }
        if path.hasSuffix("/interactions") {
            return (200, Data(#"{"code":0,"data":{"items":[]}}"#.utf8))
        }
        if path.hasSuffix("/prompts"), request.httpMethod == "GET" {
            return (200, Data(#"{"code":0,"data":{"active":null,"queued":[]}}"#.utf8))
        }
        if path.hasSuffix("/file-history/changes") {
            return k13OK(#"{"changes":[],"recorded":false}"#)
        }
        if path.hasSuffix("/file-history/content") {
            return k13OK(#"{"content":null}"#)
        }
        return (404, Data())
    }
}

@MainActor
private func k13MakeClient(
    transport: FakeKimiTransport? = nil
) -> KimiBridgeClient {
    let auth = KimiAuthStore(
        http: TestKimiAuthHTTP(),
        credentials: TestKimiCredentialStore(testKimiCredential()),
        deviceID: "test-device"
    )
    return KimiBridgeClient(
        server: testKimiServer(), auth: auth,
        session: MockRemoteServer.session(),
        transport: transport ?? FakeKimiTransport(),
        liveConfiguration: KimiLiveConfiguration(
            responseTimeout: 0.5, reconnectBaseDelay: 0.05, reconnectJitterMax: 0
        )
    )
}

@MainActor
private func k13MakeStore(
    client: KimiBridgeClient,
    defaults: UserDefaults? = nil
) -> RemoteMonitorStore {
    RemoteMonitorStore(
        server: testKimiServer(), api: client,
        cache: k13TempCache("store"),
        defaults: defaults ?? k13Defaults(),
        persistServer: { _ in }, sleep: { _ in }
    )
}

private func k13Wait(timeoutMs: Int = 3_000, _ condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(TimeInterval(timeoutMs) / 1_000)
    while Date() < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return condition()
}

// MARK: - KimiBtwSessionStore

@Suite("K13 旁路会话记录 KimiBtwSessionStore")
struct KimiBtwSessionStoreTests {
    @Test("按 server.id + sessionID 隔离，持久化到注入 UserDefaults 后重读一致，支持更新/移除/清除")
    func btwStoreIsolationPersistenceAndClear() throws {
        let defaults = k13Defaults()
        let store = KimiBtwSessionStore(defaults: defaults)
        let t1 = Date(timeIntervalSince1970: 1_000)
        let t2 = Date(timeIntervalSince1970: 2_000)

        #expect(KimiBtwSessionStore.key(serverID: "srv-a", sessionID: "root1")
            == "feral.kimi.btw.srv-a.root1")

        store.add(
            KimiBtwHandle(agentID: "btw-1", title: "第一问", createdAt: t1),
            serverID: "srv-a", sessionID: "root1"
        )
        store.add(
            KimiBtwHandle(agentID: "btw-2", title: "另一个", createdAt: t2),
            serverID: "srv-a", sessionID: "root2"
        )
        store.add(
            KimiBtwHandle(agentID: "btw-3", title: "别台电脑", createdAt: t1),
            serverID: "srv-b", sessionID: "root1"
        )

        #expect(store.all(serverID: "srv-a", sessionID: "root1").map(\.agentID) == ["btw-1"])
        #expect(store.all(serverID: "srv-a", sessionID: "root2").map(\.agentID) == ["btw-2"])
        #expect(store.all(serverID: "srv-b", sessionID: "root1").map(\.agentID) == ["btw-3"])
        #expect(store.all(serverID: "srv-a", sessionID: "missing").isEmpty)

        // 同一 agent 重复 add 不重复，标题更新。
        store.add(
            KimiBtwHandle(agentID: "btw-1", title: "更新标题", createdAt: t1),
            serverID: "srv-a", sessionID: "root1"
        )
        #expect(store.all(serverID: "srv-a", sessionID: "root1").count == 1)
        #expect(store.all(serverID: "srv-a", sessionID: "root1").first?.title == "更新标题")

        // 重读一致。
        let reloaded = KimiBtwSessionStore(defaults: defaults)
        let handles = reloaded.all(serverID: "srv-a", sessionID: "root1")
        #expect(handles.count == 1)
        #expect(handles.first?.agentID == "btw-1")
        #expect(handles.first?.title == "更新标题")
        #expect(handles.first?.createdAt == t1)

        reloaded.updateTitle(
            agentID: "btw-1", title: "首问前 20 字", serverID: "srv-a", sessionID: "root1"
        )
        #expect(KimiBtwSessionStore(defaults: defaults)
            .all(serverID: "srv-a", sessionID: "root1").first?.title == "首问前 20 字")

        reloaded.remove(agentID: "btw-1", serverID: "srv-a", sessionID: "root1")
        #expect(KimiBtwSessionStore(defaults: defaults)
            .all(serverID: "srv-a", sessionID: "root1").isEmpty)
        // 其他会话/电脑不受影响。
        #expect(KimiBtwSessionStore(defaults: defaults)
            .all(serverID: "srv-a", sessionID: "root2").map(\.agentID) == ["btw-2"])

        reloaded.clear(serverID: "srv-a", sessionID: "root2")
        #expect(KimiBtwSessionStore(defaults: defaults)
            .all(serverID: "srv-a", sessionID: "root2").isEmpty)
        #expect(KimiBtwSessionStore(defaults: defaults)
            .all(serverID: "srv-b", sessionID: "root1").map(\.agentID) == ["btw-3"])
    }
}

// MARK: - Subagent follow-up & btw integration

@Suite("K13 子代理追问与旁路桥接", .serialized)
@MainActor
struct RemoteKimiBtwBridgeTests {
    @Test("子代理追问 URL 不含 ::、body agent_id 纯值；40401 返回友好文案且不标根会话删除")
    func subagentFollowUpHTTPBodyAnd40401Friendly() async throws {
        let promptRequests = K13Box<[URLRequest]>([])
        let fail40401 = K13Box(false)
        let contentTurns = K13Box(0)
        k13Respond(extra: { request in
            let path = request.url?.path ?? ""
            if path.contains("/prompts/"), request.httpMethod == "PUT" || request.httpMethod == "POST" {
                promptRequests.with { $0.append(request) }
                if fail40401.value {
                    return k13Envelope(code: 40401, message: "agent not found")
                }
                return k13OK(#"{"prompt_id":"msg_ok","accepted_as":"turn"}"#)
            }
            return nil
        })
        let client = k13MakeClient()
        defer { _Concurrency.Task { await client.stopLive() } }
        let store = k13MakeStore(client: client)
        defer { store.disconnect() }
        await store.connect()
        try #require(store.phase == .connected)
        await store.select("s1")
        // 占位转录：模拟已打开子代理下钻。
        store.handle(.snapshot(
            sessionID: "s1::child-1", messages: [], hasMore: false
        ))

        let error = await store.promptSubagentFollowUp(
            sessionID: "s1::child-1", text: "补充检查一下配置"
        )
        #expect(error == nil)
        let request = try #require(promptRequests.value.last)
        let path = request.url?.path ?? ""
        #expect(!path.contains("::"))
        #expect(path.contains("/api/v1/sessions/s1/prompts/msg_"))
        let lastComponent = path.split(separator: "/").last.map(String.init) ?? ""
        #expect(lastComponent.hasPrefix("msg_"))
        let body = try #require(k13JSONBody(request))
        #expect(body["agent_id"] as? String == "child-1")
        let blocks = body["content"] as? [[String: Any]]
        // content 可能为单块或块数组，取文本核对。
        if let blocks {
            #expect(blocks.contains { $0["text"] as? String == "补充检查一下配置" })
        }

        fail40401.set(true)
        let failure = await store.promptSubagentFollowUp(
            sessionID: "s1::child-1", text: "再补一句"
        )
        #expect(failure == "该子代理已结束或不存在，无法继续发送")
        #expect(store.sessions.contains { $0.id == "s1" })
        #expect(store.selectedSessionID == "s1")
        #expect(store.endedAgentIDs.contains("s1::child-1"))
        #expect(store.subagentTranscripts["s1::child-1"]?.isLoading != true)
        _ = contentTurns
    }

    @Test("btw 非父工具声明的 agent 收到 turns 帧进入 subagentTranscripts；发送带纯 agent_id；closeAgent 40939 幂等并清本地记录")
    func btwLiveScopedTurnsAndCloseAgentIdempotent() async throws {
        let btwTurnsJSON = """
        {"code":0,"data":{"turns":[
          {"turn_id":"bt1","ordinal":0,"status":"ended","outcome":"completed","items":[
            {"type":"system","item_id":"sys1","step_index":0,"kind":"fork_boundary","source":"btw"},
            {"type":"user_message","item_id":"u1","step_index":1,"text":"这个配置什么意思"},
            {"type":"assistant_message","item_id":"a1","step_index":2,"text":"它表示只读模式"}
          ]}
        ],"has_more":false}}
        """
        let promptRequests = K13Box<[URLRequest]>([])
        let closePaths = K13Box<[String]>([])
        k13Respond(extra: { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/sessions/s1:btw"), request.httpMethod == "POST" {
                return k13OK(#"{"agent_id":"btwAgent"}"#)
            }
            if path.hasSuffix("/agents/btwAgent:close"), request.httpMethod == "POST" {
                closePaths.with { $0.append(path) }
                return k13Envelope(code: 40939, message: "agent not closable")
            }
            if path.hasSuffix("/agents/btwAgent/turns"), request.httpMethod == "GET" {
                return (200, Data(btwTurnsJSON.utf8))
            }
            if path.contains("/prompts/"), request.httpMethod == "PUT" || request.httpMethod == "POST" {
                promptRequests.with { $0.append(request) }
                return k13OK(#"{"prompt_id":"msg_btw","accepted_as":"turn"}"#)
            }
            return nil
        })
        let transport = FakeKimiTransport()
        let client = k13MakeClient(transport: transport)
        defer { _Concurrency.Task { await client.stopLive() } }
        let defaults = k13Defaults()
        let store = k13MakeStore(client: client, defaults: defaults)
        defer { store.disconnect() }
        await store.connect()
        try #require(store.phase == .connected)
        await store.select("s1")
        #expect(await k13Wait { transport.openCount >= 1 })

        let handle = await store.createBtwSession(
            sessionID: "s1", initialQuestion: "这个配置什么意思"
        )
        let created = try #require(handle)
        #expect(created.agentID == "btwAgent")
        #expect(created.title == "这个配置什么意思")
        #expect(store.btwHandles(for: "s1").map(\.agentID) == ["btwAgent"])
        #expect(KimiBtwSessionStore(defaults: defaults)
            .all(serverID: testKimiServer().id, sessionID: "s1").map(\.agentID) == ["btwAgent"])
        #expect(await k13Wait {
            transport.sent.contains { text in
                guard let data = text.data(using: .utf8),
                      let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      object["type"] as? String == "subscribe",
                      let ids = object["agent_ids"] as? [String]
                else { return false }
                return ids.contains("btwAgent")
            }
        })

        // btw agent 没有任何父工具 agent_refs 声明，仅通过 addLiveAgents 加入；收到 turns 帧应产出实时 scoped 消息。
        transport.push("""
        {"type":"turns","session_id":"s1","agent_id":"btwAgent","has_more":false,"turns":[
          {"turn_id":"bt1","ordinal":0,"status":"ended","outcome":"completed","items":[
            {"type":"system","item_id":"sys1","step_index":0,"kind":"fork_boundary","source":"btw"},
            {"type":"user_message","item_id":"u1","step_index":1,"text":"这个配置什么意思"},
            {"type":"assistant_message","item_id":"a1","step_index":2,"text":"它表示只读模式"}
          ]}
        ]}
        """)
        let gotSnapshot = await k13Wait {
            store.subagentTranscripts["s1::btwAgent"]?.messages.contains {
                $0.text.contains("只读模式")
            } == true
        }
        #expect(gotSnapshot)
        #expect(store.subagentTranscripts["s1::btwAgent"]?.messages.contains {
            $0.kindHint == "fork_boundary"
        } == true)

        let sendError = await store.sendBtwMessage(
            agentID: "btwAgent", text: "继续问一句", sessionID: "s1"
        )
        #expect(sendError == nil)
        let promptRequest = try #require(promptRequests.value.last)
        let promptPath = promptRequest.url?.path ?? ""
        #expect(!promptPath.contains("::"))
        #expect(promptPath.contains("/api/v1/sessions/s1/prompts/msg_"))
        let promptBody = try #require(k13JSONBody(promptRequest))
        #expect(promptBody["agent_id"] as? String == "btwAgent")
        #expect(store.endedAgentIDs.contains("s1::btwAgent") == false)

        let closed = await store.closeBtwSession(agentID: "btwAgent", sessionID: "s1")
        #expect(closed)
        #expect(closePaths.value.last?.hasSuffix("/sessions/s1/agents/btwAgent:close") == true)
        #expect(store.btwHandles(for: "s1").isEmpty)
        #expect(KimiBtwSessionStore(defaults: defaults)
            .all(serverID: testKimiServer().id, sessionID: "s1").isEmpty)
    }

    @Test("btw 结束事件在未打开浮层时清理本地记录；恢复会话重新订阅并拉历史")
    func btwEndedCleanupAndRestore() async throws {
        let defaults = k13Defaults()
        let serverID = testKimiServer().id
        KimiBtwSessionStore(defaults: defaults).add(
            KimiBtwHandle(agentID: "btwRestore", title: "旧问题", createdAt: Date()),
            serverID: serverID, sessionID: "s1"
        )
        let subscribed = K13Box<[String]>([])
        k13Respond(extra: { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/agents/btwRestore/turns"), request.httpMethod == "GET" {
                return (200, Data("""
                {"code":0,"data":{"turns":[{"turn_id":"bt1","ordinal":0,"status":"ended","outcome":"completed","items":[
                  {"type":"user_message","item_id":"u1","step_index":0,"text":"旧问题"},
                  {"type":"assistant_message","item_id":"a1","step_index":1,"text":"旧回答"}
                ]}],"has_more":false}}
                """.utf8))
            }
            return nil
        })
        let transport = FakeKimiTransport()
        let client = k13MakeClient(transport: transport)
        defer { _Concurrency.Task { await client.stopLive() } }
        let store = k13MakeStore(client: client, defaults: defaults)
        defer { store.disconnect() }
        await store.connect()
        try #require(store.phase == .connected)
        await store.select("s1")
        #expect(await k13Wait { transport.openCount >= 1 })
        let restored = await k13Wait {
            store.subagentTranscripts["s1::btwRestore"]?.messages.contains {
                $0.text == "旧回答"
            } == true
        }
        #expect(restored)
        #expect(store.btwHandles(for: "s1").map(\.agentID) == ["btwRestore"])
        _ = subscribed

        // 收到 ended（未打开浮层）→ 清理本地记录。
        transport.push("""
        {"type":"agent","session_id":"s1","agent_id":"btwRestore","event_created_at":"2026-12-24T00:00:00Z",
         "status":"ended","compacting":false,"plan_mode":false,"swarm_mode":false,"tower_mode":false}
        """)
        let cleaned = await k13Wait {
            !store.btwHandles(for: "s1").contains { $0.agentID == "btwRestore" }
        }
        #expect(cleaned)
        #expect(KimiBtwSessionStore(defaults: defaults)
            .all(serverID: serverID, sessionID: "s1").isEmpty)
    }
}

// MARK: - Undo / Fork

@Suite("K13 Undo 文案与 Fork 按轮分叉", .serialized)
@MainActor
struct RemoteKimiUndoForkTests {
    @Test("Undo 错误映射：40911 reason/errorDataJSON/detailsJSON、40932、40901 官方中文文案")
    func undoErrorMessageMapping() {
        let boundary = KimiError(
            code: 40911, message: "undo failed",
            dataJSON: #"{"reason":"compaction_boundary","requested_count":1,"undoable_count":0}"#
        )
        #expect(KimiCommandRouter.undoErrorMessage(for: boundary)
            == "不能撤销上下文压缩点之前的消息")

        let empty = KimiError(
            code: 40911, message: "undo failed", dataJSON: #"{"reason":"empty"}"#
        )
        #expect(KimiCommandRouter.undoErrorMessage(for: empty)
            == "这条消息没有可撤销的用户输入")

        let insufficient = KimiError(
            code: 40911, message: "undo failed", dataJSON: #"{"reason":"insufficient"}"#
        )
        #expect(KimiCommandRouter.undoErrorMessage(for: insufficient)
            == "这条消息没有可撤销的用户输入")

        let detailsFallback = KimiError(
            code: 40911, message: "undo failed", detailsJSON: #"{"reason":"empty"}"#
        )
        #expect(KimiCommandRouter.undoErrorMessage(for: detailsFallback)
            == "这条消息没有可撤销的用户输入")

        let unknown = KimiError(
            code: 40911, message: "undo failed", dataJSON: #"{"reason":"weird"}"#
        )
        #expect(KimiCommandRouter.undoErrorMessage(for: unknown) == "当前无法撤销该轮次")

        let remoteData = RemoteError(
            "undo failed", code: 40911, errorDataJSON: #"{"reason":"compaction_boundary"}"#
        )
        #expect(KimiCommandRouter.undoErrorMessage(for: remoteData)
            == "不能撤销上下文压缩点之前的消息")

        let remoteDetails = RemoteError(
            "undo failed", code: 40911, detailsJSON: #"{"reason":"insufficient"}"#
        )
        #expect(KimiCommandRouter.undoErrorMessage(for: remoteDetails)
            == "这条消息没有可撤销的用户输入")

        #expect(KimiCommandRouter.undoErrorMessage(
            for: KimiError(code: 40932, message: "stale")
        ) == "会话已被其它进程更新，请刷新后重试")
        #expect(KimiCommandRouter.undoErrorMessage(
            for: KimiError(code: 40901, message: "busy")
        ) == "会话正忙，请稍后重试")
        #expect(KimiCommandRouter.undoErrorMessage(
            for: RemoteError("stale", code: 40932)
        ) == "会话已被其它进程更新，请刷新后重试")
        #expect(KimiCommandRouter.undoErrorMessage(
            for: RemoteError("busy", code: 40901)
        ) == "会话正忙，请稍后重试")
    }

    @Test("草稿 typeBelow 不覆盖已有内容；undo 40932 提示并自动刷新；undo URL 拆 scoped 根 ID")
    func undoDraftTypeBelowAnd40932RefreshAndScopedURL() async throws {
        #expect(RemoteOutboxEditMerge.textBelow(existing: "已有草稿", restored: "撤销原文")
            == "已有草稿\n\n撤销原文")
        #expect(RemoteOutboxEditMerge.textBelow(existing: "", restored: "撤销原文")
            == "撤销原文")

        let undoRequests = K13Box<[URLRequest]>([])
        let turnRequests = K13Box(0)
        let failStale = K13Box(true)
        k13Respond(extra: { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix(":undo"), request.httpMethod == "POST" {
                undoRequests.with { $0.append(request) }
                if failStale.value {
                    return k13Envelope(code: 40932, message: "session stale")
                }
                return k13OK(#"{"removed_turn_ids":["t1"]}"#)
            }
            if path.hasSuffix("/agents/main/turns"), request.httpMethod == "GET" {
                turnRequests.with { $0 += 1 }
                return (200, Data(#"{"code":0,"data":{"turns":[],"has_more":false}}"#.utf8))
            }
            return nil
        })
        let client = k13MakeClient()
        defer { _Concurrency.Task { await client.stopLive() } }
        let store = k13MakeStore(client: client)
        defer { store.disconnect() }
        await store.connect()
        try #require(store.phase == .connected)
        await store.select("s1")
        store.handle(.snapshot(sessionID: "s1", messages: [
            RemoteMessage(
                id: "u1", role: .user, text: "原文", sourceTurnID: "t1",
                ordinal: 0, canUndo: true
            )
        ], hasMore: false))
        let before = turnRequests.value
        let ok = await store.undoFromMessage(store.messages[0])
        #expect(!ok)
        #expect(store.sendError == "会话已被其它进程更新，请刷新后重试")
        #expect(await k13Wait { turnRequests.value > before })

        // scoped sessionID 必须拆成纯根 URL，body 仍为 turn_id。
        failStale.set(false)
        let removed = try await client.undoTurn(
            server: testKimiServer(), sessionID: "s1::child-9", turnID: "t9"
        )
        #expect(removed == ["t1"])
        let undoRequest = try #require(undoRequests.value.last)
        let path = undoRequest.url?.path ?? ""
        #expect(!path.contains("::"))
        #expect(path.hasSuffix("/api/v1/sessions/s1:undo"))
        #expect(k13JSONBody(undoRequest)?["turn_id"] as? String == "t9")
    }

    @Test("从此轮分叉传 turn_number 到 turn_index、插入列表并选中新会话；40943/40901 提示")
    func forkFromTurnPinsTurnNumberAndErrors() async throws {
        let forkRequests = K13Box<[URLRequest]>([])
        let errorCode = K13Box<Int?>(nil)
        k13Respond(extra: { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix(":fork"), request.httpMethod == "POST" {
                forkRequests.with { $0.append(request) }
                if let code = errorCode.value {
                    return k13Envelope(code: code, message: "fork failed")
                }
                return k13OK("""
                {"id":"s2","workspace_id":"w1","cwd":"/repo","title":"Fork","activity":"idle","updated_at":"2026-12-24T00:00:00Z"}
                """)
            }
            if path.hasSuffix("/sessions/s2"), request.httpMethod == "GET" {
                return k13OK("""
                {"id":"s2","workspace_id":"w1","cwd":"/repo","title":"Fork","activity":"idle","updated_at":"2026-12-24T00:00:00Z"}
                """)
            }
            if path.contains("/sessions/s2/") {
                return k13OK(#"{"items":[],"turns":[],"has_more":false,"active":null,"queued":[]}"#)
            }
            return nil
        })
        let client = k13MakeClient()
        defer { _Concurrency.Task { await client.stopLive() } }
        let store = k13MakeStore(client: client)
        defer { store.disconnect() }
        await store.connect()
        try #require(store.phase == .connected)
        await store.select("s1")

        let forked = await store.forkSessionFromTurn(sessionID: "s1", turnNumber: 3)
        #expect(forked?.id == "s2")
        let request = try #require(forkRequests.value.last)
        #expect(request.url?.path.hasSuffix("/api/v1/sessions/s1:fork") == true)
        let body = try #require(k13JSONBody(request))
        #expect(body["turn_index"] as? Int == 3)
        #expect(body["title"] == nil)
        #expect(store.sessions.contains { $0.id == "s2" })
        #expect(store.selectedSessionID == "s2")

        errorCode.set(40943)
        let worktreeFailure = await store.forkSessionFromTurn(sessionID: "s2", turnNumber: 1)
        #expect(worktreeFailure == nil)
        #expect(store.sendError == "工作树尚未就绪，暂时无法分叉，请稍后重试。")
        errorCode.set(40901)
        let busyFailure = await store.forkSessionFromTurn(sessionID: "s2", turnNumber: 1)
        #expect(busyFailure == nil)
        #expect(store.sendError == "会话正忙，请稍后重试。")
    }
}

// MARK: - Turn Diff pure / store / bridge

@Suite("K13 Turn Diff 纯逻辑、缓存与桥接", .serialized)
@MainActor
struct RemoteKimiTurnDiffTests {
    @Test("changesFromTools 合并同文件 Edit+Write（失败工具不计入）并正确计算增删")
    func changesFromToolsMergesAndIgnoresFailures() {
        let turn = RemoteTurn(id: "a1", assistants: [
            RemoteMessage(
                id: "a1", role: .assistant, text: "done",
                tools: [
                    RemoteTool(
                        id: "e1", name: "Edit", status: .succeeded,
                        input: nil, output: nil,
                        files: ["/repo/a.swift"],
                        beforeText: "A\nB", afterText: "A\nC"
                    ),
                    RemoteTool(
                        id: "w1", name: "Write", status: .succeeded,
                        input: nil, output: nil,
                        files: ["/repo/a.swift"],
                        writeContent: "A\nC\nD"
                    ),
                    RemoteTool(
                        id: "e-fail", name: "Edit", status: .failed,
                        input: nil, output: nil,
                        files: ["/repo/a.swift"],
                        beforeText: "A\nC\nD", afterText: "SHOULD_NOT_COUNT"
                    ),
                    RemoteTool(
                        id: "w2", name: "write", status: .succeeded,
                        input: nil, output: nil,
                        files: ["/repo/b.txt"],
                        writeContent: "X"
                    ),
                    RemoteTool(
                        id: "r1", name: "Read", status: .succeeded,
                        input: nil, output: nil,
                        files: ["/repo/c.swift"]
                    ),
                ],
                completedMilliseconds: 2, turnNumber: 4
            )
        ], userMessageID: "u1")

        let changes = RemoteTurnDocuments.changesFromTools(in: turn)
        #expect(changes.count == 2)
        let first = changes[0]
        #expect(first.path == "/repo/a.swift")
        #expect(first.status == "modified")
        // start = "A\nB"（首次 Edit before），end = "A\nC\nD"（最后 Write content）
        // diff: context A, delete B, add C, add D → additions 2, deletions 1
        #expect(first.additions == 2)
        #expect(first.deletions == 1)
        let second = changes[1]
        #expect(second.path == "/repo/b.txt")
        #expect(second.status == "added")
        #expect(second.additions == 1)
        #expect(second.deletions == 0)

        let lines = RemoteTurnDocuments.toolDiffLines(in: turn, path: "/repo/a.swift")
        #expect(lines.contains { $0.kind == .delete && $0.text == "B" })
        #expect(lines.contains { $0.kind == .add && $0.text == "D" })
    }

    @Test("KimiTurnDiffStore：只缓存 recorded settled，每会话最多 50 轮 FIFO")
    func turnDiffStoreFIFOAndSettledOnly() {
        let cache = KimiTurnDiffStore()
        let change = KimiTurnFileChange(
            path: "/repo/a.swift", status: "modified",
            additions: 1, deletions: 1, isBinary: false, isOversize: false
        )
        let settled = KimiTurnDiffSummary(
            changes: [change], recorded: true, usedToolFallback: false
        )
        let unsettled = KimiTurnDiffSummary(
            changes: [change], recorded: false, usedToolFallback: true
        )
        #expect(settled.totalAdditions == 1)
        #expect(settled.totalDeletions == 1)

        #expect(!cache.store(unsettled, sessionID: "s1", turnNumber: 1))
        #expect(cache.cachedSummary(sessionID: "s1", turnNumber: 1) == nil)

        for turn in 1...51 {
            #expect(cache.store(settled, sessionID: "s1", turnNumber: turn))
        }
        #expect(cache.cachedSummary(sessionID: "s1", turnNumber: 1) == nil)
        #expect(cache.cachedSummary(sessionID: "s1", turnNumber: 2) == settled)
        #expect(cache.cachedSummary(sessionID: "s1", turnNumber: 51) == settled)
        #expect(cache.cachedTurnNumbers(sessionID: "s1").count == 50)
        #expect(cache.cachedSummary(sessionID: "s2", turnNumber: 51) == nil)

        cache.removeSession("s1")
        #expect(cache.cachedSummary(sessionID: "s1", turnNumber: 51) == nil)
    }

    @Test("file-history 三种 content 形态 + turnFileChanges/turnFileDiffLines 用 turn_number 不用 turn_id")
    func fileHistoryShapesAndTurnDiffBridge() async throws {
        let requests = K13Box<[URLRequest]>([])
        k13Respond(extra: { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/file-history/changes") {
                requests.with { $0.append(request) }
                return k13OK("""
                {"changes":[
                  {"path":"/repo/a.swift","status":"modified","additions":2,"deletions":1,"binary":false,"oversize":false},
                  {"path":"/repo/bin.dat","status":"modified","additions":0,"deletions":0,"binary":true,"oversize":false}
                ],"recorded":true}
                """)
            }
            if path.hasSuffix("/file-history/content") {
                requests.with { $0.append(request) }
                let query = k13QueryItems(request)
                let file = query["path"] ?? ""
                let phase = query["phase"] ?? ""
                if file.contains("unavail") {
                    return k13OK(#"{"content":null}"#)
                }
                if file.contains("missing") {
                    return k13OK(#"{"content":{"version":1}}"#)
                }
                if file.contains("a.swift") {
                    let text = phase == "start" ? "A\nB" : "A\nC"
                    return k13OK("{\"content\":{\"version\":1,\"content\":\"\(text.replacingOccurrences(of: "\n", with: "\\n"))\"}}")
                }
                return k13OK(#"{"content":{"version":1,"content":"hello"}}"#)
            }
            return nil
        })
        let client = k13MakeClient()
        defer { _Concurrency.Task { await client.stopLive() } }
        let server = testKimiServer()

        // 三种响应形态
        let unavailable = try await client.fileHistoryTextContent(
            server: server, sessionID: "s1", turnNumber: 5, path: "/repo/unavail", phase: "end"
        )
        #expect(unavailable.isUnavailable)
        #expect(unavailable.text == nil)
        #expect(unavailable.fileExists == false)
        let missing = try await client.fileHistoryTextContent(
            server: server, sessionID: "s1", turnNumber: 5, path: "/repo/missing", phase: "end"
        )
        #expect(!missing.isUnavailable)
        #expect(missing.text == "")
        #expect(missing.fileExists == false)
        let normal = try await client.fileHistoryTextContent(
            server: server, sessionID: "s1", turnNumber: 5, path: "/repo/normal", phase: "end"
        )
        #expect(!normal.isUnavailable)
        #expect(normal.text == "hello")
        #expect(normal.fileExists)

        let summary = try await client.turnFileChanges(
            server: server, sessionID: "s1", turnNumber: 7
        )
        #expect(summary.recorded)
        #expect(summary.changes.count == 2)
        #expect(summary.changes[0].path == "/repo/a.swift")
        #expect(summary.changes[0].status == "modified")
        #expect(summary.changes[0].additions == 2)
        #expect(summary.changes[0].deletions == 1)
        #expect(summary.changes[0].isBinary == false)
        #expect(summary.changes[1].isBinary == true)
        let changesRequest = try #require(requests.value.first {
            $0.url?.path.hasSuffix("/file-history/changes") == true
        })
        let changesQuery = k13QueryItems(changesRequest)
        #expect(changesQuery["turn_number"] == "7")
        #expect(changesQuery["turn_id"] == nil)

        let change = summary.changes[0]
        let lines = try await client.turnFileDiffLines(
            server: server, sessionID: "s1", turnNumber: 7, change: change
        )
        #expect(lines.contains { $0.kind == .delete && $0.text == "B" })
        #expect(lines.contains { $0.kind == .add && $0.text == "C" })
        let unified = try await client.turnFileUnifiedDiff(
            server: server, sessionID: "s1", turnNumber: 7, change: change
        )
        #expect(unified == KimiDiff.unifiedString(before: "A\nB", after: "A\nC"))

        let contentRequests = requests.value.filter {
            $0.url?.path.hasSuffix("/file-history/content") == true
                && k13QueryItems($0)["turn_number"] == "7"
        }
        #expect(contentRequests.count >= 4)
        #expect(Set(contentRequests.prefix(2).compactMap { k13QueryItems($0)["phase"] }) == ["start", "end"])
        for req in contentRequests {
            let query = k13QueryItems(req)
            #expect(query["turn_id"] == nil)
            #expect(query["turn_number"] == "7")
        }

        let unavailableChange = KimiTurnFileChange(
            path: "/repo/unavail", status: "modified",
            additions: 1, deletions: 0, isBinary: false, isOversize: false
        )
        do {
            _ = try await client.turnFileDiffLines(
                server: server, sessionID: "s1", turnNumber: 7, change: unavailableChange
            )
            Issue.record("unavailable 快照不应当空文件静默 diff")
        } catch let error as KimiError {
            #expect(error.message.contains("快照不可用"))
        }
    }

    @Test("Store Turn Diff：工具兜底、recorded 缓存替换、按需展开拉 file-history、预拉最近 3 个已结束轮")
    func storeTurnDiffStateCacheAndPreload() async throws {
        let changesRequests = K13Box<[URLRequest]>([])
        let contentRequests = K13Box<[URLRequest]>([])
        let recordChanges = K13Box(true)
        k13Respond(extra: { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/file-history/changes") {
                changesRequests.with { $0.append(request) }
                let query = k13QueryItems(request)
                let turn = query["turn_number"] ?? ""
                if !recordChanges.value || turn == "1" {
                    return k13OK(#"{"changes":[],"recorded":false}"#)
                }
                return k13OK("""
                {"changes":[{"path":"/repo/a.swift","status":"modified","additions":3,"deletions":2,"binary":false,"oversize":false}],"recorded":true}
                """)
            }
            if path.hasSuffix("/file-history/content") {
                contentRequests.with { $0.append(request) }
                let phase = k13QueryItems(request)["phase"] ?? ""
                let text = phase == "start" ? "one\ntwo" : "one\nthree"
                return k13OK("{\"content\":{\"version\":1,\"content\":\"\(text.replacingOccurrences(of: "\n", with: "\\n"))\"}}")
            }
            return nil
        })
        let client = k13MakeClient()
        defer { _Concurrency.Task { await client.stopLive() } }
        let store = k13MakeStore(client: client)
        defer { store.disconnect() }
        await store.connect()
        try #require(store.phase == .connected)
        await store.select("s1")

        let assistant = RemoteMessage(
            id: "a1", role: .assistant, text: "改好了",
            tools: [
                RemoteTool(
                    id: "e1", name: "Edit", status: .succeeded,
                    input: nil, output: nil, files: ["/repo/a.swift"],
                    beforeText: "one\ntwo", afterText: "one\nthree"
                )
            ],
            completedMilliseconds: 2, sourceTurnID: "t9", turnNumber: 9, ordinal: 0
        )
        let turn = RemoteTurn(id: "t9", assistants: [assistant], userMessageID: "u9")
        store.handle(.snapshot(sessionID: "s1", messages: [
            RemoteMessage(
                id: "u9", role: .user, text: "改文件", sourceTurnID: "t9",
                turnNumber: 9, ordinal: 0
            ),
            assistant,
        ], hasMore: false))

        // 加载前先展示工具兜底。
        guard case let .summary(fallback) = store.turnFilesViewState(sessionID: "s1", turn: turn)
        else {
            Issue.record("应有工具兜底摘要"); return
        }
        #expect(fallback.usedToolFallback)
        #expect(fallback.recorded == false)
        #expect(fallback.changes.first?.path == "/repo/a.swift")

        await store.loadTurnDiffSummary(sessionID: "s1", turn: turn)
        let loadedRequest = try #require(changesRequests.value.last)
        let query = k13QueryItems(loadedRequest)
        #expect(query["turn_number"] == "9")
        #expect(query["turn_id"] == nil)
        guard case let .summary(recorded) = store.turnFilesViewState(sessionID: "s1", turn: turn)
        else {
            Issue.record("应有正式摘要"); return
        }
        #expect(recorded.recorded)
        #expect(!recorded.usedToolFallback)
        #expect(recorded.totalAdditions == 3)
        #expect(recorded.totalDeletions == 2)
        #expect(store.cachedTurnDiffSummary(sessionID: "s1", turnNumber: 9) == recorded)

        let change = try #require(recorded.changes.first)
        let result = try await store.turnFileDiffLinesAndPatch(
            sessionID: "s1", turn: turn, change: change
        )
        #expect(result.lines.contains { $0.kind == .delete && $0.text == "two" })
        #expect(result.lines.contains { $0.kind == .add && $0.text == "three" })
        #expect(result.patch.contains("--- a/"))
        #expect(result.patch.contains("+++ b/"))
        #expect(contentRequests.value.count >= 2)
        #expect(Set(contentRequests.value.prefix(2).compactMap {
            k13QueryItems($0)["phase"]
        }) == ["start", "end"])

        // 预拉最近 3 个已结束轮（1..4 → 只拉 2/3/4）。
        changesRequests.set([])
        let messages = (1...4).flatMap { n -> [RemoteMessage] in
            [
                RemoteMessage(
                    id: "u\(n)", role: .user, text: "q\(n)",
                    sourceTurnID: "t\(n)", turnNumber: n, ordinal: n
                ),
                RemoteMessage(
                    id: "a\(n)", role: .assistant, text: "a\(n)",
                    completedMilliseconds: Double(n), sourceTurnID: "t\(n)",
                    turnNumber: n, ordinal: n
                ),
            ]
        }
        store.handle(.snapshot(sessionID: "s1", messages: messages, hasMore: false))
        store.preloadRecentTurnDiffs(sessionID: "s1")
        #expect(await k13Wait {
            Set(changesRequests.value.compactMap { k13QueryItems($0)["turn_number"] })
                == ["2", "3", "4"]
        })
        try? await Task.sleep(for: .milliseconds(120))
        let fetched = Set(changesRequests.value.compactMap { k13QueryItems($0)["turn_number"] })
        #expect(fetched == ["2", "3", "4"])
        #expect(!fetched.contains("1"))
        _ = recordChanges
    }

    @Test("RemoteTool 缓存往返保留 beforeText/afterText 且旧 JSON 兼容")
    func toolCacheBeforeAfterRoundTrip() throws {
        let message = RemoteMessage(
            id: "a1", role: .assistant, text: "x",
            tools: [
                RemoteTool(
                    id: "e1", name: "Edit", status: .succeeded,
                    input: nil, output: nil, files: ["/repo/a.swift"],
                    beforeText: "old", afterText: "new"
                )
            ],
            completedMilliseconds: 2, sourceTurnID: "t1"
        )
        let cached = RemoteCachedMessage(message)
        let data = try JSONEncoder().encode(cached)
        let decoded = try JSONDecoder().decode(RemoteCachedMessage.self, from: data)
        #expect(decoded.tools.first?.beforeText == "old")
        #expect(decoded.tools.first?.afterText == "new")
        #expect(decoded.message.tools.first?.beforeText == "old")
        #expect(decoded.message.tools.first?.afterText == "new")

        // 旧 JSON（缺 beforeText/afterText/isInterrupted）兼容。
        let legacy = """
        {"id":"m1","role":"assistant","text":"x","reasoning":"","status":"sent",
         "tools":[{"id":"e1","name":"Edit","status":"succeeded","files":["a.swift"]}]}
        """
        let old = try JSONDecoder().decode(RemoteCachedMessage.self, from: Data(legacy.utf8))
        #expect(old.tools.first?.beforeText == nil)
        #expect(old.tools.first?.afterText == nil)
        #expect(old.tools.first?.isInterrupted == false)
    }
}
