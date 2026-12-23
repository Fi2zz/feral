import Foundation
import Testing
import KimiKit

// MARK: - K7 shared test support (lock-protected, no Keychain / real network / standard defaults)

final class K7TestTransport: KimiHTTPTransport, @unchecked Sendable {
    typealias Handler = @Sendable (KimiHTTPRequest) async throws -> KimiHTTPResponse

    private let lock = NSLock()
    private var recorded: [KimiHTTPRequest] = []
    private var handler: Handler

    init(handler: @escaping Handler = { _ in K7TestJSON.response([:]) }) {
        self.handler = handler
    }

    func setHandler(_ newHandler: @escaping Handler) {
        lock.lock()
        handler = newHandler
        lock.unlock()
    }

    var requests: [KimiHTTPRequest] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }

    func perform(_ request: KimiHTTPRequest) async throws -> KimiHTTPResponse {
        let current: Handler = lock.withLock {
            recorded.append(request)
            return handler
        }
        return try await current(request)
    }
}

final class K7MemoryCredentialStore: KimiCredentialStore, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: KimiCredential?
    private var saves = 0
    private var clears = 0

    init(_ initial: KimiCredential? = nil) {
        stored = initial
    }

    var credential: KimiCredential? {
        lock.withLock { stored }
    }

    var saveCount: Int {
        lock.withLock { saves }
    }

    var clearCount: Int {
        lock.withLock { clears }
    }

    func load() throws -> KimiCredential? {
        lock.withLock { stored }
    }

    func save(_ credential: KimiCredential) throws {
        lock.withLock {
            stored = credential
            saves += 1
        }
    }

    func clear() throws {
        lock.withLock {
            stored = nil
            clears += 1
        }
    }
}

final class K7FakeAuthHTTP: KimiAuthHTTP, @unchecked Sendable {
    private let lock = NSLock()
    private var recordedFields: [[String: String]] = []
    private var responseData: Data
    private var statusCode: Int

    init(responseData: Data = Data(), statusCode: Int = 200) {
        self.responseData = responseData
        self.statusCode = statusCode
    }

    var calls: [[String: String]] {
        lock.withLock { recordedFields }
    }

    func setResponse(data: Data, status: Int = 200) {
        lock.withLock {
            responseData = data
            statusCode = status
        }
    }

    func postForm(
        path: String,
        fields: [String: String],
        headers: [String: String],
        allowErrorStatus: Bool
    ) async throws -> Data {
        try await postFormWithStatus(
            path: path,
            fields: fields,
            headers: headers,
            allowErrorStatus: allowErrorStatus
        ).0
    }

    func postFormWithStatus(
        path: String,
        fields: [String: String],
        headers: [String: String],
        allowErrorStatus: Bool
    ) async throws -> (Data, Int) {
        let pair: (Data, Int) = lock.withLock {
            recordedFields.append(fields)
            return (responseData, statusCode)
        }
        return pair
    }
}

final class K7Box<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T

    init(_ initial: T) {
        value = initial
    }

    var get: T {
        lock.withLock { value }
    }

    func set(_ newValue: T) {
        lock.withLock { value = newValue }
    }

    func update(_ body: (inout T) -> Void) {
        lock.withLock { body(&value) }
    }
}

