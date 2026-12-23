import Foundation
import Testing
@testable import KimiKit

private final class ClosureHTTPTransport: KimiHTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var requestsStorage: [KimiHTTPRequest] = []
    private let handler: @Sendable (KimiHTTPRequest, Int) async throws -> KimiHTTPResponse

    init(handler: @escaping @Sendable (KimiHTTPRequest, Int) async throws -> KimiHTTPResponse) {
        self.handler = handler
    }

    var requests: [KimiHTTPRequest] {
        lock.withLock { requestsStorage }
    }

    func perform(_ request: KimiHTTPRequest) async throws -> KimiHTTPResponse {
        let index = lock.withLock { () -> Int in
            requestsStorage.append(request)
            return requestsStorage.count - 1
        }
        return try await handler(request, index)
    }
}

private final class MutableTokenBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: String

    init(_ initial: String) {
        self.value = initial
    }

    var token: String {
        lock.withLock { value }
    }

    func set(_ next: String) {
        lock.withLock { value = next }
    }
}

private struct TestValue: Codable, Equatable, Sendable {
    var value: String
}

@Suite("KimiKit KimiHTTPClient 与 KimiServerEndpoint")
struct KimiHTTPClientTests {
    private func header(_ request: KimiHTTPRequest, _ name: String) -> String? {
        request.headers.first(where: { $0.key.lowercased() == name.lowercased() })?.value
    }

    private func jsonResponse(_ status: Int = 200, _ raw: String, contentType: String = "application/json") -> KimiHTTPResponse {
        KimiHTTPResponse(
            statusCode: status,
            headers: ["Content-Type": contentType],
            body: Data(raw.utf8)
        )
    }

    // MARK: - Endpoint

    @Test("KimiServerEndpoint 校验矩阵：官方 relay 白名单、直连前缀与内嵌账密拒绝")
    func endpointValidationMatrix() throws {
        let validEndpoints: [KimiServerEndpoint] = [
            KimiServerEndpoint(origin: "https://code-rc.kimi.com", deviceID: "d1"),
            KimiServerEndpoint(origin: "https://code-rc.kimi.ai/", deviceID: "dev-2", region: .global),
            KimiServerEndpoint(origin: "http://192.168.1.5:58627"),
            KimiServerEndpoint(origin: "https://domain.com/kimi/", directToken: "t"),
            KimiServerEndpoint(origin: "https://h"),
        ]
        for endpoint in validEndpoints {
            try endpoint.validate()
        }
        #expect(validEndpoints[0].isDirect == false)
        #expect(validEndpoints[2].isDirect == true)
        #expect(validEndpoints[2].deviceID == nil)

        let invalidEndpoints: [KimiServerEndpoint] = [
            KimiServerEndpoint(origin: "https://code-rc.kimi.com", deviceID: "   "),
            KimiServerEndpoint(origin: "https://code-rc.kimi.com", deviceID: ""),
            KimiServerEndpoint(origin: "http://code-rc.kimi.com", deviceID: "d1"),
            KimiServerEndpoint(origin: "https://code-rc.kimi.com.evil.com", deviceID: "d1"),
            KimiServerEndpoint(origin: "https://example.com", deviceID: "d1"),
            KimiServerEndpoint(origin: "https://code-rc.kimi.com:8443", deviceID: "d1"),
            KimiServerEndpoint(origin: "https://u:p@code-rc.kimi.com", deviceID: "d1"),
            KimiServerEndpoint(origin: "ftp://h"),
            KimiServerEndpoint(origin: "https://user:pass@h/kimi"),
            KimiServerEndpoint(origin: "not a url"),
            KimiServerEndpoint(origin: ""),
        ]
        for endpoint in invalidEndpoints {
            do {
                try endpoint.validate()
                Issue.record("不应通过校验：\(endpoint)")
            } catch is KimiError {
                // expected
            }
        }
    }

