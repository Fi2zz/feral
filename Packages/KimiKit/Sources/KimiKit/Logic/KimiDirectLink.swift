import Foundation

public struct KimiDirectServerInfo: Equatable, Sendable {
    public var id: String
    public var name: String
    public var url: String
    public var token: String

    public init(id: String, name: String, url: String, token: String) {
        self.id = id
        self.name = name
        self.url = url
        self.token = token
    }
}

/// Kimi 直连地址或 `https://<domain>/#token=<token>` 链接。`#` 片段不会发往服务器或代理。
public struct KimiDirectLink: Equatable, Sendable {
    public let origin: String
    public let token: String?

    public init?(rawString: String) {
        let text = rawString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: text),
              let origin = Self.normalizedOrigin(Self.originText(from: text))
        else { return nil }
        self.origin = origin
        self.token = Self.token(fromFragment: components.fragment)
    }

    public var serverID: String {
        let url = URL(string: origin)
        let host = url?.host ?? "kimi"
        let port = url?.port.map { ":\($0)" } ?? ""
        return "kimi-direct-\(host)\(port)"
    }

    /// 生成纯值 `KimiDirectServerInfo`（K8 可直接映射为 `RemoteServer(provider: .kimiCode, deviceID: nil)`）。
    public func serverInfo(token: String, name: String? = nil) -> KimiDirectServerInfo {
        let host = URL(string: origin)?.host ?? "Kimi 直连"
        let preferred = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return KimiDirectServerInfo(
            id: serverID,
            name: preferred.isEmpty ? host : preferred,
            url: origin,
            token: token.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    public static func normalizedOrigin(_ raw: String) -> String? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var components = URLComponents(string: text),
              let scheme = components.scheme?.lowercased(),
              ["http", "https"].contains(scheme),
              let host = components.host, !host.isEmpty,
              components.user == nil,
              components.password == nil,
              components.query == nil,
              components.fragment == nil,
              components.path.isEmpty || components.path == "/",
              components.port.map({ (1...65535).contains($0) }) ?? true
        else { return nil }
        components.scheme = scheme
        components.host = host.lowercased()
        components.path = ""
        if (scheme == "http" && components.port == 80) || (scheme == "https" && components.port == 443) {
            components.port = nil
        }
        return components.url?.absoluteString
    }

    private static func originText(from text: String) -> String {
        guard let hash = text.firstIndex(of: "#") else { return text }
        return String(text[..<hash])
    }

    private static func token(fromFragment fragment: String?) -> String? {
        guard let fragment, !fragment.isEmpty else { return nil }
        for pair in fragment.split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, parts[0] == "token" else { continue }
            let raw = String(parts[1])
            let decoded = raw.removingPercentEncoding ?? raw
            return decoded.isEmpty ? nil : decoded
        }
        return nil
    }
}
