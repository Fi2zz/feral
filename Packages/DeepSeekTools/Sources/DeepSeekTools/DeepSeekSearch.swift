import Foundation

/// 一条 DeepSeek 搜索结果。`summary` 给模型读，`snippet` 用于界面展示。
public struct DeepSeekSearchResult: Sendable, Equatable {
    public let title: String
    public let url: String
    public let snippet: String
    public let summary: String
    public let content: String
    public let siteName: String?
    public let date: String?
    public let authority: Int?
    public let rerankScore: Double?

    public init(
        title: String,
        url: String,
        snippet: String = "",
        summary: String = "",
        content: String = "",
        siteName: String? = nil,
        date: String? = nil,
        authority: Int? = nil,
        rerankScore: Double? = nil
    ) {
        self.title = title
        self.url = url
        self.snippet = snippet
        self.summary = summary
        self.content = content
        self.siteName = siteName
        self.date = date
        self.authority = authority
        self.rerankScore = rerankScore
    }
}

/// `POST /v1/tools/search` 的传输细节：请求体、响应解码、服务端错误提取。
enum DeepSeekSearch {
    /// 搜索结果带正文，留 4 MB 上限，超过按解析失败处理。
    static let maxResponseBytes = 4 * 1024 * 1024
    static let timeout: TimeInterval = 12

    static func endpoint(baseURL: URL) -> URL {
        baseURL.appendingPathComponent("v1/tools/search")
    }

    static func search(
        apiKey: String,
        session: URLSession,
        baseURL: URL,
        query: String,
        count: Int,
        needContent: Bool
    ) async throws -> [DeepSeekSearchResult] {
        // 接口要求 query / ori_question 为 1–128 个 Unicode 字符。
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let searchQuery = String(trimmed.prefix(128))

        let body: Data
        do {
            body = try JSONSerialization.data(withJSONObject: [
                "query": searchQuery,
                "count": count,
                "ori_question": searchQuery,
                "need_content": needContent,
            ])
        } catch {
            throw DeepSeekToolsError(
                feature: .search,
                kind: .decoding,
                message: error.localizedDescription
            )
        }

        var request = URLRequest(url: endpoint(baseURL: baseURL))
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw DeepSeekToolsError(
                feature: .search,
                kind: .transport,
                message: error.localizedDescription
            )
        }

        guard let http = response as? HTTPURLResponse else {
            throw DeepSeekToolsError(
                feature: .search,
                kind: .transport,
                message: "not an HTTP response"
            )
        }
        guard http.statusCode == 200 else {
            throw DeepSeekToolsError(
                feature: .search,
                kind: .http,
                status: http.statusCode,
                message: serverMessage(from: data)
            )
        }
        guard data.count <= maxResponseBytes else {
            throw DeepSeekToolsError(
                feature: .search,
                kind: .decoding,
                message: "response larger than \(maxResponseBytes) bytes"
            )
        }
        guard let payload = try? JSONDecoder().decode(Response.self, from: data) else {
            throw DeepSeekToolsError(
                feature: .search,
                kind: .decoding,
                message: String(decoding: data.prefix(200), as: UTF8.self)
            )
        }
        return payload.results.map { result in
            DeepSeekSearchResult(
                title: result.title ?? "",
                url: result.url ?? "",
                snippet: result.snippet ?? "",
                summary: result.summary ?? "",
                content: result.content ?? "",
                siteName: result.siteName,
                date: result.date,
                authority: result.authority,
                rerankScore: result.rerankScore
            )
        }
    }

    private struct Response: Decodable {
        let results: [Result]
    }

    private struct Result: Decodable {
        let title: String?
        let url: String?
        let snippet: String?
        let summary: String?
        let content: String?
        let siteName: String?
        let date: String?
        let authority: Int?
        let rerankScore: Double?

        enum CodingKeys: String, CodingKey {
            case title, url, snippet, summary, content, date, authority
            case siteName = "site_name"
            case rerankScore = "rerank_score"
        }
    }

    private struct ServerError: Decodable {
        struct Detail: Decodable { let message: String? }
        let error: Detail?
    }

    private static func serverMessage(from data: Data) -> String {
        guard let payload = try? JSONDecoder().decode(ServerError.self, from: data),
              let message = payload.error?.message else { return "" }
        return message
    }
}
