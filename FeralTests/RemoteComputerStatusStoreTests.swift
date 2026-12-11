import Foundation
import Testing

@testable import Feral

@Suite("侧栏电脑状态")
@MainActor
struct RemoteComputerStatusStoreTests {
    @Test("一台在线显示运行中数量，另一台失败只影响自己")
    func refreshesEachComputerIndependently() async {
        let api = FakeRemoteAPI()
        api.infoHandler = { server, _ in
            if server.name == "offline" { throw RemoteError("no") }
            return RemoteServerInfo(version: "1", pid: 1, urls: nil)
        }
        api.activeHandler = { server in
            server.name == "offline" ? [] : ["a", "b"]
        }
        api.sessionsHandler = { _ in
            [RemoteSession(id: "a", projectID: "p", title: "Running", directory: "/a", updatedAt: .init(), idleMilliseconds: nil, viewedMilliseconds: nil, model: nil, parentID: nil)]
        }
        let store = RemoteComputerStatusStore(api: api)
        let online = RemoteServer(name: "online", url: "http://a:4096", token: "t")
        let offline = RemoteServer(name: "offline", url: "http://b:4096", token: "t")

        await store.refresh(servers: [online, offline])

        #expect(store.statuses[online.id]?.isOnline == true)
        #expect(store.statuses[online.id]?.runningCount == 2)
        #expect(store.statuses[online.id]?.runningSessions.map(\.id) == ["a"])
        #expect(store.statuses[online.id]?.sessions.map(\.id) == ["a"])
        #expect(store.statuses[online.id]?.sessionError == nil)
        #expect(store.statuses[offline.id]?.isOnline == false)
        #expect(store.statuses[offline.id]?.sessions.isEmpty == true)
    }

    @Test("会话读取失败仍算在线，但标记错误")
    func marksSessionLoadFailure() async {
        let api = FakeRemoteAPI()
        api.infoHandler = { _, _ in RemoteServerInfo(version: "1", pid: 1, urls: nil) }
        api.sessionsHandler = { _ in throw RemoteError("boom") }
        let store = RemoteComputerStatusStore(api: api)
        let server = RemoteServer(name: "Mac", url: "http://a:4096", token: "t")

        await store.refresh(servers: [server])

        #expect(store.statuses[server.id]?.isOnline == true)
        #expect(store.statuses[server.id]?.sessions.isEmpty == true)
        #expect(store.statuses[server.id]?.sessionError != nil)
    }

    @Test("刷新后清掉不再配对的电脑状态")
    func purgesRemovedServers() async {
        let api = FakeRemoteAPI()
        api.infoHandler = { _, _ in RemoteServerInfo(version: "1", pid: 1, urls: nil) }
        let store = RemoteComputerStatusStore(api: api)
        let first = RemoteServer(name: "A", url: "http://a:4096", token: "t")
        let second = RemoteServer(name: "B", url: "http://b:4096", token: "t")

        await store.refresh(servers: [first, second])
        await store.refresh(servers: [first])

        #expect(store.statuses[first.id] != nil)
        #expect(store.statuses[second.id] == nil)
    }
}

@Suite("侧栏电脑状态：备用地址")
@MainActor
struct RemoteComputerStatusFallbackTests {
    @Test("首选地址死了，备用地址仍显示在线")
    func fallsBackToAlternateAddress() async {
        let api = FakeRemoteAPI()
        api.infoHandler = { _, url in
            if url.contains("tailnet") { return RemoteServerInfo(version: "1", pid: 1, urls: nil) }
            throw RemoteError("lan down")
        }
        api.activeHandler = { _ in ["s1"] }
        let store = RemoteComputerStatusStore(api: api)
        let server = RemoteServer(
            name: "Mac", url: "http://192.168.1.2:4096", token: "t",
            alternateURLs: ["http://tailnet:4096"]
        )

        await store.refresh(servers: [server])

        #expect(store.statuses[server.id]?.isOnline == true)
        #expect(store.statuses[server.id]?.runningCount == 1)
    }
}
