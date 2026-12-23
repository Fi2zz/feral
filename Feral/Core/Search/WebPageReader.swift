import Foundation
import CoreFoundation
#if canImport(Darwin)
import Darwin
#endif

/// 网页读取错误。`blockedHost` 同时覆盖私网/回环命中与 DNS 解析失败（谨慎策略：解析不出地址不盲发）。
enum WebPageError: Error, Equatable, LocalizedError {
    case invalidURL
    case unsupportedScheme
    case blockedHost
    case tooManyRedirects
    case redirectMissingLocation
    case httpError(Int)
    case tooLarge
    case unsupportedContentType(String)
    case emptyContent
    case timeout

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "无效的网页链接地址"
        case .unsupportedScheme:
            return "仅支持 http/https 网页链接"
        case .blockedHost:
            return "内网或本地地址不支持读取"
        case .tooManyRedirects:
            return "网页重定向次数过多"
        case .redirectMissingLocation:
            return "网页重定向缺少目标地址"
        case .httpError(let code):
            return "网页请求失败（HTTP \(code)）"
        case .tooLarge:
            return "网页内容过大（超过 8 MiB 上限）"
        case .unsupportedContentType(let type):
            return "不支持的网页内容类型（\(type.isEmpty ? "未知类型" : type)）"
        case .emptyContent:
            return "网页正文为空（可能需要 JS 渲染）"
        case .timeout:
            return "读取网页超时"
        }
    }
}

extension WebPageError: CustomStringConvertible {
    var description: String { errorDescription ?? "网页读取失败" }
}

/// 单篇网页读取结果。`text` 为提取后的正文或纯文本/markdown 原文。
struct FetchedWebPage: Equatable, Sendable {
    var url: String
    var title: String
    var text: String
    var isPassthrough: Bool
    var truncated: Bool

    init(
        url: String,
        title: String = "",
        text: String,
        isPassthrough: Bool = false,
        truncated: Bool = false
    ) {
        self.url = url
        self.title = title
        self.text = text
        self.isPassthrough = isPassthrough
        self.truncated = truncated
    }

    /// 转成搜索/prompt 通道共用的 `FetchedPage`（复用 `<page_contents>` 注入）。
    var fetchedPage: FetchedPage {
        FetchedPage(url: url, text: text)
    }

    func toFetchedPage() -> FetchedPage {
        fetchedPage
    }
}

protocol WebPageFetching: Sendable {
    func fetch(url: String, maxCharacters: Int) async throws -> FetchedWebPage
}

/// 带真 SSRF 防护的轻量网页正文读取器：
/// - scheme 仅允许 http/https；host 为 IP 字面量直接 `inet_pton` 校验，否则经 `hostResolver` 解析全部 IP，任一私网/回环或解析失败即拒。
/// - 禁用 URLSession 自动重定向，手动处理最多 5 跳 301/302/303/307/308，每跳重新做 scheme + SSRF 校验。
/// - 单次请求 20s 超时、整链 25s deadline、响应上限 8 MiB（Content-Length 与实读字节双检查）。
/// - `text/plain`、`text/markdown`、`text/x-markdown` 原文透传；HTML 走 `HTMLTextExtractor`；其余 MIME 拒绝。
struct WebPageReader: WebPageFetching {
    typealias HostResolver = @Sendable (String) -> [String]?
    typealias RequestPerformer = @Sendable (URLRequest) async throws -> (HTTPURLResponse, Data)

    static let maxResponseBytes: Int = 8 * 1024 * 1024
    static let defaultRequestTimeout: TimeInterval = 20
    static let defaultTotalDeadline: TimeInterval = 25
    static let maxRedirectHops: Int = 5
    static let truncationNotice = "\n\n[正文已截断]"

    private static let redirectStatuses: Set<Int> = [301, 302, 303, 307, 308]
    private static let passthroughMimes: Set<String> = ["text/plain", "text/markdown", "text/x-markdown"]
    private static let htmlMimes: Set<String> = ["text/html", "application/xhtml+xml"]
    private static let defaultUserAgent =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"

    private let hostResolver: HostResolver
    private let performRequest: RequestPerformer
    private let requestTimeout: TimeInterval
    private let maxBytes: Int
    private let maxRedirects: Int
    private let totalDeadline: TimeInterval

