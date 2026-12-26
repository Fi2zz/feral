import Foundation
import Testing

@testable import Feral

private final class ConnectTestGate: @unchecked Sendable {
    private let lock = NSLock()
    private var open = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    var isOpen: Bool {
        lock.lock()
        defer { lock.unlock() }
        return open
    }

    func signal() {
        lock.lock()
        open = true
        let pending = waiters
        waiters.removeAll()
        lock.unlock()
        for waiter in pending { waiter.resume() }
    }

    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { continuation in
            lock.lock()
            if open {
                lock.unlock()
                continuation.resume()
                return
            }
            waiters.append(continuation)
            lock.unlock()
        }
    }
}

@Suite("远程连接与首屏加载提速", .serialized)
@MainActor
struct RemoteConnectPerformanceTests {
    private func makeSession(_ id: String) -> RemoteSession {
        RemoteSession(
            id: id, projectID: "p1", title: id, directory: "/repo",
            updatedAt: .init(timeIntervalSince1970: 100), idleMilliseconds: nil,
            viewedMilliseconds: nil, model: nil, parentID: nil
        )
    }

    private func makeMessage(_ id: String, text: String = "hello") -> RemoteMessage {
        RemoteMessage(id: id, role: .assistant, text: text, sourceTurnID: "t_\(id)", ordinal: 1)
    }

    private func baseAPI() -> FakeRemoteAPI {
        let api = FakeRemoteAPI()
        api.infoHandler = { _, _ in RemoteServerInfo(version: "2.11.0", pid: nil, urls: nil) }
        api.sessionsHandler = { _ in [self.makeSession("s1")] }
        api.activeHandler = { _ in [] }
        api.eventsHandler = { _ in AsyncThrowingStream { _ in } }
        api.modelsHandler = { _, _ in [] }
        api.inboxHandler = { _, _ in [] }
        api.pendingHandler = { _, _, _ in RemotePendingRequests() }
        return api
    }

    private func makeStore(
        _ api: FakeRemoteAPI, provider: RemoteProvider = .opencode
    ) -> RemoteMonitorStore {
        let cache = RemoteCache(
            root: FileManager.default.temporaryDirectory
                .appendingPathComponent("feral-connect-perf-\(UUID().uuidString)")
        )
        let server = RemoteServer(
            id: "srv-perf", name: "Mac", url: "https://code-rc.kimi.com",
            token: "tok", provider: provider,
            deviceID: provider == .kimiCode ? "dev-1" : nil
        )
        return RemoteMonitorStore(
            server: server, api: api, cache: cache,
            defaults: UserDefaults(suiteName: "perf-\(UUID().uuidString)") ?? .standard,
            persistServer: { _ in }, sleep: { _ in }
        )
    }

