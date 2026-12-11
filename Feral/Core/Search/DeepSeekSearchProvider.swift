import DeepSeekTools
import Foundation

/// DeepSeek Search：一次请求带回命中项与正文，映射成 App 的搜索模型。
struct DeepSeekSearchProvider: Sendable {
    private let client: DeepSeekToolsClient

    init(apiKey: String, session: URLSession = .shared) {
        client = DeepSeekToolsClient(apiKey: apiKey, session: session)
    }

    func search(
        _ query: String,
        limit: Int = 5,
        fetchCount: Int = 2,
        maxCharacters: Int = 3000
    ) async throws -> SearchBundle {
        let results = try await client.search(query, count: limit, needContent: true)
        let hits = results.map { result in
            SearchHit(
                title: result.title,
                url: result.url,
                snippet: result.snippet,
                summary: result.summary.isEmpty ? nil : result.summary
            )
        }
        let pages = results
            .filter { !$0.content.isEmpty }
            .prefix(fetchCount)
            .map { result in
                FetchedPage(
                    url: result.url,
                    text: String(result.content.prefix(maxCharacters))
                )
            }
        return SearchBundle(hits: hits, pages: Array(pages))
    }
}