    init(
        hostResolver: @escaping HostResolver = WebPageReader.defaultHostResolver,
        performRequest: RequestPerformer? = nil,
        requestTimeout: TimeInterval = WebPageReader.defaultRequestTimeout,
        maxBytes: Int = WebPageReader.maxResponseBytes,
        maxRedirects: Int = WebPageReader.maxRedirectHops,
        totalDeadline: TimeInterval = WebPageReader.defaultTotalDeadline
    ) {
        self.hostResolver = hostResolver
        self.maxBytes = maxBytes
        self.maxRedirects = maxRedirects
        self.requestTimeout = requestTimeout
        self.totalDeadline = totalDeadline
        if let performRequest {
            self.performRequest = performRequest
        } else {
            self.performRequest = Self.makeURLSessionPerformer(
                timeout: requestTimeout,
                totalDeadline: totalDeadline,
                maxBytes: maxBytes
            )
        }
    }

    func fetch(url: String, maxCharacters: Int) async throws -> FetchedWebPage {
        let startedAt = Date()
        var currentURL = try validateURL(urlString: url)
        var redirectCount = 0

        while true {
            try Task.checkCancellation()
            let remaining = totalDeadline - Date().timeIntervalSince(startedAt)
            guard remaining > 0 else { throw WebPageError.timeout }
            let effectiveTimeout = max(0.001, min(requestTimeout, remaining))

            var request = URLRequest(
                url: currentURL,
                cachePolicy: .reloadIgnoringLocalCacheData,
                timeoutInterval: effectiveTimeout
            )
            request.httpMethod = "GET"
            request.setValue("text/html, application/xhtml+xml, text/plain, text/markdown;q=0.9", forHTTPHeaderField: "Accept")
            request.setValue("zh-CN,zh;q=0.9,en;q=0.8", forHTTPHeaderField: "Accept-Language")
            request.setValue(Self.defaultUserAgent, forHTTPHeaderField: "User-Agent")

            let response: HTTPURLResponse
            let data: Data
            do {
                (response, data) = try await Self.performRequestWithDeadline(
                    performer: performRequest,
                    request: request,
                    timeout: effectiveTimeout
                )
            } catch let error as WebPageError {
                throw error
            } catch is CancellationError {
                throw CancellationError()
            } catch let urlError as URLError {
                if Task.isCancelled {
                    throw CancellationError()
                }
                if urlError.code == .timedOut {
                    throw WebPageError.timeout
                }
                if urlError.code == .cancelled {
                    throw CancellationError()
                }
                throw urlError
            }

            try Task.checkCancellation()
            if Date().timeIntervalSince(startedAt) > totalDeadline {
                throw WebPageError.timeout
            }

            // 30x 重定向先处理 Location 跳转，再对非重定向正文做 tooLarge 检查（大 Content-Length 的 302 不误报）。
            if Self.redirectStatuses.contains(response.statusCode) {
                guard redirectCount < maxRedirects else {
                    throw WebPageError.tooManyRedirects
                }
                guard let location = Self.headerValue("Location", in: response)?
                    .trimmingCharacters(in: .whitespacesAndNewlines), !location.isEmpty else {
                    throw WebPageError.redirectMissingLocation
                }
                guard let next = URL(string: location, relativeTo: currentURL)?.absoluteURL
                    ?? location.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed)
                        .flatMap({ URL(string: $0, relativeTo: currentURL)?.absoluteURL }) else {
                    throw WebPageError.invalidURL
                }
                // 跳转前先对目标 URL 做 scheme + SSRF 校验再发请求，确保跳私网时第二次请求绝不发出。
                currentURL = try validateURL(urlString: next.absoluteString)
                redirectCount += 1
                continue
            }

            if let lengthHeader = Self.headerValue("Content-Length", in: response),
               let declared = Int64(lengthHeader.trimmingCharacters(in: .whitespaces)),
               declared > Int64(maxBytes) {
                throw WebPageError.tooLarge
            }
            if data.count > maxBytes {
                throw WebPageError.tooLarge
            }

            guard (200..<300).contains(response.statusCode) else {
                throw WebPageError.httpError(response.statusCode)
            }

            let rawContentType = Self.headerValue("Content-Type", in: response) ?? ""
            let mime = rawContentType
                .split(separator: ";", maxSplits: 1)
                .first
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() } ?? ""

