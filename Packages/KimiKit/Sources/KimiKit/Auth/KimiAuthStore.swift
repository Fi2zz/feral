import Foundation
#if canImport(UIKit)
import UIKit
#endif

public enum KimiDeviceIdentity {
    public static let defaultsKey = "feral.kimi.deviceID"
    private static let lock = NSLock()

    public static var current: String {
        current(in: .standard)
    }

    public static func current(in defaults: UserDefaults) -> String {
        lock.lock()
        defer { lock.unlock() }
        if let existing = defaults.string(forKey: defaultsKey), !existing.isEmpty {
            return existing
        }
        let generated = UUID().uuidString
        defaults.set(generated, forKey: defaultsKey)
        return generated
    }

    public static func reset(in defaults: UserDefaults = .standard) {
        lock.lock()
        defaults.removeObject(forKey: defaultsKey)
        lock.unlock()
    }
}

public struct KimiDeviceAuthorization: Equatable, Sendable {
    public var deviceCode: String
    public var userCode: String
    public var verificationURL: URL
    public var interval: TimeInterval
    public var expiresAt: Date
    public var verificationURI: String
    public var expiresIn: TimeInterval?

    public init(
        deviceCode: String,
        userCode: String,
        verificationURL: URL,
        interval: TimeInterval,
        expiresAt: Date,
        verificationURI: String = "",
        expiresIn: TimeInterval? = nil
    ) {
        self.deviceCode = deviceCode
        self.userCode = userCode
        self.verificationURL = verificationURL
        self.interval = interval
        self.expiresAt = expiresAt
        self.verificationURI = verificationURI
        self.expiresIn = expiresIn
    }
}

public enum KimiPollResult: Equatable, Sendable {
    case pending
    case slowDown
    case denied
    case expired
    case authorized(KimiCredential)
}

