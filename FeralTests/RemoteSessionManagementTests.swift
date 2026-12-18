import Foundation
import Testing

@testable import Feral

private actor CreateSessionGate {
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var opened = false
    private(set) var started = false

    func wait() async {
        started = true
        if opened { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        opened = true
        for waiter in waiters { waiter.resume() }
        waiters = []
    }
}

@Suite("远程会话管理 API", .serialized)
struct RemoteSessionManagementClientTests {
    private let server = RemoteServer(name: "Mac", url: "http://192.168.1.2:4096", token: "tok")

    private func client() -> RemoteClient {
        RemoteClient(session: MockRemoteServer.session())
    }

    @Test("project 列表解码")
    func decodesProjects() async throws {
        MockRemoteServer.json(#"[{"id":"p1","canonical":"/tmp/p1","name":"项目一"},{"id":"p2","canonical":"/tmp/p2"}]"#)

        let projects = try await client().projects(server: server)

        #expect(projects.map(\.id) == ["p1", "p2"])
        #expect(projects[0].displayName == "项目一")
        #expect(projects[1].displayName == "p2")
    }

    @Test("新建会话 POST /api/session，解析返回的 session")
    func createsSession() async throws {
        MockRemoteServer.respond { request in
            #expect(request.httpMethod == "POST")
            #expect(request.url?.path == "/api/session")
            return (200, Data(#"{"data":{"id":"s-new","projectID":"p1","title":"新会话","time":{"updated":1730000000000},"location":{"directory":"/tmp/p1"},"parentID":null}}"#.utf8))
        }

        let session = try await client().createSession(server: server, directory: "/tmp/p1")

        #expect(session.id == "s-new")
        #expect(session.directory == "/tmp/p1")
    }

    @Test("重命名、归档、删除、fork、导出走对方法和路径")
    func managementRequests() async throws {
        var seen: [(String, String)] = []
        MockRemoteServer.respond { request in
            seen.append((request.httpMethod ?? "", request.url?.path ?? ""))
            if request.url?.path.hasSuffix("/fork") == true {
                return (200, Data(#"{"data":{"id":"s-fork","projectID":"p1","title":"Fork","time":{"updated":1730000000000},"location":{"directory":"/tmp/p1"},"parentID":null}}"#.utf8))
            }
            if request.url?.path.contains("/export") == true {
                return (200, Data("# exported".utf8))
            }
            return (204, Data())
        }

        _ = try await client().renameSession(server: server, sessionID: "s1", title: "新标题")
        _ = try await client().setArchived(server: server, sessionID: "s1", archived: true)
        _ = try await client().deleteSession(server: server, sessionID: "s1")
        let fork = try await client().forkSession(server: server, sessionID: "s1")
        let export = try await client().exportSession(server: server, sessionID: "s1")

        #expect(fork.id == "s-fork")
        #expect(String(decoding: export, as: UTF8.self) == "# exported")
        #expect(seen.contains { $0 == ("PATCH", "/api/session/s1") })
        #expect(seen.contains { $0 == ("DELETE", "/api/session/s1") })
        #expect(seen.contains { $0 == ("POST", "/api/session/s1/fork") })
        #expect(seen.contains { $0 == ("GET", "/api/experimental/session/s1/export") })
    }
}

@Suite("远程会话管理 Store", .serialized)
@MainActor
struct RemoteSessionManagementStoreTests {
    private let server = RemoteServer(name: "Mac", url: "http://192.168.1.2:4096", token: "tok")

    private func store(_ api: FakeRemoteAPI) async -> RemoteMonitorStore {
        api.infoHandler = { _, _ in RemoteServerInfo(version: "1", pid: 1, urls: nil) }
        api.sessionsHandler = { _ in
            [RemoteSession(id: "s1", projectID: "p1", title: "A", directory: "/a", updatedAt: .init(), idleMilliseconds: nil, viewedMilliseconds: nil, model: nil, parentID: nil)]
        }
        api.eventsHandler = { _ in AsyncThrowingStream { _ in } }
        let store = RemoteMonitorStore(server: server, api: api, persistServer: { _ in }, sleep: { _ in })
        await store.connect()
        return store
    }

    private func session(_ id: String, title: String = "X") -> RemoteSession {
        RemoteSession(id: id, projectID: "p1", title: title, directory: "/a", updatedAt: .init(), idleMilliseconds: nil, viewedMilliseconds: nil, model: nil, parentID: nil)
    }

    @Test("新建插入列表")
    func creates() async {
        let api = FakeRemoteAPI()
        api.createSessionHandler = { _, directory in
            self.session("s-new", title: directory)
        }
        let store = await store(api)

        let created = await store.createSession(directory: "/new")

        #expect(created?.id == "s-new")
        #expect(store.sessions.first?.id == "s-new")
    }

    @Test("新建期间刷新先带回同一会话时不会重复插入")
    func createDedupesAgainstConcurrentRefresh() async {
        let api = FakeRemoteAPI()
        let gate = CreateSessionGate()
        var serverSessions = [self.session("s1")]
        api.infoHandler = { _, _ in RemoteServerInfo(version: "1", pid: 1, urls: nil) }
        api.sessionsHandler = { _ in serverSessions }
        api.activeHandler = { _ in [] }
        api.eventsHandler = { _ in AsyncThrowingStream { _ in } }
        api.createSessionHandler = { _, directory in
            let created = self.session("s-new", title: directory)
            serverSessions.insert(created, at: 0)
            await gate.wait()
            return created
        }
        let store = RemoteMonitorStore(
            server: server, api: api, persistServer: { _ in }, sleep: { _ in }
        )
        await store.connect()

        let creating = _Concurrency.Task { await store.createSession(directory: "/new") }
        for _ in 0..<200 {
            if await gate.started { break }
            await _Concurrency.Task.yield()
        }
        #expect(await gate.started)

        store.handle(.sessionCreated(sessionID: "s-new", parentID: nil))
        for _ in 0..<200 {
            if store.sessions.contains(where: { $0.id == "s-new" }) { break }
            await _Concurrency.Task.yield()
        }
        #expect(store.sessions.map(\.id) == ["s-new", "s1"])

        await gate.open()
        _ = await creating.value

        #expect(store.sessions.map(\.id) == ["s-new", "s1"])
    }

    @Test("重命名、删除、归档、fork 更新列表")
    func mutates() async {
        let api = FakeRemoteAPI()
        api.renameSessionHandler = { _, _, _ in }
        api.deleteSessionHandler = { _, _ in }
        api.archiveSessionHandler = { _, _, _ in }
        api.forkSessionHandler = { _, _ in self.session("s-fork", title: "Fork") }
        let store = await store(api)
        let first = store.sessions[0]

        await store.renameSession(first, title: "B")
        #expect(store.sessions[0].title == "B")

        let forked = await store.forkSession(first)
        #expect(forked?.id == "s-fork")
        #expect(store.sessions.contains { $0.id == "s-fork" })

        await store.archiveSession(first, archived: true)
        #expect(!store.sessions.contains { $0.id == "s1" })

        await store.deleteSession(store.sessions[0])
        #expect(!store.sessions.contains { $0.id == "s-fork" })
    }

    @Test("归档筛选拉归档列表")
    func archivedFilter() async {
        let api = FakeRemoteAPI()
        api.archivedSessionsHandler = { _ in [self.session("s-old")] }
        let store = await store(api)

        await store.setShowsArchived(true)

        #expect(store.showsArchived)
        #expect(store.archivedSessions.map(\.id) == ["s-old"])
    }

    @Test("项目加载成功会清掉之前的操作错误")
    func loadProjectsClearsStaleError() async {
        let api = FakeRemoteAPI()
        api.createSessionHandler = { _, _ in throw RemoteError("新建失败") }
        api.projectsHandler = { _ in [RemoteProject(id: "p1", name: "Feral", directory: "/a")] }
        let store = await store(api)
        _ = await store.createSession(directory: "/a")
        #expect(store.sessionActionError == "新建失败")

        await store.loadProjects()

        #expect(store.projects.map(\.id) == ["p1"])
        #expect(store.sessionActionError == nil)
    }

    @Test("项目加载失败保留错误提示")
    func loadProjectsFailureSetsError() async {
        let api = FakeRemoteAPI()
        api.projectsHandler = { _ in throw RemoteError("读不到项目") }
        let store = await store(api)

        await store.loadProjects()

        #expect(store.sessionActionError == "读不到项目")
    }

    @Test("新建失败不插入会话并保留错误")
    func createFailureKeepsSessionList() async {
        let api = FakeRemoteAPI()
        api.createSessionHandler = { _, _ in throw RemoteError("目录不存在") }
        let store = await store(api)

        let created = await store.createSession(directory: "/bad")

        #expect(created == nil)
        #expect(store.sessions.map(\.id) == ["s1"])
        #expect(store.sessionActionError == "目录不存在")
    }
}

@Suite("远程会话搜索与置顶", .serialized)
@MainActor
struct RemoteSessionSearchTests {
    @Test("置顶排到最前；搜索走 server")
    func pinsAndSearches() async {
        let server = RemoteServer(name: "Mac", url: "http://host", token: "t")
        let api = FakeRemoteAPI()
        api.infoHandler = { _, _ in RemoteServerInfo(version: "1", pid: 1, urls: nil) }
        api.sessionsHandler = { _ in
            [
                RemoteSession(id: "s1", projectID: "p", title: "A", directory: "/a", updatedAt: .init(timeIntervalSince1970: 1), idleMilliseconds: nil, viewedMilliseconds: nil, model: nil, parentID: nil),
                RemoteSession(id: "s2", projectID: "p", title: "B", directory: "/b", updatedAt: .init(timeIntervalSince1970: 2), idleMilliseconds: nil, viewedMilliseconds: nil, model: nil, parentID: nil),
            ]
        }
        api.searchSessionsHandler = { _, query in
            query == "B" ? [RemoteSession(id: "s2", projectID: "p", title: "B", directory: "/b", updatedAt: .init(), idleMilliseconds: nil, viewedMilliseconds: nil, model: nil, parentID: nil)] : []
        }
        api.eventsHandler = { _ in AsyncThrowingStream { _ in } }
        let defaults = UserDefaults(suiteName: "remote-search-\(UUID().uuidString)")!
        let store = RemoteMonitorStore(server: server, api: api, defaults: defaults, persistServer: { _ in }, sleep: { _ in })
        await store.connect()

        store.togglePin("s1")
        #expect(store.sessions.first?.id == "s1")
        #expect(store.isPinned("s1"))

        let results = await store.searchSessions("B")
        #expect(results.map(\.id) == ["s2"])
    }

    @Test("项目置顶可多个，并按电脑持久化")
    func projectPinsPersist() {
        let server = RemoteServer(name: "Mac", url: "http://host", token: "t")
        let defaults = UserDefaults(suiteName: "remote-project-pins-\(UUID().uuidString)")!
        let store = RemoteMonitorStore(
            server: server,
            api: FakeRemoteAPI(),
            defaults: defaults,
            persistServer: { _ in },
            sleep: { _ in }
        )

        store.toggleProjectPin("p1")
        store.toggleProjectPin("p2")
        #expect(store.isProjectPinned("p1"))
        #expect(store.isProjectPinned("p2"))

        let reloaded = RemoteMonitorStore(
            server: server,
            api: FakeRemoteAPI(),
            defaults: defaults,
            persistServer: { _ in },
            sleep: { _ in }
        )
        #expect(reloaded.pinnedProjectIDs == ["p1", "p2"])

        store.toggleProjectPin("p1")
        #expect(!store.isProjectPinned("p1"))
        #expect(store.isProjectPinned("p2"))
    }
}
