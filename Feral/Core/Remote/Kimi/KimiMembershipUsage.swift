import Foundation

/// Kimi 会员用量。桌面端 `GetSubscriptionStats` 返回 5 小时 / 7 天 / 月度余额，
/// 月度在 `subscriptionBalance.amountUsedRatio`。
nonisolated struct KimiMembershipUsage: Equatable, Sendable {
    struct Window: Equatable, Sendable {
        let usedFraction: Double
        let resetsAt: Date?

        var clampedFraction: Double { min(max(usedFraction, 0), 1) }
    }

    let fiveHour: Window?
    let weekly: Window?
    let monthly: Window?
}

nonisolated struct KimiMembershipUsageClient: Sendable {
    typealias CredentialProvider = @Sendable (_ forceRefresh: Bool) async throws -> String

    static let endpoint = URL(
        string: "https://www.kimi.com/apiv2/kimi.gateway.membership.v2.MembershipService/GetSubscriptionStats"
    )!

    var session: URLSession = .shared
    private let credential: CredentialProvider?

    init(session: URLSession = .shared, credential: CredentialProvider? = nil) {
        self.session = session
        self.credential = credential
    }

    func fetch() async throws -> KimiMembershipUsage {
        let token = try await resolveToken(forceRefresh: false)
        do {
            return try await fetch(token: token)
        } catch KimiUsageError.unauthorized {
            let refreshed = try await resolveToken(forceRefresh: true)
            return try await fetch(token: refreshed)
        }
    }

    func fetch(token: String) async throws -> KimiMembershipUsage {
        do {
            return try await request(token: token, body: #"{"mute_notice":false}"#)
        } catch KimiUsageError.http(400) {
            // Connect JSON 解析器对字段名兼容不一，proto 字段名失败时换 camelCase。
            return try await request(token: token, body: #"{"muteNotice":false}"#)
        }
    }

    private func request(token: String, body: String) async throws -> KimiMembershipUsage {
        var request = URLRequest(url: Self.endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("1", forHTTPHeaderField: "Connect-Protocol-Version")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("ios", forHTTPHeaderField: "x-msh-platform")
        request.setValue(Self.appVersion, forHTTPHeaderField: "x-msh-version")
        request.setValue(TimeZone.current.identifier, forHTTPHeaderField: "R-Timezone")
        request.setValue("zh-CN", forHTTPHeaderField: "X-Language")
        request.setValue(KimiDeviceIdentity.current, forHTTPHeaderField: "x-msh-device-id")
        request.setValue(UUID().uuidString, forHTTPHeaderField: "X-Traffic-Id")
        request.setValue("Feral/0.1.0", forHTTPHeaderField: "User-Agent")
        request.httpBody = Data(body.utf8)
        request.timeoutInterval = 30

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw KimiUsageError.transport(error.localizedDescription)
        }

        guard let http = response as? HTTPURLResponse else {
            throw KimiUsageError.invalidResponse
        }
        switch http.statusCode {
        case 200:
            break
        case 401, 403:
            throw KimiUsageError.unauthorized
        case 404:
            throw KimiUsageError.unsupported
        default:
            throw KimiUsageError.http(http.statusCode)
        }

        guard let usage = try? JSONDecoder().decode(KimiMembershipUsage.self, from: data) else {
            throw KimiUsageError.invalidResponse
        }
        return usage
    }

    private func resolveToken(forceRefresh: Bool) async throws -> String {
        do {
            if let credential {
                return try await credential(forceRefresh)
            }
            return try await KimiAuthStore.shared.accessToken(forceRefresh: forceRefresh)
        } catch KimiAuthError.notLoggedIn {
            throw KimiUsageError.notLoggedIn
        } catch {
            throw KimiUsageError.unauthorized
        }
    }

    private static var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"
    }
}

extension KimiMembershipUsage: Decodable {
    private enum CodingKeys: String, CodingKey {
        case ratelimit5h
        case ratelimit5hSnake = "ratelimit_5h"
        case ratelimit7d
        case ratelimit7dSnake = "ratelimit_7d"
        case subscriptionBalance
        case subscriptionBalanceSnake = "subscription_balance"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)

        let five = Self.decodeWindow(
            container,
            first: .ratelimit5h,
            second: .ratelimit5hSnake
        )
        let week = Self.decodeWindow(
            container,
            first: .ratelimit7d,
            second: .ratelimit7dSnake
        )
        let balance = Self.decodeBalance(container)

        fiveHour = five?.window
        weekly = week?.window
        monthly = balance?.window
    }

    private static func decodeWindow(
        _ container: KeyedDecodingContainer<CodingKeys>,
        first: CodingKeys,
        second: CodingKeys
    ) -> WindowPayload? {
        if let value = (try? container.decodeIfPresent(WindowPayload.self, forKey: first)) ?? nil {
            return value
        }
        return (try? container.decodeIfPresent(WindowPayload.self, forKey: second)) ?? nil
    }

    private static func decodeBalance(
        _ container: KeyedDecodingContainer<CodingKeys>
    ) -> BalancePayload? {
        if let value = (try? container.decodeIfPresent(BalancePayload.self, forKey: .subscriptionBalance)) ?? nil {
            return value
        }
        return (try? container.decodeIfPresent(BalancePayload.self, forKey: .subscriptionBalanceSnake)) ?? nil
    }
}