public actor KimiAuthStore {
    public static let shared = KimiAuthStore()

    public static let regionDefaultsKey = "feral.kimi.region"
    /// 提前 60 秒刷新 access token（与 Feral 过期前保守刷新一致并留网络余量）。
    public static let refreshLeeway: TimeInterval = 60

    public nonisolated let currentDeviceID: String

    private var httpOverride: (any KimiAuthHTTP)?
    private let session: URLSession
    private let exchangeTransportOverride: (any KimiHTTPTransport)?
    private let cookieExchangeOrigin: String?
    private let credentials: any KimiCredentialStore
    private let now: @Sendable () -> Date
    private let userDefaults: UserDefaults

    private var region: KimiRegion
    private var generation: UInt64 = 0

    private var inFlightRefresh: (id: Int, task: Task<KimiCredential, any Error>)?
    private var refreshSequence = 0

    private struct CachedCookie {
        var cookie: String
        var accessToken: String
        var exchangeURL: String
    }
    private var cachedCookie: CachedCookie?

    private var inFlightExchange: (id: Int, key: String, task: Task<String, any Error>)?
    private var exchangeSequence = 0

    public init(
        http: (any KimiAuthHTTP)? = nil,
        credentials: any KimiCredentialStore = KeychainKimiCredentialStore(),
        deviceID: String? = nil,
        now: @escaping @Sendable () -> Date = { Date() },
        region: KimiRegion = .mainland,
        userDefaults: UserDefaults = .standard,
        session: URLSession? = nil,
        exchangeTransport: (any KimiHTTPTransport)? = nil,
        cookieExchangeOrigin: String? = nil
    ) {
        self.httpOverride = http
        self.credentials = credentials
        if let deviceID, !deviceID.isEmpty {
            self.currentDeviceID = deviceID
        } else {
            self.currentDeviceID = KimiDeviceIdentity.current(in: userDefaults)
        }
        self.now = now
        self.userDefaults = userDefaults
        self.session = session ?? URLSessionKimiHTTPTransport.makeDefaultSession()
        self.exchangeTransportOverride = exchangeTransport
        self.cookieExchangeOrigin = cookieExchangeOrigin
        let persisted = userDefaults.string(forKey: Self.regionDefaultsKey)
            .flatMap(KimiRegion.init(rawValue:))
        self.region = persisted ?? region
    }

    public var isLoggedIn: Bool {
        do {
            return try credentialSnapshot() != nil
        } catch {
            return false
        }
    }

    public nonisolated var deviceHeaders: [String: String] {
        let version = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String).flatMap {
            $0.isEmpty ? nil : $0
        } ?? "0"
        #if canImport(UIKit)
        let platform = "ios"
        let deviceName = UIDevice.current.name
        let deviceModel = UIDevice.current.model
        let osVersion = UIDevice.current.systemVersion
        #else
        let platform = "macos"
        let deviceName = Host.current().localizedName ?? "Mac"
        let deviceModel = "Mac"
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let osVersion = "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
        #endif
        return [
            "X-Msh-Device-Id": kimiASCIIHeader(currentDeviceID, fallback: "unknown"),
            "X-Msh-Platform": kimiASCIIHeader(platform, fallback: "ios"),
            "X-Msh-Version": kimiASCIIHeader(version, fallback: "0"),
            "X-Msh-Device-Name": kimiASCIIHeader(deviceName, fallback: "unknown"),
            "X-Msh-Device-Model": kimiASCIIHeader(deviceModel, fallback: "unknown"),
            "X-Msh-Os-Version": kimiASCIIHeader(osVersion, fallback: "0"),
        ]
    }

    // MARK: - Region

    public func currentRegion() -> KimiRegion {
        region
    }

    public func setRegion(_ newRegion: KimiRegion) throws {
        if newRegion != region {
            let existing = (try? credentials.load()) ?? nil
            let existingRegion = existing?.region.flatMap(KimiRegion.init(rawValue:)) ?? region
            if existingRegion != newRegion {
                do {
                    try credentials.clear()
                } catch {
                    throw KimiAuthError.keychain(error.localizedDescription)
                }
            }
        }
        generation &+= 1
        inFlightRefresh = nil
        inFlightExchange = nil
        cachedCookie = nil
        region = newRegion
        userDefaults.set(newRegion.rawValue, forKey: Self.regionDefaultsKey)
    }

    // MARK: - Credentials

    public func credentialSnapshot() throws -> KimiCredential? {
        guard let stored = try loadCredential(), matchesCurrentRegion(stored) else {
            return nil
        }
        return stored
    }

    public func bearerToken(forceRefresh: Bool = false) async throws -> String {
        try await credential(forceRefresh: forceRefresh).refreshToken
    }

    public func refreshTokenValue() async throws -> String {
        try await bearerToken(forceRefresh: false)
    }

    public func accessToken(forceRefresh: Bool = false) async throws -> String {
        try await credential(forceRefresh: forceRefresh).accessToken
    }

    public func handleUnauthorized() async throws -> String {
        do {
            return try await bearerToken(forceRefresh: true)
        } catch KimiAuthError.notLoggedIn {
            clearSessionCookieCache()
            throw KimiAuthError.unauthorized
        } catch KimiAuthError.unauthorized {
            clearSessionCookieCache()
            throw KimiAuthError.unauthorized
        }
    }

    private func credential(forceRefresh: Bool) async throws -> KimiCredential {
        guard let current = try loadCredential(), matchesCurrentRegion(current) else {
            throw KimiAuthError.notLoggedIn
        }
        if !forceRefresh, current.expiresAt.timeIntervalSince(now()) > Self.refreshLeeway {
            return current
        }
        if let inFlightRefresh {
            return try await inFlightRefresh.task.value
        }

        let startGeneration = generation
        let startRegion = region
        refreshSequence += 1
        let id = refreshSequence
        let task = Task<KimiCredential, any Error> { [self] in
            try await self.performRefresh(current, generation: startGeneration, expectedRegion: startRegion)
        }
        inFlightRefresh = (id: id, task: task)
        do {
            let result = try await task.value
            if inFlightRefresh?.id == id { inFlightRefresh = nil }
            return result
        } catch {
            if inFlightRefresh?.id == id { inFlightRefresh = nil }
            throw error
        }
    }

    private func performRefresh(
        _ current: KimiCredential,
        generation startGeneration: UInt64,
        expectedRegion startRegion: KimiRegion
    ) async throws -> KimiCredential {
        let (data, status) = try await performFormWithStatus(
            path: "/api/oauth/token",
            fields: [
                "client_id": KimiRelay.oauthClientID,
                "refresh_token": current.refreshToken,
                "grant_type": "refresh_token",
            ],
            allowErrorStatus: true
        )

        // 网络返回后第一件事校验代际与区域：已过期（logout / 新登录 / setRegion）的 refresh 绝不碰 Keychain。
        guard generation == startGeneration, region == startRegion else {
            throw KimiAuthError.cancelled
        }

        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let tokenResponse = try? JSONDecoder().decode(TokenResponse.self, from: data)
        let errorCode = tokenResponse?.error ?? (object?["error"] as? String)
        let detail = tokenResponse?.errorDescription ?? extractErrorMessage(from: object)

        // OAuth 401 / invalid_grant 判撤销；403 仅在 body 明确带 OAuth invalid_grant / invalid_client 时判撤销，
        // 纯网关 HTML/WAF 403 绝不清本地凭证。
        let revoked = status == 401
            || errorCode == "invalid_grant"
            || (status == 403 && (errorCode == "invalid_grant" || errorCode == "invalid_client"))
        if revoked {
            // compare-and-delete：仅当 Keychain 里仍是本次 refresh 使用的旧 token 时才清除，
            // 若已被其它写入替换成新 token 则保留。
            if let stored = try? credentials.load(), stored.refreshToken == current.refreshToken {
                try? credentials.clear()
                clearSessionCookieCache()
            }
            throw KimiAuthError.unauthorized
        }

        guard status >= 200, status < 300 else {
            if let detail, !detail.isEmpty {
                throw KimiAuthError.server(detail, status)
            }
            throw KimiAuthError.http(status)
        }

        guard let accessToken = tokenResponse?.accessToken, !accessToken.isEmpty else {
            if let detail, !detail.isEmpty {
                throw KimiAuthError.server(detail, nil)
            }
            throw KimiAuthError.invalidResponse
        }

        guard generation == startGeneration, region == startRegion else {
            throw KimiAuthError.cancelled
        }

        let refreshedToken = tokenResponse?.refreshToken.flatMap { $0.isEmpty ? nil : $0 } ?? current.refreshToken
        let expiresIn = tokenResponse?.expiresIn.flatMap { $0 > 0 ? $0 : nil } ?? 3_600
        let updated = KimiCredential(
            refreshToken: refreshedToken,
            accessToken: accessToken,
            expiresAt: now().addingTimeInterval(expiresIn),
            tokenType: tokenResponse?.tokenType ?? current.tokenType,
            region: region.rawValue
        )
        do {
            try credentials.save(updated)
        } catch {
            throw KimiAuthError.keychain(error.localizedDescription)
        }
        cachedCookie = nil
        return updated
    }

    private func loadCredential() throws -> KimiCredential? {
        do {
            return try credentials.load()
        } catch {
            throw KimiAuthError.keychain(error.localizedDescription)
        }
    }

    private func matchesCurrentRegion(_ credential: KimiCredential) -> Bool {
        guard let raw = credential.region, let credentialRegion = KimiRegion(rawValue: raw) else {
            return true
        }
        return credentialRegion == region
    }

    // MARK: - Device authorization

    public func beginAuthorization() async throws -> KimiDeviceAuthorization {
        let data = try await performForm(
            path: "/api/oauth/device_authorization",
            fields: ["client_id": KimiRelay.oauthClientID],
            allowErrorStatus: false
        )
        let response = try decode(DeviceAuthorizationResponse.self, from: data)
        guard !response.deviceCode.isEmpty, !response.userCode.isEmpty else {
            throw KimiAuthError.invalidResponse
        }
        let candidate = response.verificationURIComplete.flatMap { $0.isEmpty ? nil : $0 }
            ?? response.verificationURI
        guard let url = URL(string: candidate),
              let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              url.host != nil
        else {
            throw KimiAuthError.invalidResponse
        }
        let interval = response.interval ?? 5
        let expiresIn = response.expiresIn ?? 600
        return KimiDeviceAuthorization(
            deviceCode: response.deviceCode,
            userCode: response.userCode,
            verificationURL: url,
            interval: interval,
            expiresAt: now().addingTimeInterval(expiresIn),
            verificationURI: response.verificationURI,
            expiresIn: response.expiresIn
        )
    }

    public func startDeviceAuthorization() async throws -> KimiDeviceAuthorization {
        try await beginAuthorization()
    }

    public func pollOnce(deviceCode: String) async throws -> KimiPollResult {
        let data = try await performForm(
            path: "/api/oauth/token",
            fields: [
                "client_id": KimiRelay.oauthClientID,
                "device_code": deviceCode,
                "grant_type": "urn:ietf:params:oauth:grant-type:device_code",
            ],
            allowErrorStatus: true
        )
        let response = try decode(TokenResponse.self, from: data)
        if let credential = response.credential(now: now(), region: region.rawValue) {
            do {
                try credentials.save(credential)
            } catch {
                throw KimiAuthError.keychain(error.localizedDescription)
            }
            // 新登录成功写入凭证后递增代际并丢弃在途 refresh 引用，使所有旧 refresh 迟到结果失效。
            generation &+= 1
            inFlightRefresh = nil
            inFlightExchange = nil
            cachedCookie = nil
            return .authorized(credential)
        }
        switch response.error {
        case "authorization_pending": return .pending
        case "slow_down": return .slowDown
        case "access_denied": return .denied
        case "expired_token": return .expired
        case let message?:
            throw KimiAuthError.server(response.errorDescription ?? message, nil)
        case nil:
            throw KimiAuthError.invalidResponse
        }
    }

    public func pollDeviceToken(_ authorization: KimiDeviceAuthorization) async throws -> KimiPollResult {
        try await pollOnce(deviceCode: authorization.deviceCode)
    }

    public func logout() throws {
        generation &+= 1
        inFlightRefresh = nil
        inFlightExchange = nil
        clearSessionCookieCache()
        if let storage = session.configuration.httpCookieStorage {
            for cookie in storage.cookies ?? [] where isKimiDomain(cookie.domain) {
                storage.deleteCookie(cookie)
            }
        }
        do {
            try credentials.clear()
        } catch {
            throw KimiAuthError.keychain(error.localizedDescription)
        }
    }

    // MARK: - Session Cookie (/auth/exchange)

    /// 立即执行一次新的 `/auth/exchange`（并发调用合并为同一网络请求，同时写入缓存）。
    /// 401 后再次调用本方法即可换新 Cookie，绝不触发 OAuth refresh token 轮换。
    public func exchangeSessionCookie(origin: String? = nil) async throws -> String {
        let cred = try await credential(forceRefresh: false)
        let exchangeURL = try resolveExchangeURL(origin: origin)
        let key = "\(exchangeURL.absoluteString)\n\(cred.accessToken)"

        if let inFlightExchange, inFlightExchange.key == key {
            return try await inFlightExchange.task.value
        }

        exchangeSequence += 1
        let id = exchangeSequence
        let startGeneration = generation
        let task = Task<String, any Error> { [self] in
            try await self.performExchange(
                url: exchangeURL, credential: cred, generation: startGeneration
            )
        }
        inFlightExchange = (id: id, key: key, task: task)
        do {
            let result = try await task.value
            if inFlightExchange?.id == id { inFlightExchange = nil }
            return result
        } catch {
            if inFlightExchange?.id == id { inFlightExchange = nil }
            throw error
        }
    }

    /// 带 accessToken 指纹缓存的会话 Cookie；`forceRefresh: true` 强制重新 exchange。
    public func sessionCookie(forceRefresh: Bool = false, origin: String? = nil) async throws -> String {
        let cred = try await credential(forceRefresh: false)
        let exchangeURL = try resolveExchangeURL(origin: origin)
        if !forceRefresh, let cached = cachedCookie,
           cached.accessToken == cred.accessToken,
           cached.exchangeURL == exchangeURL.absoluteString {
            return cached.cookie
        }
        return try await exchangeSessionCookie(origin: origin)
    }

    private func resolveExchangeURL(origin: String?) throws -> URL {
        let raw: String
        if let origin, !origin.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            raw = origin.trimmingCharacters(in: .whitespacesAndNewlines)
        } else if let cookieExchangeOrigin, !cookieExchangeOrigin.isEmpty {
            raw = cookieExchangeOrigin
        } else {
            raw = region.relayOrigin
        }
        var base = raw
        while base.hasSuffix("/") { base.removeLast() }
        guard let url = URL(string: base + "/auth/exchange") else {
            throw KimiAuthError.server("Cookie exchange 地址无效。", nil)
        }
        return url
    }

    private func performExchange(
        url: URL,
        credential cred: KimiCredential,
        generation startGeneration: UInt64
    ) async throws -> String {
        let expiresIn = Int(max(0, cred.expiresAt.timeIntervalSince(now())))
        let bodyObject: [String: Any] = [
            "access_token": cred.accessToken,
            "refresh_token": cred.refreshToken,
            "expires_in": expiresIn,
        ]
        guard let body = try? JSONSerialization.data(withJSONObject: bodyObject) else {
            throw KimiAuthError.invalidResponse
        }

        let transport: any KimiHTTPTransport = exchangeTransportOverride
            ?? URLSessionKimiHTTPTransport(session: session)
        let response: KimiHTTPResponse
        do {
            response = try await transport.perform(KimiHTTPRequest(
                url: url,
                method: "POST",
                headers: [
                    "Content-Type": "application/json",
                    "Accept": "application/json",
                ],
                body: body,
                timeout: 15
            ))
        } catch is CancellationError {
            throw KimiAuthError.cancelled
        } catch let error as URLError where error.code == .cancelled {
            throw KimiAuthError.cancelled
        } catch let error as URLError {
            throw KimiAuthError.network(error.localizedDescription)
        } catch let error as KimiAuthError {
            throw error
        } catch {
            throw KimiAuthError.network(error.localizedDescription)
        }

        if response.statusCode == 401 || response.statusCode == 403 {
            throw KimiAuthError.unauthorized
        }
        guard (200..<300).contains(response.statusCode) else {
            let message = cloudMessage(from: response.body) ?? "Cookie exchange 失败"
            throw KimiAuthError.server(message, response.statusCode)
        }

        var rawLines = response.setCookieHeaders
        if rawLines.isEmpty, let combined = response.value(forHeader: "set-cookie") {
            rawLines = KimiSetCookieParser.split(combined)
        }

        var pairs: [String] = []
        for line in rawLines {
            let parsed = HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": line], for: url)
            if !parsed.isEmpty {
                for cookie in parsed where !cookie.name.isEmpty {
                    pairs.append("\(cookie.name)=\(cookie.value)")
                }
            } else if let semicolon = line.firstIndex(of: ";") ?? Optional(line.endIndex) {
                let pair = String(line[..<semicolon]).trimmingCharacters(in: .whitespacesAndNewlines)
                let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                if parts.count == 2, !parts[0].isEmpty,
                   parts[0].rangeOfCharacter(from: .whitespacesAndNewlines) == nil {
                    pairs.append(pair)
                }
            }
        }

        let cookieHeader = pairs.filter { !$0.isEmpty }.joined(separator: "; ")
        guard !cookieHeader.isEmpty else {
            throw KimiAuthError.server("Cookie exchange 未返回有效 Cookie。", response.statusCode)
        }

        guard generation == startGeneration else {
            throw KimiAuthError.cancelled
        }
        cachedCookie = CachedCookie(
            cookie: cookieHeader,
            accessToken: cred.accessToken,
            exchangeURL: url.absoluteString
        )
        return cookieHeader
    }

    private func clearSessionCookieCache() {
        cachedCookie = nil
    }

    // MARK: - HTTP helpers

    private var activeHTTP: any KimiAuthHTTP {
        if let httpOverride { return httpOverride }
        return URLSessionKimiAuthHTTP(
            baseURL: URL(string: region.authOrigin)!,
            session: session
        )
    }

    private func performForm(
        path: String,
        fields: [String: String],
        allowErrorStatus: Bool
    ) async throws -> Data {
        do {
            return try await activeHTTP.postForm(
                path: path,
                fields: fields,
                headers: deviceHeaders,
                allowErrorStatus: allowErrorStatus
            )
        } catch let error as KimiAuthError {
            throw error
        } catch is CancellationError {
            throw KimiAuthError.cancelled
        } catch let error as URLError where error.code == .cancelled {
            throw KimiAuthError.cancelled
        } catch let error as URLError {
            throw KimiAuthError.network(error.localizedDescription)
        } catch {
            throw KimiAuthError.network(error.localizedDescription)
        }
    }

    private func performFormWithStatus(
        path: String,
        fields: [String: String],
        allowErrorStatus: Bool
    ) async throws -> (Data, Int) {
        do {
            return try await activeHTTP.postFormWithStatus(
                path: path,
                fields: fields,
                headers: deviceHeaders,
                allowErrorStatus: allowErrorStatus
            )
        } catch let error as KimiAuthError {
            throw error
        } catch is CancellationError {
            throw KimiAuthError.cancelled
        } catch let error as URLError where error.code == .cancelled {
            throw KimiAuthError.cancelled
        } catch let error as URLError {
            throw KimiAuthError.network(error.localizedDescription)
        } catch {
            throw KimiAuthError.network(error.localizedDescription)
        }
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw KimiAuthError.invalidResponse
        }
    }

    private func isKimiDomain(_ domain: String) -> Bool {
        let lowered = domain.lowercased()
        return lowered.hasSuffix("kimi.com") || lowered.hasSuffix("kimi.ai")
    }
}

