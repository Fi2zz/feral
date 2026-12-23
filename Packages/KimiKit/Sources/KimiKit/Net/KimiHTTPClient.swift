import Foundation

/// 用于只关心成功/失败或响应可能为 null 的 KAP 接口；接受任意 `data`（null、字典 `{ok:true}` 等）。
public struct KimiEmptyResponse: Decodable, Sendable, Equatable {
    public init() {}
    public init(from decoder: Decoder) throws {}
}

public actor KimiHTTPClient {
    public nonisolated let endpoint: KimiServerEndpoint
    public nonisolated let transport: any KimiHTTPTransport

    private let authTokenProvider: (@Sendable () async throws -> String)?
    private let onUnauthorized: (@Sendable () async throws -> Void)?
    private let refreshingTokenProvider: (@Sendable (Bool) async throws -> String)?

    private var unavailableRoutes: Set<String> = []

    public init(
        endpoint: KimiServerEndpoint,
        transport: any KimiHTTPTransport = URLSessionKimiHTTPTransport(),
        authTokenProvider: (@Sendable () async throws -> String)? = nil,
        onUnauthorized: (@Sendable () async throws -> Void)? = nil,
        refreshingTokenProvider: (@Sendable (Bool) async throws -> String)? = nil
    ) {
        self.endpoint = endpoint
        self.transport = transport
        self.authTokenProvider = authTokenProvider
        self.onUnauthorized = onUnauthorized
        self.refreshingTokenProvider = refreshingTokenProvider
    }

    // MARK: - Public API

    public func send(
        _ path: String,
        method: String = "GET",
        query: [URLQueryItem] = [],
        headers: [String: String] = [:],
        body: Data? = nil,
        timeout: TimeInterval? = nil
    ) async throws {
        let response = try await performWithAuth(
            path: path,
            method: method,
            query: query,
            headers: headers,
            body: body,
            contentType: nil,
            timeout: timeout,
            acceptJSON: true,
            fileURL: nil,
            uploadProgress: nil,
            checksEnvelopeAuthCode: true
        )
        let code = Self.extractCode(from: response.body)
        let statusOK = (200..<300).contains(response.statusCode)
        let codeOK = code.map { $0 == 0 } ?? true
        guard statusOK, codeOK else {
            throw KimiError.fromHTTP(httpStatus: response.statusCode, body: response.body, endpoint: path)
        }
    }

    public func envelope<T: Decodable>(
        _ type: T.Type = T.self,
        _ path: String,
        method: String = "GET",
        query: [URLQueryItem] = [],
        body: Data? = nil,
        timeout: TimeInterval? = nil,
        headers: [String: String] = [:],
        fileURL: URL? = nil,
        uploadProgress: (@Sendable (Int64, Int64) -> Void)? = nil
    ) async throws -> T {
        let response = try await performWithAuth(
            path: path,
            method: method,
            query: query,
            headers: headers,
            body: body,
            contentType: nil,
            timeout: timeout,
            acceptJSON: true,
            fileURL: fileURL,
            uploadProgress: uploadProgress,
            checksEnvelopeAuthCode: true
        )
        return try decodeEnvelope(response, type: type, path: path)
    }

    /// 允许路径在前、`as:` 指定解码类型的便利重载（如 `let m: KimiMeta = try await client.envelope("/api/v1/meta", as: KimiMeta.self)`）。
    public func envelope<T: Decodable>(
        _ path: String,
        as type: T.Type = T.self,
        method: String = "GET",
        query: [URLQueryItem] = [],
        body: Data? = nil,
        timeout: TimeInterval? = nil,
        headers: [String: String] = [:]
    ) async throws -> T {
        try await envelope(
            type,
            path,
            method: method,
            query: query,
            body: body,
            timeout: timeout,
            headers: headers
        )
    }

    /// 路径在前、类型在后的无标签便利重载（如 `let m: KimiMeta = try await client.envelope("/api/v1/meta", KimiMeta.self)`）。
    public func envelope<T: Decodable>(
        _ path: String,
        _ type: T.Type,
        method: String = "GET",
        query: [URLQueryItem] = [],
        body: Data? = nil,
        timeout: TimeInterval? = nil,
        headers: [String: String] = [:]
    ) async throws -> T {
        try await envelope(
            type,
            path,
            method: method,
            query: query,
            body: body,
            timeout: timeout,
            headers: headers
        )
    }

    public func raw(
        _ path: String,
        method: String = "GET",
        query: [URLQueryItem] = [],
        headers: [String: String] = [:],
        body: Data? = nil,
        contentType: String? = nil,
        timeout: TimeInterval? = nil,
        allowedStatuses: Set<Int> = [200, 206],
        fileURL: URL? = nil,
        uploadProgress: (@Sendable (Int64, Int64) -> Void)? = nil,
        expectErrorEnvelopeOn200: Bool = false
    ) async throws -> KimiHTTPResponse {
        let response = try await performWithAuth(
            path: path,
            method: method,
            query: query,
            headers: headers,
            body: body,
            contentType: contentType,
            timeout: timeout,
            acceptJSON: false,
            fileURL: fileURL,
            uploadProgress: uploadProgress,
            checksEnvelopeAuthCode: false
        )

        guard allowedStatuses.contains(response.statusCode) else {
            throw KimiError.fromHTTP(httpStatus: response.statusCode, body: response.body, endpoint: path)
        }

        // 防代理/打包接口把错误包成 HTTP 200：默认 false 不猜 JSON 文件内容（如 .json 文件里业务字段 code）。
        // 仅 :export / /export 路径或调用方显式 expectErrorEnvelopeOn200: true 时检查严格 KAP 错误信封形状，
        // 且文件/媒体下载路径一律豁免；非 2xx 已在上方按真实 HTTP 状态码处理。
        let pathOnly = path.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? path
        let isExportPath = pathOnly.hasSuffix(":export") || pathOnly.hasSuffix("/export")
        if (expectErrorEnvelopeOn200 || isExportPath),
           !Self.isFileDownloadPath(pathOnly, method: method),
           Self.isStrictErrorEnvelope(response) {
            throw KimiError.fromHTTP(httpStatus: response.statusCode, body: response.body, endpoint: path)
        }

        return response
    }

    // MARK: - Negative cache

    public nonisolated static func routeKey(method: String, path: String) -> String {
        "\(method.uppercased()) \(path)"
    }

    public func isRouteUnavailable(_ key: String) -> Bool {
        unavailableRoutes.contains(key)
    }

    public func markRouteUnavailable(_ key: String) {
        unavailableRoutes.insert(key)
    }

    public func clearUnavailableRoutes() {
        unavailableRoutes.removeAll()
    }

    // MARK: - Request execution & 401 retry

    private func performWithAuth(
        path: String,
        method: String,
        query: [URLQueryItem],
        headers: [String: String],
        body: Data?,
        contentType: String?,
        timeout: TimeInterval?,
        acceptJSON: Bool,
        fileURL: URL?,
        uploadProgress: (@Sendable (Int64, Int64) -> Void)?,
        checksEnvelopeAuthCode: Bool
    ) async throws -> KimiHTTPResponse {
        let url = try makeURL(path: path, query: query)
        let normalizedMethod = method.uppercased()

        for attempt in 0...1 {
            // onUnauthorized 非空时回调内部已负责刷新/更新 token：重试直接读最新值（forceRefresh: false），
            // 避免回调已刷新后 token provider 又强制刷新一次（序列 [false, true] -> [false, false]）。
            // 仅未提供 onUnauthorized 时，重试仍传 forceRefresh: true 让 refreshingTokenProvider 自行刷新。
            let token = try await resolveToken(forceRefresh: attempt > 0 && onUnauthorized == nil)
            let mergedHeaders = buildHeaders(
                token: token,
                custom: headers,
                contentType: contentType,
                bodyPresent: body != nil,
                acceptJSON: acceptJSON
            )
            let request = KimiHTTPRequest(
                url: url,
                method: normalizedMethod,
                headers: mergedHeaders,
                body: body,
                fileURL: fileURL,
                timeout: timeout ?? 35,
                uploadProgress: uploadProgress
            )

            let response: KimiHTTPResponse
            do {
                response = try await transport.perform(request)
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as URLError where error.code == .cancelled {
                throw CancellationError()
            } catch let error as KimiError {
                throw error
            } catch let error as URLError {
                let message: String
                if error.code == .timedOut {
                    message = endpoint.isDirect
                        ? "Kimi 请求超时，请检查直连连接或隧道状态。"
                        : "Kimi 请求超时（relay 限制约 30 秒，远端任务可能仍在运行）。"
                } else {
                    message = "\(endpoint.isDirect ? "Kimi 直连" : "Kimi relay")网络请求失败：\(error.localizedDescription)"
                }
                throw KimiError(code: nil, message: message, httpStatus: 0, kind: .other)
            } catch {
                throw KimiError(code: nil, message: "Kimi 网络请求失败：\(error.localizedDescription)", httpStatus: 0, kind: .other)
            }

            let code = Self.extractCode(from: response.body)
            let isModelCredentialError = code.map { [40110, 40111, 40112, 40113].contains($0) } ?? false
            // envelope/send 检查 KAP 信封 code == 40101（含 HTTP 200 错误信封）；
            // raw 返回原始文件字节（.json 文件内容可能含业务 code 40101），只对真实 HTTP 401 判登录态失效。
            let isAuthExpiredSignal = !isModelCredentialError && (
                checksEnvelopeAuthCode
                    ? (code == 40101 || (response.statusCode == 401 && code == nil))
                    : (response.statusCode == 401 && (code == nil || code == 40101))
            )

            if isAuthExpiredSignal {
                let hasDirectTunnelToken = endpoint.isDirect
                    && !(endpoint.resolvedDirectToken() ?? "").isEmpty
                if hasDirectTunnelToken {
                    // direct 隧道 token 的 401 代表隧道 token 无效/已轮换，绝不调用云端 OAuth 的 onUnauthorized
                    throw KimiError.fromHTTP(httpStatus: response.statusCode, body: response.body, endpoint: path)
                }
                if attempt == 0 {
                    if let onUnauthorized {
                        try await onUnauthorized()
                    }
                    continue
                } else {
                    // 不硬覆盖 kind：fromHTTP 已对 40101 / 无 code 401 归为 .authExpired，其它 code 保留自身分类
                    throw KimiError.fromHTTP(
                        httpStatus: response.statusCode,
                        body: response.body,
                        endpoint: path
                    )
                }
            }

            return response
        }

        throw KimiError(code: nil, message: "Kimi 登录已失效，请重新登录。", httpStatus: 401, kind: .authExpired)
    }

    private func resolveToken(forceRefresh: Bool) async throws -> String {
        if endpoint.isDirect {
            if let directToken = endpoint.resolvedDirectToken(), !directToken.isEmpty {
                return directToken
            }
            if let refreshingTokenProvider {
                return try await refreshingTokenProvider(forceRefresh)
            }
            if let authTokenProvider {
                return try await authTokenProvider()
            }
            // 安全：direct 模式无 directToken 且未显式注入 provider 时返回空串（不带 Authorization 头），
            // 绝不回落到 KimiAuthStore.shared，避免把云端 OAuth token 发到局域网明文 http:// 地址。
            return ""
        }

        if let refreshingTokenProvider {
            return try await refreshingTokenProvider(forceRefresh)
        }
        if let authTokenProvider {
            return try await authTokenProvider()
        }
        return try await KimiAuthStore.shared.bearerToken(forceRefresh: forceRefresh)
    }

    private func buildHeaders(
        token: String,
        custom: [String: String],
        contentType: String?,
        bodyPresent: Bool,
        acceptJSON: Bool
    ) -> [String: String] {
        var result: [String: String] = [:]
        func setCanonical(_ name: String, _ value: String) {
            for existing in result.keys.filter({ $0.lowercased() == name.lowercased() }) {
                result.removeValue(forKey: existing)
            }
            result[name] = value
        }

        if acceptJSON {
            setCanonical("Accept", "application/json")
        }
        if !token.isEmpty {
            setCanonical("Authorization", "Bearer \(token)")
        }
        setCanonical("X-Request-Id", UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased())
        setCanonical("X-Kimi-Client-Name", "feral-ios")
        let version = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String).flatMap {
            $0.isEmpty ? nil : $0
        } ?? "0.1.0"
        setCanonical("X-Kimi-Client-Version", version)
        setCanonical("X-Kimi-Client-UI-Mode", "web")

        if let contentType {
            setCanonical("Content-Type", contentType)
        } else if bodyPresent {
            setCanonical("Content-Type", "application/json")
        }

        // 自定义 header 优先级最高（大小写不敏感覆盖，不残留双写 key）
        for (name, value) in custom {
            setCanonical(name, value)
        }
        return result
    }

    private func makeURL(path: String, query: [URLQueryItem]) throws -> URL {
        let base = try endpoint.apiBaseString()
        let parts = path.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let pathOnly = String(parts[0])
        var inlineQuery: [URLQueryItem] = []
        if parts.count > 1 {
            let queryString = String(parts[1])
            inlineQuery = URLComponents(string: "http://kimi.invalid/?" + queryString)?.queryItems ?? []
        }

        guard var components = URLComponents(string: base) else {
            throw KimiError(code: nil, message: "Kimi 请求地址无效。", httpStatus: 0, kind: .other)
        }
        let basePrefix = components.percentEncodedPath
        var relative = pathOnly
        while relative.hasPrefix("/") { relative.removeFirst() }

        let fullPath: String
        if relative == "api/v1" || relative.hasPrefix("api/v1/") {
            fullPath = basePrefix + "/" + relative
        } else {
            fullPath = basePrefix + "/api/v1" + (relative.isEmpty ? "" : "/" + relative)
        }

        // 通过 path 语义赋值让 URLComponents 统一做 percent 编码：
        // 预编码的 a%20b 先解码成 "a b" 再编码仍为 a%20b（不会二次编码成 %2520）；
        // 裸中文/空格/字面量 % 也能安全编码（直接写 percentEncodedPath 遇非 ASCII 会触发 fatalError）。
        components.path = fullPath.removingPercentEncoding ?? fullPath
        let combinedQuery = inlineQuery + query
        if combinedQuery.isEmpty {
            components.percentEncodedQuery = nil
        } else {
            // RFC 3986 unreserved 集合：把字面 `+`、空格、`&`、`=`、`:`、`/` 与非 ASCII 全部 percent-encode，
            // 避免 Foundation queryItems 不编码 `+` 导致服务端按 form-urlencoded 把 `C++` 解成 `C  `。
            let queryAllowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
            func encodeQueryPart(_ raw: String) -> String {
                raw.addingPercentEncoding(withAllowedCharacters: queryAllowed) ?? raw
            }
            let encodedItems = combinedQuery.map { item -> String in
                let name = encodeQueryPart(item.name)
                guard let value = item.value else { return name }
                return name + "=" + encodeQueryPart(value)
            }
            components.percentEncodedQuery = encodedItems.joined(separator: "&")
        }

        guard let url = components.url, url.host != nil else {
            throw KimiError(code: nil, message: "Kimi 请求地址无效。", httpStatus: 0, kind: .other)
        }
        return url
    }

    // MARK: - Envelope decoding

    private func decodeEnvelope<T: Decodable>(
        _ response: KimiHTTPResponse,
        type: T.Type,
        path: String
    ) throws -> T {
        let status = response.statusCode
        let body = response.body
        let object = (try? JSONSerialization.jsonObject(with: body, options: [.fragmentsAllowed])) as? [String: Any]
        let code = Self.extractCode(from: body)

        if let code, code != 0 {
            throw KimiError.fromHTTP(httpStatus: status, body: body, endpoint: path)
        }

        let statusOK = (200..<300).contains(status)
        if !statusOK, code != 0 {
            throw KimiError.fromHTTP(httpStatus: status, body: body, endpoint: path)
        }

        if T.self == KimiEmptyResponse.self {
            return (KimiEmptyResponse() as Any) as! T
        }

        guard let object else {
            if statusOK, let decoded = try? JSONDecoder().decode(T.self, from: body) {
                return decoded
            }
            throw invalidResponseError(path: path, status: status, reason: "响应不是有效 JSON 对象")
        }

        if let dataValue = object["data"], !(dataValue is NSNull) {
            guard let dataBytes = try? JSONSerialization.data(
                withJSONObject: dataValue, options: [.fragmentsAllowed]
            ) else {
                throw invalidResponseError(path: path, status: status, reason: "data 无法编码")
            }
            do {
                return try JSONDecoder().decode(T.self, from: dataBytes)
            } catch {
                throw invalidResponseError(path: path, status: status, reason: "data 解码为 \(String(describing: T.self)) 失败")
            }
        }

        // data 缺失或为 null：Optional 目标类型返回 nil
        if let decoded: T = try? JSONDecoder().decode(T.self, from: Data("null".utf8)) {
            return decoded
        }

        // 非信封裸对象兼容（code 不存在且 data 键不存在时才尝试按整对象解码）
        if code == nil, object["data"] == nil,
           let rawData = try? JSONSerialization.data(withJSONObject: object, options: [.fragmentsAllowed]),
           let decoded = try? JSONDecoder().decode(T.self, from: rawData) {
            return decoded
        }

        throw invalidResponseError(path: path, status: status, reason: "code=0 但 data 为空且目标类型非 Optional")
    }

    private func invalidResponseError(path: String, status: Int, reason: String) -> KimiError {
        // 不带原始 body，确保不会泄露超长响应内容
        let safePath = String(path.prefix(120))
        return KimiError(
            code: nil,
            message: "接口 \(safePath) 响应无效（HTTP \(status)）：\(reason)。",
            httpStatus: status,
            kind: .invalidResponse
        )
    }

    /// 已知文件/媒体下载接口：它们返回真实文件 Content-Type（如 .json 文件就是 application/json），
    /// 业务错误走真实 4xx HTTP 状态码，一律豁免 HTTP 200 JSON 错误信封猜测。
    private static func isFileDownloadPath(_ pathOnly: String, method: String) -> Bool {
        if pathOnly.contains("fs:content") || pathOnly.contains(":download")
            || pathOnly.contains("/media/") {
            return true
        }
        if method.uppercased() == "GET", pathOnly.contains("/files/") {
            return true
        }
        return false
    }

    /// 严格 KAP 错误信封形状：JSON Content-Type + Int code >= 40000（排除 200/0，拒绝 String code）
    /// + 非空 msg: String + 存在 data 或 request_id 键。
    private static func isStrictErrorEnvelope(_ response: KimiHTTPResponse) -> Bool {
        let contentType = response.value(forHeader: "content-type")?.lowercased() ?? ""
        guard contentType.contains("json"),
              let object = (try? JSONSerialization.jsonObject(with: response.body)) as? [String: Any],
              let rawCode = object["code"],
              !(rawCode is String)
        else { return false }
        if let number = rawCode as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() {
            return false
        }
        guard let code = rawCode as? Int, code >= 40_000,
              let msg = object["msg"] as? String, !msg.isEmpty,
              object.keys.contains("data") || object.keys.contains("request_id")
        else { return false }
        return true
    }

    private static func extractCode(from data: Data) -> Int? {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let raw = object["code"]
        else { return nil }
        if let intValue = raw as? Int { return intValue }
        if let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() {
            return number.intValue
        }
        if let string = raw as? String { return Int(string) }
        return nil
    }
}
