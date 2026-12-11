import Foundation
import Testing

@testable import Feral

@Suite("web_search 工具")
struct WebSearchToolTests {
    @Test("把搜索结果格式成标题、链接、摘要")
    func formatsResults() {
        let bundle = SearchBundle(
            hits: [
                SearchHit(title: "OpenCode 用量", url: "https://example.com/a", snippet: "接口说明"),
                SearchHit(title: "模型用量", url: "https://example.com/b", snippet: "按模型拆分"),
            ],
            pages: []
        )

        let text = WebSearchTool.format(bundle)

        #expect(text.contains("OpenCode 用量"))
        #expect(text.contains("https://example.com/a"))
        #expect(text.contains("接口说明"))
        #expect(text.contains("模型用量"))
    }

    @Test("空结果有可读文案")
    func emptyResults() {
        #expect(WebSearchTool.format(.empty) == "没有搜到结果。")
    }

}
