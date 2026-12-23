import Foundation
import Testing

@testable import Feral

private final class DirectKimiURLStub: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private static var handler: ((URLRequest) -> (Int, Data))?
    private static var captured: [URLRequest] = []

    static var requests: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return captured
    }

    static func reset(handler: @escaping (URLRequest) -> (Int, Data)) {
        lock.lock()
        defer { lock.unlock() }
        Self.handler = handler
        captured = []
    }

    static func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DirectKimiURLStub.self]
        return URLSession(configuration: config)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        let handler = Self.handler
        Self.lock.unlock()
        guard let handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        let (status, data) = handler(request)
        Self.lock.lock()
        Self.captured.append(request)
        Self.lock.unlock()
        let response = HTTPURLResponse(
            url: request.url ?? URL(string: "https://example.com")!,
            statusCode: status,
            httpVersion: nil,
            headerFields: ["Content-Type": "application/json"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

private final class FailingOpenTransport: KimiTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var opens = 0
    private var seenHeaders: [[String: String]] = []
    private let failure: any Error

    init(error: any Error = URLError(.networkConnectionLost)) {
        self.failure = error
    }

    var openCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return opens
    }

    var allHeaders: [[String: String]] {
        lock.lock()
        defer { lock.unlock() }
        return seenHeaders
    }

    func open(url: URL, headers: [String: String]) async throws {
        lock.lock()
        opens += 1
        seenHeaders.append(headers)
        lock.unlock()
        throw failure
    }

    func frames() -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { $0.finish() }
    }

    func send(_ text: String) async throws {}
    func close() async {}
}

@Suite("Kimi 直连 KAP 连接", .serialized)
struct KimiDirectConnectionTests {
    private let origin = "https://node.example.opentunnel.xyz"

    private func directServer(token: String = "tunnel-token") -> RemoteServer {
        RemoteServer(
            id: "kimi-direct-\(origin)",
            name: "node",
            url: origin,
            token: token,
            provider: .kimiCode,
            deviceID: nil
        )
    }

    private func auth(httpCalls: TestKimiAuthHTTP) -> KimiAuthStore {
        KimiAuthStore(
            http: httpCalls,
            credentials: TestKimiCredentialStore(testKimiCredential(refresh: "oauth-refresh")),
            deviceID: "test-device"
        )
    }

