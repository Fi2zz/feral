import Foundation

/// `opencode pair` 产出的一次性配对码。
///
/// 支持四种形态：JSON、`https://opencode.ai/pair#<base64url>` 页面、`opencode(-ios)://pair|connect`
/// deep link，以及 `http(s)://<server>/auth/connect/<code>` 直链。地址只保留 origin；任何带
/// 凭据、查询或片段的地址都视为坏地址，整条配对码拒绝。
nonisolated struct OpenCodePairingLink: Equatable, Sendable {
    var origin: String
    var code: String
    var alternateOrigins: [String] = []
    var name: String?

    var candidateOrigins: [String] {
        var seen: Set<String> = []
        return ([origin] + alternateOrigins).filter { seen.insert($0).inserted }
    }

    /// 手机永远连不到 loopback；只有所有地址都是 loopback 时才保留，用来给出准确错误。
    var redeemOrigins: [String] {
        let reachable = candidateOrigins.filter { !Self.isLoopbackOrigin($0) }
        return reachable.isEmpty ? candidateOrigins : reachable
    }

    var isLoopback: Bool {
        candidateOrigins.allSatisfy(Self.isLoopbackOrigin)
    }

    static func decode(_ text: String) -> Self? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("{") { return decodePayload(text) }
        return decodeDeepLink(text) ?? decodePairPage(text) ?? decodeLink(text)
    }

    static func isPairPage(_ text: String) -> Bool {
        guard let components = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              components.scheme?.lowercased() == "https",
              components.host?.lowercased() == "opencode.ai"
        else { return false }
        return components.path == "/pair" || components.path == "/pair/"
    }

    static func isPairingScheme(_ text: String) -> Bool {
        guard let components = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = components.scheme?.lowercased(),
              scheme == "opencode" || scheme == "opencode-ios",
              let host = components.host?.lowercased()
        else { return false }
        return host == "pair" || host == "connect"
    }

    static func isPairingHTTPPath(_ text: String) -> Bool {
        guard let components = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              ["http", "https"].contains(components.scheme?.lowercased() ?? ""),
              components.host?.isEmpty == false
        else { return false }
        let parts = components.path.split(separator: "/", omittingEmptySubsequences: true)
        return parts.count >= 2 && parts[0] == "auth" && parts[1] == "connect"
    }

    private struct Payload: Decodable {
        var code: String
        var urls: [String]
        var name: String?
    }

    private static func decodePayload(_ text: String) -> Self? {
        guard let payload = try? JSONDecoder().decode(Payload.self, from: Data(text.utf8)),
              isCode(payload.code)
        else { return nil }
        return validatedLink(code: payload.code, rawURLs: payload.urls, name: payload.name)
    }

    private static func decodePairPage(_ text: String) -> Self? {
        guard isPairPage(text),
              let components = URLComponents(string: text),
              components.user == nil, components.password == nil,
              components.port == nil, components.query == nil,
              let fragment = components.percentEncodedFragment, !fragment.isEmpty,
              let json = base64URLDecoded(fragment)
        else { return nil }
        return decodePayload(json)
    }

    private static func decodeDeepLink(_ text: String) -> Self? {
        guard isPairingScheme(text),
              let link = URLComponents(string: text),
              link.user == nil, link.password == nil, link.port == nil, link.fragment == nil,
              let queryItems = link.queryItems, !queryItems.isEmpty
        else { return nil }

        let pathCode: String?
        if link.path.isEmpty || link.path == "/" {
            pathCode = nil
        } else {
            let parts = link.path.split(separator: "/", omittingEmptySubsequences: false)
            guard parts.count == 2, parts[0].isEmpty, !parts[1].isEmpty else { return nil }
            pathCode = String(parts[1])
        }

        var queryCode: String?
        var rawURLs: [String] = []
        var name: String?
        for item in queryItems {
            switch item.name.lowercased() {
            case "code":
                guard queryCode == nil, let value = item.value, !value.isEmpty else { return nil }
                queryCode = value
            case "url":
                guard let value = item.value, !value.isEmpty else { return nil }
                rawURLs.append(value)
            case "urls":
                guard let value = item.value?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !value.isEmpty
                else { return nil }
                if value.hasPrefix("[") {
                    guard let decoded = try? JSONDecoder().decode([String].self, from: Data(value.utf8)),
                          !decoded.isEmpty
                    else { return nil }
                    rawURLs.append(contentsOf: decoded)
                } else {
                    rawURLs.append(value)
                }
            case "name":
                guard name == nil else { return nil }
                name = item.value
            default:
                // 凭据或未知参数：整条拒绝，避免把 token 当地址。
                return nil
            }
        }
        if let pathCode, let queryCode, pathCode != queryCode { return nil }
        guard let code = queryCode ?? pathCode, isCode(code) else { return nil }
        return validatedLink(code: code, rawURLs: rawURLs, name: name)
    }

    private static func decodeLink(_ text: String) -> Self? {
        guard var link = URLComponents(string: text) else { return nil }
        let parts = link.path.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 4, parts[0].isEmpty, parts[1] == "auth", parts[2] == "connect",
              isCode(String(parts[3]))
        else { return nil }
        link.path = ""
        guard let address = link.string.flatMap(normalizedOrigin) else { return nil }
        return Self(origin: address, code: String(parts[3]))
    }

    private static func validatedLink(code: String, rawURLs: [String], name: String?) -> Self? {
        let addresses = rawURLs.map(normalizedOrigin)
        guard !addresses.isEmpty, !addresses.contains(nil) else { return nil }
        var seen: Set<String> = []
        let origins = addresses.compactMap { $0 }.filter { seen.insert($0).inserted }
        guard let first = origins.first else { return nil }
        let trimmedName = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        return Self(
            origin: first,
            code: code,
            alternateOrigins: Array(origins.dropFirst()),
            name: trimmedName?.isEmpty == false ? trimmedName : nil
        )
    }

    private static func normalizedOrigin(_ address: String) -> String? {
        RemoteServer.normalizedOrigin(address)
    }

    private static func isCode(_ code: String) -> Bool {
        !code.isEmpty && code.unicodeScalars.allSatisfy {
            $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_")
        }
    }

    private static func base64URLDecoded(_ text: String) -> String? {
        guard text.unicodeScalars.allSatisfy({
            $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_" || $0 == "=")
        }) else { return nil }
        var base64 = text
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        base64 = base64.trimmingCharacters(in: CharacterSet(charactersIn: "="))
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        guard let data = Data(base64Encoded: base64) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func isLoopbackOrigin(_ origin: String) -> Bool {
        guard let host = URLComponents(string: origin)?.host?.lowercased() else { return false }
        return host == "localhost"
            || host == "127.0.0.1"
            || host == "0.0.0.0"
            || host == "::1"
            || host.hasSuffix(".localhost")
    }
}
