import Foundation
import Testing

@testable import Feral

private final class InMemoryKimiCredentialStore: KimiCredentialStore, @unchecked Sendable {
    var credential: KimiCredential?
    init(_ credential: KimiCredential? = nil) { self.credential = credential }
    func load() throws -> KimiCredential? { credential }
    func save(_ credential: KimiCredential) throws { self.credential = credential }
    func clear() throws { credential = nil }
}

private final class FakeKimiAuthHTTP: KimiAuthHTTP, @unchecked Sendable {
    private let lock = NSLock()
    private var responsesStorage: [String: Data] = [:]
    private var errorStorage: (any Error)?
    private var callsStorage: [(path: String, fields: [String: String], headers: [String: String])] = []

    var responses: [String: Data] {
        get { lock.lock(); defer { lock.unlock() }; return responsesStorage }
        set { lock.lock(); defer { lock.unlock() }; responsesStorage = newValue }
    }

    var error: (any Error)? {
        get { lock.lock(); defer { lock.unlock() }; return errorStorage }
        set { lock.lock(); defer { lock.unlock() }; errorStorage = newValue }
    }

    var calls: [(path: String, fields: [String: String], headers: [String: String])] {
        lock.lock(); defer { lock.unlock() }
        return callsStorage
    }

    func postForm(
        path: String,
        fields: [String: String],
        headers: [String: String],
        allowErrorStatus: Bool
    ) async throws -> Data {
        lock.lock()
        callsStorage.append((path, fields, headers))
        let error = errorStorage
        let response = responsesStorage[path] ?? Data()
        lock.unlock()
        if let error { throw error }
        return response
    }

    func reset() {
        lock.lock()
        callsStorage = []
        errorStorage = nil
        responsesStorage = [:]
        lock.unlock()
    }
}