private nonisolated struct WindowPayload: Decodable {
    let enabled: Bool?
    let ratio: Double?
    let resetsAt: Date?

    private enum CodingKeys: String, CodingKey {
        case enabled
        case ratio
        case resetTime
        case resetTimeSnake = "reset_time"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        enabled = (try? container.decodeIfPresent(Bool.self, forKey: .enabled)) ?? nil
        ratio = Self.number(from: container, forKey: .ratio)
        let raw = (try? container.decodeIfPresent(String.self, forKey: .resetTime)) ?? nil
        let snake = (try? container.decodeIfPresent(String.self, forKey: .resetTimeSnake)) ?? nil
        resetsAt = KimiDate.optional(raw ?? snake)
    }

    var window: KimiMembershipUsage.Window? {
        guard enabled == true, let ratio else { return nil }
        return KimiMembershipUsage.Window(usedFraction: ratio, resetsAt: resetsAt)
    }

    private static func number(
        from container: KeyedDecodingContainer<CodingKeys>,
        forKey key: CodingKeys
    ) -> Double? {
        if let value = try? container.decode(Double.self, forKey: key) {
            return value
        }
        if let value = try? container.decode(Int.self, forKey: key) {
            return Double(value)
        }
        if let raw = try? container.decode(String.self, forKey: key),
           let value = Double(raw) {
            return value
        }
        return nil
    }
}

private nonisolated struct BalancePayload: Decodable {
    let amountUsedRatio: Double?
    let expireTime: Date?

    private enum CodingKeys: String, CodingKey {
        case amountUsedRatio
        case amountUsedRatioSnake = "amount_used_ratio"
        case expireTime
        case expireTimeSnake = "expire_time"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        amountUsedRatio = Self.number(from: container, forKey: .amountUsedRatio)
            ?? Self.number(from: container, forKey: .amountUsedRatioSnake)
        let raw = (try? container.decodeIfPresent(String.self, forKey: .expireTime)) ?? nil
        let snake = (try? container.decodeIfPresent(String.self, forKey: .expireTimeSnake)) ?? nil
        expireTime = KimiDate.optional(raw ?? snake)
    }

    var window: KimiMembershipUsage.Window? {
        guard let amountUsedRatio else { return nil }
        return KimiMembershipUsage.Window(usedFraction: amountUsedRatio, resetsAt: expireTime)
    }

    private static func number(
        from container: KeyedDecodingContainer<CodingKeys>,
        forKey key: CodingKeys
    ) -> Double? {
        if let value = try? container.decode(Double.self, forKey: key) {
            return value
        }
        if let value = try? container.decode(Int.self, forKey: key) {
            return Double(value)
        }
        if let raw = try? container.decode(String.self, forKey: key),
           let value = Double(raw) {
            return value
        }
        return nil
    }
}
