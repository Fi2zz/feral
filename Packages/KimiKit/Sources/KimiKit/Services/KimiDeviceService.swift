import Foundation

/// Kimi 云端设备列表与 KAP 本机代理设备管理（重命名、停用、删除）。
public struct KimiDeviceService: Sendable {
    private let auth: KimiAuthStore
    private let httpTransport: any KimiHTTPTransport
    private let cloudBaseURLOverride: URL?
    private let exchangeCookieProvider: (@Sendable () async throws -> String)?
    private let bearerTokenProvider: (@Sendable (_ forceRefresh: Bool) async throws -> String)?

    public init(
        auth: KimiAuthStore = .shared,
        httpTransport: any KimiHTTPTransport = URLSessionKimiHTTPTransport(),
        cloudBaseURLOverride: URL? = nil,
        exchangeCookieProvider: (@Sendable () async throws -> String)? = nil,
        bearerTokenProvider: (@Sendable (_ forceRefresh: Bool) async throws -> String)? = nil
    ) {
        self.auth = auth
        self.httpTransport = httpTransport
        self.cloudBaseURLOverride = cloudBaseURLOverride
        self.exchangeCookieProvider = exchangeCookieProvider
        self.bearerTokenProvider = bearerTokenProvider
    }

    /// 获取云端账号设备列表：优先 `/auth/exchange` Cookie，exchange 非 401 不可用时回退 Bearer refresh token。
    public func devices() async throws -> KimiDeviceList {
        let base: String
        if let override = cloudBaseURLOverride {
            base = override.absoluteString
        } else {
            base = await auth.currentRegion().relayOrigin
        }
        do {
            return try await cloudDevicesViaCookie(base: base)
        } catch is CookieExchangeUnavailable {
            return try await cloudDevicesViaBearer(base: base)
        }
    }

    // MARK: - KAP 本机代理设备管理（全部复用 K4 封装路由）

    public func listManagedDevices(using client: KimiRESTClient) async throws -> KimiDeviceList {
        let result = try await client.remoteControlDevices()
        return KimiDeviceList(
            devices: result.devices.map { item in
                KimiDevice(
                    deviceID: item.deviceID,
                    alias: item.alias,
                    status: item.status,
                    platform: item.platform,
                    clientVersion: item.clientVersion,
                    localBaseURL: item.localBaseURL
                )
            },
            maxDevices: result.maxDevices
        )
    }

    public func listManagedDevices(using httpClient: KimiHTTPClient) async throws -> KimiDeviceList {
        try await listManagedDevices(using: KimiRESTClient(http: httpClient))
    }

    public func renameDevice(id: String, alias: String, using client: KimiRESTClient) async throws {
        let cleanID = try validatedDeviceID(id)
        let cleanAlias = try validatedAlias(alias)
        try await client.renameRemoteControlDevice(id: cleanID, alias: cleanAlias)
    }

    public func renameDevice(id: String, alias: String, using httpClient: KimiHTTPClient) async throws {
        try await renameDevice(id: id, alias: alias, using: KimiRESTClient(http: httpClient))
    }

    public func deactivateDevice(
        id: String,
        using client: KimiRESTClient,
        currentDeviceID: String? = nil,
        force: Bool = false
    ) async throws {
        try assertSafeTarget(id: id, currentDeviceID: currentDeviceID, force: force)
        let cleanID = try validatedDeviceID(id)
        try await client.deactivateRemoteControlDevice(id: cleanID)
    }

    public func deactivateDevice(
        id: String,
        currentDeviceID: String?,
        force: Bool = false,
        using client: KimiRESTClient
    ) async throws {
        try await deactivateDevice(id: id, using: client, currentDeviceID: currentDeviceID, force: force)
    }

    public func deactivateDevice(
        id: String,
        using httpClient: KimiHTTPClient,
        currentDeviceID: String? = nil,
        force: Bool = false
    ) async throws {
        try await deactivateDevice(
            id: id,
            using: KimiRESTClient(http: httpClient),
            currentDeviceID: currentDeviceID,
            force: force
        )
    }

    public func deleteDevice(
        id: String,
        using client: KimiRESTClient,
        currentDeviceID: String? = nil,
        force: Bool = false
    ) async throws {
        try assertSafeTarget(id: id, currentDeviceID: currentDeviceID, force: force)
        let cleanID = try validatedDeviceID(id)
        try await client.deleteRemoteControlDevice(id: cleanID)
    }

    public func deleteDevice(
        id: String,
        currentDeviceID: String?,
        force: Bool = false,
        using client: KimiRESTClient
    ) async throws {
        try await deleteDevice(id: id, using: client, currentDeviceID: currentDeviceID, force: force)
    }

    public func deleteDevice(
        id: String,
        using httpClient: KimiHTTPClient,
        currentDeviceID: String? = nil,
        force: Bool = false
    ) async throws {
        try await deleteDevice(
            id: id,
            using: KimiRESTClient(http: httpClient),
            currentDeviceID: currentDeviceID,
            force: force
        )
    }

