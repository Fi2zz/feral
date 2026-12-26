import Foundation
import Testing

@testable import Feral

@Suite("ComputerHomeModel store 复用与清空", .serialized)
@MainActor
struct ComputerHomeStoreReuseTests {
    @Test("同一台电脑重复 select 不重建 store")
    func sameServerKeepsStore() throws {
        let a = RemoteServer(id: "reuse-a", name: "a", url: "http://127.0.0.1:4096", token: "t")
        let service = "feral.test.reuse.\(UUID().uuidString)"
        let serverStore = RemoteServerStore(service: service)
        try serverStore.save([a])
        defer { _ = try? serverStore.remove(id: a.id) }
        let defaults = UserDefaults(suiteName: "reuse-\(UUID().uuidString)")!
        defaults.set(a.id, forKey: "feral.remote.currentComputerID")
        let model = ComputerHomeModel(
            serverStore: serverStore, defaults: defaults,
            makeStore: { RemoteMonitorStore(server: $0, api: FakeRemoteAPI(), persistServer: { _ in }) }
        )
        model.start()
        let store = model.store
        model.select(a)
        #expect(model.store === store)
    }

    @Test("移除所有电脑后断开并清空 store")
    func noServerClearsAndDisconnects() async throws {
        let a = RemoteServer(id: "remove-a", name: "a", url: "http://127.0.0.1:4096", token: "t")
        let service = "feral.test.remove.\(UUID().uuidString)"
        let serverStore = RemoteServerStore(service: service)
        try serverStore.save([a])
        let defaults = UserDefaults(suiteName: "remove-\(UUID().uuidString)")!
        defaults.set(a.id, forKey: "feral.remote.currentComputerID")
        let api = FakeRemoteAPI()
        api.infoHandler = { _, _ in RemoteServerInfo(version: "1", pid: 1, urls: nil) }
        let model = ComputerHomeModel(
            serverStore: serverStore, defaults: defaults,
            makeStore: { RemoteMonitorStore(server: $0, api: api, persistServer: { _ in }) }
        )
        model.start()
        let oldStore = try #require(model.store)
        await oldStore.connect()
        model.remove(a)
        defer { oldStore.disconnect() }

        #expect(oldStore.phase == .idle)
        for _ in 0..<100 where model.store != nil {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(model.store == nil)
        #expect(oldStore.phase == .idle)
    }
}

@Suite("同时只连一台电脑与切换主动断开", .serialized)
@MainActor
struct ComputerSingleConnectionTests {
    private func makeServer(_ id: String, provider: RemoteProvider = .opencode) -> RemoteServer {
        RemoteServer(
            id: id, name: id,
            url: provider == .kimiCode ? "https://code-rc.kimi.com" : "http://\(id).local:4096",
            token: "t", provider: provider, deviceID: provider == .kimiCode ? id : nil
        )
    }

    private func makeAPI(for server: RemoteServer) -> FakeRemoteAPI {
        let api = FakeRemoteAPI()
        api.infoHandler = { _, _ in RemoteServerInfo(version: "1", pid: 1, urls: nil) }
        api.sessionsHandler = { _ in [] }
        api.activeHandler = { _ in [] }
        api.eventsHandler = { _ in AsyncThrowingStream { _ in } }
        return api
    }

    private func makeKeychainStore(
        _ servers: [RemoteServer]
    ) throws -> (RemoteServerStore, String) {
        let service = "feral.test.single-conn.\(UUID().uuidString)"
        let store = RemoteServerStore(service: service)
        try store.save(servers)
        return (store, service)
    }

