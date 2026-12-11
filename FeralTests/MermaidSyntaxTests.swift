import Foundation
import Testing

@testable import Feral

@Suite("Mermaid 源码识别")
struct MermaidSyntaxTests {
    @Test("mermaid 语言标记返回源码")
    func acceptsMermaid() {
        #expect(
            MermaidSyntax.source(language: "mermaid", content: "flowchart LR\n A --> B")
                == "flowchart LR\n A --> B"
        )
    }

    @Test("语言标记忽略大小写和首尾空白")
    func trimsLanguage() {
        #expect(MermaidSyntax.source(language: " Mermaid ", content: "graph TD\n A --> B") != nil)
    }

    @Test("其他语言和缺失语言不当作图表")
    func rejectsOtherLanguages() {
        #expect(MermaidSyntax.source(language: "swift", content: "let a = 1") == nil)
        #expect(MermaidSyntax.source(language: nil, content: "graph TD\n A --> B") == nil)
        #expect(MermaidSyntax.source(language: "", content: "graph TD\n A --> B") == nil)
    }

    @Test("空内容不渲染")
    func rejectsEmptyContent() {
        #expect(MermaidSyntax.source(language: "mermaid", content: "") == nil)
        #expect(MermaidSyntax.source(language: "mermaid", content: "  \n\t") == nil)
    }

    @Test("源码原样交给渲染器，保留缩进")
    func keepsSourceVerbatim() {
        let source = "flowchart LR\n  A[开始] --> B{判断}\n"
        #expect(MermaidSyntax.source(language: "mermaid", content: source) == source)
    }
}