private nonisolated func kimiASCIIHeader(_ raw: String, fallback: String) -> String {
    let scalars = raw.unicodeScalars.filter { $0.value >= 0x20 && $0.value <= 0x7E }
    let cleaned = String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespaces)
    return cleaned.isEmpty ? fallback : cleaned
}

private nonisolated func extractErrorMessage(from object: [String: Any]?) -> String? {
    guard let object else { return nil }
    if let description = object["error_description"] as? String, !description.isEmpty {
        return description
    }
    if let message = object["message"] as? String, !message.isEmpty { return message }
    if let msg = object["msg"] as? String, !msg.isEmpty { return msg }
    if let nested = object["error"] as? [String: Any], let message = nested["message"] as? String, !message.isEmpty {
        return message
    }
    return nil
}

private nonisolated func cloudMessage(from data: Data) -> String? {
    let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    return extractErrorMessage(from: object)
}

private nonisolated struct DeviceAuthorizationResponse: Decodable {
    var deviceCode: String
    var userCode: String
    var verificationURI: String
    var verificationURIComplete: String?
    var expiresIn: TimeInterval?
    var interval: TimeInterval?

    private enum CodingKeys: String, CodingKey {
        case deviceCode = "device_code"
        case userCode = "user_code"
        case verificationURI = "verification_uri"
        case verificationURIComplete = "verification_uri_complete"
        case expiresIn = "expires_in"
        case interval
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        deviceCode = (try? container.decode(String.self, forKey: .deviceCode)) ?? ""
        userCode = (try? container.decode(String.self, forKey: .userCode)) ?? ""
        verificationURI = (try? container.decode(String.self, forKey: .verificationURI)) ?? ""
        verificationURIComplete = try? container.decode(String.self, forKey: .verificationURIComplete)
        expiresIn = (try? container.decode(TimeInterval.self, forKey: .expiresIn))
            ?? (try? container.decode(String.self, forKey: .expiresIn)).flatMap(TimeInterval.init)
        interval = (try? container.decode(TimeInterval.self, forKey: .interval))
            ?? (try? container.decode(String.self, forKey: .interval)).flatMap(TimeInterval.init)
    }
}

