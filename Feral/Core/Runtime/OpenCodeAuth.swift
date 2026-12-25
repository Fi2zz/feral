import FeralSharedCore
import Foundation

/// OpenCode Console 设备码登录。
///
/// 只有 OAuth 凭据（access / refresh / 过期时间）单独存一条钥匙串记录；
/// 当前 access token 写进提供商原本的凭据键，运行时完全不用知道 OAuth 的存在。
/// Console 的 refresh token 是单次使用的，每次刷新都会换一把新的，所以刷新要串行。
@MainActor
final class OpenCodeAuth {
    static let shared = OpenCodeAuth()

    struct Credential: Codable, Equatable {
        var access: String
        var refresh: String
        var expiresAt: Date
    }

    struct DeviceCode: Equatable {
        let deviceCode: String
        let userCode: String
        let verificationURL: URL
        let expiresAt: Date
        let interval: TimeInterval
    }

    enum Failure: LocalizedError {
        case notSignedIn
        case invalidResponse
        case denied
        case expired
        case rejected(String)

        var errorDescription: String? {
            switch self {
            case .notSignedIn: "OpenCode 还没登录，请先在设置里登录。"
            case .invalidResponse: "OpenCode 返回的数据看不懂，请重试。"
            case .denied: "登录在浏览器里被拒绝了。"
            case .expired: "登录码过期了，请重新发起登录。"
            case .rejected(let reason): "OpenCode 登录失败：\(reason)"
            }
        }
    }

    private struct DeviceCodeResponse: Decodable {
        let deviceCode: String
        let userCode: String
        let verificationUri: String
        let verificationUriComplete: String
        let expiresIn: TimeInterval
        let interval: TimeInterval

        enum CodingKeys: String, CodingKey {
            case deviceCode = "device_code"
            case userCode = "user_code"
            case verificationUri = "verification_uri"
            case verificationUriComplete = "verification_uri_complete"
            case expiresIn = "expires_in"
            case interval
        }
    }

    private struct TokenResponse: Decodable {
        let accessToken: String
        let refreshToken: String
        let expiresIn: TimeInterval

        enum CodingKeys: String, CodingKey {
            case accessToken = "access_token"
            case refreshToken = "refresh_token"
            case expiresIn = "expires_in"
        }
    }

    private struct ErrorResponse: Decodable {
        let error: String
    }

    private struct OAuthError: Error {
        let code: String
    }

    private let provider = ChatProvider.openCodeGo
    private let session: URLSession
    private let consoleBase = URL(string: "https://opencode.ai/console")!
    /// 不冒充官方 CLI：OpenClaw 也是用自己的 client id 走同一套设备码流程。
    private let clientID = "feral"
    private let oauthAccount = "OPENCODE_OAUTH"
    private var refreshTask: Task<String, Error>?

    init(session: URLSession = .shared) {
        self.session = session
    }

    /// 有 OAuth 凭据就算已登录；access token 过期也能靠 refresh 续上。
    func isSignedIn() -> Bool {
        (try? loadCredential()) != nil
    }

    func startSignIn() async throws -> DeviceCode {
        let body = try JSONEncoder().encode(DeviceCodeRequest(clientID: clientID, supportsOrgScope: true))
        let (data, status) = try await post(path: "auth/device/code", body: body)
        guard status == 200 else { throw Failure.invalidResponse }
        let response = try decode(DeviceCodeResponse.self, from: data)
        guard let url = URL(string: response.verificationUriComplete, relativeTo: consoleBase)?.absoluteURL else {
            throw Failure.invalidResponse
        }
        return DeviceCode(
            deviceCode: response.deviceCode,
            userCode: response.userCode,
            verificationURL: url,
            expiresAt: Date().addingTimeInterval(response.expiresIn),
            interval: max(1, response.interval)
        )
    }

    /// 轮询到用户在浏览器里批准为止。`Task` 取消会抛 `CancellationError`。
    func waitForApproval(_ device: DeviceCode) async throws -> Credential {
        var interval = device.interval
        while Date() < device.expiresAt {
            try await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
            try Task.checkCancellation()
            guard Date() < device.expiresAt else { break }
            do {
                let token = try await requestToken([
                    "grant_type": "urn:ietf:params:oauth:grant-type:device_code",
                    "device_code": device.deviceCode,
                ])
                return try store(token)
            } catch let error as OAuthError {
                switch error.code {
                case "authorization_pending": continue
                case "slow_down": interval += 5
                case "access_denied": throw Failure.denied
                case "expired_token": throw Failure.expired
                default: throw Failure.rejected(error.code)
                }
            }
        }
        throw Failure.expired
    }

