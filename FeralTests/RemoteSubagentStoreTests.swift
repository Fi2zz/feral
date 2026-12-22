import Foundation
import Testing

@testable import Feral

@Suite("远程子代理 Store", .serialized)
@MainActor
struct RemoteSubagentStoreTests {
    private let server = RemoteServer(name: "Mac", url: "http://192.168.1.2:4096", token: "tok")

    private func session(
        _ id: String, title: String = "", directory: String = "/a",
        agent: String? = nil, parentID: String? = nil
    ) -> RemoteSession {
        RemoteSession(
            id: id, projectID: "p", title: title, directory: directory,
            updatedAt: Date(timeIntervalSince1970: 1), idleMilliseconds: nil,
            viewedMilliseconds: nil, model: nil, agent: agent, parentID: parentID
        )
    }

    private func taskTool(
        _ id: String, session: String? = nil, agent: String? = nil,
        description: String? = nil, status: RemoteTool.Status = .running
    ) -> RemoteTool {
        RemoteTool(
            id: id, name: "task", status: status, input: nil, output: nil,
            subagentSessionID: session, subagentAgent: agent,
            subagentDescription: description
        )
    }

    private func makeStore(
        _ api: FakeRemoteAPI, server: RemoteServer? = nil
    ) -> RemoteMonitorStore {
        RemoteMonitorStore(
            server: server ?? self.server, api: api,
            persistServer: { _ in }, sleep: { _ in }
        )
    }

    private func configureBase(
        _ api: FakeRemoteAPI,
        rootTitle: String = "Root",
        rootTools: [RemoteTool] = [],
        sessions: [RemoteSession]? = nil
    ) {
        api.infoHandler = { _, _ in RemoteServerInfo(version: "1", pid: 1, urls: nil) }
        let root = session("root", title: rootTitle)
        api.sessionsHandler = { _ in sessions ?? [root] }
        api.activeHandler = { _ in [] }
        api.eventsHandler = { _ in AsyncThrowingStream { _ in } }
        api.messagesHandler = { _, sessionID, _ in
            if sessionID == "root" {
                return RemoteMessagesPage(messages: [
                    RemoteMessage(id: "root-message", role: .assistant, tools: rootTools)
                ])
            }
            if sessionID == "other" {
                return RemoteMessagesPage(messages: [])
            }
            throw RemoteError("no messages")
        }
        api.sessionHandler = { _, id in
            RemoteSession(
                id: id, projectID: "p", title: id, directory: "/a",
                updatedAt: Date(timeIntervalSince1970: 1), idleMilliseconds: nil,
                viewedMilliseconds: nil, model: nil, parentID: nil
            )
        }
        api.pendingHandler = { _, _, _ in RemotePendingRequests() }
    }

