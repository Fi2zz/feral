import Foundation

/// 一台要连接的 Kimi 设备端点（包内自包含，不依赖 Feral `RemoteServer`）。
public struct KimiServerEndpoint: Sendable, Equatable {
    public var origin: String
    public var deviceID: String?
    public var directToken: String?
    public var region: KimiRegion

    public init(
        origin: String,
        deviceID: String? = nil,
        directToken: String? = nil,
        region: KimiRegion = .mainland
    ) {
        self.origin = origin
        self.deviceID = deviceID
        self.directToken = directToken
        self.region = region
    }

    public var isDirect: Bool {
        deviceID == nil
    }

    /// 校验端点合法性；失败抛 `KimiError`（中文 message）。
    public func validate() throws {
        _ = try parsed()
    }

    /// 非抛错校验：合法返回 nil，非法返回对应 `KimiError`。
    public func validationError() -> KimiError? {
        do {
            try validate()
            return nil
        } catch let error as KimiError {
            return error
        } catch {
            return KimiError(code: nil, message: "Kimi 地址无效。", httpStatus: 0, kind: .other)
        }
    }

    /// `scheme://host[:port]`（不含路径前缀与尾部斜杠）。
    public func normalizedOrigin() throws -> String {
        try parsed().originOnly
    }

    /// 相对 origin 的 base path：relay 为 `<前缀>/devices/<deviceID>`，直连为可选路径前缀（如 `/kimi` 或空）。
    public func basePath() throws -> String {
        try parsed().basePath
    }

    /// 请求 base 字符串（无尾部 `/`）：relay `https://code-rc.kimi.com/devices/d1`；直连 `https://h/kimi`。
    public func apiBaseString() throws -> String {
        let p = try parsed()
        return p.originOnly + p.basePath
    }

    /// WS URL：`http`→`ws`、`https`→`wss`，路径 `<basePath>/api/v1/ws`，可带 `client_id` query。
    public func webSocketURL(clientID: String? = nil) throws -> URL {
        let p = try parsed()
        var components = URLComponents(string: p.originOnly)
        components?.scheme = p.scheme == "https" ? "wss" : "ws"
        components?.percentEncodedPath = p.basePath + "/api/v1/ws"
        if let clientID, !clientID.isEmpty {
            components?.queryItems = [URLQueryItem(name: "client_id", value: clientID)]
        }
        guard let url = components?.url else {
            throw invalidEndpointError("Kimi WebSocket 地址无效。")
        }
        return url
    }

    /// 直连 token：`directToken` 优先，其次 `origin` 的 `#token=` fragment（不会发往服务器）。
    public func resolvedDirectToken() -> String? {
        if let directToken, !directToken.isEmpty { return directToken }
        return (try? parsed())?.fragmentToken
    }

    // MARK: - Private

    private struct Parsed {
        var scheme: String
        var originOnly: String
        var basePath: String
        var fragmentToken: String?
    }

    private func parsed() throws -> Parsed {
        let text = origin.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var components = URLComponents(string: text),
              let rawScheme = components.scheme,
              let host = components.host,
              !host.isEmpty
        else {
            throw invalidEndpointError("Kimi 地址无效：\(origin.prefix(80))")
        }
        let scheme = rawScheme.lowercased()
        guard scheme == "http" || scheme == "https" else {
            throw invalidEndpointError("Kimi 地址仅支持 http/https 协议。")
        }
        guard components.user == nil, components.password == nil else {
            throw invalidEndpointError("Kimi 地址不允许内嵌用户名或密码。")
        }
        if let port = components.port, !(1...65535).contains(port) {
            throw invalidEndpointError("Kimi 地址端口无效。")
        }
        guard components.query == nil else {
            throw invalidEndpointError("Kimi origin 地址不能带 query 参数。")
        }

        if let port = components.port,
           (scheme == "http" && port == 80) || (scheme == "https" && port == 443) {
            components.port = nil
        }

        var originComponents = URLComponents()
        originComponents.scheme = scheme
        originComponents.host = host.lowercased()
        originComponents.port = components.port
        guard let originURL = originComponents.url else {
            throw invalidEndpointError("Kimi origin 地址无效。")
        }
        let originOnly = originURL.absoluteString

        var pathPrefix = components.percentEncodedPath
        while pathPrefix.hasSuffix("/") { pathPrefix.removeLast() }

        var fragmentToken: String?
        if let fragment = components.fragment, !fragment.isEmpty {
            guard isDirect, let extracted = tokenFromFragment(fragment) else {
                throw invalidEndpointError("Kimi origin 地址不能带 fragment。")
            }
            fragmentToken = extracted
        }

        if isDirect {
            return Parsed(
                scheme: scheme,
                originOnly: originOnly,
                basePath: pathPrefix,
                fragmentToken: fragmentToken
            )
        }

        // Relay 模式：官方 HTTPS 白名单 + 非空 deviceID。
        let trimmedID = (deviceID ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedID.isEmpty else {
            throw invalidEndpointError("这台 Kimi 设备缺少 device id，请重新添加。")
        }
        guard scheme == "https",
              KimiRelay.isOfficial(originURL),
              host.lowercased() == "code-rc.kimi.com" || host.lowercased() == "code-rc.kimi.ai"
        else {
            throw invalidEndpointError("Kimi relay 地址无效：必须使用官方 HTTPS relay 地址（code-rc.kimi.com 或 code-rc.kimi.ai）。")
        }

        let allowedSegment = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        let encodedID = trimmedID.addingPercentEncoding(withAllowedCharacters: allowedSegment) ?? trimmedID
        return Parsed(
            scheme: scheme,
            originOnly: originOnly,
            basePath: pathPrefix + "/devices/" + encodedID,
            fragmentToken: nil
        )
    }

    private func tokenFromFragment(_ fragment: String) -> String? {
        // 注意：URLComponents.fragment 本身已经过一次 percent decode，这里不可再次 removingPercentEncoding，
        // 否则 token 里字面量 "%20"/"%41" 等会被二次解码变形。
        for pair in fragment.split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, parts[0] == "token" else { continue }
            let raw = String(parts[1])
            if !raw.isEmpty { return raw }
        }
        return nil
    }
}

private nonisolated func invalidEndpointError(_ message: String) -> KimiError {
    KimiError(code: nil, message: message, httpStatus: 0, kind: .other)
}
