import Foundation
import Testing

@testable import Feral

@Suite("远程 monitor 状态", .serialized)
@MainActor
struct RemoteMonitorStoreTests {
    private let server = RemoteServer(
        name: "Mac",
        url: "http://192.168.1.2:4096",
        token: "tok",
        alternateURLs: ["http://100.64.0.2:4096"]
    )

    private func makeStore(_ api: FakeRemoteAPI) -> RemoteMonitorStore {
        RemoteMonitorStore(
            server: server,
            api: api,
            persistServer: { _ in },
            sleep: { _ in }
        )
    }

    @Test("连接时并行探测地址，选第一个可用的")
    func choosesReachableAddress() async {
        let api = FakeRemoteAPI()
        api.infoHandler = { _, url in
            if url.contains("100.64") { return RemoteServerInfo(version: "1", pid: 1, urls: nil) }
            throw RemoteError("unreachable")
        }
        api.sessionsHandler = { _ in
            [RemoteSession(id: "s1", projectID: "p", title: "A", directory: "/a", updatedAt: .init(), idleMilliseconds: nil, viewedMilliseconds: nil, model: nil, parentID: nil)]
        }
        api.activeHandler = { _ in ["s1"] }
        api.eventsHandler = { _ in AsyncThrowingStream { _ in } }

        let store = makeStore(api)
        await store.connect()

        #expect(store.phase == .connected)
        #expect(store.server.url == "http://100.64.0.2:4096")
        #expect(store.sessions.map(\.id) == ["s1"])
        #expect(store.activeSessionIDs == ["s1"])
        #expect(store.isSelectedSessionWorking == false)
    }

    @Test("隐藏时不连接，激活后才连接")
    func connectsOnlyWhenVisible() async {
        let api = FakeRemoteAPI()
        var infoCount = 0
        api.infoHandler = { _, _ in
            infoCount += 1
            return RemoteServerInfo(version: "1", pid: 1, urls: nil)
        }
        api.sessionsHandler = { _ in [] }
        api.activeHandler = { _ in [] }
        api.eventsHandler = { _ in AsyncThrowingStream { _ in } }

        let store = makeStore(api)
        await store.setVisible(false)
        #expect(store.phase == .idle)
        #expect(infoCount == 0)

        await store.setVisible(true)
        #expect(store.phase == .connected)
        #expect(infoCount > 0)
    }

    @Test("text delta 追加到对应消息，execution 更新运行中")
    func appliesLiveEvents() async {
        let api = FakeRemoteAPI()
        api.infoHandler = { _, _ in RemoteServerInfo(version: "1", pid: 1, urls: nil) }
        api.sessionsHandler = { _ in
            [RemoteSession(id: "s1", projectID: "p", title: "A", directory: "/a", updatedAt: .init(), idleMilliseconds: nil, viewedMilliseconds: nil, model: nil, parentID: nil)]
        }
        api.eventsHandler = { _ in AsyncThrowingStream { _ in } }

        let store = makeStore(api)
        await store.connect()
        await store.select("s1")
        store.handle(.executionStarted(sessionID: "s1"))
        store.handle(.textDelta(sessionID: "s1", messageID: "m1", ordinal: 0, delta: "你好"))
        store.handle(.reasoningDelta(sessionID: "s1", messageID: "m1", ordinal: 1, delta: "想"))

        #expect(store.activeSessionIDs == ["s1"])
        #expect(store.messages.first?.text == "你好")
        #expect(store.messages.first?.reasoning == "想")
    }

    @Test("选中会话拉消息基线")
    func selectsSession() async {
        let api = FakeRemoteAPI()
        api.infoHandler = { _, _ in RemoteServerInfo(version: "1", pid: 1, urls: nil) }
        api.sessionsHandler = { _ in
            [RemoteSession(id: "s1", projectID: "p", title: "A", directory: "/a", updatedAt: .init(), idleMilliseconds: nil, viewedMilliseconds: nil, model: nil, parentID: nil)]
        }
        api.messagesHandler = { _, _, _ in
            RemoteMessagesPage(messages: [RemoteMessage(id: "m1", role: .assistant, text: "hi")])
        }
        api.eventsHandler = { _ in AsyncThrowingStream { _ in } }

        let store = makeStore(api)
        await store.connect()
        await store.select("s1")

        #expect(store.selectedSessionID == "s1")
        #expect(store.messages.map(\.id) == ["m1"])
    }