    private func waitUntil(
        _ condition: @escaping @MainActor () -> Bool, attempts: Int = 300
    ) async {
        for _ in 0..<attempts {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    @Test("递归发现子会话，失败静默，工具元数据缺失时补元数据")
    func discoversNestedFamily() async {
        let api = FakeRemoteAPI()
        let rootTools = [
            taskTool("t-meta", session: "c-meta", agent: "explore", description: "补元数据")
        ]
        configureBase(api, rootTools: rootTools)
        api.childSessionsHandler = { _, parent in
            switch parent {
            case "root":
                return [
                    self.session("c1", title: "Explore", parentID: "root"),
                    self.session("c2", title: "Docs", parentID: "root"),
                ]
            case "c1":
                return [self.session("g1", title: "Nested", parentID: "c1")]
            case "c2":
                throw RemoteError("child list failed")
            default:
                return []
            }
        }
        api.sessionHandler = { _, id in
            if id == "c-meta" {
                return self.session("c-meta", title: "Meta", agent: "explore", parentID: "root")
            }
            throw RemoteError("unexpected session lookup")
        }

        let store = makeStore(api)
        await store.connect()
        await store.select("root")
        await waitUntil {
            let keys: Set<String> = ["c1", "c2", "g1", "c-meta"]
            return Set(store.subagentSessions.keys) == keys
        }

        #expect(store.phase == .connected)
        #expect(store.sendError == nil)
        #expect(Set(store.subagentSessions.keys) == ["c1", "c2", "g1", "c-meta"])
        #expect(store.subagentSessions["g1"]?.title == "Nested")
        #expect(store.subagentSessions["c-meta"]?.agent == "explore")
        #expect(api.sessionCalls == ["c-meta"])

        // 刷新不能清掉已发现的子代理 lineage。
        api.childSessionsHandler = { _, _ in throw RemoteError("offline") }
        api.sessionHandler = { _, _ in throw RemoteError("offline") }
        let sessionCallsBefore = api.sessionCalls.count
        let rootCallsBefore = api.childSessionsCalls.filter { $0 == "root" }.count
        await store.refresh()
        await waitUntil {
            api.childSessionsCalls.filter { $0 == "root" }.count > rootCallsBefore
        }
        #expect(await store.rootSessionID(for: "g1") == "root")
        #expect(api.sessionCalls.count == sessionCallsBefore)
    }

    @Test("切换根会话清空家族并丢弃迟到的发现结果")
    func clearsFamilyAndIgnoresStaleDiscovery() async {
        let api = FakeRemoteAPI()
        configureBase(api, sessions: [
            session("root", title: "Root"),
            session("other", title: "Other"),
        ])
        api.sessionsHandler = { _ in
            [self.session("root", title: "Root"), self.session("other", title: "Other")]
        }
        var staleCompleted = false
        api.childSessionsHandler = { _, parent in
            if parent == "root" {
                try? await Task.sleep(for: .milliseconds(80))
                staleCompleted = true
                return [self.session("stale", title: "Stale", parentID: "root")]
            }
            return []
        }

        let store = makeStore(api)
        await store.connect()
        let first = Task { await store.select("root") }
        await waitUntil { api.childSessionsCalls.contains("root") }
        await store.select("other")
        await first.value
        await waitUntil { staleCompleted }

        #expect(store.selectedSessionID == "other")
        #expect(store.subagentSessions.isEmpty)
        #expect(store.subagentTranscripts.isEmpty)
        #expect(store.connectionGeneration == 1)
    }

    @Test("子代理 SSE 只更新独立转录；executionEnded 只重拉该转录")
    func routesChildEventsToTranscript() async {
        let api = FakeRemoteAPI()
        configureBase(api)
        api.childSessionsHandler = { _, parent in
            parent == "root" ? [self.session("c1", title: "Explore", parentID: "root")] : []
        }
        var rootFetches = 0
        var childFetches = 0
        api.messagesHandler = { _, sessionID, _ in
            if sessionID == "root" {
                rootFetches += 1
                return RemoteMessagesPage(messages: [
                    RemoteMessage(id: "root-message", role: .assistant, text: "根")
                ])
            }
            if sessionID == "c1" {
                childFetches += 1
                return RemoteMessagesPage(messages: [
                    RemoteMessage(id: "m1", role: .assistant, text: childFetches == 1 ? "旧" : "新")
                ])
            }
            throw RemoteError("no messages")
        }
        api.sessionHandler = { _, id in
            if id == "g1" {
                return self.session("g1", title: "Startup", parentID: "c1")
            }
            if id == "c1" {
                return self.session("c1", title: "Explore", parentID: "root")
            }
            throw RemoteError("missing")
        }

        let store = makeStore(api)
        await store.connect()
        await store.select("root")
        await waitUntil { store.subagentSessions["c1"] != nil }
        await store.openSubagent("c1")

        #expect(store.subagentTranscripts["c1"]?.isLoaded == true)
        #expect(store.subagentTranscripts["c1"]?.messages.map(\.text) == ["旧"])

        store.handle(.textDelta(sessionID: "c1", messageID: "m1", ordinal: 0, delta: "增"))
        store.handle(.reasoningDelta(sessionID: "c1", messageID: "m1", ordinal: 1, delta: "想"))
        #expect(store.subagentTranscripts["c1"]?.messages.first?.text == "旧增")
        #expect(store.subagentTranscripts["c1"]?.messages.first?.reasoning == "想")
        #expect(store.messages.first?.text == "根")

        store.handle(.tool(
            sessionID: "c1", messageID: "m1", toolID: "t1", name: "task",
            status: .running, output: nil, input: nil,
            subagent: RemoteSubagentToolInfo(sessionID: "g1", agent: "explore", description: "嵌套")
        ))
        let tool = store.subagentTranscripts["c1"]?.messages.first?.tools.first
        #expect(tool?.subagentSessionID == "g1")
        #expect(tool?.subagentAgent == "explore")
        #expect(tool?.subagentDescription == "嵌套")
        await waitUntil { store.subagentSessions["g1"] != nil }
        #expect(store.subagentSessions["g1"]?.title == "Startup")
        #expect(store.messages.first?.tools.isEmpty == true)

        let rootFetchesBefore = rootFetches
        store.handle(.executionEnded(sessionID: "c1"))
        await waitUntil { childFetches == 2 }
        #expect(childFetches == 2)
        #expect(rootFetches == rootFetchesBefore)
        #expect(store.subagentTranscripts["c1"]?.messages.first?.text == "新")
    }

    @Test("sessionCreated(parentID) 加入家族；删除后保留墓碑并清掉 pending")
    func createdAndDeletedSubtree() async {
        let api = FakeRemoteAPI()
        configureBase(api, rootTools: [taskTool("t1", session: "c1", agent: "explore")])
        api.childSessionsHandler = { _, _ in [] }
        api.activeHandler = { _ in ["c1", "g1"] }
        api.pendingHandler = { _, _, _ in
            RemotePendingRequests(permissions: [
                RemotePermissionRequest(id: "p1", sessionID: "c1", action: "bash", resources: [], save: nil)
            ])
        }
        api.messagesHandler = { _, sessionID, _ in
            if sessionID == "c1" {
                return RemoteMessagesPage(messages: [
                    RemoteMessage(id: "m1", role: .assistant, text: "子代理内容", tools: [
                        self.taskTool("t1", agent: "explore")
                    ])
                ])
            }
            if sessionID == "root" {
                return RemoteMessagesPage(messages: [
                    RemoteMessage(id: "root-message", role: .assistant, tools: [
                        self.taskTool("t1", session: "c1", agent: "explore")
                    ])
                ])
            }
            return RemoteMessagesPage(messages: [])
        }
        api.sessionHandler = { _, id in
            switch id {
            case "c1": return self.session("c1", title: "Explore", parentID: "root")
            case "g1": return self.session("g1", title: "Nested", parentID: "c1")
            case "late-grand": return self.session("late-grand", title: "Late", parentID: "c1")
            default: throw RemoteError("missing")
            }
        }

        let store = makeStore(api)
        await store.connect()
        await store.select("root")
        await waitUntil { store.subagentSessions["c1"] != nil }
        await store.openSubagent("c1")
        #expect(store.pendingPermissions.map(\.id) == ["p1"])
        #expect(store.subagentTranscripts["c1"]?.messages.map(\.id) == ["m1"])

        store.handle(.sessionCreated(sessionID: "g1", parentID: "c1"))
        await waitUntil { store.subagentSessions["g1"] != nil }
        #expect(store.subagentSessions["g1"]?.title == "Nested")

        store.handle(.sessionDeleted(sessionID: "c1"))
        #expect(store.subagentSessions["c1"] == nil)
        #expect(store.subagentSessions["g1"] == nil)
        #expect(store.pendingPermissions.isEmpty)
        #expect(!store.activeSessionIDs.contains("c1"))
        #expect(!store.activeSessionIDs.contains("g1"))
        let transcript = store.subagentTranscripts["c1"]
        #expect(transcript?.isUnavailable == true)
        #expect(transcript?.messages.map(\.id) == ["m1"])

        let fetches = api.messagesCalls.filter { $0 == "c1" }.count
        store.handle(.textDelta(sessionID: "c1", messageID: "m1", ordinal: 0, delta: "不应写入"))
        store.handle(.tool(
            sessionID: "c1", messageID: "m1", toolID: "t1", name: "task",
            status: .running, output: nil, input: nil,
            subagent: RemoteSubagentToolInfo(sessionID: "late-grand", agent: "explore", description: "不应")
        ))
        try? await Task.sleep(for: .milliseconds(20))
        #expect(store.subagentSessions["late-grand"] == nil)
        #expect(store.subagentTranscripts["c1"]?.messages.first?.text == "子代理内容")
        #expect(store.subagentTranscripts["c1"]?.messages.first?.tools.first?.subagentSessionID == nil)
        store.handle(.executionEnded(sessionID: "c1"))
        await store.openSubagent("c1")
        try? await Task.sleep(for: .milliseconds(20))
        #expect(api.messagesCalls.filter { $0 == "c1" }.count == fetches)
    }

    @Test("转录失败保留错误并可重试；停止与回复错误走 subagentError")
    func transcriptErrorAndErrorScope() async {
        let api = FakeRemoteAPI()
        configureBase(api)
        api.childSessionsHandler = { _, parent in
            parent == "root" ? [self.session("c1", title: "Explore", parentID: "root")] : []
        }
        api.sessionHandler = { _, id in
            self.session(id, title: id, parentID: id == "c1" ? "root" : nil)
        }
        var shouldFail = true
        api.messagesHandler = { _, sessionID, _ in
            if sessionID == "c1" {
                if shouldFail { throw RemoteError("会话读取失败") }
                return RemoteMessagesPage(messages: [
                    RemoteMessage(id: "m1", role: .assistant, text: "恢复")
                ])
            }
            return RemoteMessagesPage(messages: [])
        }

        let store = makeStore(api)
        await store.connect()
        await store.select("root")
        await waitUntil { store.subagentSessions["c1"] != nil }
        await store.openSubagent("c1")
        #expect(store.subagentTranscripts["c1"]?.error == "会话读取失败")
        #expect(store.subagentTranscripts["c1"]?.isLoaded == false)
        #expect(store.subagentTranscripts["c1"]?.isLoading == false)

        shouldFail = false
        await store.openSubagent("c1")
        #expect(store.subagentTranscripts["c1"]?.error == nil)
        #expect(store.subagentTranscripts["c1"]?.isLoaded == true)
        #expect(store.subagentTranscripts["c1"]?.messages.map(\.id) == ["m1"])

        api.interruptHandler = { _, _ in throw RemoteError("停止失败") }
        await store.stopSubagent("c1")
        #expect(api.interruptCalls.contains("c1"))
        #expect(store.subagentError == "停止失败")
        #expect(store.sendError == nil)
        store.clearSubagentError()
        #expect(store.subagentError == nil)

        let request = RemotePermissionRequest(
            id: "p1", sessionID: "c1", action: "bash", resources: [], save: nil
        )
        api.replyPermissionHandler = { _, _, _, _, _ in throw RemoteError("回复失败") }
        await store.replyPermission(request, decision: .once, errorScope: .subagent)
        #expect(store.subagentError == "回复失败")
        #expect(store.sendError == nil)

        store.clearSubagentError()
        await store.replyPermission(request, decision: .once)
        #expect(store.sendError == "回复失败")
        #expect(store.subagentError == nil)
    }

    @Test("子代理历史图片按子会话 ID 加载")
    func loadsSubagentImageBySessionID() async {
        let api = FakeRemoteAPI()
        configureBase(api)
        api.childSessionsHandler = { _, parent in
            parent == "root" ? [self.session("c1", title: "Explore", parentID: "root")] : []
        }
        api.sessionHandler = { _, id in
            self.session(id, title: id, parentID: id == "c1" ? "root" : nil)
        }
        let remoteImage = RemoteImage(
            id: "img", remote: RemoteImageRef(sessionID: "c1", fileID: "f1", mime: "image/png", name: nil)
        )
        api.messagesHandler = { _, sessionID, _ in
            if sessionID == "c1" {
                return RemoteMessagesPage(messages: [
                    RemoteMessage(id: "u1", role: .user, images: [remoteImage])
                ])
            }
            return RemoteMessagesPage(messages: [])
        }
        api.mediaHandler = { _, _, _ in Data([1, 2, 3]) }

        let store = makeStore(api)
        await store.connect()
        await store.select("root")
        await waitUntil { store.subagentSessions["c1"] != nil }
        await store.openSubagent("c1")
        await store.loadRemoteImage(sessionID: "c1", messageID: "u1", imageID: "img")

        #expect(store.subagentTranscripts["c1"]?.messages.first?.images.first?.data == Data([1, 2, 3]))
        #expect(api.mediaCalls.last?.sessionID == "c1")
        #expect(api.mediaCalls.last?.fileID == "f1")
    }

    @Test("Kimi 开启子代理能力，子代理卡片与下钻可用")
    func kimiEnablesSubagents() async {
        let api = FakeRemoteAPI()
        configureBase(api, rootTools: [taskTool("t1", session: "c1", agent: "explore")])
        api.messagesHandler = { _, sessionID, _ in
            if sessionID == "root" {
                return RemoteMessagesPage(messages: [
                    RemoteMessage(id: "m1", role: .assistant, tools: [
                        self.taskTool("t1", session: "c1", agent: "explore")
                    ])
                ])
            }
            return RemoteMessagesPage(messages: [
                RemoteMessage(id: "child-m1", role: .assistant, text: "子代理输出")
            ])
        }
        let kimi = RemoteServer(
            name: "Kimi", url: "https://code-rc.kimi.com", token: "",
            provider: .kimiCode, deviceID: "d1"
        )
        let store = makeStore(api, server: kimi)
        await store.connect()
        await store.select("root")
        await store.openSubagent("c1")

        #expect(store.capabilities.subagentSessions)
        #expect(store.subagentTranscripts["c1"]?.isLoaded == true)
        #expect(store.subagentTranscripts["c1"]?.messages.map(\.text) == ["子代理输出"])
        let cards = store.subagentCards(parentSessionID: "root", tools: store.messages.flatMap(\.tools))
        #expect(cards.map(\.sessionID) == ["c1"])
    }

    @Test("数量条汇总当前根家族的运行与启动中子代理")
    func barSummaryFromStore() async {
        let api = FakeRemoteAPI()
        configureBase(api, rootTools: [
            taskTool("starting"),
            taskTool("known", session: "c1"),
        ])
        api.childSessionsHandler = { _, parent in
            switch parent {
            case "root": return [self.session("c1", title: "C1", parentID: "root")]
            case "c1": return [self.session("g1", title: "G1", parentID: "c1")]
            default: return []
            }
        }
        api.activeHandler = { _ in ["c1", "g1"] }

        let store = makeStore(api)
        await store.connect()
        await store.select("root")
        await waitUntil { store.subagentSessions["g1"] != nil }

        #expect(store.subagentBarSummary == RemoteSubagentBarSummary(active: 3, waiting: 0))
    }

    @Test("同一工具多次事件合并时保留 agent 与 description")
    func mergesSubagentToolEvents() async {
        let api = FakeRemoteAPI()
        configureBase(api)
        api.childSessionsHandler = { _, _ in [] }
        api.sessionHandler = { _, id in
            self.session(id, title: "Child", parentID: "root")
        }
        let store = makeStore(api)
        await store.connect()
        await store.select("root")

        store.handle(.tool(
            sessionID: "root", messageID: "root-message", toolID: "t1", name: "task",
            status: .running, output: nil, input: nil,
            subagent: RemoteSubagentToolInfo(sessionID: nil, agent: "explore", description: "查登录")
        ))
        store.handle(.tool(
            sessionID: "root", messageID: "root-message", toolID: "t1", name: nil,
            status: .running, output: nil, input: nil,
            subagent: RemoteSubagentToolInfo(sessionID: "child", agent: nil, description: nil)
        ))
        store.handle(.tool(
            sessionID: "root", messageID: "root-message", toolID: "t1", name: nil,
            status: .succeeded, output: "done", input: nil,
            subagent: RemoteSubagentToolInfo(sessionID: "child", agent: nil, description: nil)
        ))

        let tool = store.messages.first?.tools.first
        #expect(tool?.subagentSessionID == "child")
        #expect(tool?.subagentAgent == "explore")
        #expect(tool?.subagentDescription == "查登录")
        #expect(tool?.status == .succeeded)
    }

    @Test("转录加载中再次重拉会排队取到最新页")
    func reloadQueuesWhileLoading() async {
        let api = FakeRemoteAPI()
        configureBase(api)
        api.childSessionsHandler = { _, parent in
            parent == "root" ? [self.session("c1", title: "Explore", parentID: "root")] : []
        }
        var childFetches = 0
        api.messagesHandler = { _, sessionID, _ in
            if sessionID == "c1" {
                childFetches += 1
                let fetch = childFetches
                if fetch == 1 {
                    try? await Task.sleep(for: .milliseconds(60))
                    return RemoteMessagesPage(messages: [
                        RemoteMessage(id: "m1", role: .assistant, text: "旧")
                    ])
                }
                return RemoteMessagesPage(messages: [
                    RemoteMessage(id: "m1", role: .assistant, text: "新")
                ])
            }
            return RemoteMessagesPage(messages: [])
        }
        api.sessionHandler = { _, id in
            self.session(id, title: id, parentID: id == "c1" ? "root" : nil)
        }

        let store = makeStore(api)
        await store.connect()
        await store.select("root")
        let opening = Task { await store.openSubagent("c1") }
        await waitUntil { api.messagesCalls.contains("c1") }
        await store.reloadSubagentTranscript("c1")
        await opening.value
        await waitUntil {
            store.subagentTranscripts["c1"]?.messages.first?.text == "新"
        }

        #expect(api.messagesCalls.filter { $0 == "c1" }.count >= 2)
        #expect(store.subagentTranscripts["c1"]?.messages.first?.text == "新")
        #expect(store.subagentTranscripts["c1"]?.isLoading == false)
    }

    @Test("根会话刷新不会丢弃进行中的子代理转录加载")
    func refreshDuringTranscriptLoadKeepsResult() async {
        let api = FakeRemoteAPI()
        configureBase(api)
        api.childSessionsHandler = { _, parent in
            parent == "root" ? [self.session("c1", title: "Explore", parentID: "root")] : []
        }
        var childFetchStarted = false
        api.messagesHandler = { _, sessionID, _ in
            if sessionID == "c1" {
                childFetchStarted = true
                try? await Task.sleep(for: .milliseconds(80))
                return RemoteMessagesPage(messages: [
                    RemoteMessage(id: "m1", role: .assistant, text: "内容")
                ])
            }
            return RemoteMessagesPage(messages: [])
        }
        api.sessionHandler = { _, id in
            self.session(id, title: id, parentID: id == "c1" ? "root" : nil)
        }

        let store = makeStore(api)
        await store.connect()
        await store.select("root")
        await waitUntil { store.subagentSessions["c1"] != nil }
        let opening = Task { await store.openSubagent("c1") }
        await waitUntil { childFetchStarted }
        await store.refresh()
        await opening.value
        await waitUntil { store.subagentTranscripts["c1"]?.isLoaded == true }

        #expect(store.subagentTranscripts["c1"]?.isLoaded == true)
        #expect(store.subagentTranscripts["c1"]?.messages.first?.text == "内容")
        #expect(store.subagentTranscripts["c1"]?.isLoading == false)
    }

    @Test("根会话刷新不会丢弃进行中的子代理元数据加载")
    func refreshDuringMetadataLoadKeepsMetadata() async {
        let api = FakeRemoteAPI()
        configureBase(api)
        api.childSessionsHandler = { _, _ in [] }
        api.sessionHandler = { _, id in
            if id == "late" {
                try? await Task.sleep(for: .milliseconds(60))
                return self.session("late", title: "Late", parentID: "root")
            }
            throw RemoteError("missing")
        }
        api.messagesHandler = { _, sessionID, _ in
            if sessionID == "late" {
                return RemoteMessagesPage(messages: [
                    RemoteMessage(id: "m1", role: .assistant, text: "内容")
                ])
            }
            return RemoteMessagesPage(messages: [])
        }

        let store = makeStore(api)
        await store.connect()
        await store.select("root")
        let opening = Task { await store.openSubagent("late") }
        await waitUntil { api.sessionCalls.contains("late") }
        await store.refresh()
        await opening.value

        #expect(store.subagentSessions["late"]?.title == "Late")
        #expect(store.subagentTranscripts["late"]?.isLoaded == true)
        #expect(store.subagentTranscripts["late"]?.messages.first?.text == "内容")
    }

    @Test("选中会话不等待子代理家族发现")
    func selectDoesNotWaitForFamilyDiscovery() async {
        let api = FakeRemoteAPI()
        configureBase(api)
        api.childSessionsHandler = { _, parent in
            if parent == "root" {
                try? await Task.sleep(for: .milliseconds(250))
            }
            return []
        }
        let store = makeStore(api)
        await store.connect()
        let started = ContinuousClock.now
        await store.select("root")
        let elapsed = started.duration(to: .now)
        #expect(elapsed < .milliseconds(150))
    }

    @Test("删除后迟到的元数据与发现结果不会复活子代理")
    func deletionBlocksLateMetadataAndDiscovery() async {
        let api = FakeRemoteAPI()
        configureBase(api)
        api.childSessionsHandler = { _, parent in
            if parent == "root" {
                try? await Task.sleep(for: .milliseconds(60))
                return [self.session("ghost", title: "Ghost", parentID: "root")]
            }
            return []
        }
        api.sessionHandler = { _, id in
            if id == "late" {
                try? await Task.sleep(for: .milliseconds(80))
                return self.session("late", title: "Late", parentID: "root")
            }
            throw RemoteError("missing")
        }
        let store = makeStore(api)
        await store.connect()
        await store.select("root")
        await waitUntil { api.childSessionsCalls.contains("root") }

        store.handle(.sessionCreated(sessionID: "late", parentID: "root"))
        await waitUntil { api.sessionCalls.contains("late") }
        store.handle(.sessionDeleted(sessionID: "ghost"))
        store.handle(.sessionDeleted(sessionID: "late"))
        try? await Task.sleep(for: .milliseconds(160))

        #expect(store.subagentSessions["ghost"] == nil)
        #expect(store.subagentSessions["late"] == nil)
    }

    @Test("子代理元数据加载中删除会话不会复活也不拉消息")
    func deleteDuringMetadataLoad() async {
        let api = FakeRemoteAPI()
        configureBase(api)
        api.childSessionsHandler = { _, _ in [] }
        api.sessionHandler = { _, id in
            if id == "c1" {
                try? await Task.sleep(for: .milliseconds(60))
                return self.session("c1", title: "Explore", parentID: "root")
            }
            throw RemoteError("missing")
        }
        api.messagesHandler = { _, sessionID, _ in
            if sessionID == "c1" {
                return RemoteMessagesPage(messages: [
                    RemoteMessage(id: "m1", role: .assistant, text: "不应加载")
                ])
            }
            return RemoteMessagesPage(messages: [])
        }

        let store = makeStore(api)
        await store.connect()
        await store.select("root")
        let opening = Task { await store.openSubagent("c1") }
        await waitUntil { api.sessionCalls.contains("c1") }
        #expect(store.subagentTranscripts["c1"] != nil)

        store.handle(.sessionDeleted(sessionID: "c1"))
        await opening.value

        #expect(store.subagentSessions["c1"] == nil)
        #expect(store.subagentTranscripts["c1"]?.isUnavailable == true)
        #expect(!api.messagesCalls.contains("c1"))
    }

    @Test("子会话工具事件更新当前动作摘要，根转录不受影响")
    func subagentToolUpdatesActivity() async {
        let api = FakeRemoteAPI()
        configureBase(api, rootTools: [taskTool("t1", session: "c1", description: "查登录")])
        api.messagesHandler = { _, sessionID, _ in
            if sessionID == "root" {
                return RemoteMessagesPage(messages: [
                    RemoteMessage(id: "root-message", role: .assistant, tools: [
                        self.taskTool("t1", session: "c1", description: "查登录")
                    ])
                ])
            }
            return RemoteMessagesPage(messages: [])
        }
        let store = makeStore(api)
        await store.connect()
        await store.select("root")

        store.handle(.tool(
            sessionID: "c1", messageID: "cm1", toolID: "ct1",
            name: "Bash", status: .running, output: nil, input: nil, subagent: nil
        ))

        #expect(store.subagentActivity["c1"] == "执行命令")
        #expect(store.subagentTranscripts["c1"] == nil)
        await store.openSubagent("c1")
        store.handle(.tool(
            sessionID: "c1", messageID: "cm2", toolID: "ct2",
            name: "Read", status: .running, output: nil, input: nil, subagent: nil
        ))
        #expect(store.subagentTranscripts["c1"]?.messages.last?.tools.last?.name == "Read")
        let rootTools = store.messages.flatMap(\.tools)
        #expect(rootTools.count == 1 && rootTools[0].name == "task")
        let card = store.subagentCards(parentSessionID: "root", tools: rootTools).first
        #expect(card?.activity == "读取文件")
    }

    @Test("Kimi 子作用域快照进子转录且刷新不抹掉子代理活跃状态")
    func kimiSubagentScopeSnapshotAndActive() async {
        let api = FakeRemoteAPI()
        let kimiServer = testKimiServer()
        configureBase(api, rootTools: [], sessions: [
            session("root", title: "Root"),
        ])
        api.sessionsHandler = { _ in [self.session("root", title: "Root")] }
        api.activeHandler = { _ in ["root"] }
        api.messagesHandler = { _, sessionID, _ in
            RemoteMessagesPage(messages: sessionID == "root" ? [
                RemoteMessage(id: "root-message", role: .assistant, text: "根内容")
            ] : [])
        }
        let store = makeStore(api, server: kimiServer)
        await store.connect()
        await store.select("root")
        let childKey = KimiSubagentKey.make(sessionID: "root", agentID: "child-1")

        store.handle(.snapshot(
            sessionID: childKey,
            messages: [RemoteMessage(id: "ct1:0", role: .assistant, text: "子代理在跑")],
            hasMore: false
        ))
        store.handle(.executionStarted(sessionID: childKey))
        #expect(store.subagentTranscripts[childKey]?.messages.map(\.text) == ["子代理在跑"])
        #expect(store.activeSessionIDs.contains(childKey))

        await store.refresh()

        #expect(store.activeSessionIDs.contains(childKey))
        #expect(store.messages.map(\.text) == ["根内容"])
        #expect(store.subagentTranscripts[childKey]?.messages.map(\.text) == ["子代理在跑"])
    }
}