            if Self.passthroughMimes.contains(mime) {
                guard let decoded = Self.decodeText(data: data, contentType: rawContentType) else {
                    throw WebPageError.emptyContent
                }
                let cleaned = decoded.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cleaned.isEmpty else { throw WebPageError.emptyContent }
                let (text, truncated) = Self.truncate(cleaned, maxCharacters: maxCharacters)
                return FetchedWebPage(
                    url: currentURL.absoluteString,
                    title: "",
                    text: text,
                    isPassthrough: true,
                    truncated: truncated
                )
            }

            if Self.htmlMimes.contains(mime) {
                return try Self.extractHTMLPage(
                    data: data,
                    finalURL: currentURL.absoluteString,
                    maxCharacters: maxCharacters,
                    contentType: rawContentType
                )
            }

            if mime.isEmpty {
                // 无 Content-Type 时只在嗅探到 HTML 标记时按 HTML 处理，避免把二进制当文本。
                guard let decoded = Self.decodeText(data: data, contentType: "") else {
                    throw WebPageError.unsupportedContentType("unknown")
                }
                let headSample = String(decoded.prefix(8192)).lowercased()
                guard headSample.contains("<html") || headSample.contains("<body") || headSample.contains("<!doctype html") else {
                    throw WebPageError.unsupportedContentType("application/octet-stream")
                }
                return try Self.extractHTMLPage(
                    data: data,
                    finalURL: currentURL.absoluteString,
                    maxCharacters: maxCharacters,
                    contentType: rawContentType
                )
            }

