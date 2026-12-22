import Foundation

/// Kimi 直连地址或 `https://<domain>/#token=<token>` 链接。`#` 片段不会发往服务器或代理。
nonisolated struct KimiDirectLink: Equatable, Sendable {
    let origin: String
    let token: String?

    init?(rawString: String) {
        let text = rawString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: text),
              let origin = RemoteServer.normalizedOrigin(Self.originText(from: text))
        else { return nil }
        self.origin = origin
        self.token = Self.token(fromFragment: components.fragment)
    }

    func server(token: String, name: String? = nil) -> RemoteServer {
        let host = URL(string: origin)?.host ?? "Kimi 直连"
        let port = URL(string: origin)?.port.map { ":\($0)" } ?? ""
        let preferred = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return RemoteServer(
            id: "kimi-direct-\(host)\(port)",
            name: preferred.isEmpty ? host : preferred,
            url: origin,
            token: token.trimmingCharacters(in: .whitespacesAndNewlines),
            provider: .kimiCode,
            deviceID: nil
        )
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
