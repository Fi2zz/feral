import Foundation

/// Kimi Code 订阅额度。新版接口给 `usages.*.used_ratio`，旧版给 `usage` + `limits[]`；
/// 每一档都独立可选，坏掉一档不影响其他档。
nonisolated struct KimiCodeUsage: Decodable, Equatable, Sendable {
    struct Window: Equatable, Sendable {
        let usedFraction: Double
        let resetsAt: Date?

        var clampedFraction: Double { min(max(usedFraction, 0), 1) }
    }

    let fiveHour: Window?
    let weekly: Window?
    let monthTotal: Window?

    private enum CodingKeys: String, CodingKey {
        case usages
        case usage
        case limits
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)

        let newUsages: NewUsages?
        do {
            newUsages = try container.decodeIfPresent(NewUsages.self, forKey: .usages)
        } catch {
            newUsages = nil
        }

        let legacyUsage: LegacyWindow?
        do {
            legacyUsage = try container.decodeIfPresent(LegacyWindow.self, forKey: .usage)
        } catch {
            legacyUsage = nil
        }

        let legacyLimits: [LegacyLimit]?
        do {
            legacyLimits = try container.decodeIfPresent([LegacyLimit].self, forKey: .limits)
        } catch {
            legacyLimits = nil
        }

        let legacyFiveHour = legacyLimits?
            .first(where: \.isFiveHour)?
            .detail?
            .window

        fiveHour = newUsages?.limit5h?.window ?? legacyFiveHour
        weekly = newUsages?.limit7d?.window ?? legacyUsage?.window
        monthTotal = newUsages?.monthTotal?.window
    }
}

enum KimiUsageError: LocalizedError, Equatable {
    case notLoggedIn
    case unauthorized
    case unsupported
    case frozen
    case http(Int)
    case invalidResponse
    case transport(String)

    var errorDescription: String? {
        switch self {
        case .notLoggedIn: "登录 Kimi 后可查看用量。"
        case .unauthorized: "Kimi 登录已失效，请重新登录。"
        case .unsupported: "当前账号没有可显示的 Kimi Code 额度。"
        case .frozen: "本月额度已冻结，额度重置或升级后可恢复。"
        case .http(let status): "读取 Kimi 用量失败（HTTP \(status)）。"
        case .invalidResponse: "Kimi 返回的用量数据看不懂，请稍后再试。"
        case .transport(let message): "读取 Kimi 用量失败：\(message)"
        }
    }
}

