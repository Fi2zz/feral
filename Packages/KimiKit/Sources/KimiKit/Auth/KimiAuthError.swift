import Foundation

public enum KimiAuthError: Error, Equatable, Sendable, LocalizedError {
    case notLoggedIn
    case unauthorized
    case deviceAuthorizationPending
    case authorizationDeclined
    case expiredToken
    case cancelled
    case network(String)
    case server(String, Int?)
    case keychain(String)
    case http(Int)
    /// 保留 Feral 原有分类，兼容旧迁移代码与登录协调器。
    case invalidResponse
    case refreshFailed(String)

    public var errorDescription: String? {
        switch self {
        case .notLoggedIn:
            return "还没有登录 Kimi。"
        case .unauthorized:
            return "Kimi 登录已失效，请重新登录。"
        case .deviceAuthorizationPending:
            return "等待在网页确认授权。"
        case .authorizationDeclined:
            return "登录被拒绝。"
        case .expiredToken:
            return "授权已过期，请重新登录。"
        case .cancelled:
            return "登录已取消。"
        case let .network(message):
            let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "Kimi 登录网络连接失败，请稍后重试。" : trimmed
        case let .server(message, status):
            let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
            if let status { return "Kimi 登录失败（HTTP \(status)）。" }
            return "Kimi 登录服务繁忙，请稍后重试。"
        case let .keychain(message):
            let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "钥匙串读写失败。" : "钥匙串读写失败：\(trimmed)"
        case let .http(status):
            return "Kimi 登录失败（HTTP \(status)）。"
        case .invalidResponse:
            return "Kimi 登录响应缺少字段。"
        case let .refreshFailed(message):
            return "Kimi 登录已失效：\(message)"
        }
    }
}
