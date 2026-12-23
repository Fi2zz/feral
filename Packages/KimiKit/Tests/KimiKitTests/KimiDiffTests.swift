import Foundation
import Testing
@testable import KimiKit

@Suite("KimiDiff LCS 与 unified diff 解析")
struct KimiDiffTests {
    private func summary(_ lines: [KimiDiffLine]) -> [String] {
        lines.map { "\($0.kind.rawValue):\($0.text):\($0.oldLine.map(String.init) ?? "-"):\($0.newLine.map(String.init) ?? "-")" }
    }

    @Test("KimiDiffLine 字段、id 与 displayText 前缀约定")
    func lineModelAndDisplayText() {
        #expect(KimiDiffLineKind.context.rawValue == "context")
        #expect(KimiDiffLineKind.add.rawValue == "add")
        #expect(KimiDiffLineKind.delete.rawValue == "delete")
        #expect(KimiDiffLineKind.meta.rawValue == "meta")

        let add = KimiDiffLine(id: 3, kind: .add, text: "new", oldLine: nil, newLine: 2)
        #expect(add.id == 3)
        #expect(add.displayText == "+new")
        let del = KimiDiffLine(kind: .delete, text: "old")
        #expect(del.displayText == "-old")
        let ctx = KimiDiffLine(kind: .context, text: "same")
        #expect(ctx.displayText == " same")
        let meta = KimiDiffLine(kind: .meta, text: "@@ -1 +1 @@")
        #expect(meta.displayText == "@@ -1 +1 @@")
    }

    @Test("空字符串为 0 行、尾换行不产生幻影空行、CRLF 归一")
    func splitConvention() {
        #expect(KimiDiff.lines(before: "", after: "").isEmpty)
        #expect(KimiDiff.unifiedString(before: "", after: "") == "")

        let adds = KimiDiff.lines(before: "", after: "a\nb\n")
        #expect(adds.map(\.kind) == [.add, .add])
        #expect(adds.map(\.text) == ["a", "b"])
        #expect(adds.map(\.newLine) == [1, 2])
        #expect(adds.allSatisfy { $0.oldLine == nil })
        #expect(adds.map(\.id) == [0, 1])

        // "a\nb" 与 "a\nb\n" 行视图一致（尾换行不额外产生空行）
        #expect(KimiDiff.lines(before: "a\nb", after: "a\nb\n").allSatisfy { $0.kind == .context })
        // 真正的空行保留
        let blankLine = KimiDiff.lines(before: "a\n\n", after: "")
        #expect(blankLine.map(\.kind) == [.delete, .delete])
        #expect(blankLine.map(\.text) == ["a", ""])

        let crlf = KimiDiff.lines(before: "a\r\nb\r\n", after: "a\nb\n")
        #expect(crlf.allSatisfy { $0.kind == .context })
    }

