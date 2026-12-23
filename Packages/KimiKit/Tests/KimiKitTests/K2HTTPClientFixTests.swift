import Foundation
import Testing
@testable import KimiKit

private final class K2ClosureTransport: KimiHTTPTransport, @unchecked Sendable {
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

private final class K2LockBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T

    init(_ initial: T) {
        value = initial
    }

    var current: T { lock.withLock { value } }

    func update(_ body: (inout T) -> Void) {
        lock.withLock { body(&value) }
    }
}

private struct K2Payload: Decodable, Equatable {
    var value: String
}

@Suite("K2 HTTPClient 修复（Important 4/5/6 + Minor 1）")
struct K2HTTPClientFixTests {
    private func json(_ status: Int, _ raw: String, contentType: String = "application/json") -> KimiHTTPResponse {
        KimiHTTPResponse(
            statusCode: status,
            headers: ["Content-Type": contentType],
            body: Data(raw.utf8)
        )
    }

    private func header(_ request: KimiHTTPRequest, _ name: String) -> String? {
        request.headers.first(where: { $0.key.lowercased() == name.lowercased() })?.value
    }

    private func hasHeader(_ request: KimiHTTPRequest, _ name: String) -> Bool {
        request.headers.keys.contains { $0.lowercased() == name.lowercased() }
    }

    // MARK: - Important 4: 401 分类 / direct 不刷 OAuth / forceRefresh 序列