    private func waitUntil(timeoutMS: Int = 1000, _ condition: () -> Bool) async -> Bool {
        for _ in 0..<(timeoutMS / 10) {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    @Test("切换电脑先断开旧电脑并等旧实时流关闭后才放入新 store")
    func switchDisconnectsOldBeforeCreatingNew() async throws {
        let serverA = makeServer("mac-a", provider: .kimiCode)
        let serverB = makeServer("mac-b", provider: .opencode)
        let (serverStore, service) = try makeKeychainStore([serverA, serverB])
        defer { for s in [serverA, serverB] { _ = try? serverStore.remove(id: s.id) } }
        let defaults = UserDefaults(suiteName: "single-conn-\(UUID().uuidString)")!
        defaults.set(serverA.id, forKey: "feral.remote.currentComputerID")

        let apiA = makeAPI(for: serverA)
        apiA.stopLiveDelayMilliseconds = 80
        let apiB = makeAPI(for: serverB)
        var createdStores: [String: RemoteMonitorStore] = [:]
        let model = ComputerHomeModel(
            serverStore: serverStore, defaults: defaults,
            makeStore: { server in
                let api = server.id == serverA.id ? apiA : apiB
                let store = RemoteMonitorStore(
                    server: server, api: api, persistServer: { _ in }, sleep: { _ in }
                )
                createdStores[server.id] = store
                return store
            }
        )
        model.start()
        await model.store?.connect()
        let storeA = try #require(model.store)
        #expect(storeA.phase == .connected)

        model.select(serverB)
        defer {
            model.store?.disconnect()
            storeA.disconnect()
            _ = createdStores
        }

        #expect(storeA.phase == .idle, "切换应立即主动断开旧电脑")
        try await Task.sleep(for: .milliseconds(25))
        #expect(!apiA.stopLiveFinished)
        #expect(apiB.infoCalls.isEmpty, "旧电脑未关闭前不能连新电脑")
        #expect(storeA.phase == .idle, "旧电脑不能自己重连")

        let created = await waitUntil { model.store?.server.id == serverB.id }
        #expect(created)
        #expect(apiA.stopLiveFinished, "切到新 store 前旧电脑的 WS 已关闭")
        await model.store?.activate()
        let connectedB = await waitUntil { model.store?.phase == .connected }
        #expect(connectedB)
        #expect(apiB.infoCalls.count == 1)
        #expect(storeA.phase == .idle)
    }

    @Test("状态刷新只探测当前选中的电脑，不碰另一台")
    func statusRefreshOnlyProbesCurrentComputer() async throws {
        let serverA = makeServer("kimi-a", provider: .kimiCode)
        let serverB = makeServer("oc-b", provider: .opencode)
        let (serverStore, service) = try makeKeychainStore([serverA, serverB])
        defer { for s in [serverA, serverB] { _ = try? serverStore.remove(id: s.id) } }
        let defaults = UserDefaults(suiteName: "single-conn-\(UUID().uuidString)")!
        defaults.set(serverB.id, forKey: "feral.remote.currentComputerID")

        let statusAPI = makeAPI(for: serverA)
        let model = ComputerHomeModel(
            serverStore: serverStore, defaults: defaults,
            statusStore: RemoteComputerStatusStore(api: statusAPI)
        )
        model.start()
        model.reloadComputers()

        let probed = await waitUntil { !statusAPI.infoCalls.isEmpty }
        #expect(probed)
        try await Task.sleep(for: .milliseconds(80))
        #expect(statusAPI.infoCalls.allSatisfy { $0.server.id == serverB.id })
        #expect(model.statusStore.statuses[serverA.id] == nil)
    }

    @Test("连续快速切换多台电脑只保留最后一台且不并行连接")
    func rapidSwitchKeepsOnlyLastComputer() async throws {
        let a = makeServer("a"), b = makeServer("b"), c = makeServer("c")
        let (serverStore, service) = try makeKeychainStore([a, b, c])
        defer { for s in [a, b, c] { _ = try? serverStore.remove(id: s.id) } }
        let defaults = UserDefaults(suiteName: "single-conn-\(UUID().uuidString)")!
        defaults.set(a.id, forKey: "feral.remote.currentComputerID")

        let apis = [a.id: makeAPI(for: a), b.id: makeAPI(for: b), c.id: makeAPI(for: c)]
        apis[a.id]?.stopLiveDelayMilliseconds = 60
        let model = ComputerHomeModel(
            serverStore: serverStore, defaults: defaults,
            makeStore: { server in
                RemoteMonitorStore(
                    server: server, api: apis[server.id]!,
                    persistServer: { _ in }, sleep: { _ in }
                )
            }
        )
        model.start()
        await model.store?.connect()
        defer { model.store?.disconnect() }

        model.select(b)
        model.select(c)

        let settled = await waitUntil { model.store?.server.id == c.id }
        #expect(settled)
        #expect(apis[a.id]?.stopLiveFinished == true)
        #expect(apis[b.id]?.infoCalls.isEmpty == true)
    }
}
