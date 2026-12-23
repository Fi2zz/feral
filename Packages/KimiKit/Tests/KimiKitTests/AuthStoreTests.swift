import Foundation
import Testing
@testable import KimiKit

private final class InMemoryAuthCredentialStore: KimiCredentialStore, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: KimiCredential?
    var saveError: (any Error)?
    var loadError: (any Error)?
    private(set) var saveCount = 0
    private(set) var clearCount = 0

    init(_ initial: KimiCredential? = nil) {
        self.stored = initial
    }

    var credential: KimiCredential? {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }

    func load() throws -> KimiCredential? {
        lock.lock()
        defer { lock.unlock() }
        if let loadError { throw loadError }
        return stored
    }

    func save(_ credential: KimiCredential) throws {
        lock.lock()
        defer { lock.unlock() }
        if let saveError { throw saveError }
        stored = credential
        saveCount += 1
    }

    func clear() throws {
        lock.lock()
        defer { lock.unlock() }
        stored = nil
        clearCount += 1
    }
}

private final class FakeKimiAuthHTTP: KimiAuthHTTP, @unchecked Sendable {
    struct Call: Sendable {
        var path: String
        var fields: [String: String]
        var headers: [String: String]
        var allowErrorStatus: Bool
    }

    private let lock = NSLock()
    private var responsesStorage: [String: Data] = [:]
    private var statusStorage: [String: Int] = [:]
    private var errorStorage: (any Error)?
    private var callsStorage: [Call] = []
    var delayNanos: UInt64 = 0

    var responses: [String: Data] {
        get { lock.lock(); defer { lock.unlock() }; return responsesStorage }
        set { lock.lock(); responsesStorage = newValue; lock.unlock() }
    }

    var statuses: [String: Int] {
        get { lock.lock(); defer { lock.unlock() }; return statusStorage }
        set { lock.lock(); statusStorage = newValue; lock.unlock() }
    }

    var error: (any Error)? {
        get { lock.lock(); defer { lock.unlock() }; return errorStorage }
        set { lock.lock(); errorStorage = newValue; lock.unlock() }
    }

    var calls: [Call] {
        lock.lock()
        defer { lock.unlock() }
        return callsStorage
    }

    func postForm(
        path: String,
        fields: [String: String],
        headers: [String: String],
        allowErrorStatus: Bool
    ) async throws -> Data {
        let (error, response, delay) = record(Call(
            path: path, fields: fields, headers: headers, allowErrorStatus: allowErrorStatus
        ))
        if delay > 0 {
            try? await Task.sleep(nanoseconds: delay)
        }
        if let error { throw error }
        return response
    }

    private func record(_ call: Call) -> ((any Error)?, Data, UInt64) {
        lock.withLock {
            callsStorage.append(call)
            return (errorStorage, responsesStorage[call.path] ?? Data(), delayNanos)
        }
    }

    func postFormWithStatus(
        path: String,
        fields: [String: String],
        headers: [String: String],
        allowErrorStatus: Bool
    ) async throws -> (Data, Int) {
        let data = try await postForm(
            path: path, fields: fields, headers: headers, allowErrorStatus: allowErrorStatus
        )
        return (data, statuses[path] ?? 200)
    }

    func reset() {
        lock.lock()
        callsStorage = []
        responsesStorage = [:]
        errorStorage = nil
        lock.unlock()
    }
}

private final class FakeExchangeTransport: KimiHTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var requestsStorage: [KimiHTTPRequest] = []
    var handler: @Sendable (KimiHTTPRequest) async throws -> KimiHTTPResponse
    var delayNanos: UInt64 = 0

    init(handler: @escaping @Sendable (KimiHTTPRequest) async throws -> KimiHTTPResponse) {
        self.handler = handler
    }

    var requests: [KimiHTTPRequest] {
        lock.lock()
        defer { lock.unlock() }
        return requestsStorage
    }

    func perform(_ request: KimiHTTPRequest) async throws -> KimiHTTPResponse {
        let delay = lock.withLock {
            requestsStorage.append(request)
            return delayNanos
        }
        if delay > 0 {
            try? await Task.sleep(nanoseconds: delay)
        }
        return try await handler(request)
    }
}

private final class AuthURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var handlerStorage: (@Sendable (URLRequest) -> (Int, [String: String], Data))?

    static var handler: (@Sendable (URLRequest) -> (Int, [String: String], Data))? {
        get { lock.lock(); defer { lock.unlock() }; return handlerStorage }
        set { lock.lock(); handlerStorage = newValue; lock.unlock() }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.unknown))
            return
        }
        let (status, headers, body) = handler(request)
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: status,
            httpVersion: "HTTP/1.1",
            headerFields: headers
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    static func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [AuthURLProtocol.self]
        config.httpShouldSetCookies = false
        return URLSession(configuration: config)
    }

    static func bodyData(_ request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 1024)
        while stream.hasBytesAvailable {
            let n = stream.read(&buffer, maxLength: buffer.count)
            if n <= 0 { break }
            data.append(contentsOf: buffer[0..<n])
        }
        return data
    }
}