    // MARK: - 云端 Cookie 路径

    private struct CookieExchangeUnavailable: Error {
        let underlying: any Error
    }

    private func exchangeCookieOnce() async throws -> String {
        if let exchangeCookieProvider {
            return try await exchangeCookieProvider()
        }
        return try await auth.exchangeSessionCookie()
    }

    private func obtainInitialCookie() async throws -> String {
        do {
            return try await exchangeCookieOnce()
        } catch {
            if isCancellation(error) { throw CancellationError() }
            if isNotLoggedInError(error) { throw Self.authExpiredError() }
            if isUnauthorizedError(error) {
                // exchange 自身 401：只重新 exchange 一次 Cookie，绝不调用 bearerToken(forceRefresh: true)。
                do {
                    return try await exchangeCookieOnce()
                } catch {
                    if isCancellation(error) { throw CancellationError() }
                    if isUnauthorizedError(error) || isNotLoggedInError(error) {
                        throw Self.authExpiredError()
                    }
                    throw CookieExchangeUnavailable(underlying: error)
                }
            }
            throw CookieExchangeUnavailable(underlying: error)
        }
    }

    private func cloudDevicesViaCookie(base: String) async throws -> KimiDeviceList {
        var cookie = try await obtainInitialCookie()
        var response = try await performCloudGET(base: base, headers: [
            "Cookie": cookie,
            "Accept": "application/json",
        ])

        if response.statusCode == 401 {
            do {
                cookie = try await exchangeCookieOnce()
            } catch {
                if isCancellation(error) { throw CancellationError() }
                if isUnauthorizedError(error) || isNotLoggedInError(error) {
                    throw Self.authExpiredError()
                }
                // Cookie 已无法换取且属于 exchange 非 401 故障时，交由已验证的 Bearer refresh token 兜底。
                throw CookieExchangeUnavailable(underlying: error)
            }
            response = try await performCloudGET(base: base, headers: [
                "Cookie": cookie,
                "Accept": "application/json",
            ])
            if response.statusCode == 401 {
                throw Self.authExpiredError()
            }
        }

        guard (200..<300).contains(response.statusCode) else {
            throw mapCloudHTTPError(response)
        }
        return try decodeCloudDeviceList(response.body)
    }

    // MARK: - 云端 Bearer refresh token 兜底路径

    private func resolveBearerToken(forceRefresh: Bool) async throws -> String {
        do {
            if let bearerTokenProvider {
                return try await bearerTokenProvider(forceRefresh)
            }
            return try await auth.bearerToken(forceRefresh: forceRefresh)
        } catch {
            if isCancellation(error) { throw CancellationError() }
            throw mapThrownCloudError(error)
        }
    }

    private func cloudDevicesViaBearer(base: String) async throws -> KimiDeviceList {
        var token = try await resolveBearerToken(forceRefresh: false)
        var response = try await performCloudGET(base: base, headers: [
            "Authorization": "Bearer \(token)",
            "Accept": "application/json",
        ])

        if response.statusCode == 401 {
            token = try await resolveBearerToken(forceRefresh: true)
            response = try await performCloudGET(base: base, headers: [
                "Authorization": "Bearer \(token)",
                "Accept": "application/json",
            ])
            if response.statusCode == 401 {
                throw Self.authExpiredError()
            }
        }

        guard (200..<300).contains(response.statusCode) else {
            throw mapCloudHTTPError(response)
        }
        return try decodeCloudDeviceList(response.body)
    }

    // MARK: - HTTP / 解码 / 错误

    private func performCloudGET(base: String, headers: [String: String]) async throws -> KimiHTTPResponse {
        var cleanBase = base.trimmingCharacters(in: .whitespacesAndNewlines)
        while cleanBase.hasSuffix("/") { cleanBase.removeLast() }
        guard let url = URL(string: cleanBase + "/v1/remote/devices"), url.host != nil else {
            throw KimiError(
                code: nil,
                message: "Kimi 设备服务地址无效。",
                httpStatus: 0,
                kind: .invalidResponse
            )
        }
        let request = KimiHTTPRequest(
            url: url,
            method: "GET",
            headers: headers,
            timeout: 20
        )
        do {
            return try await httpTransport.perform(request)
        } catch {
            if isCancellation(error) { throw CancellationError() }
            if let kimiError = error as? KimiError { throw kimiError }
            throw KimiError(
                code: nil,
                message: "Kimi 设备网络请求失败：\(error.localizedDescription)",
                httpStatus: 0,
                kind: .other,
                isRetryableNetwork: true
            )
        }
    }

    private func decodeCloudDeviceList(_ data: Data) throws -> KimiDeviceList {
        let invalid = KimiError(
            code: nil,
            message: "Kimi 设备列表格式无法识别。",
            httpStatus: 200,
            kind: .invalidResponse
        )
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw invalid
        }