    @Test("进入会话加载消息期间显示 loading，消息到达后收起")
    func exposesLoadingWhileMessagesLoad() async throws {
        let api = FakeRemoteAPI()
        api.infoHandler = { _, _ in RemoteServerInfo(version: "1", pid: 1, urls: nil) }
        api.sessionsHandler = { _ in
            [RemoteSession(id: "s1", projectID: "p", title: "A", directory: "/a", updatedAt: .init(), idleMilliseconds: nil, viewedMilliseconds: nil, model: nil, parentID: nil)]
        }
        api.eventsHandler = { _ in AsyncThrowingStream { _ in } }
        api.messagesHandler = { _, _, _ in
            try await Task.sleep(for: .milliseconds(80))
            return RemoteMessagesPage(messages: [
                RemoteMessage(id: "m1", role: .assistant, text: "hi")
            ])
        }
        let store = makeStore(api)
        await store.connect()
        #expect(!store.isLoadingDetail)

        let task = Task { await store.select("s1") }
        for _ in 0..<100 where !store.isLoadingDetail {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(store.isLoadingDetail)

        await task.value
        #expect(!store.isLoadingDetail)
        #expect(store.messages.map(\.id) == ["m1"])
    }

    @Test("会话加载失败后收起 loading 并保留错误提示")
    func failedSelectionClearsLoading() async throws {
        let api = FakeRemoteAPI()
        api.infoHandler = { _, _ in RemoteServerInfo(version: "1", pid: 1, urls: nil) }
        api.sessionsHandler = { _ in
            [RemoteSession(id: "s1", projectID: "p", title: "A", directory: "/a", updatedAt: .init(), idleMilliseconds: nil, viewedMilliseconds: nil, model: nil, parentID: nil)]
        }
        api.eventsHandler = { _ in AsyncThrowingStream { _ in } }
        api.messagesHandler = { _, _, _ in
            try await Task.sleep(for: .milliseconds(50))
            throw RemoteError("消息加载失败")
        }
        let store = makeStore(api)
        await store.connect()

        let task = Task { await store.select("s1") }
        for _ in 0..<100 where !store.isLoadingDetail {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(store.isLoadingDetail)

        await task.value
        #expect(!store.isLoadingDetail)
        #expect(store.sendError == "消息加载失败")
    }

    @Test("离开会话取消加载时收起 loading 且不报错")
    func cancelledSelectionClearsLoading() async throws {
        let api = FakeRemoteAPI()
        api.infoHandler = { _, _ in RemoteServerInfo(version: "1", pid: 1, urls: nil) }
        api.sessionsHandler = { _ in
            [RemoteSession(id: "s1", projectID: "p", title: "A", directory: "/a", updatedAt: .init(), idleMilliseconds: nil, viewedMilliseconds: nil, model: nil, parentID: nil)]
        }
        api.eventsHandler = { _ in AsyncThrowingStream { _ in } }
        api.messagesHandler = { _, _, _ in
            do {
                try await Task.sleep(for: .seconds(5))
                return RemoteMessagesPage(messages: [])
            } catch {
                throw URLError(.cancelled)
            }
        }
        let store = makeStore(api)
        await store.connect()

        let task = Task { await store.select("s1") }
        for _ in 0..<100 where api.messagesCalls.isEmpty {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(store.isLoadingDetail)

        task.cancel()
        await task.value
        #expect(!store.isLoadingDetail)
        #expect(store.sendError == nil)
    }

    @Test("切换会话时旧会话加载结束不会提前收起新会话 loading")
    func staleSelectionDoesNotClearLoading() async throws {
        let api = FakeRemoteAPI()
        api.infoHandler = { _, _ in RemoteServerInfo(version: "1", pid: 1, urls: nil) }
        api.sessionsHandler = { _ in
            [
                RemoteSession(id: "s1", projectID: "p", title: "A", directory: "/a", updatedAt: .init(), idleMilliseconds: nil, viewedMilliseconds: nil, model: nil, parentID: nil),
                RemoteSession(id: "s2", projectID: "p", title: "B", directory: "/b", updatedAt: .init(), idleMilliseconds: nil, viewedMilliseconds: nil, model: nil, parentID: nil),
            ]
        }
        api.eventsHandler = { _ in AsyncThrowingStream { _ in } }
        api.messagesHandler = { _, sessionID, _ in
            if sessionID == "s1" {
                try await Task.sleep(for: .milliseconds(80))
                return RemoteMessagesPage(messages: [
                    RemoteMessage(id: "m1", role: .assistant, text: "old")
                ])
            }
            try await Task.sleep(for: .milliseconds(160))
            return RemoteMessagesPage(messages: [
                RemoteMessage(id: "m2", role: .assistant, text: "new")
            ])
        }
        let store = makeStore(api)
        await store.connect()

        let first = Task { await store.select("s1") }
        for _ in 0..<100 where api.messagesCalls.isEmpty {
            try await Task.sleep(for: .milliseconds(5))
        }
        let second = Task { await store.select("s2") }
        for _ in 0..<100 where !api.messagesCalls.contains("s2") {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(store.isLoadingDetail)

        await first.value
        #expect(store.isLoadingDetail)
        #expect(store.messages.isEmpty)

        await second.value
        #expect(!store.isLoadingDetail)
        #expect(store.messages.map(\.id) == ["m2"])
    }

    @Test("重命名/删除更新列表；retry 重新探测地址")
    func updatesListAndRetries() async {
        let api = FakeRemoteAPI()
        var reachable = false
        api.infoHandler = { _, _ in
            if reachable { return RemoteServerInfo(version: "1", pid: 1, urls: nil) }
            throw RemoteError("down")
        }
        api.sessionsHandler = { _ in
            [RemoteSession(id: "s1", projectID: "p", title: "A", directory: "/a", updatedAt: .init(), idleMilliseconds: nil, viewedMilliseconds: nil, model: nil, parentID: nil)]
        }
        api.eventsHandler = { _ in AsyncThrowingStream { _ in } }

        let store = makeStore(api)
        await store.connect()
        #expect(store.phase != .connected)

        reachable = true
        await store.retry()
        #expect(store.phase == .connected)
        #expect(api.infoCalls.count >= 2)

        store.handle(.sessionRenamed(sessionID: "s1", title: "B"))
        #expect(store.sessions.first?.title == "B")
        store.handle(.sessionDeleted(sessionID: "s1"))
        #expect(store.sessions.isEmpty)
    }

    @Test("加载更早按游标翻页、去重并插到最前")
    func loadsEarlierMessages() async {
        let api = FakeRemoteAPI()
        api.infoHandler = { _, _ in RemoteServerInfo(version: "1", pid: 1, urls: nil) }
        api.sessionsHandler = { _ in
            [RemoteSession(id: "s1", projectID: "p", title: "A", directory: "/a", updatedAt: .init(), idleMilliseconds: nil, viewedMilliseconds: nil, model: nil, parentID: nil)]
        }
        api.eventsHandler = { _ in AsyncThrowingStream { _ in } }
        api.messagesHandler = { _, _, cursor in
            if cursor == nil {
                return RemoteMessagesPage(
                    messages: [message("m3"), message("m4")],
                    nextCursor: "c1",
                    contextUsage: RemoteContextUsage(tokens: 100, modelProviderID: "p", modelID: "m")
                )
            }
            return RemoteMessagesPage(
                messages: [message("m1"), message("m2"), message("m3")],
                nextCursor: nil
            )
        }
        api.modelsHandler = { _, _ in
            [RemoteModelInfo(
                providerID: "p", modelID: "api-id", name: "M",
                catalogID: "m", contextLimit: 200_000
            )]
        }
        let store = makeStore(api)
        await store.connect()
        await store.select("s1")
        await store.loadControlCatalog()
        #expect(store.earlierMessagesCursor == "c1")
        #expect(store.contextUsage?.tokens == 100)
        #expect(store.contextLimit == 200_000)

        await store.loadEarlierMessages()

        #expect(store.messages.map(\.id) == ["m1", "m2", "m3", "m4"])
        #expect(store.earlierMessagesCursor == nil)
    }

    @Test("至少两条历史消息才显示加载更早按钮")
    func earlierButtonRequiresTwoMessages() async {
        let api = FakeRemoteAPI()
        api.infoHandler = { _, _ in RemoteServerInfo(version: "1", pid: 1, urls: nil) }
        api.sessionsHandler = { _ in
            [RemoteSession(id: "s1", projectID: "p", title: "A", directory: "/a", updatedAt: .init(), idleMilliseconds: nil, viewedMilliseconds: nil, model: nil, parentID: nil)]
        }
        api.eventsHandler = { _ in AsyncThrowingStream { _ in } }
        api.messagesHandler = { _, _, _ in
            RemoteMessagesPage(messages: [message("m1")], nextCursor: "c1")
        }
        let store = makeStore(api)
        await store.connect()
        await store.select("s1")
        #expect(store.earlierMessagesCursor == "c1")
        #expect(!store.canLoadEarlierMessages)

        store.handle(.snapshot(
            sessionID: "s1", messages: [message("m1"), message("m2")], hasMore: true
        ))
        #expect(store.canLoadEarlierMessages)
    }

    @Test("连续加载更早：每次点击都按新游标再往前翻一页")
    func loadsEarlierAcrossMultiplePages() async {
        let api = FakeRemoteAPI()
        api.infoHandler = { _, _ in RemoteServerInfo(version: "1", pid: 1, urls: nil) }
        api.sessionsHandler = { _ in
            [RemoteSession(id: "s1", projectID: "p", title: "A", directory: "/a", updatedAt: .init(), idleMilliseconds: nil, viewedMilliseconds: nil, model: nil, parentID: nil)]
        }
        api.eventsHandler = { _ in AsyncThrowingStream { _ in } }
        api.messagesHandler = { _, _, cursor in
            switch cursor {
            case nil:
                return RemoteMessagesPage(
                    messages: [message("m5"), message("m6")], nextCursor: "c1"
                )
            case "c1":
                return RemoteMessagesPage(
                    messages: [message("m3"), message("m4")], nextCursor: "c0"
                )
            case "c0":
                return RemoteMessagesPage(messages: [message("m1"), message("m2")])
            default:
                return RemoteMessagesPage(messages: [])
            }
        }
        let store = makeStore(api)
        await store.connect()
        await store.select("s1")
        #expect(store.earlierMessagesCursor == "c1")

        await store.loadEarlierMessages()
        #expect(store.messages.map(\.id) == ["m3", "m4", "m5", "m6"])
        #expect(store.earlierMessagesCursor == "c0")

        await store.loadEarlierMessages()
        #expect(store.messages.map(\.id) == ["m1", "m2", "m3", "m4", "m5", "m6"])
        #expect(store.earlierMessagesCursor == nil)
    }

    @Test("刷新最新页不回退已经翻过的游标")
    func refreshKeepsAdvancedCursor() async {
        let api = FakeRemoteAPI()
        api.infoHandler = { _, _ in RemoteServerInfo(version: "1", pid: 1, urls: nil) }
        api.sessionsHandler = { _ in
            [RemoteSession(id: "s1", projectID: "p", title: "A", directory: "/a", updatedAt: .init(), idleMilliseconds: nil, viewedMilliseconds: nil, model: nil, parentID: nil)]
        }
        api.eventsHandler = { _ in AsyncThrowingStream { _ in } }
        api.messagesHandler = { _, _, cursor in
            switch cursor {
            case nil:
                return RemoteMessagesPage(
                    messages: [message("m5"), message("m6")], nextCursor: "c1"
                )
            case "c1":
                return RemoteMessagesPage(
                    messages: [message("m3"), message("m4")], nextCursor: "c0"
                )
            case "c0":
                return RemoteMessagesPage(messages: [message("m1"), message("m2")])
            default:
                return RemoteMessagesPage(messages: [])
            }
        }
        let store = makeStore(api)
        await store.connect()
        await store.select("s1")
        await store.loadEarlierMessages()
        #expect(store.earlierMessagesCursor == "c0")

        // 会话结束时的 refresh 会重新拉最新一页；它不该把游标打回 c1。
        await store.refresh()
        #expect(store.earlierMessagesCursor == "c0")

        await store.loadEarlierMessages()
        #expect(store.messages.map(\.id) == ["m1", "m2", "m3", "m4", "m5", "m6"])
        #expect(store.earlierMessagesCursor == nil)
    }

    @Test("翻到历史尽头后刷新，不再把「加载更早」按钮带回来")
    func refreshAfterExhaustedHistoryStaysHidden() async {
        let api = FakeRemoteAPI()
        api.infoHandler = { _, _ in RemoteServerInfo(version: "1", pid: 1, urls: nil) }
        api.sessionsHandler = { _ in
            [RemoteSession(id: "s1", projectID: "p", title: "A", directory: "/a", updatedAt: .init(), idleMilliseconds: nil, viewedMilliseconds: nil, model: nil, parentID: nil)]
        }
        api.eventsHandler = { _ in AsyncThrowingStream { _ in } }
        api.messagesHandler = { _, _, cursor in
            switch cursor {
            case nil:
                return RemoteMessagesPage(
                    messages: [message("m3"), message("m4")], nextCursor: "c1"
                )
            case "c1":
                return RemoteMessagesPage(messages: [message("m1"), message("m2")])
            default:
                return RemoteMessagesPage(messages: [])
            }
        }
        let store = makeStore(api)
        await store.connect()
        await store.select("s1")
        await store.loadEarlierMessages()
        #expect(store.messages.map(\.id) == ["m1", "m2", "m3", "m4"])
        #expect(store.earlierMessagesCursor == nil)

        await store.refresh()
        #expect(store.earlierMessagesCursor == nil)
    }

    @Test("重开会话时，缓存里已加载的页不会让「加载更早」空点一次")
    func skipsCachedEarlierPages() async {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("feral-earlier-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = RemoteCache(root: root)

        let api = FakeRemoteAPI()
        api.infoHandler = { _, _ in RemoteServerInfo(version: "1", pid: 1, urls: nil) }
        api.sessionsHandler = { _ in
            [RemoteSession(id: "s1", projectID: "p", title: "A", directory: "/a", updatedAt: .init(), idleMilliseconds: nil, viewedMilliseconds: nil, model: nil, parentID: nil)]
        }
        api.eventsHandler = { _ in AsyncThrowingStream { _ in } }
        api.messagesHandler = { _, _, cursor in
            switch cursor {
            case nil:
                return RemoteMessagesPage(
                    messages: [message("m5"), message("m6")], nextCursor: "c1"
                )
            case "c1":
                return RemoteMessagesPage(
                    messages: [message("m3"), message("m4")], nextCursor: "c0"
                )
            case "c0":
                return RemoteMessagesPage(messages: [message("m1"), message("m2")])
            default:
                return RemoteMessagesPage(messages: [])
            }
        }

        let first = RemoteMonitorStore(
            server: server, api: api, cache: cache,
            persistServer: { _ in }, sleep: { _ in }
        )
        await first.connect()
        await first.select("s1")
        await first.loadEarlierMessages()
        #expect(first.messages.map(\.id) == ["m3", "m4", "m5", "m6"])
        #expect(first.earlierMessagesCursor == "c0")

        // 重开：缓存里已经有 m3、m4，但游标从最新一页重新开始。
        let reopened = RemoteMonitorStore(
            server: server, api: api, cache: cache,
            persistServer: { _ in }, sleep: { _ in }
        )
        await reopened.connect()
        await reopened.select("s1")
        #expect(reopened.messages.map(\.id) == ["m3", "m4", "m5", "m6"])
        #expect(reopened.earlierMessagesCursor == "c1")

        // 一次点击应该跨过缓存里已有的 c1 页，直接带出真正更早的 m1、m2。
        await reopened.loadEarlierMessages()
        #expect(reopened.messages.map(\.id) == ["m1", "m2", "m3", "m4", "m5", "m6"])
        #expect(reopened.earlierMessagesCursor == nil)
    }

    @Test("模型目录按电脑缓存，重开先用缓存")
    func cachesModelCatalog() async {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("feral-models-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = RemoteCache(root: root)

        let api = FakeRemoteAPI()
        api.infoHandler = { _, _ in RemoteServerInfo(version: "1", pid: 1, urls: nil) }
        api.sessionsHandler = { _ in [] }
        api.activeHandler = { _ in [] }
        api.eventsHandler = { _ in AsyncThrowingStream { _ in } }
        api.modelsHandler = { _, _ in
            [RemoteModelInfo(
                providerID: "opencode-go", modelID: "deepseek-v4.1-flash",
                name: "DeepSeek V4.1 Flash 1017",
                catalogID: "deepseek-v4.1-flash", contextLimit: 200_000,
                variants: ["low", "high"]
            )]
        }

        let store = RemoteMonitorStore(
            server: server, api: api, cache: cache,
            persistServer: { _ in }, sleep: { _ in }
        )
        await store.connect()
        await store.waitForModelsLoad()
        #expect(store.models.map(\.name) == ["DeepSeek V4.1 Flash 1017"])
        #expect(store.models.first?.variants == ["low", "high"])

        // 同一个电脑的缓存：新 store 还没联网，init 就应该有目录。
        let reopened = RemoteMonitorStore(
            server: server, api: FakeRemoteAPI(), cache: cache,
            persistServer: { _ in }, sleep: { _ in }
        )
        #expect(reopened.models.map(\.name) == ["DeepSeek V4.1 Flash 1017"])
        #expect(reopened.models.first?.variants == ["low", "high"])
    }

    @Test("快照与已有历史合并，不丢更早不重复")
    func mergesSnapshots() async {
        let api = FakeRemoteAPI()
        api.infoHandler = { _, _ in RemoteServerInfo(version: "1", pid: 1, urls: nil) }
        api.sessionsHandler = { _ in
            [RemoteSession(id: "s1", projectID: "p", title: "A", directory: "/a", updatedAt: .init(), idleMilliseconds: nil, viewedMilliseconds: nil, model: nil, parentID: nil)]
        }
        api.messagesHandler = { _, _, _ in RemoteMessagesPage(messages: []) }
        api.eventsHandler = { _ in AsyncThrowingStream { _ in } }

        let store = makeStore(api)
        await store.connect()
        await store.select("s1")

        store.handle(.snapshot(
            sessionID: "s1",
            messages: [message("old1"), message("old2"), message("new")],
            hasMore: true
        ))
        store.handle(.snapshot(
            sessionID: "s1",
            messages: [message("new"), message("next")],
            hasMore: false
        ))
        store.handle(.snapshot(sessionID: "other", messages: [message("x")], hasMore: false))
        store.handle(.agentState(
            sessionID: "s1", model: "kimi-code/k3.1-pro",
            thinking: "high", permissionMode: "yolo"
        ))

        #expect(store.messages.map(\.id) == ["old1", "old2", "new", "next"])
        #expect(store.earlierMessagesCursor == nil)
        #expect(store.sessions.first?.model == "kimi-code/k3.1-pro")
    }

    @Test("旧 REST 页落后于新快照时不丢尾部消息")
    func mergeKeepsTrailing() async {
        let api = FakeRemoteAPI()
        api.infoHandler = { _, _ in RemoteServerInfo(version: "1", pid: 1, urls: nil) }
        api.sessionsHandler = { _ in
            [RemoteSession(id: "s1", projectID: "p", title: "A", directory: "/a", updatedAt: .init(), idleMilliseconds: nil, viewedMilliseconds: nil, model: nil, parentID: nil)]
        }
        api.messagesHandler = { _, _, _ in RemoteMessagesPage(messages: []) }
        api.eventsHandler = { _ in AsyncThrowingStream { _ in } }
        let store = makeStore(api)
        await store.connect()
        await store.select("s1")

        store.handle(.snapshot(sessionID: "s1", messages: [message("m3"), message("m4"), message("m5")], hasMore: true))
        store.handle(.snapshot(sessionID: "s1", messages: [message("m3"), message("m4")], hasMore: true))

        #expect(store.messages.map(\.id) == ["m3", "m4", "m5"])
    }

    @Test("数字游标只后退，结束清空")
    func numericCursor() {
        #expect(RemoteCursor.min("5", "9", numeric: true) == "5")
        #expect(RemoteCursor.min(nil, "9", numeric: true) == "9")
        #expect(RemoteCursor.min("5", nil, numeric: true) == nil)
        #expect(RemoteCursor.min("cursorA", nil, numeric: false) == "cursorA")
    }

    private func message(_ id: String) -> RemoteMessage {
        RemoteMessage(id: id, role: .user, text: id)
    }

    @Test("没有选中会话时也能按目录列文件、读文件")
    func browsesFilesWithoutSelectedSession() async {
        let api = FakeRemoteAPI()
        api.infoHandler = { _, _ in RemoteServerInfo(version: "1", pid: 1, urls: nil) }
        api.eventsHandler = { _ in AsyncThrowingStream { _ in } }
        var listedPath: String?
        api.listDirectoryHandler = { _, _, path in
            listedPath = path
            return RemoteFileListing(directory: path ?? "/", entries: [])
        }
        api.readFileHandler = { _, _, path in "content of \(path)" }
        let store = makeStore(api)
        await store.connect()
        #expect(store.selectedSessionID == nil)

        let listing = try? await store.listFiles(directory: "/work/feral")
        #expect(listedPath == "/work/feral")
        #expect(listing?.directory == "/work/feral")

        let content = try? await store.readFile(
            directory: "/work/feral", path: "/work/feral/a.swift"
        )
        #expect(content == "content of /work/feral/a.swift")
    }

    @Test("列目录失败时把服务端错误抛给调用方")
    func listFilesPropagatesError() async {
        let api = FakeRemoteAPI()
        api.infoHandler = { _, _ in RemoteServerInfo(version: "1", pid: 1, urls: nil) }
        api.eventsHandler = { _ in AsyncThrowingStream { _ in } }
        api.listDirectoryHandler = { _, _, _ in throw RemoteError("读目录失败") }
        let store = makeStore(api)
        await store.connect()

        do {
            _ = try await store.listFiles(directory: "/work")
            Issue.record("应当抛错")
        } catch {
            #expect((error as? RemoteError)?.message == "读目录失败")
        }
    }

    @Test("会话打开时加载 @ 提及用的文件列表")
    func loadsMentionFiles() async {
        let api = FakeRemoteAPI()
        api.infoHandler = { _, _ in RemoteServerInfo(version: "1", pid: 1, urls: nil) }
        api.eventsHandler = { _ in AsyncThrowingStream { _ in } }
        api.listDirectoryHandler = { _, _, path in
            RemoteFileListing(directory: path ?? "/", entries: [
                RemoteFileEntry(path: "/work/a.swift", type: "file"),
            ])
        }
        let store = makeStore(api)
        await store.connect()

        await store.loadMentionFiles(directory: "/work")

        #expect(store.mentionFiles.map(\.path) == ["/work/a.swift"])
    }
}

@Suite("远程 monitor 发送与回执", .serialized)
@MainActor
struct RemoteMonitorSendTests {
    private let server = RemoteServer(name: "Mac", url: "http://192.168.1.2:4096", token: "tok")

    private func connectedStore(_ api: FakeRemoteAPI, idle: Int64 = 200, viewed: Int64 = 100) async -> RemoteMonitorStore {
        api.infoHandler = { _, _ in RemoteServerInfo(version: "1", pid: 1, urls: nil) }
        api.sessionsHandler = { _ in
            [RemoteSession(id: "s1", projectID: "p", title: "A", directory: "/a", updatedAt: .init(), idleMilliseconds: idle, viewedMilliseconds: viewed, model: nil, parentID: nil)]
        }
        api.eventsHandler = { _ in AsyncThrowingStream { _ in } }
        let store = RemoteMonitorStore(server: server, api: api, persistServer: { _ in }, sleep: { _ in })
        await store.connect()
        await store.select("s1")
        return store
    }

    @Test("发送插入 pending 气泡并带 delivery")
    func sendsPrompt() async {
        let api = FakeRemoteAPI()
        let store = await connectedStore(api)

        await store.send("继续修", delivery: .steer)

        #expect(api.promptCalls.count == 1)
        #expect(api.promptCalls[0].text == "继续修")
        #expect(api.promptCalls[0].delivery == .steer)
        #expect(api.promptCalls[0].messageID.hasPrefix("msg_"))
        #expect(store.messages.last?.text == "继续修")
        #expect(store.messages.last?.status == .sent)
    }

    @Test("发送失败标红并保留原文")
    func sendFailure() async {
        let api = FakeRemoteAPI()
        api.promptHandler = { _, _, _, _, _, _, _ in throw RemoteError("断线了") }
        let store = await connectedStore(api)

        await store.send("继续修", delivery: nil)

        #expect(store.messages.last?.status == .failed("断线了"))
        #expect(store.sendError == "断线了")
    }

    @Test("只发图的失败消息带图进 outbox，重试仍带图")
    func imageOnlySendRetriesWithImages() async {
        let api = FakeRemoteAPI()
        var fail = true
        api.promptHandler = { _, _, _, _, _, _, messageID in if fail { throw RemoteError("断线了") }; return RemotePromptReceipt(promptID: messageID, status: .running) }
        let store = await connectedStore(api)
        let image = RemoteImage(id: "img", data: Data([1]), mime: "image/jpeg", name: "a.jpg")

        await store.send("", images: [image], delivery: nil)

        #expect(store.messages.last?.images == [image])
        #expect(store.outbox.first?.images == [image])
        #expect(api.promptCalls.last?.images == [image])
        #expect(api.promptCalls.last?.text == "")

        fail = false
        await store.flushOutbox()

        #expect(store.outbox.isEmpty)
        #expect(api.promptCalls.count == 2)
        #expect(api.promptCalls.last?.images == [image])
    }

    @Test("停止与取消排队")
    func stopAndCancelInbox() async {
        let api = FakeRemoteAPI()
        var interrupted = false
        var cancelled: String?
        api.interruptHandler = { _, _ in interrupted = true }
        api.cancelInboxHandler = { _, _, id in cancelled = id }
        let store = await connectedStore(api)
        store.handle(.inboxEnqueued(RemoteInboxItem(
            id: "i1", sessionID: "s1", text: "排队", delivery: .queue, isCompaction: false
        )))

        await store.stop()
        await store.cancelInbox("i1")

        #expect(interrupted)
        #expect(cancelled == "i1")
    }

    @Test("阅读回执只在 idle 前进时写，并处理其他客户端的 viewed")
    func readReceipts() async {
        let api = FakeRemoteAPI()
        let store = await connectedStore(api)

        #expect(api.viewedCalls.count == 1)
        #expect(api.viewedCalls[0].idle == 200)

        await store.markViewedIfNeeded()
        #expect(api.viewedCalls.count == 1)

        store.handle(.sessionViewed(sessionID: "s1", idle: 300))
        #expect(store.sessions.first?.viewedMilliseconds == 300)
    }

}

@Suite("远程 monitor 权限与表单", .serialized)
@MainActor
struct RemoteMonitorRequestsTests {
    private let server = RemoteServer(name: "Mac", url: "http://192.168.1.2:4096", token: "tok")

    private func store(_ api: FakeRemoteAPI) async -> RemoteMonitorStore {
        api.infoHandler = { _, _ in RemoteServerInfo(version: "1", pid: 1, urls: nil) }
        api.sessionsHandler = { _ in
            [RemoteSession(id: "root", projectID: "p", title: "Root", directory: "/a", updatedAt: .init(), idleMilliseconds: nil, viewedMilliseconds: nil, model: nil, parentID: nil)]
        }
        api.sessionHandler = { _, id in
            RemoteSession(
                id: id, projectID: "p", title: id == "other" ? "Other" : "Child",
                directory: "/a", updatedAt: .init(), idleMilliseconds: nil,
                viewedMilliseconds: nil, model: nil,
                parentID: id == "other" ? nil : "root"
            )
        }
        api.eventsHandler = { _ in AsyncThrowingStream { _ in } }
        let store = RemoteMonitorStore(server: server, api: api, persistServer: { _ in }, sleep: { _ in })
        await store.connect()
        await store.select("root")
        return store
    }

    @Test("子代理请求归到根 session，其他 session 的请求不显示")
    func filtersByRootSession() async {
        let api = FakeRemoteAPI()
        api.pendingHandler = { _, _, _ in
            RemotePendingRequests(
                permissions: [
                    RemotePermissionRequest(id: "p1", sessionID: "root", action: "bash", resources: ["ls"], save: nil),
                    RemotePermissionRequest(id: "p2", sessionID: "child", action: "edit", resources: ["a.swift"], save: nil),
                    RemotePermissionRequest(id: "p3", sessionID: "other", action: "bash", resources: ["rm"], save: nil),
                ],
                forms: [
                    RemoteFormRequest(id: "f1", sessionID: "child", title: "问", fields: [], metadata: nil),
                    RemoteFormRequest(id: "f2", sessionID: "global", title: "全局", fields: [], metadata: nil),
                ]
            )
        }
        let store = await store(api)

        #expect(store.pendingPermissions.map(\.id) == ["p1", "p2"])
        #expect(store.pendingForms.map(\.id) == ["f1", "f2"])
    }

    @Test("刷新/重连重新拉权限快照")
    func refreshesPendingSnapshot() async {
        let api = FakeRemoteAPI()
        api.pendingHandler = { _, _, _ in RemotePendingRequests() }
        let store = await store(api)
        let before = api.pendingCalls.count

        await store.refresh()

        #expect(api.pendingCalls.count > before)
    }

    @Test("回复权限成功后移除；409 提示已在别处处理")
    func repliesPermission() async {
        let api = FakeRemoteAPI()
        api.pendingHandler = { _, _, _ in
            RemotePendingRequests(permissions: [
                RemotePermissionRequest(id: "p1", sessionID: "root", action: "bash", resources: ["ls"], save: nil)
            ])
        }
        var replied: RemotePermissionDecision?
        api.replyPermissionHandler = { _, _, _, decision, _ in replied = decision }
        let store = await store(api)
        #expect(store.pendingPermissions.count == 1)

        await store.replyPermission(store.pendingPermissions[0], decision: .once)

        #expect(replied == .once)
        #expect(store.pendingPermissions.isEmpty)
    }

    @Test("表单回复与取消")
    func repliesAndCancelsForm() async {
        let api = FakeRemoteAPI()
        var forms = [RemoteFormRequest(
            id: "f1", sessionID: "root", title: "问", fields: [], metadata: nil
        )]
        api.pendingHandler = { _, _, _ in RemotePendingRequests(forms: forms) }
        var answered: [String: RemoteFormValue] = [:]
        var cancelled = false
        api.replyFormHandler = { _, _, _, answer in answered = answer }
        api.cancelFormHandler = { _, _, _ in cancelled = true }
        let store = await store(api)

        await store.replyForm(store.pendingForms[0], answer: ["ok": .boolean(true)])
        #expect(answered["ok"] == .boolean(true))
        #expect(store.pendingForms.isEmpty)

        // 刚回复的表单在墓碑 TTL 内不会因慢半拍的 old snapshot 复活。
        await store.refresh()
        #expect(store.pendingForms.isEmpty)

        // 重新拉一次新表单，验证取消路径。
        forms = [RemoteFormRequest(
            id: "f2", sessionID: "root", title: "问 2", fields: [], metadata: nil
        )]
        await store.refresh()
        await store.cancelForm(store.pendingForms[0])
        #expect(cancelled)
    }
}

@Suite("远程 monitor 跨会话隔离", .serialized)
@MainActor
struct RemoteMonitorIsolationTests {
    private let server = RemoteServer(name: "Mac", url: "http://192.168.1.2:4096", token: "tok")

    private func store(_ api: FakeRemoteAPI) async -> RemoteMonitorStore {
        api.infoHandler = { _, _ in RemoteServerInfo(version: "1", pid: 1, urls: nil) }
        api.sessionsHandler = { _ in
            [
                RemoteSession(id: "s1", projectID: "p", title: "A", directory: "/a", updatedAt: .init(), idleMilliseconds: nil, viewedMilliseconds: nil, model: nil, parentID: nil),
                RemoteSession(id: "s2", projectID: "p", title: "B", directory: "/b", updatedAt: .init(), idleMilliseconds: nil, viewedMilliseconds: nil, model: nil, parentID: nil),
            ]
        }
        api.eventsHandler = { _ in AsyncThrowingStream { _ in } }
        let store = RemoteMonitorStore(server: server, api: api, persistServer: { _ in }, sleep: { _ in })
        await store.connect()
        await store.select("s1")
        return store
    }

    @Test("另一个 session 的正文/工具事件不污染当前消息")
    func transcriptEventsAreScoped() async {
        let api = FakeRemoteAPI()
        let store = await store(api)

        store.handle(.textDelta(sessionID: "s2", messageID: "m2", ordinal: 0, delta: "别的会话"))
        store.handle(.reasoningDelta(sessionID: "s2", messageID: "m2", ordinal: 1, delta: "别的思考"))
        store.handle(.tool(sessionID: "s2", messageID: "m2", toolID: "t", name: "bash", status: .running, output: nil, input: nil))

        #expect(store.messages.isEmpty)
    }

    @Test("另一个 session 的排队消息不进入当前输入框")
    func inboxIsScoped() async {
        let api = FakeRemoteAPI()
        let store = await store(api)

        store.handle(.inboxEnqueued(RemoteInboxItem(
            id: "i2", sessionID: "s2", text: "别的", delivery: .queue, isCompaction: false
        )))
        #expect(store.inbox.isEmpty)

        store.handle(.inboxEnqueued(RemoteInboxItem(
            id: "i1", sessionID: "s1", text: "自己的", delivery: .queue, isCompaction: false
        )))
        #expect(store.inbox.map(\.id) == ["i1"])
    }

    @Test("权限事件给列表打等待标记，回复后清除")
    func attentionTracked() async {
        let api = FakeRemoteAPI()
        var pending: [RemotePermissionRequest] = [
            RemotePermissionRequest(id: "p1", sessionID: "s1", action: "bash", resources: [], save: nil)
        ]
        api.pendingHandler = { _, _, _ in RemotePendingRequests(permissions: pending) }
        let store = await store(api)

        store.handle(.permissionAsked(sessionID: "s1"))
        try? await Task.sleep(for: .milliseconds(30))
        #expect(store.attentionSessionIDs.contains("s1"))

        pending = []
        store.handle(.permissionReplied(sessionID: "s1", requestID: "p1"))
        try? await Task.sleep(for: .milliseconds(30))
        #expect(!store.attentionSessionIDs.contains("s1"))
    }

    @Test("切换会话后，旧的权限刷新结果不覆盖新会话")
    func stalePendingRefreshDoesNotOverwrite() async {
        let api = FakeRemoteAPI()
        api.pendingHandler = { _, _, directory in
            if directory == "/a" {
                try? await Task.sleep(for: .milliseconds(80))
                return RemotePendingRequests(permissions: [
                    RemotePermissionRequest(id: "old", sessionID: "s1", action: "old", resources: [], save: nil)
                ])
            }
            return RemotePendingRequests(permissions: [
                RemotePermissionRequest(id: "new", sessionID: "s2", action: "new", resources: [], save: nil)
            ])
        }
        let store = await store(api)

        // 让 s1 的权限刷新先跑起来，再切到 s2。
        _Concurrency.Task { await store.select("s1") }
        try? await Task.sleep(for: .milliseconds(10))
        await store.select("s2")
        try? await Task.sleep(for: .milliseconds(120))

        #expect(store.pendingPermissions.map(\.id) == ["new"])
    }

    @Test("权限快照失败时保留上一份卡片并报错")
    func pendingFailureKeepsLastSnapshot() async {
        let api = FakeRemoteAPI()
        var shouldFail = false
        api.pendingHandler = { _, _, _ in
            if shouldFail { throw RemoteError("权限列表拉取失败") }
            return RemotePendingRequests(permissions: [
                RemotePermissionRequest(id: "p1", sessionID: "s1", action: "bash", resources: [], save: nil)
            ])
        }
        let store = await store(api)
        #expect(store.pendingPermissions.map(\.id) == ["p1"])

        shouldFail = true
        await store.refresh()

        #expect(store.pendingPermissions.map(\.id) == ["p1"])
        #expect(store.pendingError == "权限列表拉取失败")
    }

    @Test("lineage 查询失败时 fail open，仍显示请求")
    func lineageFailureFailsOpen() async {
        let api = FakeRemoteAPI()
        api.sessionHandler = { _, _ in throw RemoteError("无 lineage") }
        api.pendingHandler = { _, _, _ in
            RemotePendingRequests(permissions: [
                RemotePermissionRequest(id: "p1", sessionID: "child", action: "bash", resources: [], save: nil)
            ])
        }
        let store = await store(api)

        #expect(store.pendingPermissions.map(\.id) == ["p1"])
    }

    @Test("详情页不可见时不写阅读回执")
    func noReceiptWhenDetailNotVisible() async {
        let api = FakeRemoteAPI()
        api.sessionsHandler = { _ in
            [RemoteSession(id: "s1", projectID: "p", title: "A", directory: "/a", updatedAt: .init(), idleMilliseconds: 300, viewedMilliseconds: 100, model: nil, parentID: nil)]
        }
        let store = await store(api)
        let before = api.viewedCalls.count

        store.setDetailVisible(false)
        await store.markViewedIfNeeded()

        #expect(api.viewedCalls.count == before)
    }

    @Test("409 回复提示已在别处处理并重拉")
    func conflictRefresh() async {
        let api = FakeRemoteAPI()
        api.pendingHandler = { _, _, _ in
            RemotePendingRequests(permissions: [
                RemotePermissionRequest(id: "p1", sessionID: "s1", action: "bash", resources: [], save: nil)
            ])
        }
        api.replyPermissionHandler = { _, _, _, _, _ in
            throw RemoteError("already", statusCode: 409)
        }
        let store = await store(api)
        let before = api.pendingCalls.count

        await store.replyPermission(store.pendingPermissions[0], decision: .once)

        #expect(store.sendError == "已在别处处理或已过期。")
        #expect(api.pendingCalls.count > before)
    }

    @Test("离开会话时取消在途请求不把 cancelled 报成错误")
    func cancelledSelectionDoesNotReportError() async throws {
        let api = FakeRemoteAPI()
        api.infoHandler = { _, _ in RemoteServerInfo(version: "1", pid: 1, urls: nil) }
        api.sessionsHandler = { _ in
            [RemoteSession(id: "s1", projectID: "p", title: "A", directory: "/a", updatedAt: .init(), idleMilliseconds: nil, viewedMilliseconds: nil, model: nil, parentID: nil)]
        }
        api.activeHandler = { _ in [] }
        api.eventsHandler = { _ in AsyncThrowingStream { _ in } }
        api.pendingHandler = { _, _, _ in
            do {
                try await Task.sleep(for: .seconds(5))
                return RemotePendingRequests()
            } catch {
                throw URLError(.cancelled)
            }
        }
        let store = RemoteMonitorStore(server: server, api: api, persistServer: { _ in }, sleep: { _ in })
        await store.connect()

        let task = Task { await store.select("s1") }
        for _ in 0..<100 where api.pendingCalls.isEmpty {
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(!api.pendingCalls.isEmpty)
        task.cancel()
        await task.value

        #expect(store.sendError == nil)
        #expect(store.pendingError == nil)
    }

    @Test("重新进入会话会清掉上一次残留的 pendingError")
    func selectClearsPreviousPendingError() async throws {
        let api = FakeRemoteAPI()
        api.infoHandler = { _, _ in RemoteServerInfo(version: "1", pid: 1, urls: nil) }
        api.sessionsHandler = { _ in
            [
                RemoteSession(id: "s1", projectID: "p", title: "A", directory: "/a", updatedAt: .init(), idleMilliseconds: nil, viewedMilliseconds: nil, model: nil, parentID: nil),
                RemoteSession(id: "s2", projectID: "p", title: "B", directory: "/b", updatedAt: .init(), idleMilliseconds: nil, viewedMilliseconds: nil, model: nil, parentID: nil),
            ]
        }
        api.activeHandler = { _ in [] }
        api.eventsHandler = { _ in AsyncThrowingStream { _ in } }
        var shouldFail = true
        api.pendingHandler = { _, _, _ in
            if shouldFail { throw RemoteError("权限列表拉取失败") }
            try await Task.sleep(for: .seconds(5))
            return RemotePendingRequests()
        }
        let store = RemoteMonitorStore(server: server, api: api, persistServer: { _ in }, sleep: { _ in })
        await store.connect()
        await store.select("s1")
        #expect(store.pendingError == "权限列表拉取失败")

        shouldFail = false
        let before = api.pendingCalls.count
        let task = Task { await store.select("s2") }
        for _ in 0..<100 where api.pendingCalls.count == before {
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(api.pendingCalls.count > before)
        #expect(store.pendingError == nil)
        task.cancel()
        await task.value
    }

    @Test("旧会话被取消的加载不会污染新会话的错误提示")
    func cancelledOldSessionDoesNotOverwriteNewSession() async throws {
        let api = FakeRemoteAPI()
        api.infoHandler = { _, _ in RemoteServerInfo(version: "1", pid: 1, urls: nil) }
        api.sessionsHandler = { _ in
            [
                RemoteSession(id: "s1", projectID: "p", title: "A", directory: "/a", updatedAt: .init(), idleMilliseconds: nil, viewedMilliseconds: nil, model: nil, parentID: nil),
                RemoteSession(id: "s2", projectID: "p", title: "B", directory: "/b", updatedAt: .init(), idleMilliseconds: nil, viewedMilliseconds: nil, model: nil, parentID: nil),
            ]
        }
        api.activeHandler = { _ in [] }
        api.eventsHandler = { _ in AsyncThrowingStream { _ in } }
        api.messagesHandler = { _, sessionID, _ in
            if sessionID == "s1" {
                do {
                    try await Task.sleep(for: .seconds(5))
                    return RemoteMessagesPage(messages: [])
                } catch {
                    throw URLError(.cancelled)
                }
            }
            return RemoteMessagesPage(messages: [])
        }
        let store = RemoteMonitorStore(server: server, api: api, persistServer: { _ in }, sleep: { _ in })
        await store.connect()

        let first = Task { await store.select("s1") }
        try? await Task.sleep(for: .milliseconds(30))
        await store.select("s2")
        first.cancel()
        await first.value

        #expect(store.selectedSessionID == "s2")
        #expect(store.sendError == nil)
        #expect(store.pendingError == nil)
    }
}
