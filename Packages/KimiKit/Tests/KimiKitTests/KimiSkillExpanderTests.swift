import Testing
@testable import KimiKit

@Suite("KimiSkillExpander 技能参数展开")
struct KimiSkillExpanderTests {
    @Test("分词器支持空格与单双引号分组，越界索引替换为空串")
    func tokenizerAndPositional() {
        let result = KimiSkillExpander.expand(
            template: "$0|$1|$2|$3",
            args: "fix \"login error\" now"
        )
        #expect(result == "fix|login error|now|")

        #expect(KimiSkillExpander.expand(template: "$0|$1", args: "'hello world' plain") == "hello world|plain")
        #expect(KimiSkillExpander.expand(template: "<$0><$1>", args: "\"\" x") == "<><x>")
        #expect(KimiSkillExpander.expand(template: "$0,$1", args: "  a   b  ") == "a,b")
        #expect(KimiSkillExpander.expand(template: "$0,$1", args: "only") == "only,")
    }

    @Test("$ARGUMENTS 保留原始未 trim 整串，$ARGUMENTS[N] 取分词")
    func argumentsPlaceholders() {
        #expect(KimiSkillExpander.expand(template: "[$ARGUMENTS]", args: "  a  b  ") == "[  a  b  ]")
        #expect(KimiSkillExpander.expand(template: "$ARGUMENTS[0]/$ARGUMENTS[2]", args: "a b c") == "a/c")
        #expect(KimiSkillExpander.expand(template: "$ARGUMENTS[5]", args: "a") == "")
        #expect(KimiSkillExpander.expand(template: "$10", args: "0 1 2 3 4 5 6 7 8 9 ten") == "ten")
    }

    @Test("命名参数按 argumentNames 下标替换且不吞长变量名前缀")
    func namedArguments() {
        let out = KimiSkillExpander.expand(
            template: "open $path in $mode ($0) [$pathExtra]",
            argumentNames: ["path", "mode"],
            args: "a.txt read"
        )
        #expect(out == "open a.txt in read (a.txt) [$pathExtra]")

        let missing = KimiSkillExpander.expand(template: "$mode", argumentNames: ["path", "mode"], args: "only")
        #expect(missing == "")
    }

    @Test("参数值 XML 转义 & < > 且替换不回溯二次展开")
    func xmlEscapingAndNoReexpansion() {
        #expect(KimiSkillExpander.expand(template: "$ARGUMENTS", args: "<a & b>") == "&lt;a &amp; b&gt;")
        #expect(KimiSkillExpander.expand(template: "$0", args: "a&b<c>d") == "a&amp;b&lt;c&gt;d")
        // 参数值里的 $1 不被再次替换
        #expect(KimiSkillExpander.expand(template: "$1 and $0", args: "a $1") == "$1 and a")
        // 反斜杠原样保留
        #expect(KimiSkillExpander.expand(template: "$0", args: #"C:\tmp\x"#) == #"C:\tmp\x"#)
    }

    @Test("无占位符且 args trim 非空时追加 ARGUMENTS 行；空白 args 不追加")
    func trailingArgumentsLine() {
        #expect(KimiSkillExpander.expand(template: "Summarize the file.", args: "README.md")
            == "Summarize the file.\n\nARGUMENTS: README.md")
        #expect(KimiSkillExpander.expand(template: "Summarize", args: " a<b ")
            == "Summarize\n\nARGUMENTS:  a&lt;b ")
        #expect(KimiSkillExpander.expand(template: "Do it", args: "   ") == "Do it")
        #expect(KimiSkillExpander.expand(template: "Do it", args: "") == "Do it")
        // 模板含占位符但越界替换为空串时，不追加 ARGUMENTS 行
        #expect(KimiSkillExpander.expand(template: "arg=$2", args: "only") == "arg=")
    }
}
