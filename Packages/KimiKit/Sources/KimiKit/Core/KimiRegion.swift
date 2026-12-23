import Foundation

/// Kimi 区域：中国大陆 `.com` 与全球 `.ai`。
public enum KimiRegion: String, Codable, Sendable, Equatable, CaseIterable {
    case mainland
    case global

    public var authOrigin: String {
        switch self {
        case .mainland: return "https://auth.kimi.com"
        case .global: return "https://auth.kimi.ai"
        }
    }

    public var relayOrigin: String {
        switch self {
        case .mainland: return "https://code-rc.kimi.com"
        case .global: return "https://code-rc.kimi.ai"
        }
    }

    public var usageAPIOrigin: String {
        switch self {
        case .mainland: return "https://api.kimi.com"
        case .global: return "https://api.kimi.ai"
        }
    }

    /// 直连 usage 等 `/coding/v1/*` 接口的 base URL。
    public var codingAPIBaseURL: String {
        usageAPIOrigin + "/coding/v1"
    }

    public var siteOrigin: String {
        switch self {
        case .mainland: return "https://www.kimi.com"
        case .global: return "https://www.kimi.ai"
        }
    }

    public var authHost: String {
        self == .mainland ? "auth.kimi.com" : "auth.kimi.ai"
    }

    public var relayHost: String {
        self == .mainland ? "code-rc.kimi.com" : "code-rc.kimi.ai"
    }

    public static func region(forRelayHost host: String) -> KimiRegion? {
        switch normalizeHost(host) {
        case "code-rc.kimi.com": return .mainland
        case "code-rc.kimi.ai": return .global
        default: return nil
        }
    }

    public static func region(forAuthHost host: String) -> KimiRegion? {
        switch normalizeHost(host) {
        case "auth.kimi.com": return .mainland
        case "auth.kimi.ai": return .global
        default: return nil
        }
    }

    public static func isOfficialRelayHost(_ host: String) -> Bool {
        region(forRelayHost: host) != nil
    }

    public static func isOfficialAuthHost(_ host: String) -> Bool {
        region(forAuthHost: host) != nil
    }

    private static func normalizeHost(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if text.contains("://") {
            if let host = URL(string: text)?.host {
                return host.lowercased()
            }
            if let range = text.range(of: "://") {
                text = String(text[range.upperBound...])
            }
        }
        if let slash = text.firstIndex(of: "/") {
            text = String(text[..<slash])
        }
        if let at = text.lastIndex(of: "@") {
            text = String(text[text.index(after: at)...])
        }
        if let colon = text.lastIndex(of: ":"), text.filter({ $0 == ":" }).count == 1 {
            text = String(text[..<colon])
        }
        if text.hasSuffix(".") {
            text = String(text.dropLast())
        }
        return text
    }
}

/// 默认（中国大陆）relay / OAuth 兼容常量与官方 host 白名单。
public enum KimiRelay {
    public static let origin = KimiRegion.mainland.relayOrigin
    public static let authOrigin = KimiRegion.mainland.authOrigin
    public static let oauthClientID = "17e5f671-d194-4dfb-9706-5516cb48c098"

    /// 纵深防御：仅放行官方两域名 relay 的 HTTPS（无端口或 443，无内嵌账密）。
    public static func isOfficial(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https" else { return false }
        guard let host = url.host?.lowercased(),
              host == "code-rc.kimi.com" || host == "code-rc.kimi.ai"
        else { return false }
        guard url.port == nil || url.port == 443 else { return false }
        guard url.user == nil, url.password == nil else { return false }
        return true
    }
}