    /// 返回可用的 access token；没登录过 OAuth 时返回 nil，走手动 API Key。
    /// 快过期（60 秒内）就先刷新，并把新 token 写回运行时读的那条钥匙串记录。
    func validAccessToken() async throws -> String? {
        guard let credential = try loadCredential() else { return nil }
        if credential.expiresAt.timeIntervalSinceNow > 60 {
            try storeAccessToken(credential.access)
            return credential.access
        }
        if let refreshTask {
            return try await refreshTask.value
        }
        let task = Task { try await self.refresh(credential) }
        refreshTask = task
        defer { refreshTask = nil }
        return try await task.value
    }

    /// App 装配前确保 OAuth 凭据还能用；失败时抛出可读原因。
    func prepareForRequests() async throws {
        _ = try await validAccessToken()
    }

    /// 手动保存 API Key 时只丢掉 OAuth 记录，别把刚存的 Key 又清了。
    func forgetCredential() {
        refreshTask?.cancel()
        refreshTask = nil
        try? KeychainStore.delete(service: provider.keychainService, account: oauthAccount)
    }

    /// 退出登录：OAuth 记录和运行时用的 access token 一起删。
    func signOut() {
        refreshTask?.cancel()
        refreshTask = nil
        try? KeychainStore.delete(service: provider.keychainService, account: oauthAccount)
        try? ChatKeyStore.clear(provider: provider)
    }

    private func refresh(_ credential: Credential) async throws -> String {
        do {
            let token = try await requestToken([
                "grant_type": "refresh_token",
                "refresh_token": credential.refresh,
            ])
            return try store(token).access
        } catch let error as OAuthError where error.code == "invalid_grant" {
            // refresh token 已被撤销或过期：清掉本地凭据，让界面回到未登录。
            forgetCredential()
            try? ChatKeyStore.clear(provider: provider)
            throw Failure.notSignedIn
        }
    }

    private func requestToken(_ fields: [String: String]) async throws -> TokenResponse {
        var body = fields
        body["client_id"] = clientID
        let data = try JSONEncoder().encode(body)
        let (responseData, status) = try await post(path: "auth/device/token", body: data)
        if let token = try? decode(TokenResponse.self, from: responseData) {
            return token
        }
        if let error = try? decode(ErrorResponse.self, from: responseData) {
            throw OAuthError(code: error.error)
        }
        throw status == 200 ? Failure.invalidResponse : Failure.rejected("HTTP \(status)")
    }

    private func store(_ token: TokenResponse) throws -> Credential {
        let credential = Credential(
            access: token.accessToken,
            refresh: token.refreshToken,
            expiresAt: Date().addingTimeInterval(token.expiresIn)
        )
        let data = try JSONEncoder().encode(credential)
        guard let json = String(data: data, encoding: .utf8) else {
            throw Failure.invalidResponse
        }
        try KeychainStore.write(
            json,
            service: provider.keychainService,
            account: oauthAccount
        )
        try storeAccessToken(credential.access)
        return credential
    }

    private func storeAccessToken(_ token: String) throws {
        let current = try KeychainStore.read(
            service: provider.keychainService,
            account: provider.credentialKey
        )
        if current != token {
            try ChatKeyStore.save(token, provider: provider)
        }
    }

    private func loadCredential() throws -> Credential? {
        guard let json = try KeychainStore.read(
            service: provider.keychainService,
            account: oauthAccount
        ), !json.isEmpty else { return nil }
        guard let data = json.data(using: .utf8),
              let credential = try? JSONDecoder().decode(Credential.self, from: data),
              !credential.access.isEmpty,
              !credential.refresh.isEmpty else {
            return nil
        }
        return credential
    }

    private func post(path: String, body: Data) async throws -> (Data, Int) {
        var request = URLRequest(url: consoleBase.appendingPathComponent(path))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = body
        request.timeoutInterval = 30
        do {
            let (data, response) = try await session.data(for: request)
            return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
        } catch {
            throw Failure.rejected(error.localizedDescription)
        }
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw Failure.invalidResponse
        }
    }

    private struct DeviceCodeRequest: Encodable {
        let clientID: String
        let supportsOrgScope: Bool

        enum CodingKeys: String, CodingKey {
            case clientID = "client_id"
            case supportsOrgScope = "supports_org_scope"
        }
    }
}

extension OpenCodeAuth: OpenCodeAuthenticating {}