@Suite("Kimi OAuth", .serialized)
struct KimiAuthTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func credential(refresh: String = "r1", expiresAt: Date? = nil) -> KimiCredential {
        KimiCredential(
            refreshToken: refresh,
            accessToken: "a1",
            expiresAt: expiresAt ?? now.addingTimeInterval(3_600),
            tokenType: "Bearer",
            region: "mainland"
        )
    }

    private func makeAuth(
        http: FakeKimiAuthHTTP,
        store: InMemoryKimiCredentialStore
    ) -> KimiAuthStore {
        KimiAuthStore(
            http: http,
            credentials: store,
            deviceID: "device-1",
            now: { [now] in now },
            userDefaults: UserDefaults(suiteName: "KimiAuthTests.\(UUID().uuidString)")!
        )
    }

    @Test("设备授权解析并带设备头")
    func beginAuthorization() async throws {
        let http = FakeKimiAuthHTTP()
        http.responses["/api/oauth/device_authorization"] = Data(#"""
        {"device_code":"dc","user_code":"uc","verification_uri":"https://auth.kimi.com/device","verification_uri_complete":"https://auth.kimi.com/device?code=uc","expires_in":1800,"interval":5}
        """#.utf8)
        let auth = makeAuth(http: http, store: InMemoryKimiCredentialStore())

        let authorization = try await auth.beginAuthorization()

        #expect(authorization.deviceCode == "dc")
        #expect(authorization.interval == 5)
        #expect(authorization.verificationURL.absoluteString.contains("code=uc"))
        #expect(http.calls.first?.fields["client_id"] == KimiRelay.oauthClientID)
        #expect(http.calls.first?.headers["X-Msh-Device-Id"] == "device-1")
    }

    @Test("轮询状态映射")
    func pollStates() async throws {
        let http = FakeKimiAuthHTTP()
        let auth = makeAuth(http: http, store: InMemoryKimiCredentialStore())

        for (payload, expected) in [
            (#"{"error":"authorization_pending"}"#, KimiPollResult.pending),
            (#"{"error":"slow_down"}"#, .slowDown),
            (#"{"error":"access_denied"}"#, .denied),
            (#"{"error":"expired_token"}"#, .expired),
        ] {
            http.responses["/api/oauth/token"] = Data(payload.utf8)
            #expect(try await auth.pollOnce(deviceCode: "dc") == expected)
        }
    }

    @Test("轮询成功写入凭证")
    func pollSuccess() async throws {
        let http = FakeKimiAuthHTTP()
        http.responses["/api/oauth/token"] = Data(#"""
        {"access_token":"a1","refresh_token":"r1","expires_in":3600,"token_type":"Bearer"}
        """#.utf8)
        let store = InMemoryKimiCredentialStore()
        let auth = makeAuth(http: http, store: store)

        let result = try await auth.pollOnce(deviceCode: "dc")

        #expect(result == .authorized(credential(expiresAt: now.addingTimeInterval(3_600))))
        #expect(store.credential?.refreshToken == "r1")
    }

    @Test("refresh token 轮换后立刻写回")
    func refreshRotates() async throws {
        let http = FakeKimiAuthHTTP()
        http.responses["/api/oauth/token"] = Data(#"""
        {"access_token":"a2","refresh_token":"r2","expires_in":3600,"token_type":"Bearer"}
        """#.utf8)
        let store = InMemoryKimiCredentialStore(credential(refresh: "r1", expiresAt: now))
        let auth = makeAuth(http: http, store: store)

        let token = try await auth.bearerToken(forceRefresh: true)

        #expect(token == "r2")
        #expect(store.credential?.refreshToken == "r2")
        #expect(http.calls.first?.fields["grant_type"] == "refresh_token")
        #expect(http.calls.first?.fields["refresh_token"] == "r1")
    }

    @Test("未过期的 access token 不触发刷新")
    func validTokenSkipsRefresh() async throws {
        let http = FakeKimiAuthHTTP()
        let store = InMemoryKimiCredentialStore(credential(refresh: "r1"))
        let auth = makeAuth(http: http, store: store)

        #expect(try await auth.bearerToken() == "r1")
        #expect(http.calls.isEmpty)
    }

    @Test("登出清空凭证")
    func logout() async throws {
        let store = InMemoryKimiCredentialStore(credential())
        let auth = makeAuth(http: FakeKimiAuthHTTP(), store: store)

        try await auth.logout()

        #expect(store.credential == nil)
        #expect(await auth.isLoggedIn == false)
    }

    @Test("refresh token 失效时清掉登录态")
    func expiredRefreshClearsCredential() async throws {
        let http = FakeKimiAuthHTTP()
        http.responses["/api/oauth/token"] = Data(#"{"error":"invalid_grant"}"#.utf8)
        let store = InMemoryKimiCredentialStore(credential(refresh: "r1", expiresAt: now))
        let auth = makeAuth(http: http, store: store)

        do {
            _ = try await auth.bearerToken(forceRefresh: true)
            Issue.record("失效 refresh 不该成功")
        } catch {}
        #expect(store.credential == nil)
        #expect(await auth.isLoggedIn == false)
    }

    @Test("并发 401 只刷新一次")
    func coalescesRefresh() async throws {
        let http = FakeKimiAuthHTTP()
        http.responses["/api/oauth/token"] = Data(#"""
        {"access_token":"a2","refresh_token":"r2","expires_in":3600,"token_type":"Bearer"}
        """#.utf8)
        let store = InMemoryKimiCredentialStore(credential(refresh: "r1", expiresAt: now))
        let auth = makeAuth(http: http, store: store)

        async let first = auth.bearerToken(forceRefresh: true)
        async let second = auth.bearerToken(forceRefresh: true)
        let values = try await (first, second)

        #expect(values.0 == "r2")
        #expect(values.1 == "r2")
        #expect(http.calls.count == 1)
    }

    @Test("Keychain 凭证往返")
    func keychainRoundTrip() throws {
        let service = "com.fi2zz.feral.kimi-code.test.\(UUID().uuidString)"
        let store = KeychainKimiCredentialStore(service: service)
        defer { try? store.clear() }

        let value = credential()
        try store.save(value)
        #expect(try store.load() == value)
        try store.clear()
        #expect(try store.load() == nil)
    }

    @Test("有效 access token 不触发刷新")
    func accessTokenSkipsRefresh() async throws {
        let http = FakeKimiAuthHTTP()
        let store = InMemoryKimiCredentialStore(credential())
        let auth = makeAuth(http: http, store: store)

        #expect(try await auth.accessToken() == "a1")
        #expect(http.calls.isEmpty)
    }

    @Test("强制刷新返回新 access token 并写回")
    func accessTokenRefreshRotates() async throws {
        let http = FakeKimiAuthHTTP()
        http.responses["/api/oauth/token"] = Data(#"""
        {"access_token":"a2","refresh_token":"r2","expires_in":3600,"token_type":"Bearer"}
        """#.utf8)
        let store = InMemoryKimiCredentialStore(credential(refresh: "r1", expiresAt: now))
        let auth = makeAuth(http: http, store: store)

        #expect(try await auth.accessToken(forceRefresh: true) == "a2")
        #expect(store.credential?.accessToken == "a2")
        #expect(store.credential?.refreshToken == "r2")
    }

    @Test("bearerToken 和 accessToken 共享一次刷新")
    func accessAndRelayShareRefresh() async throws {
        let http = FakeKimiAuthHTTP()
        http.responses["/api/oauth/token"] = Data(#"""
        {"access_token":"a2","refresh_token":"r2","expires_in":3600}
        """#.utf8)
        let store = InMemoryKimiCredentialStore(credential(refresh: "r1", expiresAt: now))
        let auth = makeAuth(http: http, store: store)

        async let relay = auth.bearerToken(forceRefresh: true)
        async let usage = auth.accessToken(forceRefresh: true)
        let values = try await (relay, usage)

        #expect(values.0 == "r2")
        #expect(values.1 == "a2")
        #expect(http.calls.count == 1)
    }
}