    @Test("isKimiDirect 判别与旧 JSON 解码兼容，requiresKimiAccount 区分 relay 与直连")
    func directFlagsAndCodable() throws {
        #expect(directServer().isKimiDirect)
        #expect(!directServer().requiresKimiAccount)
        let relay = testKimiServer(deviceID: "dev-1")
        #expect(!relay.isKimiDirect)
        #expect(relay.requiresKimiAccount)

        let legacyJSON = """
        {"id":"a","name":"Mac","url":"https://code-rc.kimi.com","token":"",
         "provider":"kimi-code","deviceID":"dev-9"}
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(RemoteServer.self, from: legacyJSON)
        #expect(!decoded.isKimiDirect)
        #expect(decoded.requiresKimiAccount)
        let directDecoded = try JSONDecoder().decode(
            RemoteServer.self,
            from: try JSONEncoder().encode(directServer())
        )
        #expect(directDecoded == directServer())
    }

    @Test("直连 REST 走自定义 origin 与隧道 token，不依赖 OAuth 也不因 401 刷新")
    func directRESTUsesTunnelTokenWithoutOAuth() async throws {
        let authHTTP = TestKimiAuthHTTP()
        let store = TestKimiCredentialStore(nil)
        let auth = KimiAuthStore(http: authHTTP, credentials: store, deviceID: "test-device")
        DirectKimiURLStub.reset { request in
            if request.value(forHTTPHeaderField: "Authorization") == "Bearer tunnel-token" {
                return (200, Data(#"{"code":0,"msg":"success","data":{"product":"kimi-code-cli","server_version":"2.10.1","kimi_agent_protocol_version":"1.0.0"}}"#.utf8))
            }
            return (401, Data(#"{"code":40101,"msg":"unauthorized"}"#.utf8))
        }
        let server = directServer()
        let client = KimiClient(
            server: server, auth: auth, session: DirectKimiURLStub.session()
        )
        let info = try await client.info(server: server, url: origin)
        #expect(info.version == "2.10.1")
        #expect(store.credential == nil)
        #expect(authHTTP.calls == 0)
        let request = DirectKimiURLStub.requests.first
        #expect(request?.url?.absoluteString == "\(origin)/api/v1/meta")
        #expect(request?.value(forHTTPHeaderField: "Authorization") == "Bearer tunnel-token")

        let badClient = KimiClient(
            server: directServer(token: "wrong"), auth: auth, session: DirectKimiURLStub.session()
        )
        do {
            _ = try await badClient.info(server: badClient.server, url: origin)
            Issue.record("错误 token 应抛 401")
        } catch let error as RemoteError {
            #expect(error.statusCode == 401)
            #expect(error.message == "隧道 token 无效或已轮换。")
        }
        #expect(DirectKimiURLStub.requests.count == 2)
        #expect(authHTTP.calls == 0)
    }

    @Test("直连 401 在 perform 层不触发 OAuth forceRefresh，relay 仍触发一次刷新")
    func direct401SkipsOAuthRefresh() async throws {
        let authHTTP = TestKimiAuthHTTP()
        let auth = auth(httpCalls: authHTTP)
        DirectKimiURLStub.reset { _ in
            (401, Data(#"{"code":40101,"msg":"unauthorized"}"#.utf8))
        }
        let directClient = KimiClient(
            server: directServer(), auth: auth, session: DirectKimiURLStub.session()
        )
        let (_, directStatus) = try await directClient.perform("/api/v1/meta")
        #expect(directStatus == 401)
        #expect(DirectKimiURLStub.requests.count == 1)
        #expect(authHTTP.calls == 0)
    }

    @Test("直连 WS 使用 wss origin 与隧道 token；握手失败不重刷 OAuth、外层流不误标 401")
    func directLiveUsesTunnelToken() async throws {
        let transport = FakeKimiTransport()
        let client = KimiClient(
            server: directServer(),
            auth: auth(httpCalls: TestKimiAuthHTTP()),
            session: DirectKimiURLStub.session(),
            transport: transport,
            liveConfiguration: KimiLiveConfiguration(reconnectBaseDelay: 0.2, reconnectJitterMax: 0)
        )
        let recorder = RemoteEventRecorder()
        let consumer = consumeRemoteEvents(client.events(server: server()), into: recorder)
        try await Task.sleep(for: .milliseconds(120))

        #expect(transport.openURL?.scheme == "wss")
        #expect(transport.openURL?.host == "node.example.opentunnel.xyz")
        #expect(transport.openURL?.path == "/api/v1/ws")
        let queryItems = URLComponents(
            url: try #require(transport.openURL), resolvingAgainstBaseURL: false
        )?.queryItems
        #expect(queryItems?.first(where: { $0.name == "client_id" })?.value?.isEmpty == false)
        #expect(transport.openHeaders["Authorization"] == "Bearer tunnel-token")
        #expect(recorder.events.contains(.connected))

        consumer.cancel()
        await client.stopLive()

        let failing = FailingOpenTransport()
        let authHTTP = TestKimiAuthHTTP()
        let failingClient = KimiClient(
            server: directServer(),
            auth: auth(httpCalls: authHTTP),
            session: DirectKimiURLStub.session(),
            transport: failing,
            liveConfiguration: KimiLiveConfiguration(
                reconnectBaseDelay: 0.2, reconnectJitterMax: 0
            )
        )
        let failingRecorder = RemoteEventRecorder()
        consumeRemoteEvents(failingClient.events(server: server()), into: failingRecorder)
        try await Task.sleep(for: .milliseconds(250))

        #expect(failing.openCount >= 1)
        #expect(authHTTP.calls == 0, "直连握手失败绝不调用云端 OAuth 刷新")
        #expect(failing.allHeaders.allSatisfy { $0["Authorization"] == "Bearer tunnel-token" })
        #expect(failingRecorder.error == nil, "直连普通网络失败不误抛手机 OAuth 401 且外层流保持打开")
        await failingClient.stopLive()

        // 直连 401 类失败：不触发云端 OAuth refresh（authHTTP 仍为 0），按 K8 契约外层流以 401 结束让 store 走未授权态
        let auth401 = FailingOpenTransport(error: URLError(.userAuthenticationRequired))
        let authHTTP2 = TestKimiAuthHTTP()
        let client401 = KimiClient(
            server: directServer(),
            auth: auth(httpCalls: authHTTP2),
            session: DirectKimiURLStub.session(),
            transport: auth401,
            liveConfiguration: KimiLiveConfiguration(
                reconnectBaseDelay: 0.2, reconnectJitterMax: 0
            )
        )
        let recorder401 = RemoteEventRecorder()
        consumeRemoteEvents(client401.events(server: server()), into: recorder401)
        _ = await eventuallySync(timeoutMs: 2_000) { recorder401.error != nil }
        #expect(authHTTP2.calls == 0)
        #expect((recorder401.error as? RemoteError)?.statusCode == 401)
        await client401.stopLive()
    }

    private func server() -> RemoteServer { directServer() }

    @Test("KimiDirectLink 解析 fragment token、拒绝非 origin 地址并生成稳定 id")
    func directLinkParsing() throws {
        let link = try #require(KimiDirectLink(
            rawString: "  https://Node.Example.com:443/#foo=1&token=a%2Bb  "
        ))
        #expect(link.origin == "https://node.example.com")
        #expect(link.token == "a+b")
        let server = link.server(token: " a+b ")
        #expect(server.token == "a+b")
        #expect(server.isKimiDirect)
        #expect(server.deviceID == nil)
        #expect(server.id == "kimi-direct-node.example.com")

        let bare = try #require(KimiDirectLink(rawString: "http://192.168.1.5:58728/"))
        #expect(bare.origin == "http://192.168.1.5:58728")
        #expect(bare.token == nil)
        #expect(bare.server(token: "t").id == "kimi-direct-192.168.1.5:58728")

        #expect(KimiDirectLink(rawString: "ftp://example.com") == nil)
        #expect(KimiDirectLink(rawString: "https://example.com/subpath") == nil)
        #expect(KimiDirectLink(rawString: "https://user:pw@example.com") == nil)
        #expect(KimiDirectLink(rawString: "not a url") == nil)
    }
}
