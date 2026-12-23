import Foundation

public enum KimiLayerKind: String, Sendable, Equatable, Codable {
    case ok, failed, pending, blocked
}

public struct KimiLayerReport: Sendable, Equatable, Identifiable, Codable {
    public var id: Int
    public var title: String
    public var kind: KimiLayerKind
    public var detail: String
    public var needsRepair: Bool

    public init(id: Int, title: String, kind: KimiLayerKind, detail: String, needsRepair: Bool = false) {
        self.id = id
        self.title = title
        self.kind = kind
        self.detail = detail
        self.needsRepair = needsRepair
    }
}

/// Kimi 连接诊断分层构建（纯函数，仅依赖包内类型）。
/// 原 6 层 id 固定为 0...5；传入 `authStatus` 时追加第 7 层 `id == 6`「电脑模型账号就绪」。
public enum KimiLayerBuilder {
    public static let modelAccountLayerID = 6

    public static func build(
        metaResult: Result<KimiMeta, any Error>,
        rttSamples: [TimeInterval] = [],
        devicesResult: Result<KimiDeviceList, any Error>,
        deviceID: String?,
        live: KimiLiveStatus,
        authStatus: KimiAuthServerStatus? = nil
    ) -> [KimiLayerReport] {
        var layers = [
            networkLayer(metaResult),
            relayLayer(metaResult),
            tokenLayer(metaResult),
            deviceLayer(devicesResult, deviceID: deviceID, metaResult: metaResult),
            metaLayer(metaResult, rttSamples: rttSamples),
            wsLayer(live),
        ]
        if let authStatus {
            layers.append(modelAccountLayer(status: authStatus))
        }
        return layers
    }

    /// 独立构建第 7 层「电脑模型账号就绪」，方便 UI 在 `/auth` 异步拉完后单独追加。
    public static func modelAccountLayer(
        authStatusResult: Result<KimiAuthServerStatus, any Error>
    ) -> KimiLayerReport {
        switch authStatusResult {
        case let .success(status):
            return modelAccountLayer(status: status)
        case let .failure(error):
            return KimiLayerReport(
                id: modelAccountLayerID,
                title: "电脑模型账号就绪",
                kind: .pending,
                detail: error.localizedDescription,
                needsRepair: false
            )
        }
    }

    public static func modelAccountLayer(status: KimiAuthServerStatus) -> KimiLayerReport {
        let managedStatus = status.managedProviderStatus?.lowercased()
        let badManaged = managedStatus.map {
            ["expired", "revoked", "unauthenticated"].contains($0)
        } ?? false

        if !status.modelsReady || badManaged {
            return KimiLayerReport(
                id: modelAccountLayerID,
                title: "电脑模型账号就绪",
                kind: .failed,
                detail: "电脑端模型账号未就绪，请在电脑上重新登录 Kimi Code",
                needsRepair: false
            )
        }

        let detail: String
        if managedStatus == "authenticated" {
            if let name = status.managedProviderName, !name.isEmpty {
                detail = "模型账号已就绪（\(name)）"
            } else {
                detail = "模型账号已就绪"
            }
        } else {
            // 第三方 / 自定义 provider 时 managed_provider 可能为 nil，以 modelsReady 为准
            detail = "模型服务已就绪（自定义/第三方 Provider）"
        }
        return KimiLayerReport(
            id: modelAccountLayerID,
            title: "电脑模型账号就绪",
            kind: .ok,
            detail: detail,
            needsRepair: false
        )
    }

    // MARK: - 原 6 层

    private static func networkLayer(_ result: Result<KimiMeta, any Error>) -> KimiLayerReport {
        switch result {
        case .success:
            return KimiLayerReport(id: 0, title: "本机网络", kind: .ok, detail: "由连接结果推断：可用")
        case let .failure(error):
            if error is KimiMetaGateError {
                return KimiLayerReport(id: 0, title: "本机网络", kind: .ok, detail: "由连接结果推断：已收到 meta")
            }
            if urlErrorCode(error) == URLError.Code.notConnectedToInternet.rawValue {
                return KimiLayerReport(id: 0, title: "本机网络", kind: .failed, detail: "手机当前没有联网")
            }
            return KimiLayerReport(id: 0, title: "本机网络", kind: .pending, detail: "由连接结果推断：与 relay 同时失败，未单独确认")
        }
    }

    private static func relayLayer(_ result: Result<KimiMeta, any Error>) -> KimiLayerReport {
        switch result {
        case .success:
            return KimiLayerReport(id: 1, title: "官方 relay", kind: .ok, detail: "relay 隧道响应成功")
        case let .failure(error):
            if error is KimiMetaGateError {
                return KimiLayerReport(id: 1, title: "官方 relay", kind: .ok, detail: "relay 已返回 meta 响应")
            }
            if let kimiError = error as? KimiError, !isTransportFailure(kimiError) {
                // 已收到 HTTP 状态码 / KAP 错误信封响应，说明隧道本身可达
                return KimiLayerReport(id: 1, title: "官方 relay", kind: .ok, detail: "已收到远端响应：\(kimiError.message)")
            }
            return KimiLayerReport(id: 1, title: "官方 relay", kind: .failed, detail: error.localizedDescription)
        }
    }

