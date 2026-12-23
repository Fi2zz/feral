import Foundation

public struct KimiHTTPRequest: Sendable {
    public var url: URL
    public var method: String
    public var headers: [String: String]
    public var body: Data?
    /// 文件流上传地址；非 nil 时优先于 `body`。
    public var fileURL: URL?
    public var timeout: TimeInterval
    public var uploadProgress: (@Sendable (_ sentBytes: Int64, _ totalBytes: Int64) -> Void)?

    public init(
        url: URL,
        method: String = "GET",
        headers: [String: String] = [:],
        body: Data? = nil,
        fileURL: URL? = nil,
        timeout: TimeInterval = 35,
        uploadProgress: (@Sendable (Int64, Int64) -> Void)? = nil
    ) {
        self.url = url
        self.method = method
        self.headers = headers
        self.body = body
        self.fileURL = fileURL
        self.timeout = timeout
        self.uploadProgress = uploadProgress
    }
}

public struct KimiHTTPResponse: Sendable, Equatable {
    public var statusCode: Int
    /// 所有 header key 统一小写。
    public var headers: [String: String]
    public var body: Data
    /// 多 `Set-Cookie` 原始行（若传输层能取得多行则填充；否则由 `headers["set-cookie"]` 拆出）。
    public var setCookieHeaders: [String]

    public init(
        statusCode: Int,
        headers: [String: String],
        body: Data,
        setCookieHeaders: [String] = []
    ) {
        self.statusCode = statusCode
        var lowered: [String: String] = [:]
        for (key, value) in headers {
            lowered[key.lowercased()] = value
        }
        self.headers = lowered
        self.body = body
        if setCookieHeaders.isEmpty, let combined = lowered["set-cookie"] {
            self.setCookieHeaders = KimiSetCookieParser.split(combined)
        } else {
            self.setCookieHeaders = setCookieHeaders
        }
    }

    public func value(forHeader name: String) -> String? {
        headers[name.lowercased()]
    }

    public var jsonObject: Any? {
        try? JSONSerialization.jsonObject(with: body, options: [.fragmentsAllowed])
    }
}

public protocol KimiHTTPTransport: Sendable {
    func perform(_ request: KimiHTTPRequest) async throws -> KimiHTTPResponse
}

/// 拆合并后的 `Set-Cookie`：仅在逗号后出现 `token=`（`token` 内无空白、`;`、`,`、`=`）时切分，避免切开 Expires 日期。
enum KimiSetCookieParser {
    static func split(_ combined: String) -> [String] {
        let chars = Array(combined)
        var results: [String] = []
        var segmentStart = 0
        var index = 0
        while index < chars.count {
            if chars[index] == "," {
                var lookahead = index + 1
                while lookahead < chars.count, chars[lookahead] == " " || chars[lookahead] == "\t" {
                    lookahead += 1
                }
                let nameStart = lookahead
                while lookahead < chars.count {
                    let c = chars[lookahead]
                    if c == "=" { break }
                    if c.isWhitespace || c == ";" || c == "," { break }
                    lookahead += 1
                }
                if lookahead < chars.count, chars[lookahead] == "=", lookahead > nameStart {
                    let piece = String(chars[segmentStart..<index]).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !piece.isEmpty { results.append(piece) }
                    segmentStart = index + 1
                    index = segmentStart
                    continue
                }
            }
            index += 1
        }
        let last = String(chars[segmentStart...]).trimmingCharacters(in: .whitespacesAndNewlines)
        if !last.isEmpty { results.append(last) }
        return results
    }
}
