@testable import FeralSharedVoice
import Testing
@testable import Feral

@Suite("TTS 文本清洗与断句")
struct TtsSpeechTextTests {
    @Test("去掉围栏代码与 mermaid，只留正文")
    func removesCode() {
        let raw = "前文\n```swift\nlet x = 1\n```\n后文\n```mermaid\ngraph TD;\n```"
        #expect(TtsSpeechText.cleaned(raw).contains("前文"))
        #expect(TtsSpeechText.cleaned(raw).contains("后文"))
        #expect(TtsSpeechText.cleaned(raw).contains("let x") == false)
        #expect(TtsSpeechText.cleaned(raw).contains("graph TD") == false)
    }

    @Test("图片去掉，链接留文字，标题/列表/表格符号不念")
    func stripsMarkdown() {
        let raw = "# 标题\n- 第一项\n| 甲 | 乙 |\n|---|---|\n![图](https://x/y.png) 见[文档](https://a/b)。"
        let text = TtsSpeechText.cleaned(raw)
        #expect(text.contains("标题"))
        #expect(text.contains("第一项"))
        #expect(text.contains("文档"))
        #expect(text.contains("![") == false)
        #expect(text.contains("https://") == false)
        #expect(text.contains("|---") == false)
    }

    @Test("（已停止）不读")
    func dropsStoppedSuffix() {
        #expect(TtsSpeechText.cleaned("讲完了。\n\n（已停止）") == "讲完了。")
    }

    @Test("同一前缀多次喂入不重复、不丢句")
    func incrementalNoDuplicate() {
        var feeder = TtsSentenceFeeder()
        #expect(feeder.append("第一句。") == ["第一句。"])
        #expect(feeder.append("第一句。第二句。") == ["第二句。"])
        #expect(feeder.append("第一句。第二句。第三句") == [])
        #expect(feeder.finish() == ["第三句"])
    }

    @Test("未闭合代码围栏内不出声")
    func unclosedFence() {
        var feeder = TtsSentenceFeeder()
        #expect(feeder.append("正文。\n```swift\nlet x = 1。") == ["正文。"])
        #expect(feeder.finish() == [])
    }

    @Test("无标点长文在逗号或硬上限处切开")
    func longSentenceSplit() {
        var feeder = TtsSentenceFeeder()
        let commaText = String(repeating: "甲", count: 130) + "，" + String(repeating: "乙", count: 130)
        let chunks = feeder.append(commaText)
        #expect(chunks.first?.count ?? 0 <= 200)
        let hard = String(repeating: "丙", count: 450)
        var hardFeeder = TtsSentenceFeeder()
        let hardChunks = hardFeeder.finish() + hardFeeder.append(hard)
        #expect(hardChunks.allSatisfy { $0.count <= 200 })
    }

    @Test("行内代码去反引号留文字")
    func stripsInlineCode() {
        #expect(TtsSpeechText.cleaned("`let x = 1`") == "let x = 1")
        #expect(TtsSpeechText.cleaned("``code``") == "code")
        #expect(TtsSpeechText.cleaned("用 `for` 循环。") == "用 for 循环。")
    }

    @Test("流式行内代码不吐反引号，也不在代码内断句")
    func streamingInlineCode() {
        var feeder = TtsSentenceFeeder()
        #expect(feeder.append("他用 `for` 循环。") == ["他用 for 循环。"])
        #expect(feeder.finish() == [])

        var terminatorFeeder = TtsSentenceFeeder()
        #expect(terminatorFeeder.append("看 `a。b` 结束。") == ["看 a。b 结束。"])
    }

    @Test("汉字算 2 个计费字符")
    func billing() {
        #expect(TtsSpeechText.billingCharacters("你好") == 4)
        #expect(TtsSpeechText.billingCharacters("ok 你好") == 7)
    }

    @Test("纯代码 / 纯图片没有可播内容")
    func noSpeakableContent() {
        #expect(TtsSpeechText.hasSpeakableContent("```swift\nlet x = 1\n```") == false)
        #expect(TtsSpeechText.hasSpeakableContent("![图](https://x/y.png)") == false)
        #expect(TtsSpeechText.hasSpeakableContent("有字。"))
    }
}
