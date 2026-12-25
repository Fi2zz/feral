@testable import FeralSharedCore
import Foundation
import Testing

@testable import Feral

@Suite("Kimi 设备列表", .serialized)
struct KimiDeviceTests {
    @Test("设备映射为 Kimi server")
    func mapsDevices() async throws {
        MockRemoteServer.json(#"""
        {"devices":[
          {"device_id":"dev-1","alias":"MacBook","status":"online",
           "platform":"darwin","client_version":"kimi-code-cli/2.9.1",
           "local_base_url":"http://127.0.0.1:58627"},
          {"device_id":"dev-2","alias":"Offline","status":"offline"}
        ],"max_devices":8}
        """#)
        let auth = KimiAuthStore(
            http: TestKimiAuthHTTP(),
            credentials: TestKimiCredentialStore(testKimiCredential()),
            deviceID: "test-device"
        )
        let client = KimiDeviceClient(session: MockRemoteServer.session(), auth: auth)

        let list = try await client.devices()

        #expect(list.maxDevices == 8)
        #expect(list.devices.map(\.id) == ["dev-1", "dev-2"])
        #expect(list.devices.first?.isOnline == true)
        #expect(list.devices[1].isOnline == false)

        let server = try #require(list.devices.first).server()
        #expect(server.id == "kimi-dev-1")
        #expect(server.name == "MacBook")
        #expect(server.url == KimiRelay.origin)
        #expect(server.deviceID == "dev-1")
        #expect(server.token.isEmpty)
        #expect(MockRemoteServer.lastRequest?.url?.path == "/v1/remote/devices")
        #expect(MockRemoteServer.lastRequest?.value(forHTTPHeaderField: "Authorization") == "Bearer refresh-1")
    }
}

private final class CancellingKimiAuthHTTP: KimiAuthHTTP, @unchecked Sendable {
    func postForm(
        path: String,
        fields: [String: String],
        headers: [String: String],
        allowErrorStatus: Bool
    ) async throws -> Data {
        throw KimiAuthError.cancelled
    }
}

@Suite("Kimi 设备取消归一", .serialized)
struct KimiDeviceCancellationTests {
    @Test("设备列表刷新凭据被取消时抛 CancellationError 而非 401")
    func devicesCancellationPropagates() async {
        MockRemoteServer.respond { _ in (200, Data(#"{"devices":[],"max_devices":0}"#.utf8)) }
        let auth = KimiAuthStore(
            http: CancellingKimiAuthHTTP(),
            credentials: TestKimiCredentialStore(
                testKimiCredential(expiresAt: Date().addingTimeInterval(-3_600))
            ),
            deviceID: "test-device"
        )
        let client = KimiDeviceClient(session: MockRemoteServer.session(), auth: auth)
        do {
            _ = try await client.devices()
            Issue.record("凭据取消应抛 CancellationError")
        } catch {
            #expect(error is CancellationError)
        }
    }
}

@Suite("Kimi 设备持久化")
struct KimiDeviceSaveTests {
    @Test("选中设备后写入钥匙串")
    func savesServer() throws {
        let service = "com.fi2zz.feral.remote-servers.test.\\(UUID().uuidString)"
        let store = RemoteServerStore(service: service)
        defer { try? KeychainStore.delete(service: service, account: "servers") }

        let device = KimiDevice(
            deviceID: "dev-9", alias: "Mac", status: "online",
            platform: "darwin", clientVersion: "kimi-code-cli/2.9.1",
            localBaseURL: "http://127.0.0.1:58627"
        )
        let server = try device.savedServer(store: store)

        #expect(try store.load() == [server])
        #expect(server.id == "kimi-dev-9")
    }
}
