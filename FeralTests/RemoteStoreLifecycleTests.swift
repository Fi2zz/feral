import Foundation
import Testing

@testable import Feral

@Suite("远程 store 替换", .serialized)
@MainActor
struct RemoteStoreLifecycleTests {
    private func server(_ id: String) -> RemoteServer {
        RemoteServer(id: id, name: id, url: "http://127.0.0.1:4096", token: "t")
    }

    private func connectedStore(_ server: RemoteServer) async -> RemoteMonitorStore {
        let api = FakeRemoteAPI()
        api.infoHandler = { _, _ in RemoteServerInfo(version: "1", pid: 1, urls: nil) }
        api.sessionsHandler = { _ in [] }
        api.activeHandler = { _ in [] }
        api.eventsHandler = { _ in AsyncThrowingStream { _ in } }

        let store = RemoteMonitorStore(
            server: server,
            api: api,
            persistServer: { _ in },
            sleep: { _ in }
        )
        await store.connect()
        return store
    }

    @Test("同一台电脑不重建")
    func sameServerKeepsStore() async {
        let current = server("a")
        let store = await connectedStore(current)

        let result = RemoteStoreLifecycle.replace(store, server: current)

        #expect(result === store)
        #expect(store.phase == .connected)
    }

    @Test("换电脑会断开旧 store 并建新的")
    func differentServerDisconnectsOld() async {
        let old = await connectedStore(server("a"))
        let next = server("b")

        let new = RemoteStoreLifecycle.replace(old, server: next) { server in
            RemoteMonitorStore(server: server, persistServer: { _ in }, sleep: { _ in })
        }

        #expect(old.phase == .idle)
        #expect(new?.server.id == next.id)
    }

    @Test("没有电脑时清空并断开")
    func noServerClearsAndDisconnects() async {
        let old = await connectedStore(server("a"))

        let new = RemoteStoreLifecycle.replace(old, server: nil)

        #expect(old.phase == .idle)
        #expect(new == nil)
    }
}