    @Test("raw 遇 HTTP 401 + 40110/40113 不触发 onUnauthorized、不重试，保留模型错误 kind")
    func raw401ModelCodesDoNotRefreshOrRetry() async throws {
        for (code, expectedKind) in [(40110, KimiError.Kind.modelAuthError), (40113, .modelNotResolved)] {
            let counter = K2LockBox(0)
            let transport = K2ClosureTransport { _, _ in
                self.json(401, #"{"code":\#(code),"msg":"model error","data":null}"#)
            }
            let client = KimiHTTPClient(
                endpoint: KimiServerEndpoint(origin: "https://code-rc.kimi.com", deviceID: "d1"),
                transport: transport,
                authTokenProvider: { "t" },
                onUnauthorized: { counter.update { $0 += 1 } }
            )
            do {
                _ = try await client.raw("/api/v1/raw-test")
                Issue.record("401 + \(code) 不应成功")
            } catch let error as KimiError {
                #expect(error.code == code)
                #expect(error.kind == expectedKind)
            }
            #expect(counter.current == 0)
            #expect(transport.requests.count == 1)
        }
    }

    @Test("首次 40101 触发刷新后，第二次 401 返回 40110/40113 时不硬覆盖 kind")
    func second401DoesNotOverwriteModelKind() async throws {
        for (secondCode, expectedKind) in [(40110, KimiError.Kind.modelAuthError), (40113, .modelNotResolved)] {
            let counter = K2LockBox(0)
            let transport = K2ClosureTransport { _, index in
                if index == 0 { return self.json(401, #"{"code":40101,"msg":"expired"}"#) }
                return self.json(401, #"{"code":\#(secondCode),"msg":"model error on retry"}"#)
            }
            let client = KimiHTTPClient(
                endpoint: KimiServerEndpoint(origin: "https://code-rc.kimi.com", deviceID: "d1"),
                transport: transport,
                authTokenProvider: { "t" },
                onUnauthorized: { counter.update { $0 += 1 } }
            )
            do {
                let _: K2Payload = try await client.envelope(K2Payload.self, "/api/v1/protected")
                Issue.record("第二次 401 不应成功")
            } catch let error as KimiError {
                #expect(error.kind == expectedKind, "第二次 401 code \(secondCode) 应保持 \(expectedKind)，实际 \(error.kind)")
                #expect(error.code == secondCode)
                #expect(error.kind != .authExpired)
            }
            #expect(counter.current == 1)
            #expect(transport.requests.count == 2)
        }
    }

    @Test("direct 模式带 directToken（或 #token=）遇 401 绝不调用 onUnauthorized、不重试也不强刷 provider")
    func directToken401NeverTriggersOAuthUnauthorized() async throws {
        for endpoint in [
            KimiServerEndpoint(origin: "http://192.168.1.20:8080", directToken: "tunnel-tok"),
            KimiServerEndpoint(origin: "http://192.168.1.20:8080/#token=frag-tok"),
        ] {
            for body in [#"{"code":40101,"msg":"expired"}"#, #"{"msg":"unauthorized"}"#] {
                let counter = K2LockBox(0)
                let forceFlags = K2LockBox<[Bool]>([])
                let transport = K2ClosureTransport { _, _ in
                    self.json(401, body)
                }
                let client = KimiHTTPClient(
                    endpoint: endpoint,
                    transport: transport,
                    onUnauthorized: { counter.update { $0 += 1 } },
                    refreshingTokenProvider: { force in
                        forceFlags.update { $0.append(force) }
                        return "should-not-be-used"
                    }
                )
                do {
                    try await client.send("/api/v1/meta")
                    Issue.record("direct token 401 不应成功")
                } catch let error as KimiError {
                    #expect(error.httpStatus == 401)
                }
                #expect(counter.current == 0, "direct tunnel token 401 不应调用 onUnauthorized")
                #expect(transport.requests.count == 1, "direct tunnel token 401 不应重发请求")
                #expect(!forceFlags.current.contains(true), "direct tunnel token 401 不应强制刷新 token provider")
                let expectedToken = endpoint.resolvedDirectToken()
                let firstReq = try #require(transport.requests.first)
                #expect(header(firstReq, "Authorization") == "Bearer \(expectedToken ?? "")")
            }
        }
    }

    @Test("40101（HTTP 401 或 HTTP 200）正常触发一次 onUnauthorized 并用新 token 重试成功")
    func code40101RefreshesOnceAndRetriesSuccessfully() async throws {
        for firstStatus in [401, 200] {
            let tokenBox = K2LockBox("old-tok")
            let counter = K2LockBox(0)
            let transport = K2ClosureTransport { request, index in
                if index == 0 {
                    #expect(self.header(request, "Authorization") == "Bearer old-tok")
                    return self.json(firstStatus, #"{"code":40101,"msg":"expired"}"#)
                }
                #expect(self.header(request, "Authorization") == "Bearer new-tok")
                return self.json(200, #"{"code":0,"data":{"value":"ok"}}"#)
            }
            let client = KimiHTTPClient(
                endpoint: KimiServerEndpoint(origin: "https://code-rc.kimi.com", deviceID: "d1"),
                transport: transport,
                authTokenProvider: { tokenBox.current },
                onUnauthorized: {
                    counter.update { $0 += 1 }
                    tokenBox.update { $0 = "new-tok" }
                }
            )
            let value: K2Payload = try await client.envelope(K2Payload.self, "/api/v1/protected")
            #expect(value.value == "ok")
            #expect(counter.current == 1)
            #expect(transport.requests.count == 2)
        }
    }

    @Test("传了 onUnauthorized 时重试不再二次 forceRefresh（forceRefresh 序列 [false, false]）")
    func onUnauthorizedAvoidsSecondForceRefresh() async throws {
        let flags = K2LockBox<[Bool]>([])
        let counter = K2LockBox(0)
        let transport = K2ClosureTransport { _, index in
            if index == 0 { return self.json(401, #"{"code":40101,"msg":"expired"}"#) }
            return self.json(200, #"{"code":0,"data":{"value":"ok"}}"#)
        }
        let client = KimiHTTPClient(
            endpoint: KimiServerEndpoint(origin: "https://code-rc.kimi.com", deviceID: "d1"),
            transport: transport,
            onUnauthorized: { counter.update { $0 += 1 } },
            refreshingTokenProvider: { force in
                flags.update { $0.append(force) }
                return force ? "forced-rotated-token" : "callback-written-token"
            }
        )
        let value: K2Payload = try await client.envelope(K2Payload.self, "/api/v1/protected")
        #expect(value.value == "ok")
        #expect(counter.current == 1)
        #expect(flags.current == [false, false], "onUnauthorized 已刷新凭证，重试不应再 forceRefresh: true，实际序列 \(flags.current)")
        #expect(transport.requests.count == 2)
        #expect(header(transport.requests[0], "Authorization") == "Bearer callback-written-token")
        #expect(header(transport.requests[1], "Authorization") == "Bearer callback-written-token")
    }

    @Test("只传 refreshingTokenProvider 不传 onUnauthorized 时，401 重试仍用 forceRefresh: true 刷新")
    func refreshingProviderAloneStillForceRefreshesOnRetry() async throws {
        let flags = K2LockBox<[Bool]>([])
        let transport = K2ClosureTransport { _, index in
            if index == 0 { return self.json(401, #"{"code":40101,"msg":"expired"}"#) }
            return self.json(200, #"{"code":0,"data":{"value":"ok"}}"#)
        }
        let client = KimiHTTPClient(
            endpoint: KimiServerEndpoint(origin: "https://code-rc.kimi.com", deviceID: "d1"),
            transport: transport,
            refreshingTokenProvider: { force in
                flags.update { $0.append(force) }
                return force ? "r2" : "r1"
            }
        )
        let value: K2Payload = try await client.envelope(K2Payload.self, "/api/v1/protected")
        #expect(value.value == "ok")
        #expect(flags.current == [false, true])
        #expect(header(transport.requests[0], "Authorization") == "Bearer r1")
        #expect(header(transport.requests[1], "Authorization") == "Bearer r2")
    }

    // MARK: - Important 5: raw 不误伤 .json 文件内容 + :export 严格信封

    @Test("①② 非 :export 路径的 HTTP 200 application/json 文件含 code 字段一律原样返回不误抛")
    func rawDoesNotMisjudgeJSONFileContents() async throws {
        let bodies = [
            #"{"code":500,"message":"业务字段"}"#,
            #"{"code":40101,"msg":"token expired?","data":null}"#,
            #"{"code":50001,"msg":"strict shape business field","data":null,"request_id":"req-file"}"#,
            #"{"code":200,"msg":"ok","data":{"x":1}}"#,
        ]
        let paths = [
            ("/api/v1/fs:content?path=/a.json", "GET"),
            ("/api/v1/sessions/s1:download", "GET"),
            ("/api/v1/media/media-1", "GET"),
            ("/api/v1/files/file-1", "GET"),
        ]
        for body in bodies {
            let counter = K2LockBox(0)
            let transport = K2ClosureTransport { _, _ in self.json(200, body) }
            let client = KimiHTTPClient(
                endpoint: KimiServerEndpoint(origin: "https://code-rc.kimi.com", deviceID: "d1"),
                transport: transport,
                authTokenProvider: { "t" },
                onUnauthorized: { counter.update { $0 += 1 } }
            )
            for (path, method) in paths {
                let response = try await client.raw(path, method: method)
                #expect(response.statusCode == 200)
                #expect(response.body == Data(body.utf8))
            }
            #expect(counter.current == 0, "raw 读取 .json 文件内容（含 code:40101）不得触发 onUnauthorized")
            #expect(transport.requests.count == paths.count, "raw 读取文件不得因文件内 code 字段重试请求")
        }
    }

    @Test("③ :export 与 /export 路径仅严格 KAP 错误信封抛错，宽松 JSON / String code / ZIP 不误伤")
    func rawExportStrictEnvelopeShape() async throws {
        let strictError = #"{"code":50001,"msg":"导出失败","data":null,"request_id":"x"}"#
        let nonErrors: [(body: String, contentType: String)] = [
            (#"{"code":200,"msg":"ok","data":{"url":"u"}}"#, "application/json"), // code < 40000
            (#"{"code":500,"msg":"file field","data":null,"request_id":"x"}"#, "application/json"), // code < 40000
            (#"{"code":"50001","msg":"string code","data":null,"request_id":"x"}"#, "application/json"), // String code 拒绝
            (#"{"code":50001,"data":null,"request_id":"x"}"#, "application/json"), // 缺 msg
            (#"{"code":50001,"msg":"","data":null,"request_id":"x"}"#, "application/json"), // msg 空
            (#"{"code":50001,"msg":"no data or request_id"}"#, "application/json"), // 缺 data/request_id 键
            (#"{"code":50001,"msg":"not json ct","data":null,"request_id":"x"}"#, "text/plain"), // Content-Type 非 json
        ]
        for path in ["/api/v1/sessions/s1:export", "/api/v1/export"] {
            // 严格错误信封抛 code 50001
            do {
                let transport = K2ClosureTransport { _, _ in self.json(200, strictError) }
                let client = KimiHTTPClient(
                    endpoint: KimiServerEndpoint(origin: "https://code-rc.kimi.com", deviceID: "d1"),
                    transport: transport,
                    authTokenProvider: { "t" }
                )
                _ = try await client.raw(path, method: "POST")
                Issue.record("\(path) 严格错误信封不应成功")
            } catch let error as KimiError {
                #expect(error.code == 50001)
                #expect(error.message == "导出失败")
            }

            // 非严格信封与真 ZIP 均正常通过
            let transport = K2ClosureTransport { _, index in
                if index < nonErrors.count {
                    let item = nonErrors[index]
                    return self.json(200, item.body, contentType: item.contentType)
                }
                return KimiHTTPResponse(
                    statusCode: 200,
                    headers: ["Content-Type": "application/zip"],
                    body: Data([0x50, 0x4B, 0x03, 0x04, 0x00, 0x00])
                )
            }
            let client = KimiHTTPClient(
                endpoint: KimiServerEndpoint(origin: "https://code-rc.kimi.com", deviceID: "d1"),
                transport: transport,
                authTokenProvider: { "t" }
            )
            for (offset, item) in nonErrors.enumerated() {
                do {
                    _ = try await client.raw(path, method: "POST")
                } catch {
                    Issue.record("\(path) 第 \(offset) 个非严格信封不应抛错：\(item.body)，错误 \(error)")
                }
            }
            let zip = try await client.raw(path, method: "POST")
            #expect(zip.body.first == 0x50 && zip.body.dropFirst().first == 0x4B)
        }
    }

    @Test("④ 真实 HTTP 404 fs:content JSON 错误（code 40409）照常按 HTTP 状态抛错")
    func rawReal404OnFsContentStillThrows() async throws {
        let transport = K2ClosureTransport { _, _ in
            self.json(404, #"{"code":40409,"msg":"file not found","data":null}"#)
        }
        let client = KimiHTTPClient(
            endpoint: KimiServerEndpoint(origin: "https://code-rc.kimi.com", deviceID: "d1"),
            transport: transport,
            authTokenProvider: { "t" }
        )
        do {
            _ = try await client.raw("/api/v1/fs:content?path=/missing.json")
            Issue.record("HTTP 404 不应成功")
        } catch let error as KimiError {
            #expect(error.httpStatus == 404)
            #expect(error.code == 40409)
            #expect(error.message == "file not found")
        }
    }

    // MARK: - Important 6: direct 无 token 不泄露云端 OAuth + fragment 不二次解码

    @Test("direct 无 directToken 且无显式 provider 时不携带 Authorization；有 token/provider 时正常携带")
    func directTokenResolutionSecurity() async throws {
        // 1. 无 directToken 且无 provider：绝不回落到云端 KimiAuthStore.shared，也不发 Authorization 头
        let anonTransport = K2ClosureTransport { _, _ in self.json(200, #"{"code":0,"data":{"ok":true}}"#) }
        let anonClient = KimiHTTPClient(
            endpoint: KimiServerEndpoint(origin: "http://192.168.1.99:58627"),
            transport: anonTransport
        )
        try await anonClient.send("/api/v1/meta")
        let anonReq = try #require(anonTransport.requests.first)
        #expect(!hasHeader(anonReq, "Authorization"), "direct 无 token 无 provider 绝不可带 Authorization（防云端 OAuth token 泄露到局域网 http）")

        // 2. 有 directToken 时正常带 Bearer <directToken>
        let directTransport = K2ClosureTransport { _, _ in self.json(200, #"{"code":0,"data":{"ok":true}}"#) }
        let directClient = KimiHTTPClient(
            endpoint: KimiServerEndpoint(origin: "http://192.168.1.99:58627", directToken: "lan-token"),
            transport: directTransport
        )
        try await directClient.send("/api/v1/meta")
        let directReq = try #require(directTransport.requests.first)
        #expect(header(directReq, "Authorization") == "Bearer lan-token")

        // 3. 无 directToken 但显式注入 authTokenProvider 时使用注入 provider
        let providerTransport = K2ClosureTransport { _, _ in self.json(200, #"{"code":0,"data":{"ok":true}}"#) }
        let providerClient = KimiHTTPClient(
            endpoint: KimiServerEndpoint(origin: "http://192.168.1.99:58627"),
            transport: providerTransport,
            authTokenProvider: { "explicit-token" }
        )
        try await providerClient.send("/api/v1/meta")
        let providerReq = try #require(providerTransport.requests.first)
        #expect(header(providerReq, "Authorization") == "Bearer explicit-token")

        // 4. relay 模式仍使用 provider
        let relayTransport = K2ClosureTransport { _, _ in self.json(200, #"{"code":0,"data":{"ok":true}}"#) }
        let relayClient = KimiHTTPClient(
            endpoint: KimiServerEndpoint(origin: "https://code-rc.kimi.com", deviceID: "d1"),
            transport: relayTransport,
            authTokenProvider: { "cloud-relay-token" }
        )
        try await relayClient.send("/api/v1/meta")
        let relayReq = try #require(relayTransport.requests.first)
        #expect(header(relayReq, "Authorization") == "Bearer cloud-relay-token")
    }

    @Test("#token= fragment 不二次 percent decode：含字面量 % 的 token 不变形")
    func fragmentTokenNotDoubleDecoded() async throws {
        #expect(
            KimiServerEndpoint(origin: "https://h/kimi/#token=abc%2541def").resolvedDirectToken() == "abc%41def"
        )
        #expect(
            KimiServerEndpoint(origin: "https://h/#token=100%2525x").resolvedDirectToken() == "100%25x"
        )
        #expect(
            KimiServerEndpoint(origin: "https://h/#token=tok%201").resolvedDirectToken() == "tok 1"
        )
        // 经 client 发请求时同样保持字面量 %
        let transport = K2ClosureTransport { _, _ in self.json(200, #"{"code":0,"data":{"ok":true}}"#) }
        let client = KimiHTTPClient(
            endpoint: KimiServerEndpoint(origin: "https://h/kimi/#token=abc%2541def"),
            transport: transport,
            onUnauthorized: {}
        )
        try await client.send("/api/v1/meta")
        let firstReq = try #require(transport.requests.first)
        #expect(header(firstReq, "Authorization") == "Bearer abc%41def")
    }

    // MARK: - Minor 1: 预编码 %20 与裸中文/空格 path

    @Test("预编码参数 a%20b 不变 %2520；裸中文/空格路径正确编码且不崩溃；query 保留")
    func pathPreEncodedAndRawUnicodeEncoding() async throws {
        let transport = K2ClosureTransport { _, _ in self.json(200, #"{"code":0,"data":{"ok":true}}"#) }
        let client = KimiHTTPClient(
            endpoint: KimiServerEndpoint(origin: "https://code-rc.kimi.com", deviceID: "d1"),
            transport: transport,
            authTokenProvider: { "t" }
        )

        try await client.send("/api/v1/sessions/a%20b:compact?path=a%20b")
        try await client.send("/api/v1/files/我的 文件.json")

        let first = try #require(transport.requests.first?.url)
        let firstPEP = try #require(URLComponents(url: first, resolvingAgainstBaseURL: false)?.percentEncodedPath)
        #expect(firstPEP.contains("a%20b"))
        #expect(!firstPEP.contains("a%2520b"))
        #expect(firstPEP.contains("a%20b:compact"))
        #expect(!firstPEP.contains("%3A"))
        let queryItems = URLComponents(url: first, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(queryItems.contains(URLQueryItem(name: "path", value: "a b")))

        let second = try #require(transport.requests.dropFirst().first?.url)
        let secondPEP = try #require(URLComponents(url: second, resolvingAgainstBaseURL: false)?.percentEncodedPath)
        #expect(second.path == "/devices/d1/api/v1/files/我的 文件.json")
        #expect(secondPEP.contains("%20"))
        #expect(!secondPEP.contains(" "))
        #expect(second.absoluteString == "https://code-rc.kimi.com/devices/d1/api/v1/files/%E6%88%91%E7%9A%84%20%E6%96%87%E4%BB%B6.json")
    }
}
