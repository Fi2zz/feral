import Foundation
import Testing
@testable import KimiKit

private final class K2ParamTransport: KimiHTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var lastRequest: KimiHTTPRequest?
    private let response: KimiHTTPResponse

    init(response: KimiHTTPResponse) {
        self.response = response
    }

    func perform(_ request: KimiHTTPRequest) async throws -> KimiHTTPResponse {
        lock.withLock { lastRequest = request }
        return response
    }
}

@Suite("K2 raw expectErrorEnvelopeOn200 显式参数")
struct K2RawParamTests {
    private func makeClient(status: Int, body: String, contentType: String = "application/json") -> (KimiHTTPClient, K2ParamTransport) {
        let transport = K2ParamTransport(response: KimiHTTPResponse(
            statusCode: status,
            headers: ["Content-Type": contentType],
            body: Data(body.utf8)
        ))
        let client = KimiHTTPClient(
            endpoint: KimiServerEndpoint(origin: "https://code-rc.kimi.com", deviceID: "d1"),
            transport: transport,
            authTokenProvider: { "t" }
        )
        return (client, transport)
    }

    @Test("非 export 路径默认 false 不猜 200 JSON 信封，显式传 true 时严格信封抛错")
    func explicitTrueEnablesStrictCheckOnCustomPath() async throws {
        let strictBody = #"{"code":50001,"msg":"导出失败","data":null,"request_id":"x"}"#

        // 默认 false（显式写 false 同样）：原样返回字节
        let (defaultClient, _) = makeClient(status: 200, body: strictBody)
        let r1 = try await defaultClient.raw("/api/v1/custom-pack", expectErrorEnvelopeOn200: false)
        #expect(r1.body == Data(strictBody.utf8))

        // 显式 true：严格信封抛带 code 50001 的 KimiError
        let (explicitClient, _) = makeClient(status: 200, body: strictBody)
        do {
            _ = try await explicitClient.raw("/api/v1/custom-pack", expectErrorEnvelopeOn200: true)
            Issue.record("显式 expectErrorEnvelopeOn200: true 遇到严格错误信封应抛错")
        } catch let error as KimiError {
            #expect(error.code == 50001)
            #expect(error.message == "导出失败")
        }
    }

    @Test("显式 true 分支仍应用严格形状且豁免文件下载路径")
    func explicitTrueKeepsStrictShapeAndDownloadExemptions() async throws {
        // 显式 true 但非严格形状（缺 data/request_id）→ 不抛
        let (looseClient, _) = makeClient(
            status: 200,
            body: #"{"code":50001,"msg":"custom json"}"#
        )
        let loose = try await looseClient.raw("/api/v1/custom-pack", expectErrorEnvelopeOn200: true)
        #expect(loose.statusCode == 200)

        // 显式 true 遇到文件下载路径 + 严格形状 body → 仍豁免不抛
        let strictBody = #"{"code":50001,"msg":"file field","data":null,"request_id":"x"}"#
        for (path, method) in [
            ("/api/v1/fs:content?path=/a.json", "GET"),
            ("/api/v1/files/f1:download", "POST"),
            ("/api/v1/media/m1", "GET"),
            ("/api/v1/files/f1", "GET"),
        ] {
            let (client, _) = makeClient(status: 200, body: strictBody)
            let resp = try await client.raw(path, method: method, expectErrorEnvelopeOn200: true)
            #expect(resp.statusCode == 200)
            #expect(resp.body == Data(strictBody.utf8))
        }

        // 非 2xx 即使 expectErrorEnvelopeOn200 为 false 也照常抛 HTTP 错误
        let (notFoundClient, _) = makeClient(
            status: 404,
            body: #"{"code":40409,"msg":"missing","data":null}"#
        )
        do {
            _ = try await notFoundClient.raw("/api/v1/fs:content?path=/none", expectErrorEnvelopeOn200: false)
            Issue.record("404 应抛错")
        } catch let error as KimiError {
            #expect(error.httpStatus == 404)
            #expect(error.code == 40409)
        }
    }
}