    @Test("LCS 计算真 diff：单行修改与局部插入删除带精确行号")
    func lcsRealDiff() {
        let before = "one\ntwo\nthree\nfour"
        let after = "one\ntwo changed\nthree\nthree-bis\nfour"
        let lines = KimiDiff.lines(before: before, after: after)
        #expect(summary(lines) == [
            "context:one:1:1",
            "delete:two:2:-",
            "add:two changed:-:2",
            "context:three:3:3",
            "add:three-bis:-:4",
            "context:four:4:5",
        ])
        #expect(KimiDiff.unifiedString(before: before, after: after) == [
            " one",
            "-two",
            "+two changed",
            " three",
            "+three-bis",
            " four",
        ].joined(separator: "\n"))
    }

    @Test("超 1_000_000 预算时退化为前 500 delete + meta + 后 500 add 且行号安全")
    func budgetFallback() {
        let oldLines = (0..<1200).map { "old-line-\($0)" }
        let newLines = (0..<1200).map { "new-line-\($0)" }
        let lines = KimiDiff.lines(before: oldLines.joined(separator: "\n"), after: newLines.joined(separator: "\n"))
        #expect(lines.count == 1001)
        #expect(lines.map(\.id) == Array(0..<1001))

        let deletes = Array(lines.prefix(500))
        #expect(deletes.allSatisfy { $0.kind == .delete && $0.newLine == nil })
        #expect(deletes.map(\.oldLine) == (1...500).map { $0 })

        let metas = lines.filter { $0.kind == .meta }
        #expect(metas.count == 1)
        #expect(lines[500].kind == .meta)
        #expect(lines[500].text == "… 1400 行未展开 …")

        let adds = Array(lines.suffix(500))
        #expect(adds.allSatisfy { $0.kind == .add && $0.oldLine == nil })
        #expect(adds.map(\.newLine) == (1...500).map { $0 })
    }

    @Test("先裁公共前后缀：长公共上下文下中段很小不会触发预算退化")
    func commonPrefixSuffixTrimming() {
        let prefix = (0..<2000).map { "shared-head-\($0)" }
        let suffix = (0..<2000).map { "shared-tail-\($0)" }
        let before = (prefix + ["old-a", "old-b", "old-c"] + suffix).joined(separator: "\n")
        let after = (prefix + ["new-x"] + suffix).joined(separator: "\n")
        let lines = KimiDiff.lines(before: before, after: after)
        #expect(lines.count == 4004)
        #expect(lines.filter { $0.kind == .meta }.isEmpty)
        #expect(lines.filter { $0.kind == .delete }.map(\.text) == ["old-a", "old-b", "old-c"])
        #expect(lines.filter { $0.kind == .add }.map(\.text) == ["new-x"])
        #expect(lines.map(\.oldLine).compactMap { $0 } == Array(1...4003))
        #expect(lines.map(\.newLine).compactMap { $0 } == Array(1...4001))
    }

    @Test("解析真实 git unified diff：头部 meta、hunk 行号与上下文/增删精确")
    func parseRealGitUnifiedDiff() {
        let diff = """
        diff --git aa.swift bb.swift
        index 823da2a..bc4e8a2 100644
        --- aa.swift
        +++ bb.swift
        @@ -1,9 +1,12 @@
         import Foundation

        -func greet(name: String) -> String {
        -    let message = "Hello, \\(name)"
        +func greet(name: String, loud: Bool = false) -> String {
        +    var message = "Hello, \\(name)"
        +    if loud {
        +        message = message.uppercased()
        +    }
             print(message)
             return message
         }

        -let unused = 42
        +let count = 3
        """
        let parsed = KimiDiff.parseUnified(diff)
        let body = parsed.filter { $0.kind != .meta }
        #expect(summary(body) == [
            "context:import Foundation:1:1",
            "context::2:2",
            "delete:func greet(name: String) -> String {:3:-",
            "delete:    let message = \"Hello, \\(name)\":4:-",
            "add:func greet(name: String, loud: Bool = false) -> String {:-:3",
            "add:    var message = \"Hello, \\(name)\":-:4",
            "add:    if loud {:-:5",
            "add:        message = message.uppercased():-:6",
            "add:    }:-:7",
            "context:    print(message):5:8",
            "context:    return message:6:9",
            "context:}:7:10",
            "context::8:11",
            "delete:let unused = 42:9:-",
            "add:let count = 3:-:12",
        ])
        #expect(parsed.contains { $0.kind == .meta && $0.text.hasPrefix("@@ -1,9 +1,12 @@") })
        #expect(parsed.map(\.id) == Array(0..<parsed.count))

        // 与 LCS 结果在非 meta 行上完全一致
        let before = [
            "import Foundation", "", "func greet(name: String) -> String {",
            "    let message = \"Hello, \\(name)\"", "    print(message)", "    return message",
            "}", "", "let unused = 42",
        ].joined(separator: "\n")
        let after = [
            "import Foundation", "", "func greet(name: String, loud: Bool = false) -> String {",
            "    var message = \"Hello, \\(name)\"", "    if loud {", "        message = message.uppercased()",
            "    }", "    print(message)", "    return message", "}", "", "let count = 3",
        ].joined(separator: "\n")
        let lcs = KimiDiff.lines(before: before, after: after)
        #expect(summary(lcs) == summary(body))
    }

    @Test("parseUnified 处理 \\ No newline 与多文件多 hunk 行号重置")
    func parseNoNewlineAndMultipleFiles() {
        let diff = """
        --- a/f.txt
        +++ b/f.txt
        @@ -1,2 +1,2 @@
         a
        -b
        \\ No newline at end of file
        +c
        \\ No newline at end of file
        diff --git a/g.txt b/g.txt
        Index: g.txt
        --- a/g.txt
        +++ b/g.txt
        @@ -10,0 +11,2 @@ func tail()
        +x
        +y
        """
        let parsed = KimiDiff.parseUnified(diff)
        let body = parsed.filter { $0.kind != .meta }
        #expect(summary(body) == [
            "context:a:1:1",
            "delete:b:2:-",
            "add:c:-:2",
            "add:x:-:11",
            "add:y:-:12",
        ])
        let noNewlineMetas = parsed.filter { $0.kind == .meta && $0.text.contains("No newline") }
        #expect(noNewlineMetas.count == 2)
        #expect(noNewlineMetas.allSatisfy { $0.oldLine == nil && $0.newLine == nil })
        #expect(KimiDiff.parseUnified("").isEmpty)
    }
}
