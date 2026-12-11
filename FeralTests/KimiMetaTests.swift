import Foundation
import Testing

@testable import Feral

@Suite("Kimi meta 与版本门", .serialized)
struct KimiMetaTests {
    private func client() -> KimiClient {
        let auth = KimiAuthStore(
            http: TestKimiAuthHTTP(),
            credentials: TestKimiCredentialStore(testKimiCredential()),
            deviceID: "test-device"
        )
        return KimiClient(
            server: testKimiServer(),
            auth: auth,
            session: MockRemoteServer.session()
        )
    }

    @Test("meta 走 relay 设备路径并读出版本")
    func readsMeta() async throws {
        MockRemoteServer.json(#"""
        {"code":0,"msg":"success","data":{
          "product":"kimi-code-cli","server_version":"2.9.1",
          "kimi_agent_protocol_version":"1.0.0",
          "capabilities":{"websocket":true}
        }}
        """#)

        let info = try await client().info(server: testKimiServer(), url: KimiRelay.origin)

        #expect(info.version == "2.9.1")
        #expect(info.product == "kimi-code-cli")
        #expect(info.kapVersion == "1.0.0")
        #expect(MockRemoteServer.lastRequest?.url?.absoluteString
                == "https://code-rc.kimi.com/devices/dev-1/api/v1/meta")
        #expect(MockRemoteServer.lastRequest?.value(forHTTPHeaderField: "Authorization") == "Bearer refresh-1")
    }

    @Test("旧版本拒绝连接")
    func rejectsOldVersion() async {
        MockRemoteServer.json(#"""
        {"code":0,"msg":"success","data":{
          "product":"kimi-code-cli","server_version":"2.6.0",
          "kimi_agent_protocol_version":"1.0.0"
        }}
        """#)
        do {
            _ = try await client().info(server: testKimiServer(), url: KimiRelay.origin)
            Issue.record("2.6 不该通过")
        } catch {
            #expect(error.localizedDescription.contains("升级"))
        }
    }

    @Test("非 Kimi 产品拒绝连接")
    func rejectsWrongProduct() async {
        MockRemoteServer.json(#"""
        {"code":0,"msg":"success","data":{
          "product":"opencode","server_version":"2.9.1",
          "kimi_agent_protocol_version":"1.0.0"
        }}
        """#)
        do {
            _ = try await client().info(server: testKimiServer(), url: KimiRelay.origin)
            Issue.record("非 Kimi 不该通过")
        } catch {
            #expect(error.localizedDescription.contains("Kimi Code"))
        }
    }

    @Test("拒绝非官方 relay origin")
    func rejectsForeignOrigin() async {
        let server = RemoteServer(
            name: "Evil", url: "https://evil.example", token: "",
            provider: .kimiCode, deviceID: "dev-1"
        )
        do {
            _ = try await client().info(server: server, url: "https://evil.example")
            Issue.record("外域地址不该成功")
        } catch {
            #expect(error.localizedDescription.contains("relay"))
        }
    }

    @Test("缺少 server_version 时给出不支持提示")
    func rejectsMissingVersion() async {
        MockRemoteServer.json(#"""
        {"code":0,"msg":"success","data":{
          "product":"kimi-code-cli","kimi_agent_protocol_version":"1.0.0"
        }}
        """#)
        do {
            _ = try await client().info(server: testKimiServer(), url: KimiRelay.origin)
            Issue.record("缺版本不该通过")
        } catch {
            #expect(error.localizedDescription.contains("Kimi Code"))
        }
    }

    @Test("离线设备给出明确提示")
    func offlineDevice() async {
        MockRemoteServer.json(
            #"{"error":{"message":"device tunnel is offline","type":"resource_not_found_error"}}"#,
            status: 404
        )
        do {
            _ = try await client().info(server: testKimiServer(), url: KimiRelay.origin)
            Issue.record("离线不该成功")
        } catch {
            #expect(error.localizedDescription.contains("设备离线"))
        }
    }

    @Test("401 刷新后仍失败则标记未授权")
    func unauthorized() async {
        MockRemoteServer.json(#"{"error":{"message":"Unauthorized"}}"#, status: 401)
        do {
            _ = try await client().info(server: testKimiServer(), url: KimiRelay.origin)
            Issue.record("401 不该成功")
        } catch let error as RemoteError {
            #expect(error.statusCode == 401)
        } catch {
            Issue.record("错误类型不对：\(error)")
        }
    }

    @Test("413 与超时给可读提示")
    func limits() {
        let message = KimiError.map(status: 413, data: Data()).message
        #expect(message.contains("10 MiB"))
    }

    @Test("工厂按 provider 选择客户端")
    func factory() {
        #expect(RemoteAPIFactory.make(for: testKimiServer()) is KimiClient)
        #expect(RemoteAPIFactory.make(for: RemoteServer(
            name: "OpenCode", url: "http://a:4096", token: "t"
        )) is RemoteClient)
    }
}
