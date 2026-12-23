import Foundation

public enum KimiDiffLineKind: String, Sendable, Equatable {
    case context
    case add
    case delete
    case meta
}

public struct KimiDiffLine: Sendable, Equatable, Identifiable {
    public var id: Int
    public var kind: KimiDiffLineKind
    /// 不带前导 `+`/`-`/` ` 的纯文本（`.meta` 为原始头部/提示文本）。
    public var text: String
    public var oldLine: Int?
    public var newLine: Int?

    public init(
        id: Int = 0,
        kind: KimiDiffLineKind,
        text: String,
        oldLine: Int? = nil,
        newLine: Int? = nil
    ) {
        self.id = id
        self.kind = kind
        self.text = text
        self.oldLine = oldLine
        self.newLine = newLine
    }

    /// 带统一 diff 前缀的展示文本（`.meta` 无前缀直接返回 `text`）。
    public var displayText: String {
        switch kind {
        case .add: return "+" + text
        case .delete: return "-" + text
        case .context: return " " + text
        case .meta: return text
        }
    }
}

/// 行级 LCS diff 与 unified diff 解析。
///
/// 行拆分约定：
/// - 空字符串 `""` 视为 0 行。
/// - `\r\n` 先归一为 `\n`；末尾一个换行符只是最后一行的终止符，不额外产生空行
///   （`"a\nb"` 与 `"a\nb\n"` 都拆成 `["a", "b"]`；`"\n"` 是 1 个空行 `[""]`，`"a\n\n"` 是 `["a", ""]`）。
public enum KimiDiff {
    private static let maxDiffCells: Int64 = 1_000_000
    private static let maxVerbatimRows = 500

    private static let hunkRegex: NSRegularExpression = {
        // ^@@ -a[,b] +c[,d] @@（行号缺省 count 为 1）
        let pattern = #"^@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@"#
        return try! NSRegularExpression(pattern: pattern, options: [])
    }()

    public static func lines(before: String, after: String) -> [KimiDiffLine] {
        let oldLines = splitLines(before)
        let newLines = splitLines(after)
        var out: [KimiDiffLine] = []
        out.reserveCapacity(min(oldLines.count, newLines.count) + 16)

        func append(_ kind: KimiDiffLineKind, _ text: String, _ oldNo: Int?, _ newNo: Int?) {
            out.append(KimiDiffLine(id: out.count, kind: kind, text: text, oldLine: oldNo, newLine: newNo))
        }

        let oldCount = oldLines.count
        let newCount = newLines.count
        if oldCount == 0 && newCount == 0 { return [] }

        var prefix = 0
        while prefix < oldCount && prefix < newCount && oldLines[prefix] == newLines[prefix] {
            prefix += 1
        }
        var suffix = 0
        while suffix < oldCount - prefix && suffix < newCount - prefix
            && oldLines[oldCount - 1 - suffix] == newLines[newCount - 1 - suffix] {
            suffix += 1
        }

        let midOld = Array(oldLines[prefix..<(oldCount - suffix)])
        let midNew = Array(newLines[prefix..<(newCount - suffix)])
        let m = midOld.count
        let n = midNew.count
        let cells = Int64(m + 1) * Int64(n + 1)

        if cells > maxDiffCells {
            return verbatimFallback(oldLines: oldLines, newLines: newLines)
        }

        var oldNo = 1
        var newNo = 1
        if prefix > 0 {
            for i in 0..<prefix {
                append(.context, oldLines[i], oldNo, newNo)
                oldNo += 1
                newNo += 1
            }
        }

        enum Op {
            case context(String)
            case add(String)
            case delete(String)
        }

        if m > 0 || n > 0 {
            let width = n + 1
            var dp = [Int](repeating: 0, count: (m + 1) * width)
            if m > 0 && n > 0 {
                for i in 1...m {
                    let row = i * width
                    let prevRow = (i - 1) * width
                    let oldLine = midOld[i - 1]
                    for j in 1...n {
                        if oldLine == midNew[j - 1] {
                            dp[row + j] = dp[prevRow + j - 1] + 1
                        } else {
                            let up = dp[prevRow + j]
                            let left = dp[row + j - 1]
                            dp[row + j] = up >= left ? up : left
                        }
                    }
                }
            }

            var ops: [Op] = []
            ops.reserveCapacity(m + n)
            var i = m
            var j = n
            while i > 0 || j > 0 {
                if i > 0 && j > 0 && midOld[i - 1] == midNew[j - 1] {
                    ops.append(.context(midOld[i - 1]))
                    i -= 1
                    j -= 1
                } else if j > 0 && (i == 0 || dp[i * width + (j - 1)] >= dp[(i - 1) * width + j]) {
                    ops.append(.add(midNew[j - 1]))
                    j -= 1
                } else {
                    ops.append(.delete(midOld[i - 1]))
                    i -= 1
                }
            }
            ops.reverse()

            for op in ops {
                switch op {
                case .context(let text):
                    append(.context, text, oldNo, newNo)
                    oldNo += 1
                    newNo += 1
                case .add(let text):
                    append(.add, text, nil, newNo)
                    newNo += 1
                case .delete(let text):
                    append(.delete, text, oldNo, nil)
                    oldNo += 1
                }
            }
        }

        if suffix > 0 {
            let startOld = oldCount - suffix
            for k in 0..<suffix {
                append(.context, oldLines[startOld + k], oldNo, newNo)
                oldNo += 1
                newNo += 1
            }
        }

        return out
    }

