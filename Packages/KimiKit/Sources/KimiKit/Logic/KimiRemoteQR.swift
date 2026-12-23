import Foundation

/// `kimi rc` / 桌面版 Remote Control 二维码与设备深链（兼容 `.com` / `.ai` 官方域名）。
///
/// 支持：
/// - `https://code-rc.kimi.com/devices/<device_id>`（可带尾斜杠与 query `?rc=1...`）
/// - `https://code-rc.kimi.com/devices/<device_id>/sessions/<session_id>`（`sessionID` percent-decode）
/// - `https://code-rc.kimi.ai/...` 同格式。
public struct KimiRemoteQR: Equatable, Sendable {
    public var deviceID: String
    public var sessionID: String?

    public init(deviceID: String, sessionID: String? = nil) {
        self.deviceID = deviceID
        self.sessionID = sessionID
    }

    public static let invalidMessage = "这不是 Kimi Code 的二维码。在电脑上运行 `kimi rc`，扫描它显示的二维码。"

    private static let officialHosts: Set<String> = ["code-rc.kimi.com", "code-rc.kimi.ai"]

    public static func decode(_ text: String) -> KimiRemoteQR? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: trimmed),
              components.scheme?.lowercased() == "https",
              let host = components.host?.lowercased(),
              officialHosts.contains(host),
              components.user == nil,
              components.password == nil,
              components.port == nil,
              components.fragment == nil
        else { return nil }

        var path = components.percentEncodedPath
        guard path.hasPrefix("/") else { return nil }
        path.removeFirst()
        if path.hasSuffix("/") { path.removeLast() }

        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2 || parts.count == 4,
              parts[0] == "devices",
              let deviceID = decodeID(parts[1])
        else { return nil }

        if parts.count == 4 {
            guard parts[2] == "sessions", let sessionID = decodeID(parts[3]) else { return nil }
            return KimiRemoteQR(deviceID: deviceID, sessionID: sessionID)
        }
        return KimiRemoteQR(deviceID: deviceID, sessionID: nil)
    }

    private static func decodeID(_ raw: Substring) -> String? {
        guard let decoded = raw.removingPercentEncoding, !decoded.isEmpty else { return nil }
        let valid = decoded.unicodeScalars.allSatisfy {
            $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_")
        }
        return valid ? decoded : nil
    }
}

/// Spec §9.8 命名别名，指向 `KimiRemoteQR`。
public typealias KimiQRParser = KimiRemoteQR

/// 未登录时扫码先把设备（与可选 sessionID）记下来，登录成功后取出并连接一次。
public struct KimiQRPairingSession: Equatable, Sendable {
    public enum ScanOutcome: Equatable, Sendable {
        case invalid
        case connect(deviceID: String, sessionID: String? = nil)
        case waitForLogin(deviceID: String, sessionID: String? = nil)
    }

    public private(set) var pendingDeviceID: String?
    public private(set) var pendingSessionID: String?

    public init() {}

    @discardableResult
    public mutating func handleScan(_ text: String, loggedIn: Bool) -> ScanOutcome {
        guard let qr = KimiRemoteQR.decode(text) else { return .invalid }
        if loggedIn {
            pendingDeviceID = nil
            pendingSessionID = nil
            return .connect(deviceID: qr.deviceID, sessionID: qr.sessionID)
        }
        pendingDeviceID = qr.deviceID
        pendingSessionID = qr.sessionID
        return .waitForLogin(deviceID: qr.deviceID, sessionID: qr.sessionID)
    }

    /// 兼容旧调用：取出并清空 `pendingDeviceID`（同时清空配对的 `pendingSessionID`）。
    public mutating func takePendingAfterLogin() -> String? {
        guard let deviceID = pendingDeviceID else { return nil }
        pendingDeviceID = nil
        pendingSessionID = nil
        return deviceID
    }

    /// 原子取出并清空 `(deviceID, sessionID)`，用于连接成功后直达会话。
    public mutating func takePendingTargetAfterLogin() -> (deviceID: String, sessionID: String?)? {
        guard let deviceID = pendingDeviceID else { return nil }
        let sessionID = pendingSessionID
        pendingDeviceID = nil
        pendingSessionID = nil
        return (deviceID, sessionID)
    }

    public mutating func reset() {
        pendingDeviceID = nil
        pendingSessionID = nil
    }
}
