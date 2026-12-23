import Foundation
import KimiKit

// 桥接类型别名：让 Feral 内既有引用点直接解析到 KimiKit 或新桥接客户端。
typealias KimiClient = KimiBridgeClient
typealias KimiSubagentKey = KimiKit.KimiSubagentKey
typealias KimiSwarmCommand = KimiKit.KimiSwarmCommand
typealias KimiCapabilities = KimiKit.KimiCapabilities
typealias KimiLiveStatus = KimiKit.KimiLiveStatus
typealias KimiLiveConfiguration = KimiKit.KimiLiveConfiguration
typealias KimiDevice = KimiKit.KimiDevice
typealias KimiDeviceList = KimiKit.KimiDeviceList
typealias KimiCredential = KimiKit.KimiCredential
typealias KimiCredentialStore = KimiKit.KimiCredentialStore
typealias KeychainKimiCredentialStore = KimiKit.KeychainKimiCredentialStore
typealias KimiAuthError = KimiKit.KimiAuthError
typealias KimiAuthHTTP = KimiKit.KimiAuthHTTP
typealias URLSessionKimiAuthHTTP = KimiKit.URLSessionKimiAuthHTTP
typealias KimiAuthStore = KimiKit.KimiAuthStore
typealias KimiDeviceIdentity = KimiKit.KimiDeviceIdentity
typealias KimiDeviceAuthorization = KimiKit.KimiDeviceAuthorization
typealias KimiPollResult = KimiKit.KimiPollResult
typealias KimiMetaGateError = KimiKit.KimiMetaGateError
typealias KimiLayerKind = KimiKit.KimiLayerKind
typealias KimiLayerReport = KimiKit.KimiLayerReport
typealias KimiLayerBuilder = KimiKit.KimiLayerBuilder
typealias KimiUsageError = KimiKit.KimiUsageError
typealias KimiError = KimiKit.KimiError
typealias KimiRelay = KimiKit.KimiRelay
typealias KimiTransport = KimiKit.KimiTransport
typealias URLSessionWebSocketTransport = KimiKit.URLSessionWebSocketTransport
typealias KimiSubagentSupport = KimiKit.KimiSubagentSupport
typealias KimiRemoteQR = KimiKit.KimiRemoteQR
typealias KimiQRPairingSession = KimiKit.KimiQRPairingSession
typealias KimiDirectLink = KimiKit.KimiDirectLink

extension KimiKit.KimiDirectLink {
    func server(token: String, name: String? = nil) -> RemoteServer {
        let info = serverInfo(token: token, name: name)
        return RemoteServer(
            id: info.id,
            name: info.name,
            url: info.url,
            token: info.token,
            provider: .kimiCode,
            deviceID: nil
        )
    }
}