    public static func unifiedString(before: String, after: String) -> String {
        lines(before: before, after: after).map(\.displayText).joined(separator: "\n")
    }

    public static func parseUnified(_ diff: String) -> [KimiDiffLine] {
        guard !diff.isEmpty else { return [] }
        var rawLines = diff.components(separatedBy: "\n")
        if diff.hasSuffix("\n") {
            rawLines.removeLast()
        }
        rawLines = rawLines.map { line in
            line.hasSuffix("\r") ? String(line.dropLast()) : line
        }

        var out: [KimiDiffLine] = []
        func append(_ kind: KimiDiffLineKind, _ text: String, _ oldNo: Int?, _ newNo: Int?) {
            out.append(KimiDiffLine(id: out.count, kind: kind, text: text, oldLine: oldNo, newLine: newNo))
        }

        var inHunk = false
        var currentOld = 0
        var currentNew = 0
        var oldRemaining = 0
        var newRemaining = 0

        for line in rawLines {
            if !inHunk {
                guard !line.isEmpty else { continue }
                if let match = hunkRegex.firstMatch(
                    in: line, options: [], range: NSRange(location: 0, length: (line as NSString).length)
                ) {
                    let ns = line as NSString
                    let startOld = Int(ns.substring(with: match.range(at: 1))) ?? 0
                    let startNew = Int(ns.substring(with: match.range(at: 3))) ?? 0
                    let oldCount = match.range(at: 2).location != NSNotFound
                        ? (Int(ns.substring(with: match.range(at: 2))) ?? 1) : 1
                    let newCount = match.range(at: 4).location != NSNotFound
                        ? (Int(ns.substring(with: match.range(at: 4))) ?? 1) : 1
                    currentOld = startOld
                    currentNew = startNew
                    oldRemaining = oldCount
                    newRemaining = newCount
                    inHunk = (oldRemaining > 0 || newRemaining > 0)
                    append(.meta, line, nil, nil)
                    continue
                }
                append(.meta, line, nil, nil)
                continue
            }

            if oldRemaining <= 0 && newRemaining <= 0 {
                inHunk = false
                // 用剩余计数耗尽后重新按 hunk 外处理当前行
                if line.hasPrefix("@@ ") {
                    if let match = hunkRegex.firstMatch(
                        in: line, options: [], range: NSRange(location: 0, length: (line as NSString).length)
                    ) {
                        let ns = line as NSString
                        currentOld = Int(ns.substring(with: match.range(at: 1))) ?? 0
                        currentNew = Int(ns.substring(with: match.range(at: 3))) ?? 0
                        oldRemaining = match.range(at: 2).location != NSNotFound
                            ? (Int(ns.substring(with: match.range(at: 2))) ?? 1) : 1
                        newRemaining = match.range(at: 4).location != NSNotFound
                            ? (Int(ns.substring(with: match.range(at: 4))) ?? 1) : 1
                        inHunk = (oldRemaining > 0 || newRemaining > 0)
                    }
                    append(.meta, line, nil, nil)
                } else if line.isEmpty {
                    continue
                } else {
                    append(.meta, line, nil, nil)
                }
                continue
            }

            if line.hasPrefix("\\") {
                append(.meta, line, nil, nil)
            } else if line.hasPrefix("+"), newRemaining > 0 {
                append(.add, String(line.dropFirst()), nil, currentNew)
                currentNew += 1
                newRemaining -= 1
            } else if line.hasPrefix("-"), oldRemaining > 0 {
                append(.delete, String(line.dropFirst()), currentOld, nil)
                currentOld += 1
                oldRemaining -= 1
            } else {
                // 标准上下文行为 " " 前缀；容错无前缀空行
                let text = line.hasPrefix(" ") ? String(line.dropFirst()) : line
                append(.context, text, currentOld, currentNew)
                if oldRemaining > 0 {
                    currentOld += 1
                    oldRemaining -= 1
                }
                if newRemaining > 0 {
                    currentNew += 1
                    newRemaining -= 1
                }
            }
        }

        return out
    }

    private static func splitLines(_ text: String) -> [String] {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        guard !normalized.isEmpty else { return [] }
        let body = normalized.hasSuffix("\n") ? String(normalized.dropLast()) : normalized
        return body.components(separatedBy: "\n")
    }

    private static func verbatimFallback(oldLines: [String], newLines: [String]) -> [KimiDiffLine] {
        var out: [KimiDiffLine] = []
        func append(_ kind: KimiDiffLineKind, _ text: String, _ oldNo: Int?, _ newNo: Int?) {
            out.append(KimiDiffLine(id: out.count, kind: kind, text: text, oldLine: oldNo, newLine: newNo))
        }
        let oldKept = min(oldLines.count, maxVerbatimRows)
        let newKept = min(newLines.count, maxVerbatimRows)
        if oldKept > 0 {
            for no in 1...oldKept {
                append(.delete, oldLines[no - 1], no, nil)
            }
        }
        let omitted = (oldLines.count - oldKept) + (newLines.count - newKept)
        if omitted > 0 {
            append(.meta, "… \(omitted) 行未展开 …", nil, nil)
        }
        if newKept > 0 {
            for no in 1...newKept {
                append(.add, newLines[no - 1], nil, no)
            }
        }
        return out
    }
}