    private func waitUntil(
        timeoutMS: Int = 500, _ condition: () -> Bool
    ) async -> Bool {
        let steps = max(1, timeoutMS / 10)
        for _ in 0..<steps {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    @Test("其他会话的 WS 事件不导致当前会话拉取的消息页被丢弃")
    func unrelatedSessionEventsDoNotDropFetchedDetail() async {
        let api = baseAPI()
        let started = ConnectTestGate()
        let release = ConnectTestGate()
        api.messagesHandler = { _, sessionID, _ in
            guard sessionID == "s1" else { return RemoteMessagesPage(messages: []) }
            started.signal()
            await release.wait()
            return RemoteMessagesPage(messages: [self.makeMessage("m1", text: "拉到的消息")])
        }
        let store = makeStore(api)
        await store.connect()
        defer { store.disconnect() }

        let task = Task { await store.select("s1") }
        #expect(await waitUntil { started.isOpen })

        store.handle(.textDelta(sessionID: "other", messageID: "m_other", ordinal: 1, delta: "别的会话在输出"))
        release.signal()
        await task.value

        #expect(store.messages.map(\.id) == ["m1"])
        #expect(!store.isLoadingDetail)
    }

    @Test("models 接口卡住时不阻塞进入 connected，接口返回后再补模型目录")
    func connectedDoesNotWaitForSlowModels() async {
        let api = baseAPI()
        api.sessionsHandler = { _ in [self.makeSession("s1")] }
        let modelsGate = ConnectTestGate()
        api.modelsHandler = { _, _ in
            await modelsGate.wait()
            return [RemoteModelInfo(providerID: "kimi", modelID: "k2", name: "K2")]
        }
        let store = makeStore(api)
        defer {
            modelsGate.signal()
            store.disconnect()
        }

        let connectTask = Task { await store.connect() }
        let reachedConnected = await waitUntil { store.phase == .connected }
        #expect(reachedConnected)
        #expect(!modelsGate.isOpen)

        modelsGate.signal()
        await connectTask.value
        _ = await waitUntil { store.models.map(\.modelID) == ["k2"] }
        #expect(store.models.map(\.modelID) == ["k2"])
    }

    @Test("WebSocket 事件流在首屏消息返回前就启动，且并发 connect/select 不重复拉同一页消息")
    func eventsStartBeforeDetailAndDetailIsDeduped() async {
        let api = baseAPI()
        api.sessionsHandler = { _ in [self.makeSession("s1")] }
        let messagesStarted = ConnectTestGate()
        let messagesGate = ConnectTestGate()
        api.messagesHandler = { _, _, _ in
            messagesStarted.signal()
            await messagesGate.wait()
            return RemoteMessagesPage(messages: [self.makeMessage("m1")])
        }
        let store = makeStore(api)
        defer {
            messagesGate.signal()
            store.disconnect()
        }

        let connectTask = Task { await store.connect() }
        let selectTask = Task { await store.select("s1") }
        _ = await waitUntil { messagesStarted.isOpen && store.phase == .connected }

        let eventsStartedEarly = await waitUntil { api.eventsCalls > 0 }
        #expect(eventsStartedEarly, "WS 事件流应在消息页 REST 返回前启动")

        messagesGate.signal()
        await connectTask.value
        await selectTask.value

        #expect(api.messagesCalls.filter { $0 == "s1" }.count == 1)
        #expect(store.messages.map(\.id) == ["m1"])
    }

    @Test("Kimi 首页会话回来即 connected，后续页在后台补齐并合并进列表")
    func kimiFirstPageConnectsAndRestLoadsInBackground() async {
        let api = baseAPI()
        let firstPage = (0..<100).map { self.makeSession("s\($0)") }
        let restPage = [self.makeSession("s100"), self.makeSession("s101")]
        let page2Started = ConnectTestGate()
        let page2Gate = ConnectTestGate()
        api.sessionsPageHandler = { _, cursor, pageSize in
            #expect(pageSize == 100)
            if cursor == nil { return (firstPage, "cursor-2") }
            page2Started.signal()
            await page2Gate.wait()
            return (restPage, nil)
        }
        api.sessionsHandler = { _ in
            await page2Gate.wait()
            return firstPage + restPage
        }
        let store = makeStore(api, provider: .kimiCode)
        defer {
            page2Gate.signal()
            store.disconnect()
        }

        let connectTask = Task { await store.connect() }
        let connectedEarly = await waitUntil { store.phase == .connected }
        #expect(connectedEarly, "首页 100 条会话返回后应立即 connected，不等剩余页")
        #expect(store.sessions.count == 100)

        _ = await waitUntil { page2Started.isOpen }
        #expect(store.sessions.count == 100)

        page2Gate.signal()
        await connectTask.value
        _ = await waitUntil { store.sessions.count == 102 }
        #expect(Set(store.sessions.map(\.id)).count == 102)
        #expect(store.sessions.contains { $0.id == "s101" })
    }

    @Test("loadControlCatalog 的 commands/MCP 不被慢速 models 请求卡住")
    func controlCatalogCommandsNotBlockedByModels() async {
        let api = baseAPI()
        api.commandsHandler = { _ in [RemoteCommand(name: "/compact", description: "压缩")] }
        let modelsGate = ConnectTestGate()
        let blockModels = NSLock()
        var blockingEnabled = false
        api.modelsHandler = { _, _ in
            blockModels.lock()
            let enabled = blockingEnabled
            blockModels.unlock()
            if enabled { await modelsGate.wait() }
            return [RemoteModelInfo(providerID: "kimi", modelID: "k2", name: "K2")]
        }
        let store = makeStore(api)
        await store.connect()
        blockModels.lock()
        blockingEnabled = true
        blockModels.unlock()
        defer {
            modelsGate.signal()
            store.disconnect()
        }

        let task = Task { await store.loadControlCatalog() }
        let commandsLoaded = await waitUntil { store.commands.contains { $0.name == "/compact" } }
        #expect(commandsLoaded)
        modelsGate.signal()
        await task.value
    }

    @Test("首屏消息加载失败给出页面内错误，重试成功后清除并展示消息")
    func detailFailureSurfacesErrorAndRetryRecovers() async {
        let api = baseAPI()
        var attempt = 0
        api.messagesHandler = { _, _, _ in
            attempt += 1
            if attempt == 1 { throw RemoteError("消息加载失败") }
            return RemoteMessagesPage(messages: [self.makeMessage("m1")])
        }
        let store = makeStore(api)
        await store.connect()
        defer { store.disconnect() }

        await store.select("s1")
        #expect(store.detailLoadError == "消息加载失败")
        #expect(!store.isLoadingDetail)

        await store.retryDetail()
        #expect(store.detailLoadError == nil)
        #expect(store.messages.map(\.id) == ["m1"])
    }

    @Test("连接过程记录关键阶段耗时供诊断页展示")
    func recordsConnectionTimings() async {
        let api = baseAPI()
        api.modelsHandler = { _, _ in
            [RemoteModelInfo(providerID: "kimi", modelID: "k2", name: "K2")]
        }
        api.eventsHandler = { _ in
            AsyncThrowingStream { continuation in
                continuation.yield(.connected)
            }
        }
        api.sessionsHandler = { _ in [self.makeSession("s1")] }
        let store = makeStore(api)
        await store.connect()
        defer { store.disconnect() }

        #expect(store.connectionTimings.contains { $0.stage == "info" })
        #expect(store.connectionTimings.contains { $0.stage == "sessions" })
        _ = await waitUntil {
            store.connectionTimings.contains { $0.stage == "models" }
                && store.connectionTimings.contains { $0.stage == "wsFirstEvent" }
        }
        #expect(store.connectionTimings.contains { $0.stage == "models" })
        #expect(store.connectionTimings.contains { $0.stage == "wsFirstEvent" })
    }
}
