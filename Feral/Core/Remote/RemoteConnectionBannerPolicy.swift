import Foundation

nonisolated enum RemoteConnectionBannerPolicy {
    static let graceSeconds: TimeInterval = 2.5

    static func visiblePhase(
        phase: RemoteMonitorStore.Phase,
        connectedOnce: Bool,
        outageElapsed: TimeInterval?,
        grace: TimeInterval = graceSeconds
    ) -> RemoteMonitorStore.Phase? {
        switch phase {
        case .idle, .connected: return nil
        case .unauthorized: return .unauthorized
        case .connecting, .disconnected:
            guard connectedOnce else { return phase }
            guard let outageElapsed, outageElapsed >= grace else { return nil }
            return phase
        }
    }
}

enum OCProbeFailureKind: Equatable {
    case dns, offline, tcp, timeout, tls, ats, http401, http, other
}

struct OCProbeFailureSummary: Equatable {
    var kind: OCProbeFailureKind
    var message: String
    var needsRepair: Bool
}

nonisolated enum OCProbeClassifier {
    static func summary(error: any Error, address: String) -> OCProbeFailureSummary {
        let code = urlCode(error)
        if let kind = kind(forURLCode: code) {
            var message = message(for: kind)
            if code == URLError.Code.appTransportSecurityRequiresSecureConnection.rawValue {
                message = "被系统 ATS 拦截明文 HTTP，请改用 HTTPS 或允许的地址。"
            }
            if isTailscale(address), [.dns, .tcp, .timeout, .offline].contains(kind) {
                message += " 请确认 Tailscale 已开启且已连接。"
            }
            return OCProbeFailureSummary(kind: kind, message: message, needsRepair: false)
        }
        if let remote = error as? RemoteError {
            if remote.statusCode == 401 {
                return OCProbeFailureSummary(
                    kind: .http401, message: "登录失效，请重新配对。",
                    needsRepair: true
                )
            }
            if let status = remote.statusCode, remote.code == nil {
                return OCProbeFailureSummary(
                    kind: .http, message: "HTTP \(status)：\(remote.message)",
                    needsRepair: false
                )
            }
        }
        return OCProbeFailureSummary(
            kind: .other,
            message: (error as? RemoteError)?.message ?? error.localizedDescription,
            needsRepair: false
        )
    }

    private static func urlCode(_ error: any Error) -> Int? {
        if let urlError = error as? URLError { return urlError.code.rawValue }
        return (error as? RemoteError)?.urlErrorCode
    }

    private static func kind(forURLCode code: Int?) -> OCProbeFailureKind? {
        guard let code else { return nil }
        let map: [Int: OCProbeFailureKind] = [
            URLError.Code.cannotFindHost.rawValue: .dns,
            URLError.Code.dnsLookupFailed.rawValue: .dns,
            URLError.Code.notConnectedToInternet.rawValue: .offline,
            URLError.Code.cannotConnectToHost.rawValue: .tcp,
            URLError.Code.networkConnectionLost.rawValue: .tcp,
            URLError.Code.timedOut.rawValue: .timeout,
            URLError.Code.secureConnectionFailed.rawValue: .tls,
            URLError.Code.serverCertificateUntrusted.rawValue: .tls,
            URLError.Code.serverCertificateHasBadDate.rawValue: .tls,
            URLError.Code.serverCertificateHasUnknownRoot.rawValue: .tls,
            URLError.Code.appTransportSecurityRequiresSecureConnection.rawValue: .ats,
        ]
        return map[code]
    }

    private static func message(for kind: OCProbeFailureKind) -> String {
        switch kind {
        case .dns: "域名解析失败（DNS），请检查地址拼写或 DNS 网络。"
        case .offline: "手机当前没有联网。"
        case .tcp: "无法连接主机，可能端口未开放或主机不可达。"
        case .timeout: "连接超时，目标可能不在线或链路拥塞。"
        case .tls: "TLS 或证书校验失败，请检查证书与地址协议。"
        case .ats: "明文请求被系统限制。"
        case .http401: "登录失效。"
        case .http: "HTTP 请求失败。"
        case .other: "连接失败。"
        }
    }

    private static func isTailscale(_ address: String) -> Bool {
        (URL(string: address)?.host ?? "").lowercased().hasSuffix(".ts.net")
    }
}

nonisolated enum RemoteRTTHistory {
    static func recording(
        _ sample: TimeInterval?, in samples: [String: [TimeInterval]], for address: String
    ) -> [String: [TimeInterval]] {
        guard let sample else { return samples }
        var result = samples
        result[address] = Array(((result[address] ?? []) + [sample]).suffix(5))
        return result
    }

    static func mean(_ samples: [TimeInterval]) -> TimeInterval? {
        guard !samples.isEmpty else { return nil }
        return samples.reduce(0, +) / Double(samples.count)
    }
}
