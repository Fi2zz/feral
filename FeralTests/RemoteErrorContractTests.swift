import Foundation
import Testing

@testable import Feral

@Suite("远程错误契约", .serialized)
struct RemoteErrorContractTests {
    private func kimiClient() -> KimiClient {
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

    @Test("KAP 业务码原样保留，HTTP 200 业务错误不成为路由降级")
    func preservesEnvelopeCode() {
        let data = Data(#"{"code":40927,"msg":"conflict","data":null}"#.utf8)
        let error = KimiError.map(status: 200, data: data)

        #expect(error.code == 40927)
        #expect(!error.endpointUnavailable)
    }

    @Test("Fastify 路由 404 与裸 405 才标记端点不可用")
    func detectsEndpointUnavailable() {
        let missing = Data(#"{"statusCode":404,"error":"Not Found","message":"Route PUT:/x not found"}"#.utf8)
        let method = Data("Method Not Allowed".utf8)
        let business = Data(#"{"code":40401,"msg":"session not found","data":null}"#.utf8)

        #expect(KimiError.map(status: 404, data: missing).endpointUnavailable)
        #expect(KimiError.map(status: 405, data: method).endpointUnavailable)
        #expect(!KimiError.map(status: 404, data: business).endpointUnavailable)
    }

    @Test("relay 离线 404 与代理 404 不被当作端点缺失")
    func rejectsRelayOffline404() {
        let relay = Data(#"{"error":{"message":"device tunnel is offline","type":"resource_not_found_error"}}"#.utf8)
        let proxy = Data(#"{"error":{"message":"not found"}}"#.utf8)

        #expect(!KimiError.map(status: 404, data: relay).endpointUnavailable)
        #expect(!KimiError.map(status: 404, data: proxy).endpointUnavailable)
    }

    @Test("void 请求在 HTTP 200 且 data 为 null 的非零信封时抛业务错误")
    func voidRequestChecksEnvelopeWithoutData() async {
        MockRemoteServer.json(#"{"code":40902,"msg":"interaction ended","data":null}"#)
        do {
            try await kimiClient().interrupt(server: testKimiServer(), sessionID: "s1")
            Issue.record("非零信封不应按成功返回")
        } catch let error as RemoteError {
            #expect(error.code == 40902)
        } catch {
            Issue.record("错误类型不符：\(error)")
        }
    }

    @Test("OC 网络错误保留 URLError 分类")
    func openCodePreservesURLError() async {
        MockRemoteServer.respond { _ in throw URLError(.cannotFindHost) }
        let server = RemoteServer(name: "Mac", url: "http://mac.local:4096", token: "t")
        do {
            _ = try await RemoteClient(session: MockRemoteServer.session())
                .info(server: server, url: server.url)
            Issue.record("DNS 失败不应成功")
        } catch let error as RemoteError {
            #expect(error.urlErrorCode == URLError.Code.cannotFindHost.rawValue)
        } catch {
            Issue.record("错误类型不符：\(error)")
        }
    }

    @Test("Kimi 超时保留 timedOut 分类")
    func kimiTimeoutPreservesURLError() async {
        MockRemoteServer.respond { _ in throw URLError(.timedOut) }
        do {
            _ = try await kimiClient().info(server: testKimiServer(), url: KimiRelay.origin)
            Issue.record("超时不应成功")
        } catch let error as RemoteError {
            #expect(error.urlErrorCode == URLError.Code.timedOut.rawValue)
        } catch {
            Issue.record("错误类型不符：\(error)")
        }
    }
}