@Suite("KimiKit OAuth / KimiAuthStore", .serialized)
struct AuthStoreTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func credential(
        refresh: String = "r1",
        access: String = "a1",
        expiresAt: Date? = nil,
        region: String? = nil
    ) -> KimiCredential {
        KimiCredential(
            refreshToken: refresh,
            accessToken: access,
            expiresAt: expiresAt ?? now.addingTimeInterval(3_600),
            tokenType: "Bearer",
            region: region
        )
    }

    private func makeAuth(
        http: FakeKimiAuthHTTP,
        store: InMemoryAuthCredentialStore,
        region: KimiRegion = .mainland,
        userDefaults: UserDefaults? = nil,
        exchangeTransport: (any KimiHTTPTransport)? = nil
    ) -> KimiAuthStore {
        let defaults: UserDefaults
        if let userDefaults {
            defaults = userDefaults
        } else {
            defaults = UserDefaults(suiteName: "KimiAuthTests.\(UUID().uuidString)")!
        }
        return KimiAuthStore(
            http: http,
            credentials: store,
            deviceID: "device-1",
            now: { [now] in now },
            region: region,
            userDefaults: defaults,
            exchangeTransport: exchangeTransport
        )
    }

    private func tempDefaults() -> (UserDefaults, String) {
        let name = "KimiAuthTests.suite.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        return (defaults, name)
    }

    @Test("设备授权解析 verification_uri_complete、字段与 6 个 X-Msh-* 头")
    func beginAuthorization() async throws {
        let http = FakeKimiAuthHTTP()
        http.responses["/api/oauth/device_authorization"] = Data(#"""
        {"device_code":"dc","user_code":"uc","verification_uri":"https://auth.kimi.com/device","verification_uri_complete":"https://auth.kimi.com/device?code=uc","expires_in":1800,"interval":5}
        """#.utf8)
        let auth = makeAuth(http: http, store: InMemoryAuthCredentialStore())

        let authorization = try await auth.beginAuthorization()

        #expect(authorization.deviceCode == "dc")
        #expect(authorization.userCode == "uc")
        #expect(authorization.interval == 5)
        #expect(authorization.verificationURL.absoluteString.contains("code=uc"))
        #expect(authorization.expiresAt == now.addingTimeInterval(1800))
        #expect(authorization.expiresIn == 1800)

        let call = try #require(http.calls.first)
        #expect(call.path == "/api/oauth/device_authorization")
        #expect(call.fields["client_id"] == KimiRelay.oauthClientID)
        #expect(call.allowErrorStatus == false)
        #expect(call.headers["X-Msh-Device-Id"] == "device-1")
        #expect(call.headers["X-Msh-Version"]?.isEmpty == false)
        #if canImport(UIKit)
        #expect(call.headers["X-Msh-Platform"] == "ios")
        #else
        #expect(call.headers["X-Msh-Platform"] == "macos")
        #endif
        let requiredKeys = [
            "X-Msh-Device-Id", "X-Msh-Platform", "X-Msh-Version",
            "X-Msh-Device-Name", "X-Msh-Device-Model", "X-Msh-Os-Version",
        ]
        for key in requiredKeys {
            let value = try #require(call.headers[key], "缺少头 \(key)")
            #expect(!value.isEmpty)
            #expect(value.unicodeScalars.allSatisfy { $0.value >= 0x20 && $0.value <= 0x7E })
        }
    }

    @Test("startDeviceAuthorization 别名、verification_uri 回退与无效响应")
    func startDeviceAuthorizationVariants() async throws {
        let http = FakeKimiAuthHTTP()
        http.responses["/api/oauth/device_authorization"] = Data(#"""
        {"device_code":"dc2","user_code":"uc2","verification_uri":"https://auth.kimi.ai/device"}
        """#.utf8)
        let auth = makeAuth(http: http, store: InMemoryAuthCredentialStore())
        let authz = try await auth.startDeviceAuthorization()
        #expect(authz.deviceCode == "dc2")
        #expect(authz.verificationURL.absoluteString == "https://auth.kimi.ai/device")
        #expect(authz.interval == 5)
        #expect(authz.expiresAt == now.addingTimeInterval(600))

        http.responses["/api/oauth/device_authorization"] = Data(#"{"device_code":"dc"}"#.utf8)
        do {
            _ = try await auth.beginAuthorization()
            Issue.record("缺少 user_code 不应成功")
        } catch let error as KimiAuthError {
            #expect(error == .invalidResponse)
            #expect(error.errorDescription == "Kimi 登录响应缺少字段。")
        }

        http.responses["/api/oauth/device_authorization"] = Data("not json".utf8)
        do {
            _ = try await auth.beginAuthorization()
            Issue.record("坏 JSON 不应成功")
        } catch let error as KimiAuthError {
            #expect(error == .invalidResponse)
        }
    }

    @Test("轮询状态映射 pending / slow_down / denied / expired")
    func pollStates() async throws {
        let http = FakeKimiAuthHTTP()
        let auth = makeAuth(http: http, store: InMemoryAuthCredentialStore())

        for (payload, expected) in [
            (#"{"error":"authorization_pending"}"#, KimiPollResult.pending),
            (#"{"error":"slow_down"}"#, .slowDown),
            (#"{"error":"access_denied"}"#, .denied),
            (#"{"error":"expired_token"}"#, .expired),
        ] {
            http.responses["/api/oauth/token"] = Data(payload.utf8)
            #expect(try await auth.pollOnce(deviceCode: "dc") == expected)
        }

        let call = try #require(http.calls.last)
        #expect(call.path == "/api/oauth/token")
        #expect(call.allowErrorStatus == true)
        #expect(call.fields["client_id"] == KimiRelay.oauthClientID)
        #expect(call.fields["device_code"] == "dc")
        #expect(call.fields["grant_type"] == "urn:ietf:params:oauth:grant-type:device_code")
        #expect(call.headers["X-Msh-Device-Id"] == "device-1")
    }

    @Test("轮询成功写入凭证（含 region 指纹）")
    func pollSuccessWritesCredential() async throws {
        let http = FakeKimiAuthHTTP()
        http.responses["/api/oauth/token"] = Data(#"""
        {"access_token":"a1","refresh_token":"r1","expires_in":3600,"token_type":"Bearer"}
        """#.utf8)
        let store = InMemoryAuthCredentialStore()
        let auth = makeAuth(http: http, store: store, region: .global)

        let authz = KimiDeviceAuthorization(
            deviceCode: "dc", userCode: "u", verificationURL: URL(string: "https://auth.kimi.ai/device")!,
            interval: 5, expiresAt: now.addingTimeInterval(600)
        )
        let result = try await auth.pollDeviceToken(authz)

        #expect(result == .authorized(credential(region: "global")))
        #expect(store.credential?.refreshToken == "r1")
        #expect(store.credential?.region == "global")
        #expect(await auth.isLoggedIn == true)
        #expect(try await auth.credentialSnapshot() == store.credential)
    }

    @Test("refresh token 轮换后立刻写回持久化 store")
    func refreshRotates() async throws {
        let http = FakeKimiAuthHTTP()
        http.responses["/api/oauth/token"] = Data(#"""
        {"access_token":"a2","refresh_token":"r2","expires_in":3600,"token_type":"Bearer"}
        """#.utf8)
        let store = InMemoryAuthCredentialStore(credential(refresh: "r1", expiresAt: now))
        let auth = makeAuth(http: http, store: store)

        let token = try await auth.bearerToken(forceRefresh: true)

        #expect(token == "r2")
        #expect(store.credential?.refreshToken == "r2")
        #expect(store.credential?.accessToken == "a2")
        #expect(store.credential?.expiresAt == now.addingTimeInterval(3_600))
        #expect(http.calls.first?.fields["grant_type"] == "refresh_token")
        #expect(http.calls.first?.fields["refresh_token"] == "r1")
        #expect(http.calls.first?.fields["client_id"] == KimiRelay.oauthClientID)
    }

    @Test("未过期超过 60s 不刷新；60s 内主动刷新；未登录抛 notLoggedIn")
    func refreshWindowAndNotLoggedIn() async throws {
        let http = FakeKimiAuthHTTP()
        http.responses["/api/oauth/token"] = Data(#"{"access_token":"a2","refresh_token":"r2","expires_in":3600}"#.utf8)

        let freshStore = InMemoryAuthCredentialStore(credential(expiresAt: now.addingTimeInterval(120)))
        let freshAuth = makeAuth(http: http, store: freshStore)
        #expect(try await freshAuth.bearerToken() == "r1")
        #expect(try await freshAuth.accessToken() == "a1")
        #expect(try await freshAuth.refreshTokenValue() == "r1")
        #expect(http.calls.isEmpty)

        let nearExpiryStore = InMemoryAuthCredentialStore(credential(expiresAt: now.addingTimeInterval(30)))
        let nearExpiryAuth = makeAuth(http: http, store: nearExpiryStore)
        #expect(try await nearExpiryAuth.accessToken() == "a2")
        #expect(try await nearExpiryAuth.bearerToken() == "r2")
        #expect(http.calls.count == 1)

        let emptyAuth = makeAuth(http: FakeKimiAuthHTTP(), store: InMemoryAuthCredentialStore())
        for action in ["bearer", "access"] {
            do {
                if action == "bearer" {
                    _ = try await emptyAuth.bearerToken()
                } else {
                    _ = try await emptyAuth.accessToken()
                }
                Issue.record("无凭证不应成功")
            } catch let error as KimiAuthError {
                #expect(error == .notLoggedIn)
                #expect(error.errorDescription == "还没有登录 Kimi。")
            }
        }
    }

    @Test("refresh invalid_grant 或 HTTP 401/403 清凭证并抛 unauthorized")
    func revokedRefreshClearsAndThrowsUnauthorized() async throws {
        // invalid_grant（默认 fake postFormWithStatus 状态 200）
        let http = FakeKimiAuthHTTP()
        http.responses["/api/oauth/token"] = Data(#"{"error":"invalid_grant","error_description":"revoked"}"#.utf8)
        let store = InMemoryAuthCredentialStore(credential(refresh: "r1", expiresAt: now))
        let auth = makeAuth(http: http, store: store)

        do {
            _ = try await auth.bearerToken(forceRefresh: true)
            Issue.record("失效 refresh 不该成功")
        } catch let error as KimiAuthError {
            #expect(error == .unauthorized)
        }
        #expect(store.credential == nil)
        #expect(await auth.isLoggedIn == false)

        // 非 JSON body 但 HTTP 401 也必须识别为撤销并清凭证
        http.responses["/api/oauth/token"] = Data("Unauthorized".utf8)
        http.statuses["/api/oauth/token"] = 401
        try store.save(credential(refresh: "r-old", expiresAt: now))
        do {
            _ = try await auth.accessToken(forceRefresh: true)
            Issue.record("HTTP 401 refresh 不该成功")
        } catch let error as KimiAuthError {
            #expect(error == .unauthorized)
        }
        #expect(store.credential == nil)
    }

    @Test("handleUnauthorized 成功返回新 refresh token，失败清凭证抛 unauthorized")
    func handleUnauthorizedBehavior() async throws {
        let http = FakeKimiAuthHTTP()
        http.responses["/api/oauth/token"] = Data(#"{"access_token":"a2","refresh_token":"r2","expires_in":3600}"#.utf8)
        let store = InMemoryAuthCredentialStore(credential(refresh: "r1"))
        let auth = makeAuth(http: http, store: store)

        #expect(try await auth.handleUnauthorized() == "r2")
        #expect(store.credential?.refreshToken == "r2")
        #expect(http.calls.first?.fields["refresh_token"] == "r1")

        http.responses["/api/oauth/token"] = Data(#"{"error":"invalid_grant"}"#.utf8)
        do {
            _ = try await auth.handleUnauthorized()
            Issue.record("失效 refresh 不应成功")
        } catch let error as KimiAuthError {
            #expect(error == .unauthorized)
        }
        #expect(store.credential == nil)
    }

    @Test("并发 5 个请求只触发 1 次 refresh 网络调用，bearer 与 access 共享")
    func coalescesFiveConcurrentRefreshes() async throws {
        let http = FakeKimiAuthHTTP()
        http.delayNanos = 30_000_000
        http.responses["/api/oauth/token"] = Data(#"""
        {"access_token":"a2","refresh_token":"r2","expires_in":3600}
        """#.utf8)
        let store = InMemoryAuthCredentialStore(credential(refresh: "r1", expiresAt: now))
        let auth = makeAuth(http: http, store: store)

        async let r1 = auth.bearerToken(forceRefresh: true)
        async let r2 = auth.bearerToken(forceRefresh: true)
        async let r3 = auth.bearerToken(forceRefresh: true)
        async let a1 = auth.accessToken(forceRefresh: true)
        async let a2 = auth.accessToken(forceRefresh: true)
        let values = try await [r1, r2, r3, a1, a2]

        #expect(values == ["r2", "r2", "r2", "a2", "a2"])
        #expect(http.calls.count == 1)
        #expect(store.saveCount == 1)
        #expect(store.credential?.refreshToken == "r2")
    }

    @Test("非撤销类 refresh 失败（5xx / URLError）不清凭证；写 store 失败抛 keychain 错误")
    func refreshFailureClassification() async throws {
        let http = FakeKimiAuthHTTP()
        http.responses["/api/oauth/token"] = Data(#"{"error":"temporarily_unavailable"}"#.utf8)
        http.statuses["/api/oauth/token"] = 503
        let store = InMemoryAuthCredentialStore(credential(refresh: "r1", expiresAt: now))
        let auth = makeAuth(http: http, store: store)

        do {
            _ = try await auth.bearerToken(forceRefresh: true)
            Issue.record("503 不应成功")
        } catch is KimiAuthError {
            #expect(store.credential != nil)
            #expect(await auth.isLoggedIn == true)
        }

        http.error = URLError(.notConnectedToInternet)
        do {
            _ = try await auth.accessToken(forceRefresh: true)
            Issue.record("断网不应成功")
        } catch let error as KimiAuthError {
            guard case .network = error else {
                Issue.record("期望 .network，得到 \(error)")
                return
            }
            #expect(store.credential != nil)
        }
        http.error = nil

        http.responses["/api/oauth/token"] = Data(#"{"access_token":"a2","refresh_token":"r2","expires_in":3600}"#.utf8)
        http.statuses = [:]
        store.saveError = NSError(domain: "TestKeychain", code: -1, userInfo: [NSLocalizedDescriptionKey: "locked"])
        do {
            _ = try await auth.bearerToken(forceRefresh: true)
            Issue.record("持久化失败不应成功")
        } catch let error as KimiAuthError {
            guard case .keychain = error else {
                Issue.record("期望 .keychain，得到 \(error)")
                return
            }
        }
    }

    @Test("logout 清空凭证与 Cookie 缓存、保留 region")
    func logoutClearsCredentialAndCookies() async throws {
        let exchangeTransport = FakeExchangeTransport { _ in
            KimiHTTPResponse(statusCode: 204, headers: ["Set-Cookie": "rc_session=s1; Path=/"], body: Data())
        }
        let store = InMemoryAuthCredentialStore(credential())
        let auth = makeAuth(http: FakeKimiAuthHTTP(), store: store, region: .mainland, exchangeTransport: exchangeTransport)

        _ = try await auth.sessionCookie()
        #expect(exchangeTransport.requests.count == 1)

        try await auth.logout()
        #expect(store.credential == nil)
        #expect(await auth.isLoggedIn == false)
        #expect(await auth.currentRegion() == .mainland)

        // 重新登录后不会复用 logout 前缓存的旧 Cookie
        try store.save(credential())
        _ = try await auth.sessionCookie()
        #expect(exchangeTransport.requests.count == 2)
    }

    @Test("region 持久化到注入的 UserDefaults，切换区域清除旧区域凭证并防止跨区混用")
    func regionPersistenceAndIsolation() async throws {
        let (defaults, name) = tempDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let standardBefore = UserDefaults.standard.string(forKey: "feral.kimi.region")

        let store = InMemoryAuthCredentialStore(credential(region: "mainland"))
        let auth = KimiAuthStore(
            http: FakeKimiAuthHTTP(), credentials: store, deviceID: "device-1",
            region: .mainland, userDefaults: defaults
        )
        #expect(await auth.currentRegion() == .mainland)
        #expect(await auth.isLoggedIn == true)

        try await auth.setRegion(.global)
        #expect(await auth.currentRegion() == .global)
        #expect(defaults.string(forKey: "feral.kimi.region") == "global")
        #expect(UserDefaults.standard.string(forKey: "feral.kimi.region") == standardBefore)
        #expect(store.credential == nil)
        #expect(await auth.isLoggedIn == false)

        // 新实例从同一 UserDefaults 恢复 global
        let reloaded = KimiAuthStore(
            http: FakeKimiAuthHTTP(), credentials: InMemoryAuthCredentialStore(),
            deviceID: "device-1", region: .mainland, userDefaults: defaults
        )
        #expect(await reloaded.currentRegion() == .global)

        // 已属 global 的凭证在重复设置 global 时不被误删；credential.region 不匹配时拒绝使用
        try store.save(credential(refresh: "g1", region: "global"))
        try await auth.setRegion(.global)
        #expect(store.credential?.refreshToken == "g1")

        try store.save(credential(refresh: "m1", region: "mainland"))
        #expect(try await auth.credentialSnapshot() == nil)
        #expect(await auth.isLoggedIn == false)
        do {
            _ = try await auth.bearerToken()
            Issue.record("跨区凭证不应可用")
        } catch let error as KimiAuthError {
            #expect(error == .notLoggedIn)
        }
    }

    @Test("切换 .global 后默认 URLSessionKimiAuthHTTP 请求打到 auth.kimi.ai，mainland 打到 auth.kimi.com")
    func regionSelectsAuthOriginOverRealHTTPClient() async throws {
        let (defaults, name) = tempDefaults()
        defer { defaults.removePersistentDomain(forName: name) }

        let urls = URLCollector()
        AuthURLProtocol.handler = { request in
            urls.append(request.url?.absoluteString ?? "")
            return (200, ["Content-Type": "application/json"], Data(#"""
            {"device_code":"dc","user_code":"uc","verification_uri":"https://auth.kimi.com/device","verification_uri_complete":"https://auth.kimi.com/device?code=uc"}
            """#.utf8))
        }
        defer { AuthURLProtocol.handler = nil }
        let session = AuthURLProtocol.makeSession()
        defer { session.invalidateAndCancel() }

        let auth = KimiAuthStore(
            http: nil,
            credentials: InMemoryAuthCredentialStore(),
            deviceID: "device-1",
            region: .mainland,
            userDefaults: defaults,
            session: session
        )

        _ = try await auth.beginAuthorization()
        try await auth.setRegion(.global)
        _ = try await auth.beginAuthorization()

        #expect(urls.snapshot == [
            "https://auth.kimi.com/api/oauth/device_authorization",
            "https://auth.kimi.ai/api/oauth/device_authorization",
        ])
    }

    @Test("URLSessionKimiAuthHTTP form 编码、allowErrorStatus 与状态码处理")
    func urlSessionAuthHTTPFormBehavior() async throws {
        let recorded = URLCollector()
        AuthURLProtocol.handler = { request in
            let body = String(decoding: AuthURLProtocol.bodyData(request), as: UTF8.self)
            recorded.append("\(request.httpMethod ?? "") \(request.url?.absoluteString ?? "") \(request.value(forHTTPHeaderField: "Content-Type") ?? "") body=\(body)")
            return (400, ["Content-Type": "application/json"], Data(#"{"error":"invalid_grant"}"#.utf8))
        }
        defer { AuthURLProtocol.handler = nil }
        let session = AuthURLProtocol.makeSession()
        defer { session.invalidateAndCancel() }

        let client = URLSessionKimiAuthHTTP(
            baseURL: URL(string: "https://auth.kimi.com/")!,
            session: session
        )
        do {
            _ = try await client.postForm(
                path: "/api/oauth/token",
                fields: ["b": "hello world+", "a": "1"],
                headers: ["X-Msh-Device-Id": "d1"],
                allowErrorStatus: false
            )
            Issue.record("HTTP 400 且 allowErrorStatus=false 不应成功")
        } catch let error as KimiAuthError {
            #expect(error == .http(400))
            #expect(error.errorDescription == "Kimi 登录失败（HTTP 400）。")
        }

        let (data, status) = try await client.postFormWithStatus(
            path: "/api/oauth/token",
            fields: ["b": "hello world+", "a": "1"],
            headers: [:],
            allowErrorStatus: true
        )
        #expect(status == 400)
        #expect(!data.isEmpty)
        #expect(recorded.snapshot.first == "POST https://auth.kimi.com/api/oauth/token application/x-www-form-urlencoded body=a=1&b=hello%20world%2B")
        #expect(recorded.snapshot.last?.hasSuffix("body=a=1&b=hello%20world%2B") == true)
    }

    @Test("KimiCredential region 可选字段兼容旧钥匙串 JSON 且 Codable 往返保留")
    func credentialRegionFieldCompatibility() throws {
        let legacy = Data(#"{"refreshToken":"r","accessToken":"a","expiresAt":123.5}"#.utf8)
        let decodedLegacy = try JSONDecoder().decode(KimiCredential.self, from: legacy)
        #expect(decodedLegacy.region == nil)

        let tagged = credential(region: "global")
        let data = try JSONEncoder().encode(tagged)
        #expect(try JSONDecoder().decode(KimiCredential.self, from: data) == tagged)
    }

    @Test("/auth/exchange Cookie 解析：多 Set-Cookie 与 Expires 内逗号不误切、body 字段准确")
    func exchangeCookieParsing() async throws {
        let exchangeTransport = FakeExchangeTransport { request in
            #expect(request.url.absoluteString == "https://code-rc.kimi.com/auth/exchange")
            #expect(request.method == "POST")
            return KimiHTTPResponse(
                statusCode: 204,
                headers: ["Set-Cookie": "rc_session=abc123; Path=/; HttpOnly; Expires=Wed, 21 Oct 2030 07:28:00 GMT, csrf=tok-1; Path=/"],
                body: Data()
            )
        }
        let store = InMemoryAuthCredentialStore(credential(refresh: "rt-1", access: "at-1"))
        let auth = makeAuth(http: FakeKimiAuthHTTP(), store: store, exchangeTransport: exchangeTransport)

        let cookie = try await auth.exchangeSessionCookie()
        #expect(cookie == "rc_session=abc123; csrf=tok-1")

        let requests = exchangeTransport.requests
        let request = requests[0]
        #expect(request.valueHeader("content-type") == "application/json")
        let parsedJSON = try JSONSerialization.jsonObject(with: request.body ?? Data())
        let json = parsedJSON as? [String: Any]
        #expect(json != nil)
        let bodyJSON = json ?? [:]
        #expect(bodyJSON["access_token"] as? String == "at-1")
        #expect(bodyJSON["refresh_token"] as? String == "rt-1")
        #expect(bodyJSON["expires_in"] is NSNumber)
        #expect((bodyJSON["expires_in"] as? NSNumber)?.intValue == 3600)

        // setCookieHeaders 数组形态（URLSessionKimiHTTPTransport 多行透传）
        let multiLine = FakeExchangeTransport { _ in
            KimiHTTPResponse(
                statusCode: 204,
                headers: [:],
                body: Data(),
                setCookieHeaders: [
                    "a=1; Path=/; Expires=Wed, 21 Oct 2030 07:28:00 GMT",
                    "b=2; Path=/; HttpOnly",
                ]
            )
        }
        let auth2 = makeAuth(http: FakeKimiAuthHTTP(), store: InMemoryAuthCredentialStore(credential()), exchangeTransport: multiLine)
        #expect(try await auth2.exchangeSessionCookie() == "a=1; b=2")
    }

    @Test("exchange 默认跟随 relay 区域（.ai），支持显式 origin 覆盖为 authOrigin")
    func exchangeOriginResolution() async throws {
        let (defaults, name) = tempDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let exchangeTransport = FakeExchangeTransport { request in
            let host = request.url.host ?? "unknown"
            return KimiHTTPResponse(statusCode: 204, headers: ["Set-Cookie": "s=\(host); Path=/"], body: Data())
        }
        let store = InMemoryAuthCredentialStore(credential(region: "mainland"))
        let auth = makeAuth(
            http: FakeKimiAuthHTTP(),
            store: store,
            region: .mainland,
            userDefaults: defaults,
            exchangeTransport: exchangeTransport
        )
        try await auth.setRegion(.global)
        #expect(store.credential == nil)
        try store.save(credential(refresh: "g-r", access: "g-a", region: "global"))
        _ = try await auth.exchangeSessionCookie()
        _ = try await auth.exchangeSessionCookie(origin: "https://auth.kimi.ai")

        #expect(exchangeTransport.requests.first?.url.absoluteString == "https://code-rc.kimi.ai/auth/exchange")
        #expect(exchangeTransport.requests.last?.url.absoluteString == "https://auth.kimi.ai/auth/exchange")
    }

    @Test("Cookie 缓存按 accessToken 指纹复用；重新 exchange 与 401 均不轮换 OAuth refresh token")
    func exchangeCacheAndNoOAuthRotation() async throws {
        let counter = LockCounter()
        let exchangeTransport = FakeExchangeTransport { _ in
            let n = counter.increment()
            return KimiHTTPResponse(
                statusCode: 204,
                headers: ["Set-Cookie": "rc_session=s\(n); Path=/"],
                body: Data()
            )
        }
        let oauthHTTP = FakeKimiAuthHTTP()
        oauthHTTP.responses["/api/oauth/token"] = Data(#"{"access_token":"a2","refresh_token":"r2","expires_in":3600}"#.utf8)
        let store = InMemoryAuthCredentialStore(credential(refresh: "r1", access: "a1"))
        let auth = makeAuth(http: oauthHTTP, store: store, exchangeTransport: exchangeTransport)

        #expect(try await auth.sessionCookie() == "rc_session=s1")
        #expect(try await auth.sessionCookie() == "rc_session=s1")
        #expect(exchangeTransport.requests.count == 1)

        #expect(try await auth.sessionCookie(forceRefresh: true) == "rc_session=s2")
        #expect(exchangeTransport.requests.count == 2)

        // K7 401 流程：直接再次调用 exchangeSessionCookie() 必须拿到新 Cookie 而非缓存
        #expect(try await auth.exchangeSessionCookie() == "rc_session=s3")
        #expect(exchangeTransport.requests.count == 3)
        #expect(oauthHTTP.calls.isEmpty)
        #expect(store.credential?.refreshToken == "r1")

        // accessToken 变了，缓存自动失效
        try store.save(credential(refresh: "r1", access: "a-new"))
        #expect(try await auth.sessionCookie() == "rc_session=s4")
        #expect(oauthHTTP.calls.isEmpty)
    }

    @Test("exchange 并发合并为一次网络请求")
    func exchangeCoalescesConcurrentCalls() async throws {
        let exchangeTransport = FakeExchangeTransport { _ in
            KimiHTTPResponse(statusCode: 200, headers: ["Set-Cookie": "rc_session=one; Path=/"], body: Data())
        }
        exchangeTransport.delayNanos = 30_000_000
        let auth = makeAuth(
            http: FakeKimiAuthHTTP(),
            store: InMemoryAuthCredentialStore(credential()),
            exchangeTransport: exchangeTransport
        )

        async let c1 = auth.exchangeSessionCookie()
        async let c2 = auth.exchangeSessionCookie()
        async let c3 = auth.exchangeSessionCookie()
        let values = try await [c1, c2, c3]
        #expect(values == ["rc_session=one", "rc_session=one", "rc_session=one"])
        #expect(exchangeTransport.requests.count == 1)
    }

    @Test("exchange 401 抛 unauthorized 且不清本地凭证/不轮换 refresh；缺 Cookie 与 5xx 抛明确错误")
    func exchangeErrorCases() async throws {
        let exchangeTransport = FakeExchangeTransport { _ in
            KimiHTTPResponse(statusCode: 401, headers: [:], body: Data(#"{"error":{"message":"invalid token"}}"#.utf8))
        }
        let oauthHTTP = FakeKimiAuthHTTP()
        let store = InMemoryAuthCredentialStore(credential(refresh: "keep-r", access: "a1"))
        let auth = makeAuth(http: oauthHTTP, store: store, exchangeTransport: exchangeTransport)

        do {
            _ = try await auth.exchangeSessionCookie()
            Issue.record("401 不应成功")
        } catch let error as KimiAuthError {
            #expect(error == .unauthorized)
        }
        #expect(store.credential?.refreshToken == "keep-r")
        #expect(oauthHTTP.calls.isEmpty)

        exchangeTransport.handler = { _ in
            KimiHTTPResponse(statusCode: 204, headers: [:], body: Data())
        }
        do {
            _ = try await auth.exchangeSessionCookie()
            Issue.record("缺 Cookie 不应成功")
        } catch is KimiAuthError {}

        exchangeTransport.handler = { _ in
            KimiHTTPResponse(statusCode: 503, headers: [:], body: Data(#"{"error":{"message":"exchange disabled"}}"#.utf8))
        }
        do {
            _ = try await auth.exchangeSessionCookie()
            Issue.record("503 不应成功")
        } catch let error as KimiAuthError {
            guard case let .server(message, status) = error else {
                Issue.record("期望 .server，得到 \(error)")
                return
            }
            #expect(message.contains("exchange disabled"))
            #expect(status == 503)
        }

        exchangeTransport.handler = { _ in throw URLError(.timedOut) }
        do {
            _ = try await auth.exchangeSessionCookie()
            Issue.record("超时 unexpected success")
        } catch let error as KimiAuthError {
            guard case .network = error else {
                Issue.record("期望 .network，得到 \(error)")
                return
            }
        }
    }

    @Test("KimiAuthError 中文文案与 Equatable / Sendable")
    func authErrorDescriptions() {
        #expect(KimiAuthError.notLoggedIn.errorDescription == "还没有登录 Kimi。")
        #expect(KimiAuthError.authorizationDeclined.errorDescription == "登录被拒绝。")
        #expect(KimiAuthError.expiredToken.errorDescription == "授权已过期，请重新登录。")
        #expect(KimiAuthError.refreshFailed("bad").errorDescription == "Kimi 登录已失效：bad")
        #expect(KimiAuthError.http(500).errorDescription == "Kimi 登录失败（HTTP 500）。")
        #expect(KimiAuthError.unauthorized.errorDescription?.contains("登录") == true)
        #expect(KimiAuthError.deviceAuthorizationPending.errorDescription?.isEmpty == false)
        #expect(KimiAuthError.cancelled.errorDescription?.isEmpty == false)
        #expect(KimiAuthError.network("offline").errorDescription?.contains("offline") == true)
        #expect(KimiAuthError.server("oops", 502) == .server("oops", 502))
        #expect(KimiAuthError.keychain("locked") != .keychain("other"))
    }
}

private extension KimiHTTPRequest {
    func valueHeader(_ name: String) -> String? {
        headers.first(where: { $0.key.lowercased() == name.lowercased() })?.value
    }
}

private final class URLCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String] = []

    func append(_ value: String) {
        lock.lock()
        values.append(value)
        lock.unlock()
    }

    var snapshot: [String] {
        lock.lock()
        defer { lock.unlock() }
        return values
    }
}

private final class LockCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    func increment() -> Int {
        lock.lock()
        defer { lock.unlock() }
        value += 1
        return value
    }
}
