import Foundation
import UIKit

nonisolated struct KimiCredential: Codable, Equatable, Sendable {
    var refreshToken: String
    var accessToken: String
    var expiresAt: Date
    var tokenType: String?
}

nonisolated protocol KimiCredentialStore: Sendable {
    func load() throws -> KimiCredential?
    func save(_ credential: KimiCredential) throws
    func clear() throws
}

nonisolated struct KeychainKimiCredentialStore: KimiCredentialStore {
    var service: String
    var account: String

    init(
        service: String = "com.fi2zz.feral.kimi-code",
        account: String = "credential"
    ) {
        self.service = service
        self.account = account
    }

    func load() throws -> KimiCredential? {
        guard let raw = try KeychainStore.read(service: service, account: account),
              let data = raw.data(using: .utf8)
        else { return nil }
        return try JSONDecoder().decode(KimiCredential.self, from: data)
    }

    func save(_ credential: KimiCredential) throws {
        let data = try JSONEncoder().encode(credential)
        try KeychainStore.write(
            String(decoding: data, as: UTF8.self),
            service: service,
            account: account
        )
    }

    func clear() throws {
        try KeychainStore.delete(service: service, account: account)
    }
}

nonisolated enum KimiDeviceIdentity {
    private static let key = "feral.kimi.deviceID"

    static func reset() {
        UserDefaults.standard.removeObject(forKey: key)
    }

    static var current: String {
        if let existing = UserDefaults.standard.string(forKey: key), !existing.isEmpty {
            return existing
        }
        let generated = UUID().uuidString
        UserDefaults.standard.set(generated, forKey: key)
        return generated
    }
}

nonisolated struct KimiDeviceAuthorization: Equatable, Sendable {
    var deviceCode: String
    var userCode: String
    var verificationURL: URL
    var interval: TimeInterval
    var expiresAt: Date
}

nonisolated enum KimiPollResult: Equatable, Sendable {
    case pending
    case slowDown
    case denied
    case expired
    case authorized(KimiCredential)
}

nonisolated protocol KimiAuthHTTP: Sendable {
    func postForm(
        path: String,
        fields: [String: String],
        headers: [String: String],
        allowErrorStatus: Bool
    ) async throws -> Data
    func postFormWithStatus(
        path: String,
        fields: [String: String],
        headers: [String: String],
        allowErrorStatus: Bool
    ) async throws -> (Data, Int)
}

extension KimiAuthHTTP {
    func postFormWithStatus(
        path: String,
        fields: [String: String],
        headers: [String: String],
        allowErrorStatus: Bool
    ) async throws -> (Data, Int) {
        (try await postForm(
            path: path, fields: fields, headers: headers, allowErrorStatus: allowErrorStatus
        ), 200)
    }
}

nonisolated struct URLSessionKimiAuthHTTP: KimiAuthHTTP {
    var baseURL: URL
    var session: URLSession

    init(
        baseURL: URL = URL(string: KimiRelay.authOrigin)!,
        session: URLSession = .shared
    ) {
        self.baseURL = baseURL
        self.session = session
    }

    func postForm(
        path: String,
        fields: [String: String],
        headers: [String: String],
        allowErrorStatus: Bool
    ) async throws -> Data {
        var request = URLRequest(url: baseURL.appending(path: path))
        request.httpMethod = "POST"
        request.setValue(
            "application/x-www-form-urlencoded",
            forHTTPHeaderField: "Content-Type"
        )
        for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        request.httpBody = Self.formBody(fields)

        return try await postFormWithStatus(
            path: path, fields: fields, headers: headers,
            allowErrorStatus: allowErrorStatus
        ).0
    }

    func postFormWithStatus(
        path: String,
        fields: [String: String],
        headers: [String: String],
        allowErrorStatus: Bool
    ) async throws -> (Data, Int) {
        var request = URLRequest(url: baseURL.appending(path: path))
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        request.httpBody = Self.formBody(fields)
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status >= 400, !allowErrorStatus {
            throw KimiAuthError.http(status, String(decoding: data, as: UTF8.self))
        }
        return (data, status)
    }

    private static func formBody(_ fields: [String: String]) -> Data {
        let allowed = CharacterSet(
            charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~"
        )
        let encoded = fields.map { key, value in
            let encodedKey = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
            let encodedValue = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
            return "\(encodedKey)=\(encodedValue)"
        }
        return Data(encoded.sorted().joined(separator: "&").utf8)
    }
}