    private static func tokenLayer(_ result: Result<KimiMeta, any Error>) -> KimiLayerReport {
        switch result {
        case .success:
            return KimiLayerReport(id: 2, title: "OAuth token", kind: .ok, detail: "登录凭证可用")
        case let .failure(error):
            if isOAuthAuthFailure(error) {
                return KimiLayerReport(
                    id: 2, title: "OAuth token", kind: .failed,
                    detail: "Kimi 登录已过期，去重新登录", needsRepair: true
                )
            }
            if error is KimiMetaGateError {
                return KimiLayerReport(id: 2, title: "OAuth token", kind: .ok, detail: "已通过认证并返回 meta")
            }
            return KimiLayerReport(id: 2, title: "OAuth token", kind: .blocked, detail: "未测到（网络或设备层未通过）")
        }
    }

    private static func deviceLayer(
        _ result: Result<KimiDeviceList, any Error>, deviceID: String?,
        metaResult: Result<KimiMeta, any Error>
    ) -> KimiLayerReport {
        switch result {
        case let .success(list):
            guard let match = list.devices.first(where: { $0.deviceID == deviceID }) else {
                return KimiLayerReport(id: 3, title: "远端设备", kind: .failed, detail: "不在当前 Kimi 账号的设备列表中")
            }
            return KimiLayerReport(
                id: 3, title: "远端设备", kind: match.isOnline ? .ok : .failed,
                detail: match.isOnline ? "设备列表显示在线" : "这台 Kimi 电脑当前不在线或 Remote Control 未开启"
            )
        case let .failure(error):
            if case .success = metaResult {
                return KimiLayerReport(id: 3, title: "远端设备", kind: .ok, detail: "隧道已响应（设备列表查询失败）")
            }
            return KimiLayerReport(id: 3, title: "远端设备", kind: .pending, detail: error.localizedDescription)
        }
    }

    private static func metaLayer(
        _ result: Result<KimiMeta, any Error>, rttSamples: [TimeInterval]
    ) -> KimiLayerReport {
        switch result {
        case let .success(info):
            var detail = "Kimi \(info.serverVersion ?? "-") · KAP \(info.kimiAgentProtocolVersion ?? "-")"
            if let last = rttSamples.last {
                detail += String(format: " · 往返 %.0f ms", last)
            }
            if !rttSamples.isEmpty {
                let mean = rttSamples.reduce(0, +) / Double(rttSamples.count)
                detail += String(format: "（均值 %.0f）", mean)
            }
            return KimiLayerReport(id: 4, title: "KAP 与版本门", kind: .ok, detail: detail)
        case let .failure(error):
            if let gate = error as? KimiMetaGateError {
                return KimiLayerReport(id: 4, title: "KAP 与版本门", kind: .failed, detail: gate.localizedDescription)
            }
            if urlErrorCode(error) != nil || isOAuthAuthFailure(error) || isTransportFailure(error) {
                return KimiLayerReport(id: 4, title: "KAP 与版本门", kind: .blocked, detail: "未测到（前层阻断）")
            }
            return KimiLayerReport(id: 4, title: "KAP 与版本门", kind: .failed, detail: error.localizedDescription)
        }
    }

    private static func wsLayer(_ live: KimiLiveStatus) -> KimiLayerReport {
        if live.subscriptionAcknowledged {
            return KimiLayerReport(id: 5, title: "WS 订阅流", kind: .ok, detail: "已收到服务端帧且订阅已确认")
        }
        if live.lastFrameAt != nil {
            return KimiLayerReport(id: 5, title: "WS 订阅流", kind: .pending, detail: "已收到服务端帧，订阅仍待确认")
        }
        return KimiLayerReport(
            id: 5, title: "WS 订阅流", kind: live.openRequested ? .pending : .failed,
            detail: live.lastError ?? (live.openRequested ? "已发起连接，尚未收到服务端帧" : "WS 未连接")
        )
    }

    // MARK: - Error classifiers

    private static func urlErrorCode(_ error: any Error) -> Int? {
        if let urlError = error as? URLError {
            return urlError.code.rawValue
        }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain {
            return nsError.code
        }
        return nil
    }

    /// 纯传输层失败（未收到 HTTP 响应）：URLError、KimiHTTPClient 包装的 httpStatus==0/code==nil KimiError、KimiAuthError.network。
    private static func isTransportFailure(_ error: any Error) -> Bool {
        if urlErrorCode(error) != nil { return true }
        if let kimiError = error as? KimiError {
            return kimiError.httpStatus == 0 && kimiError.code == nil
        }
        if let authError = error as? KimiAuthError, case .network = authError {
            return true
        }
        return false
    }

    /// 用户 OAuth token 失效（排除 40110–40113 模型凭证错误，避免误引导手机重新登录）。
    private static func isOAuthAuthFailure(_ error: any Error) -> Bool {
        if let kimiError = error as? KimiError {
            if let code = kimiError.code, [40110, 40111, 40112, 40113].contains(code) { return false }
            if kimiError.kind == .modelAuthError || kimiError.kind == .modelNotResolved { return false }
            return kimiError.kind == .authExpired
                || kimiError.code == 40101
                || (kimiError.httpStatus == 401 && (kimiError.code == nil || kimiError.code == 40101))
        }
        if let authError = error as? KimiAuthError {
            switch authError {
            case .unauthorized, .expiredToken, .refreshFailed:
                return true
            case let .http(status):
                return status == 401
            default:
                return false
            }
        }
        return false
    }
}
