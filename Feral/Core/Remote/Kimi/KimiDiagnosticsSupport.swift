import Foundation

enum KimiMetaGateError: LocalizedError, Equatable, Sendable {
    case productMissing
    case unsupportedProduct(String)
    case kapMissing
    case kapUnsupported(String)
    case versionMissing
    case versionInvalid(String)
    case versionTooOld(String)

    var errorDescription: String? {
        switch self {
        case .productMissing: "Kimi /meta 未返回产品标识（product）。"
        case let .unsupportedProduct(value): "这台设备返回的产品是「\(value)」，不是 Kimi Code。"
        case .kapMissing: "Kimi /meta 未返回 KAP 协议版本，需要 KAP 1.x。"
        case let .kapUnsupported(value): "KAP 协议版本为 \(value)，当前仅支持 1.x。"
        case .versionMissing: "Kimi /meta 未返回 server_version，无法确认 Kimi Code 版本门控。"
        case let .versionInvalid(value): "Kimi Code 版本号 \(value) 无法识别，要求 ≥ 2.7。"
        case let .versionTooOld(value): "电脑上的 Kimi Code 版本为 \(value)（要求 ≥ 2.7），请升级后重试。"
        }
    }
}

enum KimiLayerKind: Equatable {
    case ok, failed, pending, blocked
}

struct KimiLayerReport: Equatable, Identifiable {
    var id: Int
    var title: String
    var kind: KimiLayerKind
    var detail: String
    var needsRepair = false
}

nonisolated enum KimiLayerBuilder {
    static func build(
        metaResult: Result<RemoteServerInfo, any Error>,
        rttSamples: [TimeInterval],
        devicesResult: Result<KimiDeviceList, any Error>,
        deviceID: String?,
        live: KimiLiveStatus
    ) -> [KimiLayerReport] {
        let network = networkLayer(metaResult)
        let relay = relayLayer(metaResult)
        let token = tokenLayer(metaResult)
        let device = deviceLayer(devicesResult, deviceID: deviceID, metaResult: metaResult)
        let meta = metaLayer(metaResult, rttSamples: rttSamples)
        let ws = wsLayer(live)
        return [network, relay, token, device, meta, ws]
    }

    private static func networkLayer(_ result: Result<RemoteServerInfo, any Error>) -> KimiLayerReport {
        switch result {
        case .success:
            return KimiLayerReport(id: 0, title: "本机网络", kind: .ok, detail: "由连接结果推断：可用")
        case let .failure(error):
            if error is KimiMetaGateError {
                return KimiLayerReport(id: 0, title: "本机网络", kind: .ok, detail: "由连接结果推断：已收到 meta")
            }
            if urlCode(error) == URLError.Code.notConnectedToInternet.rawValue {
                return KimiLayerReport(id: 0, title: "本机网络", kind: .failed, detail: "手机当前没有联网")
            }
            return KimiLayerReport(id: 0, title: "本机网络", kind: .pending, detail: "由连接结果推断：与 relay 同时失败，未单独确认")
        }
    }

    private static func relayLayer(_ result: Result<RemoteServerInfo, any Error>) -> KimiLayerReport {
        switch result {
        case .success:
            return KimiLayerReport(id: 1, title: "官方 relay", kind: .ok, detail: "relay 隧道响应成功")
        case let .failure(error):
            if error is KimiMetaGateError {
                return KimiLayerReport(id: 1, title: "官方 relay", kind: .ok, detail: "relay 已返回 meta 响应")
            }
            if let remote = error as? RemoteError, remote.urlErrorCode == nil {
                return KimiLayerReport(id: 1, title: "官方 relay", kind: .ok, detail: "已收到远端响应：\(remote.message)")
            }
            return KimiLayerReport(id: 1, title: "官方 relay", kind: .failed, detail: error.localizedDescription)
        }
    }

    private static func tokenLayer(_ result: Result<RemoteServerInfo, any Error>) -> KimiLayerReport {
        switch result {
        case .success:
            return KimiLayerReport(id: 2, title: "OAuth token", kind: .ok, detail: "登录凭证可用")
        case let .failure(error):
            if (error as? RemoteError)?.statusCode == 401 {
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
        metaResult: Result<RemoteServerInfo, any Error>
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
        _ result: Result<RemoteServerInfo, any Error>, rttSamples: [TimeInterval]
    ) -> KimiLayerReport {
        switch result {
        case let .success(info):
            var detail = "Kimi \(info.version) · KAP \(info.kapVersion ?? "-")"
            if let last = rttSamples.last { detail += String(format: " · 往返 %.0f ms", last) }
            if let mean = RemoteRTTHistory.mean(rttSamples) { detail += String(format: "（均值 %.0f）", mean) }
            return KimiLayerReport(id: 4, title: "KAP 与版本门", kind: .ok, detail: detail)
        case let .failure(error):
            if let gate = error as? KimiMetaGateError {
                return KimiLayerReport(id: 4, title: "KAP 与版本门", kind: .failed, detail: gate.localizedDescription)
            }
            if urlCode(error) != nil || (error as? RemoteError)?.statusCode == 401 {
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

    private static func urlCode(_ error: any Error) -> Int? {
        if let urlError = error as? URLError { return urlError.code.rawValue }
        return (error as? RemoteError)?.urlErrorCode
    }
}