enum K7TestJSON {
    static func data(_ object: Any) -> Data {
        try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    static func response(
        _ object: Any,
        status: Int = 200,
        headers: [String: String] = [:]
    ) -> KimiHTTPResponse {
        KimiHTTPResponse(
            statusCode: status,
            headers: headers.merging(["Content-Type": "application/json"]) { a, _ in a },
            body: data(object)
        )
    }

    static func ok(_ dataValue: Any, status: Int = 200) -> KimiHTTPResponse {
        response(["code": 0, "msg": "ok", "data": dataValue, "request_id": "k7"], status: status)
    }

    static func text(_ string: String, status: Int = 200) -> KimiHTTPResponse {
        KimiHTTPResponse(
            statusCode: status,
            headers: ["Content-Type": "application/json"],
            body: Data(string.utf8)
        )
    }
}

func k7Header(_ request: KimiHTTPRequest, _ name: String) -> String? {
    for (key, value) in request.headers where key.lowercased() == name.lowercased() {
        return value
    }
    return nil
}

func k7Query(_ request: KimiHTTPRequest, _ name: String) -> String? {
    URLComponents(url: request.url, resolvingAgainstBaseURL: false)?
        .queryItems?
        .first(where: { $0.name == name })?
        .value
}

func k7BodyDict(_ request: KimiHTTPRequest) -> [String: Any]? {
    guard let body = request.body else { return nil }
    return (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
}

func k7CaptureError(_ operation: () async throws -> Any?) async -> (any Error)? {
    do {
        _ = try await operation()
        return nil
    } catch {
        return error
    }
}

func k7FreshCredential(
    refreshToken: String = "rt-initial",
    accessToken: String = "at-initial",
    region: String? = nil
) -> KimiCredential {
    KimiCredential(
        refreshToken: refreshToken,
        accessToken: accessToken,
        expiresAt: Date().addingTimeInterval(3600),
        tokenType: "Bearer",
        region: region
    )
}

/// 绝不触发 `KimiAuthStore.shared`（其默认 `KimiDeviceIdentity.current` 会写 `.standard`）：
/// 注入独立临时 suite 的 UserDefaults、显式 deviceID 与内存 credentials，init 只读不写后立即清域。
func k7IsolatedAuth(region: KimiRegion = .mainland) -> KimiAuthStore {
    let suite = "K7IsolatedAuth.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    let auth = KimiAuthStore(
        http: K7FakeAuthHTTP(),
        credentials: K7MemoryCredentialStore(),
        deviceID: "k7-phone-\(UUID().uuidString)",
        region: region,
        userDefaults: defaults,
        exchangeTransport: K7TestTransport()
    )
    defaults.removePersistentDomain(forName: suite)
    return auth
}

private func k7TempDefaults() -> (defaults: UserDefaults, suite: String, cleanup: () -> Void) {
    let suite = "K7Tests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    return (defaults, suite, { defaults.removePersistentDomain(forName: suite) })
}

private func k7Meta(version: String = "2.11.0") -> KimiMeta {
    KimiMeta(
        product: "kimi-code-cli",
        serverVersion: version,
        kimiAgentProtocolVersion: "1.0.0",
        capabilities: nil,
        experimentalFlags: [:]
    )
}

private let k7ProtectedMessage = "不能对当前正在连接的电脑执行此操作，否则会立即断开远程控制连接"

@Suite("K7 KimiDeviceService 与设备模型")
struct DeviceServiceTests {
    @Test("KimiDevice 默认别名、在线状态、lastRemoteAccessAt 与 camelCase 容错 Codable")
    func deviceModelFieldsAndCodable() throws {
        let json = #"""
        {"devices":[
          {"device_id":"dev-123456789","status":"online","clientVersion":"2.11.0","localBaseURL":"http://127.0.0.1:1234","last_remote_access_at":"2026-12-24T01:02:03Z"},
          {"id":"abcdef123456"},
          {"device_id":"","alias":"   ","status":null}
        ],"maxDevices":4}
        """#
        let list = try JSONDecoder().decode(KimiDeviceList.self, from: Data(json.utf8))
        #expect(list.maxDevices == 4)
        #expect(list.devices.count == 3)
        #expect(list.devices[0].alias == "456789")
        #expect(list.devices[0].isOnline)
        #expect(list.devices[0].clientVersion == "2.11.0")
        #expect(list.devices[0].localBaseURL == "http://127.0.0.1:1234")
        #expect(list.devices[0].lastRemoteAccessAt != nil)
        #expect(list.devices[1].deviceID == "abcdef123456")
        #expect(list.devices[1].alias == "123456")
        #expect(list.devices[1].status == "offline")
        #expect(!list.devices[1].isOnline)
        #expect(list.devices[2].alias == "Kimi 电脑")

        let encoded = try JSONEncoder().encode(list)
        let roundTrip = try JSONDecoder().decode(KimiDeviceList.self, from: encoded)
        #expect(roundTrip == list)
    }

    @Test("Cookie exchange 成功：裸 JSON、Cookie 请求头、无 Authorization、URL 正确且不轮换 OAuth")
    func cookiePathBareJSON() async throws {
        let defaultsInfo = k7TempDefaults()
        defer { defaultsInfo.cleanup() }
        let credentials = K7MemoryCredentialStore(k7FreshCredential())
        let authHTTP = K7FakeAuthHTTP()
        let exchangeTransport = K7TestTransport { req in
            #expect(req.method == "POST")
            #expect(req.url.absoluteString == "https://code-rc.kimi.com/auth/exchange")
            return KimiHTTPResponse(
                statusCode: 204,
                headers: [:],
                body: Data(),
                setCookieHeaders: ["rc_session=sess-1; Path=/; HttpOnly", "other=xyz; Path=/"]
            )
        }
        let auth = KimiAuthStore(
            http: authHTTP,
            credentials: credentials,
            deviceID: "phone-k7",
            userDefaults: defaultsInfo.defaults,
            exchangeTransport: exchangeTransport
        )
        let http = K7TestTransport { req in
            #expect(req.method == "GET")
            #expect(req.url.absoluteString == "https://code-rc.kimi.com/v1/remote/devices")
            #expect(k7Header(req, "Cookie") == "rc_session=sess-1; other=xyz")
            #expect(k7Header(req, "Accept") == "application/json")
            #expect(k7Header(req, "Authorization") == nil)
            return K7TestJSON.text(#"""
            {"devices":[{"device_id":"dev-1","alias":"MacBook","status":"online","platform":"darwin","client_version":"2.10.0","local_base_url":"http://127.0.0.1:58627"},{"device_id":"dev-2","status":"offline"}],"max_devices":3}
            """#)
        }
        let service = KimiDeviceService(auth: auth, httpTransport: http)

        let list = try await service.devices()

        #expect(list.maxDevices == 3)
        #expect(list.devices.map(\.id) == ["dev-1", "dev-2"])
        #expect(list.devices[0].isOnline)
        #expect(list.devices[0].alias == "MacBook")
        #expect(list.devices[1].alias == "dev-2")
        #expect(!list.devices[1].isOnline)
        #expect(http.requests.count == 1)
        #expect(exchangeTransport.requests.count == 1)
        #expect(authHTTP.calls.isEmpty)
        #expect(credentials.saveCount == 0)
    }

    @Test("Cookie 路径兼容 code=0 envelope.data 与 cloudBaseURLOverride")
    func cookiePathEnvelopeOverride() async throws {
        let base = URL(string: "http://127.0.0.1:18888")!
        let http = K7TestTransport { req in
            #expect(req.url.absoluteString == "http://127.0.0.1:18888/v1/remote/devices")
            #expect(k7Header(req, "Cookie") == "rc_session=override")
            return K7TestJSON.ok([
                "devices": [["device_id": "d-env", "alias": "Studio", "status": "online"]],
                "max_devices": 5,
            ])
        }
        let service = KimiDeviceService(
            auth: k7IsolatedAuth(),
            httpTransport: http,
            cloudBaseURLOverride: base,
            exchangeCookieProvider: { "rc_session=override" }
        )

        let list = try await service.devices()

        #expect(list.maxDevices == 5)
        #expect(list.devices.first?.deviceID == "d-env")
        #expect(list.devices.first?.alias == "Studio")
    }

    @Test("Cookie GET 401 只重新 exchange Cookie 一次重试，不触发 OAuth refresh token 轮换")
    func cookie401ReexchangeOnceNoOAuthRotation() async throws {
        let defaultsInfo = k7TempDefaults()
        defer { defaultsInfo.cleanup() }
        let credentials = K7MemoryCredentialStore(k7FreshCredential())
        let authHTTP = K7FakeAuthHTTP(responseData: K7TestJSON.data([
            "access_token": "should-not-be-issued",
            "refresh_token": "rotated-rt",
        ]))
        let exchangeBox = K7Box(0)
        let exchangeTransport = K7TestTransport { req in
            let attempt = exchangeBox.get + 1
            exchangeBox.set(attempt)
            return KimiHTTPResponse(
                statusCode: 204,
                headers: [:],
                body: Data(),
                setCookieHeaders: ["rc_session=cookie-\(attempt); Path=/; HttpOnly"]
            )
        }
        let auth = KimiAuthStore(
            http: authHTTP,
            credentials: credentials,
            deviceID: "phone-k7",
            userDefaults: defaultsInfo.defaults,
            exchangeTransport: exchangeTransport
        )
        let http = K7TestTransport { req in
            let cookie = k7Header(req, "Cookie") ?? ""
            if cookie.contains("cookie-1") {
                return K7TestJSON.text(#"{"message":"cookie expired"}"#, status: 401)
            }
            #expect(cookie == "rc_session=cookie-2")
            return K7TestJSON.text(#"{"devices":[{"device_id":"after-refresh","status":"online"}]}"#)
        }
        let service = KimiDeviceService(auth: auth, httpTransport: http)

        let list = try await service.devices()

        #expect(list.devices.map(\.deviceID) == ["after-refresh"])
        #expect(exchangeBox.get == 2)
        #expect(http.requests.count == 2)
        #expect(authHTTP.calls.isEmpty)
        #expect(credentials.saveCount == 0)
        #expect(credentials.credential?.refreshToken == "rt-initial")
    }

    @Test("Cookie GET 连续两次 401 抛 authExpired，exchange 最多两次")
    func cookieDouble401ThrowsAuthExpired() async {
        let exchangeBox = K7Box(0)
        let http = K7TestTransport { _ in K7TestJSON.text("unauthorized", status: 401) }
        let service = KimiDeviceService(
            auth: k7IsolatedAuth(),
            httpTransport: http,
            exchangeCookieProvider: {
                exchangeBox.update { $0 += 1 }
                return "rc_session=expired-\(exchangeBox.get)"
            },
            bearerTokenProvider: { _ in
                Issue.record("Cookie 路径二次 401 不应触发 Bearer forceRefresh 回退")
                return "unexpected"
            }
        )

        let error = await k7CaptureError { try await service.devices() }
        let kimiError = error as? KimiError
        #expect(kimiError?.kind == .authExpired)
        #expect(kimiError?.httpStatus == 401)
        #expect(kimiError?.message.contains("请重新登录") == true)
        #expect(exchangeBox.get == 2)
        #expect(http.requests.count == 2)
    }

    @Test("exchange 自身 401 只重 exchange 一次 Cookie，绝不调 bearer(forceRefresh:) 或 OAuth")
    func exchangeItself401DoesNotRotateOAuth() async {
        let exchangeBox = K7Box(0)
        let bearerBox = K7Box(0)
        let http = K7TestTransport()
        let service = KimiDeviceService(
            auth: k7IsolatedAuth(),
            httpTransport: http,
            exchangeCookieProvider: {
                exchangeBox.update { $0 += 1 }
                throw KimiAuthError.unauthorized
            },
            bearerTokenProvider: { force in
                if force { bearerBox.update { $0 += 1 } }
                throw KimiAuthError.unauthorized
            }
        )

        let error = await k7CaptureError { try await service.devices() }

        #expect((error as? KimiError)?.kind == .authExpired)
        #expect(exchangeBox.get == 2)
        #expect(bearerBox.get == 0)
        #expect(http.requests.isEmpty)
    }

    @Test("exchange 404/405 非 401 失败回退 Bearer refresh token GET，兼容 envelope")
    func exchangeNon401FallsBackToBearer() async throws {
        for exchangeError in [KimiAuthError.server("Not Found", 404), .http(405)] {
            let flags = K7Box<[Bool]>([])
            let http = K7TestTransport { req in
                #expect(req.method == "GET")
                #expect(req.url.path == "/v1/remote/devices")
                #expect(k7Header(req, "Authorization") == "Bearer refresh-token-1")
                #expect(k7Header(req, "Cookie") == nil)
                return K7TestJSON.ok([
                    "devices": [["device_id": "bearer-dev", "status": "online"]],
                    "max_devices": 8,
                ])
            }
            let service = KimiDeviceService(
                auth: k7IsolatedAuth(),
                httpTransport: http,
                exchangeCookieProvider: { throw exchangeError },
                bearerTokenProvider: { force in
                    flags.update { $0.append(force) }
                    return "refresh-token-1"
                }
            )

            let list = try await service.devices()

            #expect(list.maxDevices == 8)
            #expect(list.devices.first?.deviceID == "bearer-dev")
            #expect(flags.get == [false])
            #expect(http.requests.count == 1)
        }
    }

    @Test("Bearer 回退首次 401 时 bearerToken(forceRefresh: true) 刷新一次并重试成功")
    func bearerFallback401RefreshOnce() async throws {
        let flags = K7Box<[Bool]>([])
        let counter = K7Box(0)
        let transport = K7TestTransport { req in
            counter.update { $0 += 1 }
            if counter.get == 1 {
                #expect(k7Header(req, "Authorization") == "Bearer rt-old")
                return K7TestJSON.text("expired", status: 401)
            }
            #expect(k7Header(req, "Authorization") == "Bearer rt-new")
            return K7TestJSON.text(#"{"devices":[{"device_id":"ok-after-bearer-refresh"}]}"#)
        }
        let service = KimiDeviceService(
            auth: k7IsolatedAuth(),
            httpTransport: transport,
            exchangeCookieProvider: { throw KimiAuthError.network("offline exchange") },
            bearerTokenProvider: { force in
                flags.update { $0.append(force) }
                return force ? "rt-new" : "rt-old"
            }
        )

        let list = try await service.devices()

        #expect(list.devices.first?.deviceID == "ok-after-bearer-refresh")
        #expect(flags.get == [false, true])
        #expect(transport.requests.count == 2)
    }

    @Test("真实 KimiAuthStore：exchange 非 401 不可用回退 Bearer，401 后 OAuth 刷新写回新 refresh token")
    func realAuthBearerFallbackRefreshesOAuth() async throws {
        let defaultsInfo = k7TempDefaults()
        defer { defaultsInfo.cleanup() }
        let credentials = K7MemoryCredentialStore(k7FreshCredential(refreshToken: "rt-v1", accessToken: "at-v1"))
        let authHTTP = K7FakeAuthHTTP(responseData: K7TestJSON.data([
            "access_token": "at-v2",
            "refresh_token": "rt-v2",
            "expires_in": 3600,
            "token_type": "Bearer",
        ]))
        let exchangeTransport = K7TestTransport { _ in
            K7TestJSON.text(#"{"message":"exchange disabled"}"#, status: 405)
        }
        let auth = KimiAuthStore(
            http: authHTTP,
            credentials: credentials,
            deviceID: "phone-k7",
            userDefaults: defaultsInfo.defaults,
            exchangeTransport: exchangeTransport
        )
        let counter = K7Box(0)
        let deviceHTTP = K7TestTransport { req in
            counter.update { $0 += 1 }
            if counter.get == 1 {
                #expect(k7Header(req, "Authorization") == "Bearer rt-v1")
                return K7TestJSON.text("expired", status: 401)
            }
            #expect(k7Header(req, "Authorization") == "Bearer rt-v2")
            return K7TestJSON.text(#"{"devices":[{"device_id":"rotated-dev"}]}"#)
        }
        let service = KimiDeviceService(auth: auth, httpTransport: deviceHTTP)

        let list = try await service.devices()

        #expect(list.devices.first?.deviceID == "rotated-dev")
        #expect(authHTTP.calls.count == 1)
        #expect(authHTTP.calls.first?["refresh_token"] == "rt-v1")
        #expect(authHTTP.calls.first?["grant_type"] == "refresh_token")
        #expect(credentials.credential?.refreshToken == "rt-v2")
        #expect(exchangeTransport.requests.count == 1)
    }

    @Test("global 区域 Cookie exchange 与设备列表都走 code-rc.kimi.ai")
    func globalRegionUsesAIHosts() async throws {
        let defaultsInfo = k7TempDefaults()
        defer { defaultsInfo.cleanup() }
        let credentials = K7MemoryCredentialStore(k7FreshCredential(region: "global"))
        let exchangeTransport = K7TestTransport { req in
            #expect(req.url.host == "code-rc.kimi.ai")
            #expect(req.url.path == "/auth/exchange")
            return KimiHTTPResponse(
                statusCode: 204,
                headers: [:],
                body: Data(),
                setCookieHeaders: ["rc_session=global-cookie; Path=/"]
            )
        }
        let auth = KimiAuthStore(
            credentials: credentials,
            deviceID: "phone-k7",
            region: .global,
            userDefaults: defaultsInfo.defaults,
            exchangeTransport: exchangeTransport
        )
        let http = K7TestTransport { req in
            #expect(req.url.absoluteString == "https://code-rc.kimi.ai/v1/remote/devices")
            #expect(k7Header(req, "Cookie") == "rc_session=global-cookie")
            return K7TestJSON.text(#"{"devices":[]}"#)
        }

        _ = try await KimiDeviceService(auth: auth, httpTransport: http).devices()
        #expect(http.requests.count == 1)
        #expect(exchangeTransport.requests.count == 1)
    }

    @Test("云端非 401 HTTP 错误透传服务端 message；网络错误与坏 JSON 映射为明确 KimiError")
    func cloudErrorsMapping() async {
        let serverErrorHTTP = K7TestTransport { _ in
            K7TestJSON.text(#"{"message":"remote control is disabled on server"}"#, status: 503)
        }
        let serverError = await k7CaptureError {
            try await KimiDeviceService(
                auth: k7IsolatedAuth(),
                httpTransport: serverErrorHTTP,
                exchangeCookieProvider: { "rc_session=x" }
            ).devices()
        }
        #expect((serverError as? KimiError)?.httpStatus == 503)
        #expect(serverError?.localizedDescription.contains("remote control is disabled on server") == true)

        let offlineHTTP = K7TestTransport { _ -> KimiHTTPResponse in
            throw URLError(.notConnectedToInternet)
        }
        let offlineError = await k7CaptureError {
            try await KimiDeviceService(
                auth: k7IsolatedAuth(),
                httpTransport: offlineHTTP,
                exchangeCookieProvider: { "rc_session=x" }
            ).devices()
        }
        #expect(offlineError != nil)
        #expect((offlineError?.localizedDescription.isEmpty ?? true) == false)

        let badJSONHTTP = K7TestTransport { _ in K7TestJSON.text("not json") }
        let badJSONError = await k7CaptureError {
            try await KimiDeviceService(
                auth: k7IsolatedAuth(),
                httpTransport: badJSONHTTP,
                exchangeCookieProvider: { "rc_session=x" }
            ).devices()
        }
        #expect((badJSONError as? KimiError)?.kind == .invalidResponse)
    }

    @Test("KAP listManagedDevices 走 K4 remote-control/devices 并映射默认别名与状态")
    func listManagedDevicesViaKAP() async throws {
        let transport = K7TestTransport { req in
            #expect(req.method == "GET")
            #expect(req.url.path == "/api/v1/remote-control/devices")
            return K7TestJSON.ok([
                "devices": [
                    ["device_id": "kap-1", "alias": "工作机", "status": "online", "client_version": "2.11.0"],
                    ["id": "kap-2", "status": ""],
                ],
                "max_devices": 3,
            ])
        }
        let rest = KimiRESTClient(
            http: KimiHTTPClient(endpoint: Self.directEndpoint, transport: transport),
            initialMeta: k7Meta()
        )
        let list = try await KimiDeviceService(auth: k7IsolatedAuth()).listManagedDevices(using: rest)
        #expect(list.maxDevices == 3)
        #expect(list.devices.count == 2)
        #expect(list.devices[0].alias == "工作机")
        #expect(list.devices[0].isOnline)
        #expect(list.devices[1].deviceID == "kap-2")
        #expect(list.devices[1].status == "offline")
        #expect(list.devices[1].alias == "kap-2")
    }

    @Test("rename 长度 trim 后 <1 或 >50 抛中文错误且不发 HTTP；50 字合法并发送 trim 后 alias")
    func renameValidationAndRequest() async throws {
        let transport = K7TestTransport { _ in K7TestJSON.ok(["ok": true]) }
        let rest = KimiRESTClient(http: KimiHTTPClient(endpoint: Self.directEndpoint, transport: transport))
        let service = KimiDeviceService(auth: k7IsolatedAuth())

        for bad in ["", "   \n  ", String(repeating: "电", count: 51)] {
            let error = await k7CaptureError {
                try await service.renameDevice(id: "dev-1", alias: bad, using: rest)
            }
            #expect(error is KimiError)
            #expect(error?.localizedDescription.contains("1–50") == true)
        }
        #expect(transport.requests.isEmpty)

        let fifty = String(repeating: "名", count: 50)
        try await service.renameDevice(id: "dev-1", alias: "  \(fifty) \n", using: rest)
        let req = try #require(transport.requests.first)
        let encodedPath = URLComponents(url: req.url, resolvingAgainstBaseURL: false)?.percentEncodedPath
        #expect(req.method == "PATCH")
        #expect(encodedPath == "/api/v1/remote-control/devices/dev-1")
        #expect(k7BodyDict(req)?["alias"] as? String == fifty)
    }

    @Test("deactivateDevice 当前设备未 force 直接拒绝零请求；force 或其它设备正常 POST {ok:true}")
    func deactivateSafety() async throws {
        let transport = K7TestTransport { _ in K7TestJSON.ok(["ok": true]) }
        let rest = KimiRESTClient(http: KimiHTTPClient(endpoint: Self.directEndpoint, transport: transport))
        let service = KimiDeviceService(auth: k7IsolatedAuth())

        let blocked = await k7CaptureError {
            try await service.deactivateDevice(id: "self", using: rest, currentDeviceID: "self")
        }
        #expect(blocked?.localizedDescription == k7ProtectedMessage)
        #expect(transport.requests.isEmpty)

        let blockedOtherOrder = await k7CaptureError {
            try await service.deactivateDevice(id: "self", currentDeviceID: "self", using: rest)
        }
        #expect(blockedOtherOrder?.localizedDescription == k7ProtectedMessage)
        #expect(transport.requests.isEmpty)

        try await service.deactivateDevice(id: "other", using: rest, currentDeviceID: "self")
        #expect(transport.requests.count == 1)
        #expect(transport.requests.first?.method == "POST")
        #expect(transport.requests.first?.url.path == "/api/v1/remote-control/devices/other/deactivate")

        try await service.deactivateDevice(id: "self", using: rest, currentDeviceID: "self", force: true)
        #expect(transport.requests.count == 2)
        #expect(transport.requests.last?.url.path == "/api/v1/remote-control/devices/self/deactivate")
    }

    @Test("deleteDevice 当前设备未 force 直接拒绝零请求；其它 id 与显式 force 发 DELETE")
    func deleteSafety() async throws {
        let transport = K7TestTransport { _ in K7TestJSON.ok(["ok": true]) }
        let rest = KimiRESTClient(http: KimiHTTPClient(endpoint: Self.directEndpoint, transport: transport))
        let service = KimiDeviceService(auth: k7IsolatedAuth())

        let blocked = await k7CaptureError {
            try await service.deleteDevice(id: "self", using: rest, currentDeviceID: "self")
        }
        #expect(blocked is KimiError)
        #expect(blocked?.localizedDescription == k7ProtectedMessage)
        #expect(transport.requests.isEmpty)

        try await service.deleteDevice(id: "other", currentDeviceID: "self", using: rest)
        #expect(transport.requests.count == 1)
        #expect(transport.requests.last?.method == "DELETE")
        #expect(transport.requests.last?.url.path == "/api/v1/remote-control/devices/other")

        try await service.deleteDevice(id: "self", currentDeviceID: "self", force: true, using: rest)
        #expect(transport.requests.count == 2)
        #expect(transport.requests.last?.url.path == "/api/v1/remote-control/devices/self")
    }

    @Test("安全红线：id 或 currentDeviceID 带首尾空白时仍识别为同一台当前设备并拒绝发请求")
    func safetyTrimsBeforeComparison() async throws {
        let transport = K7TestTransport { _ in K7TestJSON.ok(["ok": true]) }
        let rest = KimiRESTClient(http: KimiHTTPClient(endpoint: Self.directEndpoint, transport: transport))
        let service = KimiDeviceService(auth: k7IsolatedAuth())

        let e1 = await k7CaptureError {
            try await service.deleteDevice(id: "  self  ", using: rest, currentDeviceID: "self")
        }
        let e2 = await k7CaptureError {
            try await service.deactivateDevice(id: "self", currentDeviceID: " self \n", using: rest)
        }

        #expect(e1?.localizedDescription == k7ProtectedMessage)
        #expect(e2?.localizedDescription == k7ProtectedMessage)
        #expect(transport.requests.isEmpty)
    }

    @Test("KAP 管理方法接受 KimiHTTPClient 重载且 URL 无 ::、无双重 /api/v1")
    func kapHTTPLabelOverloads() async throws {
        let transport = K7TestTransport { _ in K7TestJSON.ok(["ok": true]) }
        let httpClient = KimiHTTPClient(endpoint: Self.directEndpoint, transport: transport)
        let service = KimiDeviceService(auth: k7IsolatedAuth())

        try await service.renameDevice(id: "d2", alias: "新名", using: httpClient)
        try await service.deactivateDevice(id: "d2", using: httpClient)
        try await service.deleteDevice(id: "d2", using: httpClient)
        #expect(transport.requests.count == 3)
        for req in transport.requests {
            let path = URLComponents(url: req.url, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? ""
            #expect(!path.contains("::"))
            #expect(!path.contains("%3A"))
            #expect(!path.contains("/api/v1/api/v1"))
        }
    }

    private static let directEndpoint = KimiServerEndpoint(
        origin: "https://kimi-k7.test",
        deviceID: nil,
        directToken: "direct-token"
    )
}
