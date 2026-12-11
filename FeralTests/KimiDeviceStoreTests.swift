import Foundation
import Testing

@testable import Feral

private final class FakeKimiDeviceLoader: KimiDeviceLoading, @unchecked Sendable {
    var result: Result<KimiDeviceList, any Error> = .success(KimiDeviceList(devices: []))
    private(set) var calls = 0

    func devices() async throws -> KimiDeviceList {
        calls += 1
        return try result.get()
    }
}

@Suite("Kimi 设备选择状态", .serialized)
@MainActor
struct KimiDeviceStoreTests {
    @Test("加载成功后进入 loaded")
    func loads() async {
        let loader = FakeKimiDeviceLoader()
        loader.result = .success(KimiDeviceList(
            devices: [KimiDevice(deviceID: "d1", alias: "Mac", status: "online")],
            maxDevices: 8
        ))
        let store = KimiDeviceStore(client: loader)

        await store.load()

        #expect(store.phase == .loaded)
        #expect(store.devices.map(\.alias) == ["Mac"])
    }

    @Test("失败保留旧列表并给出错误")
    func keepsPreviousOnFailure() async {
        let loader = FakeKimiDeviceLoader()
        loader.result = .success(KimiDeviceList(
            devices: [KimiDevice(deviceID: "d1", alias: "Mac", status: "online")]
        ))
        let store = KimiDeviceStore(client: loader)
        await store.load()

        loader.result = .failure(RemoteError("device tunnel is offline"))
        await store.load()

        #expect(store.devices.map(\.id) == ["d1"])
        if case let .failed(message) = store.phase {
            #expect(message.contains("offline"))
        } else {
            Issue.record("应该失败")
        }
    }

    @Test("加载后同步已保存电脑的名称并移除 relay 上不存在的设备")
    func syncsSavedServers() async {
        let loader = FakeKimiDeviceLoader()
        loader.result = .success(KimiDeviceList(
            devices: [KimiDevice(deviceID: "d1", alias: "New Name", status: "online")]
        ))
        let saved = ServerBox([
            RemoteServer(
                id: "kimi-d1", name: "Old Name", url: KimiRelay.origin, token: "",
                provider: .kimiCode, deviceID: "d1"
            ),
            RemoteServer(
                id: "kimi-gone", name: "Gone", url: KimiRelay.origin, token: "",
                provider: .kimiCode, deviceID: "gone"
            ),
            RemoteServer(id: "oc-1", name: "OpenCode Mac", url: "http://a:4096", token: "t"),
        ])
        let store = KimiDeviceStore(
            client: loader,
            loadServers: { saved.servers },
            saveServers: { saved.servers = $0 }
        )

        await store.load()

        #expect(saved.servers.map(\.id) == ["kimi-d1", "oc-1"])
        #expect(saved.servers.first?.name == "New Name")
    }

    @Test("加载失败时不同步已保存电脑")
    func doesNotSyncOnFailure() async {
        let loader = FakeKimiDeviceLoader()
        loader.result = .failure(RemoteError("boom"))
        let saved = ServerBox([
            RemoteServer(
                id: "kimi-d1", name: "Old Name", url: KimiRelay.origin, token: "",
                provider: .kimiCode, deviceID: "d1"
            ),
        ])
        let store = KimiDeviceStore(
            client: loader,
            loadServers: { saved.servers },
            saveServers: { saved.servers = $0 }
        )

        await store.load()

        #expect(saved.servers.map(\.id) == ["kimi-d1"])
        #expect(saved.servers.first?.name == "Old Name")
    }

    @Test("全部离线时没有在线设备")
    func reportsNoOnlineDevice() async {
        let loader = FakeKimiDeviceLoader()
        loader.result = .success(KimiDeviceList(devices: [
            KimiDevice(deviceID: "d1", alias: "Mac", status: "offline"),
            KimiDevice(deviceID: "d2", alias: "Studio", status: "offline"),
        ]))
        let store = KimiDeviceStore(client: loader)

        await store.load()

        #expect(!store.hasOnlineDevice)
        #expect(store.devices.count == 2)
    }

    @Test("reset 清空设备并回到 idle")
    func resetClears() async {
        let loader = FakeKimiDeviceLoader()
        loader.result = .success(KimiDeviceList(
            devices: [KimiDevice(deviceID: "d1", alias: "Mac", status: "online")]
        ))
        let store = KimiDeviceStore(client: loader)
        await store.load()

        store.reset()

        #expect(store.devices.isEmpty)
        #expect(store.phase == .idle)
    }
}

private final class ServerBox {
    var servers: [RemoteServer]
    init(_ servers: [RemoteServer]) { self.servers = servers }
}
