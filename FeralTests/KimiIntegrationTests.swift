import Foundation
import Testing

@testable import Feral

@Suite("Kimi relay 集成", .serialized)
struct KimiIntegrationTests {
    @Test("设备 → server → meta → sessions")
    func endToEnd() async throws {
        MockRemoteServer.respond { request in
            let path = request.url?.path ?? ""
            if path == "/v1/remote/devices" {
                return (200, Data(#"""
                {"devices":[{"device_id":"dev-1","alias":"Mac","status":"online",
                  "platform":"darwin","client_version":"kimi-code-cli/2.9.1"}],
                 "max_devices":8}
                """#.utf8))
            }
            if path.hasSuffix("/api/v1/meta") {
                return (200, Data(#"""
                {"code":0,"msg":"success","data":{
                  "product":"kimi-code-cli","server_version":"2.9.1",
                  "kimi_agent_protocol_version":"1.0.0"}}
                """#.utf8))
            }
            if path.hasSuffix("/api/v1/sessions") {
                return (200, Data(#"""
                {"code":0,"msg":"success","data":{"items":[
                  {"id":"s1","workspace_id":"wd_1","workspace_root":"/repo",
                   "title":"集成","updated_at":"2026-12-09T01:00:00.000Z",
                   "activity":"idle","archived":false}
                ],"has_more":false}}
                """#.utf8))
            }
            return (404, Data())
        }

        let auth = KimiAuthStore(
            http: TestKimiAuthHTTP(),
            credentials: TestKimiCredentialStore(testKimiCredential()),
            deviceID: "test-device"
        )
        let devices = try await KimiDeviceClient(
            session: MockRemoteServer.session(), auth: auth
        ).devices()
        let server = try #require(devices.devices.first).server()
        let client = KimiClient(
            server: server, auth: auth, session: MockRemoteServer.session()
        )

        let info = try await client.info(server: server, url: server.url)
        let sessions = try await client.sessions(server: server)

        #expect(info.version == "2.9.1")
        #expect(info.product == "kimi-code-cli")
        #expect(sessions.map(\.id) == ["s1"])
        #expect(RemoteAPIFactory.make(for: server) is KimiClient)
    }
}