        if object["devices"] is [Any] {
            guard let decoded = try? JSONDecoder().decode(KimiDeviceList.self, from: data) else {
                throw invalid
            }
            return decoded
        }

        if let nested = object["data"] as? [String: Any], nested["devices"] is [Any] {
            guard let nestedData = try? JSONSerialization.data(withJSONObject: nested),
                  let decoded = try? JSONDecoder().decode(KimiDeviceList.self, from: nestedData)
            else { throw invalid }
            return decoded
        }

        if let rawArray = object["data"] as? [Any] {
            var wrapped: [String: Any] = ["devices": rawArray]
            if let maxDevices = object["max_devices"] { wrapped["max_devices"] = maxDevices }
            guard let wrappedData = try? JSONSerialization.data(withJSONObject: wrapped),
                  let decoded = try? JSONDecoder().decode(KimiDeviceList.self, from: wrappedData)
            else { throw invalid }
            return decoded
        }

        throw invalid
    }

    private func mapCloudHTTPError(_ response: KimiHTTPResponse) -> KimiError {
        if response.statusCode == 401 {
            return Self.authExpiredError()
        }
        return KimiError.fromHTTP(
            httpStatus: response.statusCode,
            body: response.body,
            endpoint: "/v1/remote/devices"
        )
    }

    private static func authExpiredError() -> KimiError {
        KimiError(
            code: nil,
            message: "Kimi 登录已失效，请重新登录。",
            httpStatus: 401,
            kind: .authExpired
        )
    }

    private func mapThrownCloudError(_ error: any Error) -> KimiError {
        if let kimiError = error as? KimiError {
            if kimiError.kind == .authExpired { return Self.authExpiredError() }
            return kimiError
        }
        if let authError = error as? KimiAuthError {
            switch authError {
            case .notLoggedIn, .unauthorized:
                return Self.authExpiredError()
            case let .server(message, status):
                if status == 401 { return Self.authExpiredError() }
                let clean = message.trimmingCharacters(in: .whitespacesAndNewlines)
                return KimiError(
                    code: nil,
                    message: clean.isEmpty ? "Kimi 设备请求失败（HTTP \(status ?? 0)）。" : clean,
                    httpStatus: status ?? 0,
                    kind: .other
                )
            case let .http(status):
                if status == 401 { return Self.authExpiredError() }
                return KimiError(
                    code: nil,
                    message: "Kimi 设备请求失败（HTTP \(status)）。",
                    httpStatus: status,
                    kind: .other
                )
            case let .network(message):
                return KimiError(
                    code: nil,
                    message: message.isEmpty ? "Kimi 设备网络请求失败。" : message,
                    httpStatus: 0,
                    kind: .other,
                    isRetryableNetwork: true
                )
            default:
                break
            }
        }
        let message = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        return KimiError(
            code: nil,
            message: message.isEmpty ? "Kimi 设备请求失败。" : message,
            httpStatus: 0,
            kind: .other
        )
    }

    private nonisolated func isCancellation(_ error: any Error) -> Bool {
        if error is CancellationError { return true }
        if let urlError = error as? URLError, urlError.code == .cancelled { return true }
        if let authError = error as? KimiAuthError, authError == .cancelled { return true }
        return false
    }

    private nonisolated func isNotLoggedInError(_ error: any Error) -> Bool {
        if let authError = error as? KimiAuthError, authError == .notLoggedIn { return true }
        return false
    }

    private nonisolated func isUnauthorizedError(_ error: any Error) -> Bool {
        if let authError = error as? KimiAuthError {
            switch authError {
            case .unauthorized, .http(401):
                return true
            case let .server(_, status):
                return status == 401
            default:
                break
            }
        }
        if let kimiError = error as? KimiError {
            return kimiError.kind == .authExpired || kimiError.httpStatus == 401
        }
        return false
    }

    // MARK: - 校验与红线保护

    private nonisolated func assertSafeTarget(
        id: String,
        currentDeviceID: String?,
        force: Bool
    ) throws {
        guard !force else { return }
        let cleanID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        if let currentDeviceID {
            let cleanCurrent = currentDeviceID.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleanCurrent.isEmpty, cleanID == cleanCurrent {
                throw KimiError(
                    code: nil,
                    message: "不能对当前正在连接的电脑执行此操作，否则会立即断开远程控制连接",
                    httpStatus: 0,
                    kind: .other
                )
            }
        }
    }

    private nonisolated func validatedDeviceID(_ id: String) throws -> String {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw KimiError(code: nil, message: "设备 ID 不能为空", httpStatus: 0, kind: .other)
        }
        return trimmed
    }

    private nonisolated func validatedAlias(_ alias: String) throws -> String {
        let trimmed = alias.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...50).contains(trimmed.count) else {
            throw KimiError(
                code: nil,
                message: "名称长度需在 1–50 个字符之间",
                httpStatus: 0,
                kind: .other
            )
        }
        return trimmed
    }
}