            throw WebPageError.unsupportedContentType(mime)
        }
    }

    /// 用立即结算的竞态盒给单次请求套上精确到剩余预算的 deadline：超时直接结算外层抛 timeout，
    /// 即使自定义 performRequest 不响应取消也绝不挂死整条读取链。
    private static func performRequestWithDeadline(
        performer: @escaping RequestPerformer,
        request: URLRequest,
        timeout: TimeInterval
    ) async throws -> (HTTPURLResponse, Data) {
        let box = RequestDeadlineRaceBox()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<(HTTPURLResponse, Data), Error>) in
                let child = _Concurrency.Task {
                    do {
                        let value = try await performer(request)
                        box.resume(with: .success(value))
                    } catch {
                        box.resume(with: .failure(error))
                    }
                }
                let timer = _Concurrency.Task {
                    try? await _Concurrency.Task.sleep(for: .milliseconds(max(1, Int(timeout * 1000))))
                    if !_Concurrency.Task.isCancelled {
                        box.resume(with: .failure(WebPageError.timeout))
                    }
                }
                box.attach(continuation: continuation, child: child, timer: timer)
                if _Concurrency.Task.isCancelled {
                    box.cancel()
                }
            }
        } onCancel: {
            box.cancel()
        }
    }

    // MARK: - URL / SSRF 校验

    private func validateURL(urlString: String) throws -> URL {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: trimmed),
              let rawScheme = components.scheme, !rawScheme.isEmpty else {
            throw WebPageError.invalidURL
        }
        let scheme = rawScheme.lowercased()
        guard scheme == "http" || scheme == "https" else {
            throw WebPageError.unsupportedScheme
        }
        guard let url = components.url else { throw WebPageError.invalidURL }

        let rawHost = components.host ?? url.host ?? ""
        let host = Self.stripBracketsAndScope(rawHost)
        guard !host.isEmpty else { throw WebPageError.invalidURL }

        // inet_pton 可直接识别的标准 IP 字面量无需 DNS；其余一律经 hostResolver 解析后逐一检查。
        if Self.isIPLiteral(host) {
            guard !Self.isPrivateOrLoopbackIP(host) else { throw WebPageError.blockedHost }
            return url
        }

        // 非标准数值主机（如 0x7f000001）即使 resolver 被替换也先本地保守判一遍。
        guard !Self.isPrivateOrLoopbackIP(host) else { throw WebPageError.blockedHost }

        guard let resolved = hostResolver(host), !resolved.isEmpty else {
            // 解析失败/空结果谨慎拒绝，不盲发请求。
            throw WebPageError.blockedHost
        }
        for ip in resolved {
            let trimmedIP = ip.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedIP.isEmpty, !Self.isPrivateOrLoopbackIP(trimmedIP) else {
                throw WebPageError.blockedHost
            }
        }
        return url
    }

    private static func stripBracketsAndScope(_ raw: String) -> String {
        var host = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if host.hasPrefix("["), host.hasSuffix("]") {
            host = String(host.dropFirst().dropLast())
        }
        if let percent = host.firstIndex(of: "%") {
            host = String(host[..<percent])
        }
        return host
    }

    private static func isIPLiteral(_ host: String) -> Bool {
        let clean = stripBracketsAndScope(host)
        var v4 = [UInt8](repeating: 0, count: 4)
        let ok4 = clean.withCString { cstr in
            v4.withUnsafeMutableBytes { buf in
                inet_pton(AF_INET, cstr, buf.baseAddress) == 1
            }
        }
        if ok4 { return true }
        var v6 = [UInt8](repeating: 0, count: 16)
        return clean.withCString { cstr in
            v6.withUnsafeMutableBytes { buf in
                inet_pton(AF_INET6, cstr, buf.baseAddress) == 1
            }
        }
    }

    /// 精确二进制判断 IP 是否属于私网/回环/链路本地/未指定/CGNAT（含 IPv4-mapped IPv6）。
    static func isPrivateOrLoopbackIP(_ ip: String) -> Bool {
        isPrivateOrLoopbackIP(ip, allowNumericLookup: true)
    }

    private static func isPrivateOrLoopbackIP(_ rawIP: String, allowNumericLookup: Bool) -> Bool {
        let s = stripBracketsAndScope(rawIP)
        guard !s.isEmpty else { return false }

        var v4 = [UInt8](repeating: 0, count: 4)
        let ok4 = s.withCString { cstr in
            v4.withUnsafeMutableBytes { buf in
                inet_pton(AF_INET, cstr, buf.baseAddress) == 1
            }
        }
        if ok4 { return isPrivateIPv4(v4) }

        var v6 = [UInt8](repeating: 0, count: 16)
        let ok6 = s.withCString { cstr in
            v6.withUnsafeMutableBytes { buf in
                inet_pton(AF_INET6, cstr, buf.baseAddress) == 1
            }
        }
        if ok6 {
            // :: 未指定
            if v6.allSatisfy({ $0 == 0 }) { return true }
            // ::1 回环
            if v6[0..<15].allSatisfy({ $0 == 0 }), v6[15] == 1 { return true }
            // fc00::/7 ULA
            if (v6[0] & 0xFE) == 0xFC { return true }
            // fe80::/10 链路本地
            if v6[0] == 0xFE, (v6[1] & 0xC0) == 0x80 { return true }
            // IPv4-mapped ::ffff:a.b.c.d
            if v6[0..<10].allSatisfy({ $0 == 0 }), v6[10] == 0xFF, v6[11] == 0xFF {
                return isPrivateIPv4([v6[12], v6[13], v6[14], v6[15]])
            }
            // IPv4-compatible ::a.b.c.d
            if v6[0..<12].allSatisfy({ $0 == 0 }) {
                return isPrivateIPv4([v6[12], v6[13], v6[14], v6[15]])
            }
            // NAT64 well-known 64:ff9b::/96 内嵌 IPv4
            let nat64Prefix: [UInt8] = [0x00, 0x64, 0xff, 0x9b, 0, 0, 0, 0, 0, 0, 0, 0]
            if Array(v6[0..<12]) == nat64Prefix {
                return isPrivateIPv4([v6[12], v6[13], v6[14], v6[15]])
            }
            return false
        }

        // 非标准数值写法（0x 十六进制、纯整数、缩写点分）经本地 AI_NUMERICHOST 解析再判，绝不触发网络 DNS。
        if allowNumericLookup, looksLikeNumericHost(s) {
            if hasAmbiguousLeadingZeroOctet(s) { return true }
            for addr in numericLookup(s) where isPrivateOrLoopbackIP(addr, allowNumericLookup: false) {
                return true
            }
        }
        return false
    }

    private static func isPrivateIPv4(_ b: [UInt8]) -> Bool {
        guard b.count == 4 else { return true }
        switch b[0] {
        case 0: // 0.0.0.0/8
            return true
        case 10: // 10.0.0.0/8
            return true
        case 127: // 127.0.0.0/8
            return true
        case 169: // 169.254.0.0/16
            return b[1] == 254
        case 172: // 172.16.0.0/12
            return (b[1] & 0xF0) == 16
        case 192:
            if b[1] == 168 { return true } // 192.168.0.0/16
            if b[1] == 0, b[2] == 0 { return true } // 192.0.0.0/24 IETF 协议保留
            return false
        case 100: // 100.64.0.0/10 CGNAT
            return (b[1] & 0xC0) == 64
        case 198: // 198.18.0.0/15 benchmark 保留段
            return b[1] == 18 || b[1] == 19
        default:
            // 224.0.0.0/4 组播与 240.0.0.0/4 保留（含 255.255.255.255 广播）同样不应对外抓取
            return b[0] >= 224
        }
    }

    private static func looksLikeNumericHost(_ s: String) -> Bool {
        guard let first = s.first, first.isASCII, first.isNumber else { return false }
        let allowed: Set<Character> = Set("0123456789abcdefABCDEFxX.".map { $0 })
        return s.allSatisfy { allowed.contains($0) }
    }

    private static func hasAmbiguousLeadingZeroOctet(_ s: String) -> Bool {
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 2 else { return false }
        for part in parts where part.count > 1 && part.first == "0" && part.allSatisfy({ $0.isASCII && $0.isNumber }) {
            return true
        }
        return false
    }

    private static func numericLookup(_ host: String) -> [String] {
        resolveWithGetaddrinfo(host, numericOnly: true)
    }

    /// 默认 DNS 解析器：返回所有 IPv4/IPv6 地址字符串；失败或空结果返回 nil。
    static func defaultHostResolver(_ host: String) -> [String]? {
        let clean = stripBracketsAndScope(host)
        guard !clean.isEmpty else { return nil }
        let list = resolveWithGetaddrinfo(clean, numericOnly: false)
        return list.isEmpty ? nil : list
    }

    private static func resolveWithGetaddrinfo(_ host: String, numericOnly: Bool) -> [String] {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        hints.ai_flags = numericOnly ? AI_NUMERICHOST : 0

        var result: UnsafeMutablePointer<addrinfo>?
        let rc = host.withCString { cstr in
            getaddrinfo(cstr, nil, &hints, &result)
        }
        guard rc == 0, let first = result else { return [] }
        defer { freeaddrinfo(first) }

        var addresses: [String] = []
        var cursor: UnsafeMutablePointer<addrinfo>? = first
        while let node = cursor {
            let ai = node.pointee
            if let sa = ai.ai_addr, ai.ai_family == AF_INET || ai.ai_family == AF_INET6 {
                var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                let status = getnameinfo(
                    sa,
                    socklen_t(ai.ai_addrlen),
                    &buffer,
                    socklen_t(buffer.count),
                    nil,
                    0,
                    NI_NUMERICHOST
                )
                if status == 0 {
                    addresses.append(String(cString: buffer))
                }
            }
            cursor = ai.ai_next
        }
        return addresses
    }

    // MARK: - 内容解码与截断

    private static func extractHTMLPage(
        data: Data,
        finalURL: String,
        maxCharacters: Int,
        contentType: String
    ) throws -> FetchedWebPage {
        guard let html = decodeText(data: data, contentType: contentType) else { throw WebPageError.emptyContent }
        let extracted = HTMLTextExtractor.extract(from: html)
        let body = extracted.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { throw WebPageError.emptyContent }
        let title = (extracted.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let (text, truncated) = truncate(body, maxCharacters: maxCharacters)
        return FetchedWebPage(
            url: finalURL,
            title: title,
            text: text,
            isPassthrough: false,
            truncated: truncated
        )
    }

    private static var gb18030Encoding: String.Encoding {
        String.Encoding(
            rawValue: UInt(CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        )
    }

    private static func decodeText(data: Data, contentType: String) -> String? {
        let headerCharset = contentTypeCharset(contentType)
        let meta = metaCharset(in: data)
        let declared = (headerCharset?.isEmpty == false ? headerCharset : nil) ?? meta
        if let declared {
            let lowered = declared.lowercased()
            if lowered == "gbk" || lowered == "gb2312" || lowered == "gb18030" {
                // 优先 charset 指定编码解 GB18030（兼容 GBK/GB2312 超集）；失败再退回严格 UTF-8。
                if let gb = String(data: data, encoding: gb18030Encoding) { return gb }
                if let utf8 = String(data: data, encoding: .utf8) { return utf8 }
                return String(data: data, encoding: .isoLatin1)
            }
        }
        if let utf8 = String(data: data, encoding: .utf8) { return utf8 }
        return String(data: data, encoding: .isoLatin1)
    }

    private static func contentTypeCharset(_ contentType: String) -> String? {
        guard contentType.contains(";") else { return nil }
        for part in contentType.split(separator: ";").dropFirst() {
            let item = part.trimmingCharacters(in: .whitespacesAndNewlines)
            let lower = item.lowercased()
            if lower.hasPrefix("charset=") {
                let value = item.dropFirst("charset=".count)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
                    .lowercased()
                return value.isEmpty ? nil : value
            }
        }
        return nil
    }

    /// 从头部 4KB 字节里按 Latin-1 逐字节映射扫 <meta charset=...>，不依赖整段已解码。
    private static func metaCharset(in data: Data) -> String? {
        let sample = data.prefix(4096)
        let text = String(data: Data(sample), encoding: .isoLatin1)?.lowercased() ?? ""
        guard let regex = try? NSRegularExpression(pattern: "charset\\s*=\\s*[\"' ]*([a-z0-9_-]+)") else {
            return nil
        }
        let ns = text as NSString
        guard let match = regex.firstMatch(in: text, options: [], range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges > 1 else { return nil }
        return ns.substring(with: match.range(at: 1))
    }

    /// 按字符数截断，尽量在附近的段落/换行边界收尾，末尾固定附 `[正文已截断]`。
    static func truncate(_ text: String, maxCharacters: Int) -> (text: String, truncated: Bool) {
        let limit = max(1, maxCharacters)
        guard text.count > limit else { return (text, false) }

        let suffix = truncationNotice
        let budget = max(1, limit - suffix.count)
        let prefix = String(text.prefix(budget))
        var cut = prefix

        // 在末尾 20% 区间内优先找双换行或单换行边界，避免把长段落切得太碎。
        let minOffset = max(0, Int(Double(budget) * 0.8))
        if let range = prefix.range(of: "\n\n", options: .backwards) {
            let offset = prefix.distance(from: prefix.startIndex, to: range.lowerBound)
            if offset >= minOffset { cut = String(prefix[..<range.lowerBound]) }
        } else if let range = prefix.range(of: "\n", options: .backwards) {
            let offset = prefix.distance(from: prefix.startIndex, to: range.lowerBound)
            if offset >= minOffset { cut = String(prefix[..<range.lowerBound]) }
        }

        let trimmedCut = cut.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = trimmedCut.isEmpty ? String(prefix) : trimmedCut
        return (base + suffix, true)
    }

    private static func headerValue(_ name: String, in response: HTTPURLResponse) -> String? {
        if let value = response.value(forHTTPHeaderField: name) { return value }
        for (key, value) in response.allHeaderFields {
            if let keyString = key as? String, keyString.caseInsensitiveCompare(name) == .orderedSame {
                return String(describing: value)
            }
        }
        return nil
    }

    // MARK: - 默认 URLSession 传输（禁自动重定向 + 边下边限流）

    private static func makeURLSessionPerformer(
        timeout: TimeInterval,
        totalDeadline: TimeInterval,
        maxBytes: Int
    ) -> RequestPerformer {
        { request in
            try await performCappedRequest(
                request: request,
                timeout: timeout,
                totalDeadline: totalDeadline,
                maxBytes: maxBytes
            )
        }
    }

    private static func performCappedRequest(
        request: URLRequest,
        timeout: TimeInterval,
        totalDeadline: TimeInterval,
        maxBytes: Int
    ) async throws -> (HTTPURLResponse, Data) {
        try await CappedRequestRunner.run(
            request: request,
            timeout: timeout,
            totalDeadline: totalDeadline,
            maxBytes: maxBytes
        )
    }
}

/// 单次 HTTP 请求执行器：每次请求独立 ephemeral session，delegate 拦截自动重定向并在超限时取消下载。
/// continuation 生命周期完全由锁保护：cancelFromOutside / timeout / didComplete 谁先到谁结算，恰好一次不挂起。
final class CappedRequestRunner: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private static let redirectStatuses: Set<Int> = [301, 302, 303, 307, 308]

    private let maxBytes: Int
    private let lock = NSLock()
    private var buffer = Data()
    private var response: HTTPURLResponse?
    private var oversized = false
    private var finished = false
    private var continuation: CheckedContinuation<(HTTPURLResponse, Data), Error>?
    private var pendingResult: Result<(HTTPURLResponse, Data), Error>?
    private var pendingCancellationResult: Result<(HTTPURLResponse, Data), Error>?
    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var timerTask: _Concurrency.Task<Void, Never>?
    private var cancelledBeforeStart = false

    init(maxBytes: Int) {
        self.maxBytes = maxBytes
        super.init()
    }

    static func run(
        request: URLRequest,
        timeout: TimeInterval,
        totalDeadline: TimeInterval,
        maxBytes: Int
    ) async throws -> (HTTPURLResponse, Data) {
        let runner = CappedRequestRunner(maxBytes: maxBytes)
        return try await withTaskCancellationHandler {
            try await runner.execute(
                request: request,
                timeout: timeout,
                totalDeadline: totalDeadline
            )
        } onCancel: {
            runner.cancelFromOutside()
        }
    }

    private func execute(
        request: URLRequest,
        timeout: TimeInterval,
        totalDeadline: TimeInterval
    ) async throws -> (HTTPURLResponse, Data) {
        let effectiveTimeout = max(0.01, min(timeout, totalDeadline))
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = effectiveTimeout
        config.timeoutIntervalForResource = effectiveTimeout
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.urlCache = nil

        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<(HTTPURLResponse, Data), Error>) in
            lock.lock()
            if finished || cancelledBeforeStart {
                lock.unlock()
                cont.resume(throwing: CancellationError())
                return
            }
            continuation = cont
            lock.unlock()

            let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
            let task = session.dataTask(with: request)

            lock.lock()
            self.session = session
            self.task = task
            let cancelNow = cancelledBeforeStart || finished
            lock.unlock()

            if cancelNow {
                task.cancel()
                session.invalidateAndCancel()
                return
            }
            task.resume()

            let timer = _Concurrency.Task { [weak self] in
                try? await _Concurrency.Task.sleep(for: .milliseconds(max(1, Int(effectiveTimeout * 1000))))
                guard !_Concurrency.Task.isCancelled, let self else { return }
                self.timeoutFromTimer()
            }
            lock.lock()
            if finished {
                lock.unlock()
                timer.cancel()
            } else {
                timerTask = timer
                lock.unlock()
            }
        }
    }

    func setContinuation(_ cont: CheckedContinuation<(HTTPURLResponse, Data), Error>) {
        lock.lock()
        if finished || cancelledBeforeStart {
            let result = pendingResult ?? pendingCancellationResult ?? .failure(CancellationError())
            pendingResult = nil
            pendingCancellationResult = nil
            lock.unlock()
            cont.resume(with: result)
            return
        }
        continuation = cont
        lock.unlock()
    }

    func cancelFromOutside() {
        lock.lock()
        if finished {
            lock.unlock()
            return
        }
        cancelledBeforeStart = true
        finished = true
        let cont = continuation
        continuation = nil
        pendingCancellationResult = .failure(CancellationError())
        let currentTask = task
        task = nil
        let currentSession = session
        session = nil
        let timer = timerTask
        timerTask = nil
        lock.unlock()

        timer?.cancel()
        // 先立即结算外层 continuation（即使 task/session 尚未建立或 delegate 永不回调也绝不挂起），再取消底层。
        cont?.resume(throwing: CancellationError())
        currentTask?.cancel()
        currentSession?.invalidateAndCancel()
    }

    private func timeoutFromTimer() {
        finish(with: .failure(WebPageError.timeout), invalidateStyle: .cancel)
    }

    private func finishWith(_ result: Result<(HTTPURLResponse, Data), Error>) {
        finish(with: result, invalidateStyle: .none)
    }

    private enum InvalidateStyle { case none, cancel, finish }

    private func finish(with result: Result<(HTTPURLResponse, Data), Error>, invalidateStyle: InvalidateStyle) {
        lock.lock()
        guard !finished else { lock.unlock(); return }
        finished = true
        let cont = continuation
        continuation = nil
        if cont == nil { pendingResult = result }
        let currentSession = session
        session = nil
        task = nil
        let timer = timerTask
        timerTask = nil
        lock.unlock()

        timer?.cancel()
        switch invalidateStyle {
        case .none:
            currentSession?.finishTasksAndInvalidate()
        case .cancel:
            currentSession?.invalidateAndCancel()
        case .finish:
            break
        }
        cont?.resume(with: result)
    }

    // MARK: URLSessionTaskDelegate / URLSessionDataDelegate

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        // 绝不自动跳：把 30x 原样交回上层手动逐跳校验。
        completionHandler(nil)
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        lock.lock()
        self.response = response as? HTTPURLResponse
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let isRedirect = Self.redirectStatuses.contains(status)
        let expected = response.expectedContentLength
        if !isRedirect, expected > Int64(maxBytes) {
            oversized = true
        }
        let shouldCancel = oversized
        lock.unlock()

        if shouldCancel {
            dataTask.cancel()
            completionHandler(.cancel)
        } else {
            completionHandler(.allow)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        let status = response?.statusCode ?? 0
        if Self.redirectStatuses.contains(status) || oversized {
            // 重定向响应正文不缓冲也不做 tooLarge 判定；已超限的直接忽略后续分片。
            lock.unlock()
            return
        }
        buffer.append(data)
        if buffer.count > maxBytes {
            oversized = true
        }
        let shouldCancel = oversized
        lock.unlock()
        if shouldCancel { dataTask.cancel() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        guard !finished else { lock.unlock(); return }
        finished = true
        let cont = continuation
        continuation = nil
        let resp = response
        let body = buffer
        let wasOversized = oversized
        let currentSession = self.session
        self.session = nil
        self.task = nil
        let timer = timerTask
        timerTask = nil
        lock.unlock()

        timer?.cancel()
        // finishTasksAndInvalidate 让 session 释放对 self 的强引用，避免 delegate 循环引用。
        currentSession?.finishTasksAndInvalidate()

        if wasOversized {
            cont?.resume(throwing: WebPageError.tooLarge)
        } else if let error {
            cont?.resume(throwing: error)
        } else if let resp {
            cont?.resume(returning: (resp, body))
        } else {
            cont?.resume(throwing: WebPageError.invalidURL)
        }
    }
}

