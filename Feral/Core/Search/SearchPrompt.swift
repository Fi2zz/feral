import Foundation

/// 把搜索命中和抓回来的正文包成给模型看的外部数据块（叶子层转义闭合标签与属性，防外部数据逃逸外层信封）。
enum SearchPrompt {
    private static func escapingAttribute(_ raw: String) -> String {
        raw.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    static func resultsBlock(_ hits: [SearchHit]) -> String {
        let items = hits.enumerated().map { index, hit -> String in
            var lines = ["[\(index + 1)] \(ContextCompactor.escapingClosingTags(hit.title))"]
            if !hit.url.isEmpty { lines.append("URL: \(ContextCompactor.escapingClosingTags(hit.url))") }
            let body = (hit.summary?.isEmpty == false ? hit.summary! : hit.snippet)
            if !body.isEmpty { lines.append(ContextCompactor.escapingClosingTags(body)) }
            return lines.joined(separator: "\n")
        }.joined(separator: "\n\n")
        return "<search_results>\n\(items)\n</search_results>"
    }

    static func pagesBlock(_ pages: [FetchedPage]) -> String {
        let items = pages.map { page in
            "<page url=\"\(escapingAttribute(page.url))\">\n\(ContextCompactor.escapingClosingTags(page.text))\n</page>"
        }.joined(separator: "\n\n")
        return "<page_contents>\n\(items)\n</page_contents>"
    }
}