/// 把 KimiKit 错误统一映射为 Feral `RemoteError`。
nonisolated enum KimiBridgeError {
    /// 取消一律归一为 `CancellationError`；throwing 调用方在映射前先检查它。
    static func isCancellation(_ error: any Error) -> Bool {
        if error is CancellationError { return true }
        if let urlError = error as? URLError, urlError.code == .cancelled { return true }
        if let authError = error as? KimiKit.KimiAuthError, authError == .cancelled { return true }
        return false
    }

    static func map(
        _ error: any Error,
        isDirect: Bool = false,
        urlErrorCode: Int? = nil
    ) -> RemoteError {
        if let remote = error as? RemoteError { return remote }
        if error is CancellationError {
            return RemoteError("操作已取消。", urlErrorCode: URLError.Code.cancelled.rawValue)
        }
        if let error = error as? URLError {
            return RemoteError(
                error.localizedDescription,
                urlErrorCode: urlErrorCode ?? error.code.rawValue
            )
        }

        if let ke = error as? KimiKit.KimiError {
            let status: Int? = ke.semanticStatus > 0
                ? ke.semanticStatus
                : (ke.httpStatus > 0 ? ke.httpStatus : nil)
            let code = ke.code
            let endpointUnavailable = ke.kind == .endpointUnavailable
            let details = ke.detailsJSON
            let errorData = ke.dataJSON

            if isDirect, status == 401 || ke.httpStatus == 401 || code == 40101 {
                return RemoteError(
                    "隧道 token 无效或已轮换。",
                    statusCode: 401, code: code,
                    detailsJSON: details, errorDataJSON: errorData
                )
            }
            if ke.kind == .authExpired || code == 40101 {
                return RemoteError(
                    "Kimi 登录已失效，请重新登录。",
                    statusCode: 401, code: code,
                    detailsJSON: details, errorDataJSON: errorData
                )
            }
            if ke.kind == .relayOffline {
                return RemoteError(
                    "设备离线，或电脑上已关闭远程控制。",
                    statusCode: status ?? 404, code: code,
                    detailsJSON: details, errorDataJSON: errorData
                )
            }
            if ke.kind == .uploadTooLarge || ke.httpStatus == 413 || code == 41301 {
                let text = isDirect
                    ? "文件过大，Kimi 不支持上传。"
                    : "文件过大，Kimi 不支持上传；relay 限制约 10 MiB / 30 秒。"
                return RemoteError(
                    text,
                    statusCode: 413, code: code,
                    detailsJSON: details, errorDataJSON: errorData
                )
            }
            if ke.httpStatus == 0, code == nil {
                let transportCode: Int? = urlErrorCode
                    ?? (ke.message.contains("超时") ? URLError.Code.timedOut.rawValue : nil)
                return RemoteError(
                    ke.message,
                    statusCode: nil, code: nil,
                    urlErrorCode: transportCode,
                    endpointUnavailable: false,
                    detailsJSON: details, errorDataJSON: errorData
                )
            }

            let message = code.flatMap { KimiGoalLogic.errorMessage(for: $0) } ?? ke.message
            return RemoteError(
                message,
                statusCode: status,
                code: code,
                endpointUnavailable: endpointUnavailable,
                detailsJSON: details,
                errorDataJSON: errorData
            )
        }

        if let authError = error as? KimiKit.KimiAuthError {
            switch authError {
            case .notLoggedIn, .unauthorized, .expiredToken, .refreshFailed:
                return RemoteError("Kimi 登录已失效，请重新登录。", statusCode: 401)
            case let .http(status):
                return RemoteError(authError.errorDescription ?? "Kimi 登录失败", statusCode: status)
            default:
                return RemoteError(authError.errorDescription ?? authError.localizedDescription)
            }
        }

        if let gateError = error as? KimiMetaGateError {
            return RemoteError(gateError.errorDescription ?? gateError.localizedDescription)
        }

        return RemoteError(error.localizedDescription)
    }

    static func envelopeMap(status: Int, data: Data) -> RemoteError {
        map(
            KimiKit.KimiError.fromHTTP(httpStatus: status, body: data, endpoint: nil),
            isDirect: false,
            urlErrorCode: nil
        )
    }
}

extension KimiKit.KimiError {
    /// 兼容旧 Feral 纯函数错误映射测试入口（返回 Feral `RemoteError`）。
    static func map(status: Int, data: Data) -> RemoteError {
        KimiBridgeError.envelopeMap(status: status, data: data)
    }
}

nonisolated enum KimiScope {
    /// 按最后一个 `::` 拆出纯根 sessionID 与纯 agentID（`s::main` 也正确拆为 `(s, main)`）。
    static func split(_ value: String) -> (root: String, agent: String) {
        if let range = value.range(of: "::", options: .backwards) {
            let root = String(value[..<range.lowerBound])
            let tail = String(value[range.upperBound...])
            if !root.isEmpty, !tail.isEmpty { return (root, tail) }
            if !root.isEmpty { return (root, "main") }
        }
        return (value, "main")
    }

    static func root(_ value: String) -> String { split(value).root }

    /// 提取纯 agentID（仅当值本身含 `::` 时取最后一段；普通 agentID 原样返回）。
    static func pureAgent(_ value: String) -> String {
        if let range = value.range(of: "::", options: .backwards) {
            let tail = String(value[range.upperBound...])
            return tail.isEmpty ? value : tail
        }
        return value
    }

    static func nonBlank(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