    @Test("KimiServerEndpoint base / WS URL 派生保留子路径前缀并支持 #token=")
    func endpointBaseAndWebSocketHelpers() throws {
        let relay = KimiServerEndpoint(origin: "https://code-rc.kimi.com/", deviceID: "d1")
        #expect(try relay.apiBaseString() == "https://code-rc.kimi.com/devices/d1")
        #expect(try relay.webSocketURL(clientID: "cid").absoluteString == "wss://code-rc.kimi.com/devices/d1/api/v1/ws?client_id=cid")

        let relayAI = KimiServerEndpoint(origin: "https://code-rc.kimi.ai", deviceID: "d2", region: .global)
        #expect(try relayAI.webSocketURL().absoluteString == "wss://code-rc.kimi.ai/devices/d2/api/v1/ws")

        let direct = KimiServerEndpoint(origin: "https://h/kimi/")
        #expect(try direct.apiBaseString() == "https://h/kimi")
        #expect(try direct.webSocketURL().absoluteString == "wss://h/kimi/api/v1/ws")

        let localDirect = KimiServerEndpoint(origin: "http://192.168.1.5:58627")
        #expect(try localDirect.webSocketURL().absoluteString == "ws://192.168.1.5:58627/api/v1/ws")

        let fragmentToken = KimiServerEndpoint(origin: "https://h/kimi/#token=tok%201")
        try fragmentToken.validate()
        #expect(fragmentToken.resolvedDirectToken() == "tok 1")
    }

