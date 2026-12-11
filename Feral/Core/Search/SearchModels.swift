import Foundation

/// 一条搜索结果。url 为空表示服务器只回了一段纯文本。
struct SearchHit: Identifiable, Equatable, Codable, Sendable {
    let id: UUID
    var title: String
    var url: String
    var snippet: String
    /// 长摘要，给模型读；旧快照没有这个字段，解码为 nil。
    var summary: String?

    init(
        id: UUID = UUID(),
        title: String,
        url: String,
        snippet: String = "",
        summary: String? = nil
    ) {
        self.id = id
        self.title = title
        self.url = url
        self.snippet = snippet
        self.summary = summary
    }
}

/// 抓回来的网页正文。
struct FetchedPage: Equatable, Sendable {
    var url: String
    var text: String
}

/// 一次「搜索 + 抓正文」的结果。
struct SearchBundle: Equatable, Sendable {
    var hits: [SearchHit]
    var pages: [FetchedPage]

    static let empty = SearchBundle(hits: [], pages: [])

    var isEmpty: Bool { hits.isEmpty && pages.isEmpty }
}

/// 搜索结果落库用的编解码。只存命中项（标题/链接/摘要），抓回的正文太长，不入库。
enum SearchSnapshotCodec {
    static func encode(_ hits: [SearchHit]) -> String {
        guard !hits.isEmpty, let data = try? JSONEncoder().encode(hits) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    static func decode(_ raw: String) -> [SearchHit] {
        guard !raw.isEmpty, let data = raw.data(using: .utf8) else { return [] }
        return (try? JSONDecoder().decode([SearchHit].self, from: data)) ?? []
    }
}