private nonisolated struct TokenResponse: Decodable {
    var accessToken: String?
    var refreshToken: String?
    var expiresIn: TimeInterval?
    var tokenType: String?
    var error: String?
    var errorDescription: String?

    private enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case refreshToken = "refresh_token"
        case expiresIn = "expires_in"
        case tokenType = "token_type"
        case error
        case errorDescription = "error_description"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        accessToken = try? container.decode(String.self, forKey: .accessToken)
        refreshToken = try? container.decode(String.self, forKey: .refreshToken)
        tokenType = try? container.decode(String.self, forKey: .tokenType)
        errorDescription = try? container.decode(String.self, forKey: .errorDescription)
        if let code = try? container.decode(String.self, forKey: .error) {
            error = code
        } else if let code = try? container.decode(Int.self, forKey: .error) {
            error = String(code)
        } else {
            error = nil
        }
        expiresIn = (try? container.decode(TimeInterval.self, forKey: .expiresIn))
            ?? (try? container.decode(String.self, forKey: .expiresIn)).flatMap(TimeInterval.init)
    }

    func credential(now: Date, region: String? = nil) -> KimiCredential? {
        guard let accessToken, !accessToken.isEmpty,
              let refreshToken, !refreshToken.isEmpty else { return nil }
        return KimiCredential(
            refreshToken: refreshToken,
            accessToken: accessToken,
            expiresAt: now.addingTimeInterval(expiresIn.flatMap { $0 > 0 ? $0 : nil } ?? 3_600),
            tokenType: tokenType,
            region: region
        )
    }
}
