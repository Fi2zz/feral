import Foundation

/// Kimi OAuth 与 relay 的固定端点。client_id 是 CLI 使用的公开设备码客户端。
nonisolated enum KimiRelay {
    static let origin = "https://code-rc.kimi.com"
    static let authOrigin = "https://auth.kimi.com"
    static let oauthClientID = "17e5f671-d194-4dfb-9706-5516cb48c098"

    /// 纵深防御：任何发往 relay 的地址都只允许官方 HTTPS origin。
    static func isOfficial(_ url: URL) -> Bool {
        url.scheme == "https" && url.host?.lowercased() == "code-rc.kimi.com"
    }
}

nonisolated enum KimiAuthError: LocalizedError, Equatable {
    case notLoggedIn
    case invalidResponse
    case http(Int, String)
    case refreshFailed(String)

    var errorDescription: String? {
        switch self {
        case .notLoggedIn: "还没有登录 Kimi。"
        case .invalidResponse: "Kimi 登录响应缺少字段。"
        case let .http(status, body):
            body.isEmpty ? "Kimi 登录失败（HTTP \(status)）。" : body
        case let .refreshFailed(message): "Kimi 登录已失效：\(message)"
        }
    }
}

/// relay 与 KAP 的错误统一映射成 `RemoteError`。
nonisolated enum KimiError {
    static func map(status: Int, data: Data) -> RemoteError {
        let message = relayMessage(data) ?? envelopeMessage(data)
        let detail = message ?? "Kimi 请求失败（HTTP \(status)）。"

        if status == 404, detail.lowercased().contains("device tunnel is offline") {
            return RemoteError("设备离线，或电脑上已关闭远程控制。", statusCode: 404)
        }
        if status == 401 {
            return RemoteError("Kimi 登录已失效，请重新登录。", statusCode: 401)
        }
        if let code = envelopeCode(data) {
            switch code {
            case 40101:
                return RemoteError("Kimi 登录已失效，请重新登录。", statusCode: 401)
            case 40401:
                return RemoteError(detail, statusCode: 404)
            case 40901, 40931:
                return RemoteError(detail, statusCode: 409)
            case 40001, 40927:
                return RemoteError(detail, statusCode: 400)
            default:
                break
            }
        }
        if status == 413 {
            return RemoteError("文件太大，relay 限制约 10 MiB / 30 秒。", statusCode: 413)
        }
        return RemoteError(detail, statusCode: status)
    }

    private static func relayMessage(_ data: Data) -> String? {
        struct Payload: Decodable {
            struct Error: Decodable { var message: String? }
            var error: Error?
        }
        return (try? JSONDecoder().decode(Payload.self, from: data))?.error?.message
    }

    private static func envelopeCode(_ data: Data) -> Int? {
        struct Payload: Decodable { var code: Int? }
        return (try? JSONDecoder().decode(Payload.self, from: data))?.code
    }

    private static func envelopeMessage(_ data: Data) -> String? {
        struct Payload: Decodable {
            var code: Int?
            var msg: String?
        }
        return (try? JSONDecoder().decode(Payload.self, from: data))?.msg
    }
}
