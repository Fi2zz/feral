import Testing

@testable import Feral

@Suite("图片预处理")
struct MarkdownImagePreprocessorTests {
    @Test("独占一行的图片保持原样")
    func blockImageKept() {
        #expect(
            MarkdownImagePreprocessor.process("![图](https://e.com/a.png)")
                == "![图](https://e.com/a.png)"
        )
    }

    @Test("行内图片改成可点链接")
    func inlineImageBecomesLink() {
        #expect(
            MarkdownImagePreprocessor.process("看图 ![猫](https://e.com/c.png) 再说")
                == "看图 [🖼 猫](https://e.com/c.png) 再说"
        )
    }

    @Test("空 alt 用「图片」兜底")
    func emptyAltGetsFallback() {
        #expect(
            MarkdownImagePreprocessor.process("看 ![](https://e.com/c.png)")
                == "看 [🖼 图片](https://e.com/c.png)"
        )
    }

    @Test("围栏代码块里的图片语法不动")
    func fencedCodeUntouched() {
        let input = "```md\n![猫](https://e.com/c.png)\n```"
        #expect(MarkdownImagePreprocessor.process(input) == input)
    }

    @Test("波浪线围栏也认")
    func tildeFenceUntouched() {
        let input = "~~~md\n![猫](https://e.com/c.png)\n~~~"
        #expect(MarkdownImagePreprocessor.process(input) == input)
    }

    @Test("四个反引号围栏里的三层围栏示例不被提前关闭")
    func longerFenceKeepsInnerFence() {
        let input = "````md\n```swift\n![猫](https://e.com/c.png)\n```\n````"
        #expect(MarkdownImagePreprocessor.process(input) == input)
    }

    @Test("缩进代码块里的图片语法不动")
    func indentedCodeUntouched() {
        let input = "    ![猫](https://e.com/c.png)"
        #expect(MarkdownImagePreprocessor.process(input) == input)
    }

    @Test("非 http(s) 的行内图片降级为文字")
    func nonHTTPInlineBecomesText() {
        #expect(MarkdownImagePreprocessor.process("图 ![猫](ftp://e.com/c.png)") == "图 猫")
    }

    @Test("一行多张图片都改写")
    func multipleInlineImages() {
        #expect(
            MarkdownImagePreprocessor.process("![a](https://e.com/a.png) 和 ![b](https://e.com/b.png)")
                == "[🖼 a](https://e.com/a.png) 和 [🖼 b](https://e.com/b.png)"
        )
    }
}