nonisolated struct KimiUsageClient: Sendable {
    typealias CredentialProvider = @Sendable (_ forceRefresh: Bool) async throws -> String

    static let endpoint = URL(string: "https://api.kimi.com/coding/v1/usages")!

    var session: URLSession = .shared
    private let credential: CredentialProvider?

    init(session: URLSession = .shared, credential: CredentialProvider? = nil) {
        self.session = session
        self.credential = credential
    }

    /// 界面入口：自己找 access token；401 时强制刷新一次再重试。
    func fetch() async throws -> KimiCodeUsage {
        let token = try await resolveToken(forceRefresh: false)
        do {
            return try await fetch(token: token)
        } catch KimiUsageError.unauthorized {
            let refreshed = try await resolveToken(forceRefresh: true)
            return try await fetch(token: refreshed)
        }
    }

    /// 测试入口：token 由调用方给，不碰钥匙串，也不自动重试。
    func fetch(token: String) async throws -> KimiCodeUsage {
        let data = try await requestData(token: token)
        guard let usage = try? JSONDecoder().decode(KimiCodeUsage.self, from: data) else {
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

    private func requestData(token: String) async throws -> Data {
        var request = URLRequest(url: Self.endpoint)
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Feral/0.1.0", forHTTPHeaderField: "User-Agent")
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
        case 401:
            throw KimiUsageError.unauthorized
        case 403:
            if String(decoding: data, as: UTF8.self).contains("access_terminated_error") {
                throw KimiUsageError.frozen
            }
            throw KimiUsageError.unauthorized
        case 404:
            throw KimiUsageError.unsupported
        default:
            throw KimiUsageError.http(http.statusCode)
        }
        return data
    }
}

// MARK: - 响应解码

private nonisolated struct NewUsages: Decodable {
    let limit5h: NewWindow?
    let limit7d: NewWindow?
    let monthTotal: NewWindow?

    private enum CodingKeys: String, CodingKey {
        case limit5h = "limit_5h"
        case limit7d = "limit_7d"
        case monthTotal = "limit_month_total"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        limit5h = (try? container.decodeIfPresent(NewWindow.self, forKey: .limit5h)) ?? nil
        limit7d = (try? container.decodeIfPresent(NewWindow.self, forKey: .limit7d)) ?? nil
        monthTotal = (try? container.decodeIfPresent(NewWindow.self, forKey: .monthTotal)) ?? nil
    }
}

private nonisolated struct NewWindow: Decodable {
    let usedRatio: Double
    let resetsAt: Date?

    private enum CodingKeys: String, CodingKey {
        case usedRatio = "used_ratio"
        case resetsAt = "reset_time"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        usedRatio = try Self.double(from: container, forKey: .usedRatio)
        if let raw = try? container.decodeIfPresent(String.self, forKey: .resetsAt) {
            resetsAt = KimiDate.optional(raw)
        } else {
            resetsAt = nil
        }
    }

    var window: KimiCodeUsage.Window {
        KimiCodeUsage.Window(usedFraction: usedRatio, resetsAt: resetsAt)
    }

    private static func double(
        from container: KeyedDecodingContainer<CodingKeys>,
        forKey key: CodingKeys
    ) throws -> Double {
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
        throw DecodingError.dataCorruptedError(
            forKey: key,
            in: container,
            debugDescription: "missing number"
        )
    }
}

private nonisolated struct LegacyWindow: Decodable {
    let limit: Int?
    let used: Int?
    let remaining: Int?
    let resetsAt: Date?

    private enum CodingKeys: String, CodingKey {
        case limit
        case used
        case remaining
        case resetsAt = "resetTime"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        limit = Self.integer(from: container, forKey: .limit)
        used = Self.integer(from: container, forKey: .used)
        remaining = Self.integer(from: container, forKey: .remaining)
        if let raw = try? container.decodeIfPresent(String.self, forKey: .resetsAt) {
            resetsAt = KimiDate.optional(raw)
        } else {
            resetsAt = nil
        }
    }

    var window: KimiCodeUsage.Window? {
        guard let limit, limit > 0 else { return nil }
        let fraction: Double
        if let used {
            fraction = Double(used) / Double(limit)
        } else if let remaining {
            fraction = Double(limit - remaining) / Double(limit)
        } else {
            return nil
        }
        return KimiCodeUsage.Window(usedFraction: fraction, resetsAt: resetsAt)
    }

    private static func integer(
        from container: KeyedDecodingContainer<CodingKeys>,
        forKey key: CodingKeys
    ) -> Int? {
        if let value = try? container.decode(Int.self, forKey: key) {
            return value
        }
        if let value = try? container.decode(Double.self, forKey: key) {
            return Int(value)
        }
        if let raw = try? container.decode(String.self, forKey: key) {
            if let value = Int(raw) {
                return value
            }
            if let value = Double(raw) {
                return Int(value)
            }
        }
        return nil
    }
}

private nonisolated struct LegacyLimit: Decodable {
    let window: Window?
    let detail: LegacyWindow?

    private enum CodingKeys: String, CodingKey {
        case window
        case detail
    }

    var isFiveHour: Bool {
        window?.duration == 300
            && (window?.timeUnit?.uppercased().contains("MINUTE") ?? false)
    }

    nonisolated struct Window: Decodable {
        let duration: Int?
        let timeUnit: String?

        private enum CodingKeys: String, CodingKey {
            case duration
            case timeUnit
        }
    }
}