/// 单次请求 deadline 竞态盒：保证 continuation 恰好结算一次，超时/取消立即结算外层并取消子任务与计时器。
private final class RequestDeadlineRaceBox: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<(HTTPURLResponse, Data), Error>?
    private var child: _Concurrency.Task<Void, Never>?
    private var timer: _Concurrency.Task<Void, Never>?
    private var deliveredResult: Result<(HTTPURLResponse, Data), Error>?
    private var cancelledBeforeAttach = false

    func attach(
        continuation: CheckedContinuation<(HTTPURLResponse, Data), Error>,
        child: _Concurrency.Task<Void, Never>,
        timer: _Concurrency.Task<Void, Never>
    ) {
        lock.lock()
        if let result = deliveredResult {
            lock.unlock()
            timer.cancel(); child.cancel()
            continuation.resume(with: result)
            return
        }
        if cancelledBeforeAttach {
            lock.unlock()
            timer.cancel(); child.cancel()
            continuation.resume(throwing: CancellationError())
            return
        }
        self.continuation = continuation
        self.child = child
        self.timer = timer
        lock.unlock()
    }

    func resume(with result: Result<(HTTPURLResponse, Data), Error>) {
        lock.lock()
        guard deliveredResult == nil, !cancelledBeforeAttach else {
            lock.unlock()
            return
        }
        deliveredResult = result
        let cont = continuation
        continuation = nil
        let runningChild = child
        child = nil
        let runningTimer = timer
        timer = nil
        lock.unlock()
        runningTimer?.cancel()
        runningChild?.cancel()
        cont?.resume(with: result)
    }

    func cancel() {
        lock.lock()
        if deliveredResult != nil || cancelledBeforeAttach {
            lock.unlock()
            return
        }
        cancelledBeforeAttach = true
        let cont = continuation
        continuation = nil
        let runningChild = child
        child = nil
        let runningTimer = timer
        timer = nil
        lock.unlock()
        runningTimer?.cancel()
        runningChild?.cancel()
        cont?.resume(throwing: CancellationError())
    }
}
