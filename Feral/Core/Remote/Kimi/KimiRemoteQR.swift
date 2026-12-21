import Foundation

/// `kimi rc` / 桌面版 Remote Control 打印的二维码链接。
///
/// 形如 `https://code-rc.kimi.com/devices/<device_id>/?rc=1&from=kimi_code_cli`，
/// 桌面版可能多一层 `/sessions/<session_id>`；只解析设备 id，session id 忽略。
nonisolated struct KimiRemoteQR: Equatable, Sendable {
    let deviceID: String

    static let invalidMessage = "这不是 Kimi Code 的二维码。在电脑上运行 `kimi rc`，扫描它显示的二维码。"

    static func decode(_ text: String) -> KimiRemoteQR? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: trimmed),
              components.scheme?.lowercased() == "https",
              components.host?.lowercased() == "code-rc.kimi.com",
              components.user == nil,
              components.password == nil,
              components.port == nil,
              components.fragment == nil
        else { return nil }

        var path = components.percentEncodedPath
        if path.hasPrefix("/") { path.removeFirst() }
        if path.hasSuffix("/") { path.removeLast() }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2 || parts.count == 4,
              parts[0] == "devices",
              isValidID(parts[1])
        else { return nil }
        if parts.count == 4 {
            guard parts[2] == "sessions", isValidID(parts[3]) else { return nil }
        }
        return Self(deviceID: String(parts[1]))
    }

    private static func isValidID(_ raw: Substring) -> Bool {
        !raw.isEmpty && raw.unicodeScalars.allSatisfy {
            $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_")
        }
    }
}

/// 未登录时扫码先把设备记下来，登录成功后取出并连接一次。
nonisolated struct KimiQRPairingSession: Equatable, Sendable {
    enum ScanOutcome: Equatable, Sendable {
        case invalid
        case connect(deviceID: String)
        case waitForLogin(deviceID: String)
    }

    private(set) var pendingDeviceID: String?

    mutating func handleScan(_ text: String, loggedIn: Bool) -> ScanOutcome {
        guard let qr = KimiRemoteQR.decode(text) else { return .invalid }
        if loggedIn {
            pendingDeviceID = nil
            return .connect(deviceID: qr.deviceID)
        }
        pendingDeviceID = qr.deviceID
        return .waitForLogin(deviceID: qr.deviceID)
    }

    mutating func takePendingAfterLogin() -> String? {
        defer { pendingDeviceID = nil }
        return pendingDeviceID
    }

    mutating func reset() {
        pendingDeviceID = nil
    }
}