    @Test("path 拼接：relay /devices/d1、直连 /kimi 前缀不丢、单冒号与 query 保留")
    func pathJoiningRules() async throws {
        let transport = ClosureHTTPTransport { _, _ in self.jsonResponse(200, #"{"code":0,"data":{"ok":true}}"#) }

        let relayClient = KimiHTTPClient(
            endpoint: KimiServerEndpoint(origin: "https://code-rc.kimi.com", deviceID: "d1"),
            transport: transport,
            authTokenProvider: { "tok" }
        )
        try await relayClient.send("/api/v1/meta")
        try await relayClient.send("meta")
        try await relayClient.send("/api/v1/sessions/s1:compact", method: "POST", body: Data("{}".utf8))
        _ = try await relayClient.raw(
            "/api/v1/fs:content?path=/tmp/a",
            query: [URLQueryItem(name: "extra", value: "1")]
        )

        let directClient = KimiHTTPClient(
            endpoint: KimiServerEndpoint(origin: "https://h/kimi/"),
            transport: transport,
            authTokenProvider: { "tok" }
        )
        try await directClient.send("/api/v1/meta")
        try await directClient.send("/meta")

        let urls = transport.requests.compactMap(\.url)
        #expect(urls[0].absoluteString == "https://code-rc.kimi.com/devices/d1/api/v1/meta")
        #expect(urls[1].path == "/devices/d1/api/v1/meta")
        #expect(urls[2].path == "/devices/d1/api/v1/sessions/s1:compact")
        #expect(!urls[2].path.contains("::"))
        #expect(urls[3].path == "/devices/d1/api/v1/fs:content")
        let queryItems = URLComponents(url: urls[3], resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(queryItems.contains(URLQueryItem(name: "path", value: "/tmp/a")))
        #expect(queryItems.contains(URLQueryItem(name: "extra", value: "1")))

        #expect(urls[4].absoluteString == "https://h/kimi/api/v1/meta")
        #expect(urls[5].path == "/kimi/api/v1/meta")

        // 路径里的单冒号保留为 ':' 本身，不被编码成 %3A
        func pep(_ url: URL) -> String {
            URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? ""
        }
        #expect(pep(urls[2]).contains(":"))
        #expect(pep(urls[2]).contains("s1:compact"))
        #expect(pep(urls[3]).contains(":"))
        #expect(pep(urls[3]).contains("fs:content"))
        for url in urls {
            #expect(!pep(url).contains("%3A"))
        }
    }

    // MARK: - Headers & Token

    @Test("默认请求头、X-Request-Id 唯一、自定义 header 覆盖、raw 不强制 Accept、timeout 覆盖")
    func headersAndOverrides() async throws {
        let transport = ClosureHTTPTransport { _, _ in self.jsonResponse(200, #"{"code":0,"data":{}}"#) }
        let client = KimiHTTPClient(
            endpoint: KimiServerEndpoint(origin: "https://code-rc.kimi.com", deviceID: "d1"),
            transport: transport,
            authTokenProvider: { "tok-1" }
        )

        try await client.send("/api/v1/meta")
        try await client.send("/api/v1/meta", headers: [
            "Authorization": "Bearer custom-token",
            "Accept": "text/plain",
        ], timeout: 8)
        _ = try await client.raw("/api/v1/raw", headers: ["Range": "bytes=0-10"])

        let r0 = transport.requests[0]
        #expect(r0.headers["Authorization"] == "Bearer tok-1")
        #expect(r0.headers["Accept"] == "application/json")
        #expect(r0.headers["X-Kimi-Client-Name"] == "feral-ios")
        #expect(r0.headers["X-Kimi-Client-Version"]?.isEmpty == false)
        #expect(r0.headers["X-Kimi-Client-UI-Mode"] == "web")
        let id0 = r0.headers["X-Request-Id"] ?? ""
        #expect(id0.count == 32)
        #expect(!id0.contains("-"))
        #expect(r0.timeout == 35)

        let r1 = transport.requests[1]
        #expect(r1.headers["Authorization"] == "Bearer custom-token")
        #expect(r1.headers["Accept"] == "text/plain")
        #expect(r1.headers.filter { $0.key.lowercased() == "authorization" }.count == 1)
        #expect(r1.headers.filter { $0.key.lowercased() == "accept" }.count == 1)
        #expect(r1.headers["X-Request-Id"] != id0)
        #expect(r1.timeout == 8)

        let r2 = transport.requests[2]
        #expect(header(r2, "accept") == nil)
        #expect(r2.headers["Authorization"] == "Bearer tok-1")
        #expect(r2.headers["Range"] == "bytes=0-10")
    }

    @Test("direct 模式 directToken 优先于 authTokenProvider")
    func directTokenPriority() async throws {
        let transport = ClosureHTTPTransport { _, _ in self.jsonResponse(200, #"{"code":0,"data":{}}"#) }
        let providerCalled = MutableTokenBox("no")
        let client = KimiHTTPClient(
            endpoint: KimiServerEndpoint(origin: "http://127.0.0.1:1234", directToken: "direct-tok"),
            transport: transport,
            authTokenProvider: {
                providerCalled.set("yes")
                return "provider-tok"
            }
        )
        try await client.send("/api/v1/meta")
        #expect(transport.requests.first?.headers["Authorization"] == "Bearer direct-tok")
        #expect(providerCalled.token == "no")
    }

    // MARK: - send / envelope

    @Test("send 校验 2xx 与非 0 code 信封，data:null 也不丢 code")
    func sendChecksStatusAndCode() async throws {
        let transport = ClosureHTTPTransport { _, index in
            switch index {
            case 0: return self.jsonResponse(204, "")
            case 1: return self.jsonResponse(200, #"{"code":0,"data":null}"#)
            case 2: return self.jsonResponse(200, #"{"code":41307,"msg":"too big","data":null}"#)
            case 3: return self.jsonResponse(200, #"{"code":40911,"msg":"no undo","data":null}"#)
            case 4: return self.jsonResponse(502, "", contentType: "text/plain")
            default: return self.jsonResponse(409, #"{"code":40901,"msg":"busy"}"#)
            }
        }
        let client = KimiHTTPClient(
            endpoint: KimiServerEndpoint(origin: "https://code-rc.kimi.com", deviceID: "d1"),
            transport: transport,
            authTokenProvider: { "t" }
        )

        try await client.send("/a", method: "POST")
        try await client.send("/b")

        do {
            try await client.send("/c")
            Issue.record("41307 不应成功")
        } catch let error as KimiError {
            #expect(error.code == 41307)
            #expect(error.kind == .promptBodyTooLarge)
        }

        do {
            try await client.send("/d")
            Issue.record("40911 不应成功")
        } catch let error as KimiError {
            #expect(error.code == 40911)
        }

        do {
            try await client.send("/e")
            Issue.record("502 不应成功")
        } catch let error as KimiError {
            #expect(error.httpStatus == 502)
            #expect(error.kind == .tunnelTimeoutOrBusy)
        }

        do {
            try await client.send("/f")
            Issue.record("40901 不应成功")
        } catch let error as KimiError {
            #expect(error.code == 40901)
            #expect(error.kind == .sessionBusy)
        }
    }

    @Test("envelope 解码 data、KimiEmptyResponse 兼容 null/{ok:true}、Optional nil 与非可选 nil 报错")
    func envelopeDecodingVariants() async throws {
        let transport = ClosureHTTPTransport { _, index in
            switch index {
            case 0: return self.jsonResponse(200, #"{"code":0,"data":{"server_version":"2.11.0","product":"kimi-code-cli"}}"#)
            case 1: return self.jsonResponse(200, #"{"code":0,"data":null}"#)
            case 2: return self.jsonResponse(200, #"{"code":0,"data":{"ok":true}}"#)
            case 3: return self.jsonResponse(200, #"{"code":0,"data":null}"#)
            case 4: return self.jsonResponse(200, #"{"code":0,"data":null}"#)
            default: return self.jsonResponse(200, #"{"code":0,"data":{"value":"ok-overload"}}"#)
            }
        }
        let client = KimiHTTPClient(
            endpoint: KimiServerEndpoint(origin: "https://code-rc.kimi.com", deviceID: "d1"),
            transport: transport,
            authTokenProvider: { "t" }
        )

        let meta: KimiMeta = try await client.envelope(KimiMeta.self, "/api/v1/meta")
        #expect(meta.serverVersion == "2.11.0")
        #expect(meta.product == "kimi-code-cli")

        let empty1: KimiEmptyResponse = try await client.envelope(KimiEmptyResponse.self, "/api/v1/a")
        _ = empty1
        let empty2: KimiEmptyResponse = try await client.envelope(KimiEmptyResponse.self, "/api/v1/b")
        _ = empty2

        let optionalValue: String? = try await client.envelope(String?.self, "/api/v1/c")
        #expect(optionalValue == nil)

        do {
            let _: String = try await client.envelope(String.self, "/api/v1/null-string")
            Issue.record("非可选 String 对 data:null 不应成功")
        } catch let error as KimiError {
            #expect(error.kind == .invalidResponse)
            #expect(error.message.contains("/api/v1/null-string"))
        }

        // as: 标签重载（第一个参数省略时也可从路径调用）
        let inferred: TestValue = try await client.envelope("/api/v1/meta-inferred", as: TestValue.self)
        #expect(inferred.value == "ok-overload")
        // 路径在前 + 类型位置参数第二的重载
        let positional: TestValue = try await client.envelope("/api/v1/meta-inferred-2", TestValue.self)
        #expect(positional.value == "ok-overload")
        #expect(KimiServerEndpoint(origin: "ftp://bad").validationError() != nil)
        #expect(KimiServerEndpoint(origin: "https://ok.example").validationError() == nil)
    }

    @Test("envelope 解码非字典 data（数组、字符串标量、JSONValue null）")
    func envelopeScalarAndArrayData() async throws {
        let transport = ClosureHTTPTransport { _, index in
            switch index {
            case 0: return self.jsonResponse(200, #"{"code":0,"data":["a","b"]}"#)
            case 1: return self.jsonResponse(200, #"{"code":0,"data":"plain"}"#)
            default: return self.jsonResponse(200, #"{"code":0,"data":null}"#)
            }
        }
        let client = KimiHTTPClient(
            endpoint: KimiServerEndpoint(origin: "https://code-rc.kimi.com", deviceID: "d1"),
            transport: transport,
            authTokenProvider: { "t" }
        )
        let arr: [String] = try await client.envelope([String].self, "/arr")
        #expect(arr == ["a", "b"])
        let str: String = try await client.envelope(String.self, "/str")
        #expect(str == "plain")
        let jv: JSONValue = try await client.envelope(JSONValue.self, "/null-json")
        #expect(jv == .null)
    }

    @Test("envelope 错误保留 code / details / data（40911 的 data.reason）且 40401 是业务错误")
    func envelopeErrorContentsPreserved() async throws {
        let transport = ClosureHTTPTransport { _, index in
            if index == 0 {
                return self.jsonResponse(200, #"{"code":40911,"msg":"cannot undo","data":{"reason":"compaction_boundary","requested_count":3},"details":{"scope":"turn"}}"#)
            }
            if index == 1 {
                return self.jsonResponse(404, #"{"code":40401,"msg":"session missing"}"#)
            }
            return self.jsonResponse(404, #"{"statusCode":404,"error":"Not Found","message":"Route GET:/api/v1/unknown not found"}"#)
        }
        let client = KimiHTTPClient(
            endpoint: KimiServerEndpoint(origin: "https://code-rc.kimi.com", deviceID: "d1"),
            transport: transport,
            authTokenProvider: { "t" }
        )

        do {
            let _: KimiEmptyResponse = try await client.envelope(KimiEmptyResponse.self, "/api/v1/sessions/s1:undo")
            Issue.record("40911 不应成功")
        } catch let error as KimiError {
            #expect(error.code == 40911)
            #expect(error.kind == .undoUnavailable)
            #expect(error.undoUnavailableReason == "compaction_boundary")
            #expect(error.dataJSON?.contains("requested_count") == true)
            #expect(error.detailsJSON?.contains("scope") == true)
            #expect(error.details?.objectValue?["scope"]?.stringValue == "turn")
            #expect(error.message == "cannot undo")
        }

        do {
            let _: KimiEmptyResponse = try await client.envelope(KimiEmptyResponse.self, "/api/v1/sessions/missing")
            Issue.record("40401 不应成功")
        } catch let error as KimiError {
            #expect(error.code == 40401)
            #expect(error.kind == .sessionNotFound)
            #expect(error.kind != .endpointUnavailable)
        }

        do {
            let _: KimiEmptyResponse = try await client.envelope(KimiEmptyResponse.self, "/api/v1/unknown")
            Issue.record("Fastify 404 不应成功")
        } catch let error as KimiError {
            #expect(error.kind == .endpointUnavailable)
        }
    }

    @Test("envelope 解码失败抛 .invalidResponse 且错误信息不拼接大段原始 body（最多 200 字摘要）")
    func envelopeDecodeFailureBoundedMessage() async throws {
        let marker = "SECRET_PAYLOAD_MARKER"
        let huge = marker + String(repeating: "x", count: 50_000)
        let body = #"{"code":0,"data":{"expectedInt":"\#(huge)"}}"#
        let transport = ClosureHTTPTransport { _, _ in self.jsonResponse(200, body) }
        let client = KimiHTTPClient(
            endpoint: KimiServerEndpoint(origin: "https://code-rc.kimi.com", deviceID: "d1"),
            transport: transport,
            authTokenProvider: { "t" }
        )

        struct StrictPayload: Decodable { var expectedInt: Int }
        do {
            let _: StrictPayload = try await client.envelope(StrictPayload.self, "/api/v1/strict")
            Issue.record("错误类型不应解码成功")
        } catch let error as KimiError {
            #expect(error.kind == .invalidResponse)
            #expect(error.message.contains("/api/v1/strict"))
            #expect(!error.message.contains(marker))
            #expect(error.message.count <= 250)
        }
    }

    // MARK: - 401 Handling

    @Test("HTTP 401 code 40101 触发一次 onUnauthorized 并用新 token 重试成功")
    func unauthorizedRefreshAndRetrySucceeds() async throws {
        let tokenBox = MutableTokenBox("old-token")
        let counter = LockIntCounter()

        let transport = ClosureHTTPTransport { request, index in
            if index == 0 {
                #expect(request.headers["Authorization"] == "Bearer old-token")
                return self.jsonResponse(401, #"{"code":40101,"msg":"expired"}"#)
            }
            #expect(request.headers["Authorization"] == "Bearer new-token")
            return self.jsonResponse(200, #"{"code":0,"data":{"value":"ok"}}"#)
        }
        let client = KimiHTTPClient(
            endpoint: KimiServerEndpoint(origin: "https://code-rc.kimi.com", deviceID: "d1"),
            transport: transport,
            authTokenProvider: { tokenBox.token },
            onUnauthorized: {
                counter.increment()
                tokenBox.set("new-token")
            }
        )

        let value: TestValue = try await client.envelope(TestValue.self, "/api/v1/protected")
        #expect(value.value == "ok")
        #expect(counter.value == 1)
        #expect(transport.requests.count == 2)
        #expect(transport.requests[0].headers["X-Request-Id"] != transport.requests[1].headers["X-Request-Id"])
    }

    @Test("第二次仍 401 抛 .authExpired 且只刷新一次（send / raw 同样生效）")
    func second401ThrowsAuthExpired() async throws {
        for mode in ["envelope", "send", "raw"] {
            let counter = LockIntCounter()
            let transport = ClosureHTTPTransport { _, _ in
                self.jsonResponse(401, #"{"code":40101,"msg":"still bad"}"#)
            }
            let client = KimiHTTPClient(
                endpoint: KimiServerEndpoint(origin: "https://code-rc.kimi.com", deviceID: "d1"),
                transport: transport,
                authTokenProvider: { "t" },
                onUnauthorized: { counter.increment() }
            )
            do {
                switch mode {
                case "send": try await client.send("/x")
                case "raw": _ = try await client.raw("/x")
                default: let _: KimiEmptyResponse = try await client.envelope(KimiEmptyResponse.self, "/x")
                }
                Issue.record("\(mode) 二次 401 不应成功")
            } catch let error as KimiError {
                #expect(error.kind == .authExpired, "\(mode) 应为 authExpired")
            }
            #expect(counter.value == 1, "\(mode) 只刷新一次")
            #expect(transport.requests.count == 2, "\(mode) 只重试一次")
        }
    }

    @Test("40110 / 40111 / 40112 / 40113（HTTP 401 或 HTTP 200）绝不触发 OAuth 刷新且保持模型错误分类")
    func modelAuthErrorsNeverRefresh() async throws {
        for code in [40110, 40111, 40112, 40113] {
            let expectedKind: KimiError.Kind = code == 40113 ? .modelNotResolved : .modelAuthError
            for httpStatus in [401, 200] {
                let counter = LockIntCounter()
                let transport = ClosureHTTPTransport { _, _ in
                    self.jsonResponse(httpStatus, #"{"code":\#(code),"msg":"model credential error","data":null}"#)
                }
                let client = KimiHTTPClient(
                    endpoint: KimiServerEndpoint(origin: "https://code-rc.kimi.com", deviceID: "d1"),
                    transport: transport,
                    authTokenProvider: { "t" },
                    onUnauthorized: { counter.increment() }
                )

                do {
                    let _: KimiEmptyResponse = try await client.envelope(KimiEmptyResponse.self, "/api/v1/prompt")
                    Issue.record("\(code)/\(httpStatus) 不应成功")
                } catch let error as KimiError {
                    #expect(error.kind == expectedKind)
                    #expect(error.code == code)
                    #expect(error.kind != .authExpired)
                }

                do {
                    try await client.send("/api/v1/prompt", method: "POST")
                    Issue.record("send \(code)/\(httpStatus) 不应成功")
                } catch let error as KimiError {
                    #expect(error.kind == expectedKind)
                    #expect(error.code == code)
                    #expect(error.kind != .authExpired)
                }

                #expect(counter.value == 0)
                #expect(transport.requests.count == 2) // envelope 与 send 各 1 次，均未重试
            }
        }
    }

    @Test("URLError 包装成 KimiError、取消透传、token provider 的 KimiAuthError 原样抛出")
    func transportErrorMapping() async throws {
        let timeoutTransport = ClosureHTTPTransport { _, _ in throw URLError(.timedOut) }
        let client = KimiHTTPClient(
            endpoint: KimiServerEndpoint(origin: "https://code-rc.kimi.com", deviceID: "d1"),
            transport: timeoutTransport,
            authTokenProvider: { "t" }
        )
        do {
            try await client.send("/x")
            Issue.record("超时不应成功")
        } catch let error as KimiError {
            #expect(error.httpStatus == 0)
            #expect(error.message.contains("超时"))
        }

        let cancelTransport = ClosureHTTPTransport { _, _ in throw URLError(.cancelled) }
        let cancelClient = KimiHTTPClient(
            endpoint: KimiServerEndpoint(origin: "https://code-rc.kimi.com", deviceID: "d1"),
            transport: cancelTransport,
            authTokenProvider: { "t" }
        )
        do {
            try await cancelClient.send("/x")
            Issue.record("取消不应成功")
        } catch is CancellationError {
            // expected
        }

        let authFailClient = KimiHTTPClient(
            endpoint: KimiServerEndpoint(origin: "https://code-rc.kimi.com", deviceID: "d1"),
            transport: ClosureHTTPTransport { _, _ in
                Issue.record("未登录不应发出 HTTP 请求")
                return self.jsonResponse(200, "{}")
            },
            authTokenProvider: { throw KimiAuthError.notLoggedIn }
        )
        do {
            try await authFailClient.send("/x")
            Issue.record("token provider 失败不应成功")
        } catch let error as KimiAuthError {
            #expect(error == .notLoggedIn)
        }
    }

    // MARK: - raw

    @Test("raw 接受 206、自定义 Range/If-None-Match 与响应 content-range/etag 头")
    func rawRangeAndHeaders() async throws {
        let payload = Data(repeating: 0x7F, count: 1024)
        let transport = ClosureHTTPTransport { _, _ in
            KimiHTTPResponse(
                statusCode: 206,
                headers: ["Content-Type": "application/octet-stream", "Content-Range": "bytes 0-1023/4096", "ETag": "\"v2\""],
                body: payload
            )
        }
        let client = KimiHTTPClient(
            endpoint: KimiServerEndpoint(origin: "https://code-rc.kimi.com", deviceID: "d1"),
            transport: transport,
            authTokenProvider: { "t" }
        )
        let response = try await client.raw(
            "/api/v1/files/f1",
            headers: ["Range": "bytes=0-1023", "If-None-Match": "\"v1\""]
        )
        #expect(response.statusCode == 206)
        #expect(response.body.count == 1024)
        #expect(response.value(forHeader: "Content-Range") == "bytes 0-1023/4096")
        #expect(response.value(forHeader: "etag") == "\"v2\"")
        #expect(transport.requests.first?.headers["Range"] == "bytes=0-1023")
        #expect(transport.requests.first?.headers["If-None-Match"] == "\"v1\"")
    }

    @Test("raw allowedStatuses 控制 304/404；非信封 404 归 endpointUnavailable 而 relay 离线 404 归 relayOffline")
    func rawAllowedStatusesAndStrict404Kinds() async throws {
        let transport = ClosureHTTPTransport { _, index in
            switch index {
            case 0: return self.jsonResponse(304, "")
            case 1: return self.jsonResponse(304, "")
            case 2: return self.jsonResponse(404, "device tunnel is offline", contentType: "text/plain")
            case 3: return self.jsonResponse(404, #"{"error":{"message":"device tunnel is offline"}}"#)
            default: return self.jsonResponse(200, #"{"code":0,"data":null}"#)
            }
        }
        let client = KimiHTTPClient(
            endpoint: KimiServerEndpoint(origin: "https://code-rc.kimi.com", deviceID: "d1"),
            transport: transport,
            authTokenProvider: { "t" }
        )

        do {
            _ = try await client.raw("/a")
            Issue.record("默认 allowedStatuses 不含 304，应抛错")
        } catch let error as KimiError {
            #expect(error.httpStatus == 304)
        }

        let allowed = try await client.raw("/b", allowedStatuses: [200, 206, 304])
        #expect(allowed.statusCode == 304)

        do {
            _ = try await client.raw("/c")
            Issue.record("离线文本 404 不应成功")
        } catch let error as KimiError {
            #expect(error.kind == .relayOffline)
            #expect(error.kind != .endpointUnavailable)
        }

        do {
            _ = try await client.raw("/d")
            Issue.record("离线 JSON 404 不应成功")
        } catch let error as KimiError {
            #expect(error.kind == .relayOffline)
        }

        // raw 若 Content-Type 非 json 且返回 200 code:0，正常返回
        let ok = try await client.raw("/e")
        #expect(ok.statusCode == 200)
    }

    @Test("防代理把错误包成 HTTP 200：raw 遇 application/json 非 0 code 抛错，ZIP 二进制不误伤")
    func rawRejects200JSONErrorEnvelope() async throws {
        let transport = ClosureHTTPTransport { _, index in
            if index == 0 {
                return self.jsonResponse(200, #"{"code":50001,"msg":"export failed","data":null}"#)
            }
            if index == 1 {
                return KimiHTTPResponse(
                    statusCode: 200,
                    headers: ["Content-Type": "application/zip"],
                    body: Data([0x50, 0x4B, 0x03, 0x04, 0x00, 0xFF])
                )
            }
            return self.jsonResponse(200, #"{"code":0,"data":{"ok":true}}"#)
        }
        let client = KimiHTTPClient(
            endpoint: KimiServerEndpoint(origin: "https://code-rc.kimi.com", deviceID: "d1"),
            transport: transport,
            authTokenProvider: { "t" }
        )

        do {
            _ = try await client.raw("/api/v1/sessions/s1:export", method: "POST")
            Issue.record("HTTP 200 JSON 错误信封不应被当成功返回")
        } catch let error as KimiError {
            #expect(error.code == 50001)
            #expect(error.message == "export failed")
        }

        let zip = try await client.raw("/api/v1/sessions/s1:export", method: "POST")
        #expect(zip.value(forHeader: "content-type") == "application/zip")
        #expect(zip.body.count == 6)

        let okJSON = try await client.raw("/api/v1/meta")
        #expect(okJSON.statusCode == 200)
    }

    @Test("envelope/raw 透传 fileURL 与 uploadProgress，支持 multipart 文件上传")
    func fileUploadPassthrough() async throws {
        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent("k2-fake-\(UUID().uuidString).txt")
        try Data("multipart".utf8).write(to: tempURL)
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let progressCalled = LockedFlag()
        let transport = ClosureHTTPTransport { request, _ in
            #expect(request.fileURL == tempURL)
            request.uploadProgress?(100, 100)
            return self.jsonResponse(200, #"{"code":0,"data":{"id":"file-1"}}"#)
        }
        let client = KimiHTTPClient(
            endpoint: KimiServerEndpoint(origin: "https://code-rc.kimi.com", deviceID: "d1"),
            transport: transport,
            authTokenProvider: { "t" }
        )
        struct Uploaded: Decodable { var id: String }
        let uploaded: Uploaded = try await client.envelope(
            Uploaded.self,
            "/api/v1/files",
            method: "POST",
            timeout: 60,
            headers: ["Content-Type": "multipart/form-data; boundary=X"],
            fileURL: tempURL,
            uploadProgress: { sent, total in
                if sent == total { progressCalled.set(true) }
            }
        )
        #expect(uploaded.id == "file-1")
        #expect(progressCalled.value == true)
        #expect(transport.requests.first?.uploadProgress != nil)
        #expect(transport.requests.first?.fileURL == tempURL)
        #expect(transport.requests.first?.headers["Content-Type"] == "multipart/form-data; boundary=X")

        _ = try await client.raw("/api/v1/files", method: "POST", fileURL: tempURL)
        #expect(transport.requests.last?.fileURL == tempURL)
    }

    @Test("负缓存只由显式 mark 写入；无效 endpoint 在发网络请求前抛 KimiError")
    func negativeCacheAndPrevalidation() async throws {
        let transport = ClosureHTTPTransport { _, _ in
            Issue.record("无效 endpoint 不应发网络请求")
            return self.jsonResponse(200, "{}")
        }
        let client = KimiHTTPClient(
            endpoint: KimiServerEndpoint(origin: "http://code-rc.kimi.com", deviceID: "d1"),
            transport: transport,
            authTokenProvider: { "t" }
        )

        #expect(await client.isRouteUnavailable("PUT /api/v1/prompts") == false)
        await client.markRouteUnavailable("PUT /api/v1/prompts")
        #expect(await client.isRouteUnavailable("PUT /api/v1/prompts") == true)
        #expect(await client.isRouteUnavailable("GET /api/v1/prompts") == false)

        do {
            try await client.send("/api/v1/meta")
            Issue.record("非法 relay origin 不应成功")
        } catch is KimiError {}
        do {
            _ = try await client.raw("/api/v1/meta")
            Issue.record("非法 relay origin raw 不应成功")
        } catch is KimiError {}
        #expect(transport.requests.isEmpty)
    }
}

private final class LockIntCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var value: Int { lock.withLock { count } }

    func increment() {
        lock.withLock { count += 1 }
    }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false

    var value: Bool { lock.withLock { flag } }

    func set(_ next: Bool) {
        lock.withLock { flag = next }
    }
}