actor KimiAuthStore {
    static let shared = KimiAuthStore()

    private let http: any KimiAuthHTTP
    private let credentials: any KimiCredentialStore
    nonisolated let currentDeviceID: String
    private let now: @Sendable () -> Date

    init(
        http: any KimiAuthHTTP = URLSessionKimiAuthHTTP(),
        credentials: any KimiCredentialStore = KeychainKimiCredentialStore(),
        deviceID: String = KimiDeviceIdentity.current,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.http = http
        self.credentials = credentials
        self.currentDeviceID = deviceID
        self.now = now
    }

    var isLoggedIn: Bool {
        (try? credentials.load()) != nil
    }

    func beginAuthorization() async throws -> KimiDeviceAuthorization {
        let data = try await http.postForm(
            path: "/api/oauth/device_authorization",
            fields: ["client_id": KimiRelay.oauthClientID],
            headers: deviceHeaders,
            allowErrorStatus: false
        )
        let response = try decode(DeviceAuthorizationResponse.self, from: data)
        guard let url = URL(string: response.verificationURIComplete) else {
            throw KimiAuthError.invalidResponse
        }
        return KimiDeviceAuthorization(
            deviceCode: response.deviceCode,
            userCode: response.userCode,
            verificationURL: url,
            interval: response.interval ?? 5,
            expiresAt: now().addingTimeInterval(response.expiresIn ?? 600)
        )
    }

    func pollOnce(deviceCode: String) async throws -> KimiPollResult {
        let data = try await http.postForm(
            path: "/api/oauth/token",
            fields: [
                "client_id": KimiRelay.oauthClientID,
                "device_code": deviceCode,
                "grant_type": "urn:ietf:params:oauth:grant-type:device_code",
            ],
            headers: deviceHeaders,
            allowErrorStatus: true
        )
        let response = try decode(TokenResponse.self, from: data)
        if let credential = response.credential(now: now()) {
            try credentials.save(credential)
            return .authorized(credential)
        }
        switch response.error {
        case "authorization_pending": return .pending
        case "slow_down": return .slowDown
        case "access_denied": return .denied
        case "expired_token": return .expired
        case let message?:
            throw KimiAuthError.refreshFailed(
                response.errorDescription ?? message
            )
        case nil:
            throw KimiAuthError.invalidResponse
        }
    }

    /// relay 认的是 refresh token；access token 只用来决定什么时候刷新。
    func bearerToken(forceRefresh: Bool = false) async throws -> String {
        try await credential(forceRefresh: forceRefresh).refreshToken
    }

    /// 用量接口认的是 access token。和 relay 共用同一次刷新，避免并发双刷。
    func accessToken(forceRefresh: Bool = false) async throws -> String {
        try await credential(forceRefresh: forceRefresh).accessToken
    }

    private func credential(forceRefresh: Bool) async throws -> KimiCredential {
        guard let current = try credentials.load() else {
            throw KimiAuthError.notLoggedIn
        }
        if !forceRefresh, current.expiresAt > now() {
            return current
        }
        // 并发 401 只允许一次刷新，否则会把 refresh token 连转两次。
        if let refreshTask {
            return try await refreshTask.value
        }
        let task = Task { try await self.refresh(current) }
        refreshTask = task
        defer { refreshTask = nil }
        return try await task.value
    }

    private var refreshTask: Task<KimiCredential, any Error>?

    private func refresh(_ current: KimiCredential) async throws -> KimiCredential {
        let (data, status) = try await http.postFormWithStatus(
            path: "/api/oauth/token",
            fields: [
                "client_id": KimiRelay.oauthClientID,
                "refresh_token": current.refreshToken,
                "grant_type": "refresh_token",
            ],
            headers: deviceHeaders,
            allowErrorStatus: true
        )
        let response = try decode(TokenResponse.self, from: data)
        let revoked = status == 401 || status == 403 || response.error == "invalid_grant"
        if revoked {
            try? credentials.clear()
            throw KimiAuthError.refreshFailed(
                response.errorDescription ?? response.error ?? "HTTP \(status)"
            )
        }
        guard let accessToken = response.accessToken else {
            if status >= 400 {
                throw KimiAuthError.http(status, response.errorDescription ?? response.error ?? "服务错误")
            }
            throw KimiAuthError.invalidResponse
        }
        let refreshToken = response.refreshToken ?? current.refreshToken
        let updated = KimiCredential(
            refreshToken: refreshToken,
            accessToken: accessToken,
            expiresAt: now().addingTimeInterval(response.expiresIn ?? 3_600),
            tokenType: response.tokenType ?? current.tokenType
        )
        try credentials.save(updated)
        return updated
    }

    func logout() throws {
        try credentials.clear()
    }

    private var deviceHeaders: [String: String] {
        let device = UIDevice.current
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
        return [
            "X-Msh-Device-Id": currentDeviceID,
            "X-Msh-Platform": "ios",
            "X-Msh-Version": version,
            "X-Msh-Device-Name": device.name,
            "X-Msh-Device-Model": device.model,
            "X-Msh-Os-Version": device.systemVersion,
        ]
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw KimiAuthError.invalidResponse
        }
    }
}

private nonisolated struct DeviceAuthorizationResponse: Decodable {
    var deviceCode: String
    var userCode: String
    var verificationURI: String
    var verificationURIComplete: String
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

    func credential(now: Date) -> KimiCredential? {
        guard let accessToken, let refreshToken else { return nil }
        return KimiCredential(
            refreshToken: refreshToken,
            accessToken: accessToken,
            expiresAt: now.addingTimeInterval(expiresIn ?? 3_600),
            tokenType: tokenType
        )
    }
}
