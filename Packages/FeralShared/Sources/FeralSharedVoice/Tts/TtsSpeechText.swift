import Foundation

/// 把助手正文整理成适合朗读的文本，并负责边收边断句与计费字符估算。
///
/// 只处理可见正文：围栏代码、mermaid、图片、裸 URL、HTML 和 Markdown 结构符号
/// 都不念；链接保留文字。流式输入按「完整快照」反复喂入，同一句不会重复。
public enum TtsSpeechText {
    /// 清洗正文，返回可直接交给 TTS 的纯文本。
    public static func cleaned(_ raw: String) -> String {
        var text = raw
        text = removingFencedCode(text)
        text = replacing(#"(?<!`)`{1,2}(?!`)"#, in: text, with: "")
        text = replacing(#"!\[[^\]]*\]\([^)]*\)"#, in: text, with: "")
        text = replacing(#"\[([^\]]*)\]\([^)]*\)"#, in: text, with: "$1")
        text = replacing(#"\[([^\]]*)\]\[[^\]]*\]"#, in: text, with: "$1")
        text = replacing(#"<[A-Za-z/!][^>]*>"#, in: text, with: " ")
        text = removingTableSeparators(text)
        text = replacing(#"(?m)^[ \t]*(?:#{1,6}|>|[-*+]|\d+[.)])[ \t]+"#, in: text, with: "")
        text = replacing(#"(\*\*|__|~~|\*|_)"#, in: text, with: "")
        text = replacing(#"(?:https?://|www\.)\S+"#, in: text, with: "")
        for marker in ["（已停止）", "(已停止)", "（模型没返回内容）", "(模型没返回内容)"] {
            text = text.replacingOccurrences(of: marker, with: "")
        }
        text = replacing(#"\s+"#, in: text, with: " ")
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 估算计费字符：CJK 统一表意文字算 2，其他按 UTF-16 字符算 1。
    public static func billingCharacters(_ text: String) -> Int {
        text.unicodeScalars.reduce(0) { total, scalar in
            total + (isCJKIdeograph(scalar) ? 2 : scalar.utf16.count)
        }
    }

    /// 清洗后是否还有值得朗读的字母、数字或汉字。
    public static func hasSpeakableContent(_ raw: String) -> Bool {
        let text = cleaned(raw)
        guard !text.isEmpty else { return false }
        return text.unicodeScalars.contains { scalar in
            scalar.properties.isAlphabetic || CharacterSet.decimalDigits.contains(scalar)
        }
    }

    // MARK: - 清洗细节

    /// 去掉 ``` / ~~~ 围栏代码；未闭合时一直丢到文本末尾。
    private static func removingFencedCode(_ text: String) -> String {
        var kept: [String] = []
        var fence: String?
        for line in text.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let marker = fence {
                if trimmed.hasPrefix(marker) {
                    fence = nil
                }
                continue
            }
            if trimmed.hasPrefix("```") {
                fence = "```"
                continue
            }
            if trimmed.hasPrefix("~~~") {
                fence = "~~~"
                continue
            }
            kept.append(line)
        }
        return kept.joined(separator: "\n")
    }

    /// 表格分隔行整行丢弃，其余表格保留单元格文字、去掉竖线。
    private static func removingTableSeparators(_ text: String) -> String {
        let lines = text.components(separatedBy: "\n").compactMap { line -> String? in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.contains("|") else { return line }
            let isSeparator = trimmed.allSatisfy { character in
                character == "|" || character == "-" || character == ":" || character == " "
            }
            return isSeparator ? nil : line.replacingOccurrences(of: "|", with: " ")
        }
        return lines.joined(separator: "\n")
    }

    private static func replacing(_ pattern: String, in text: String, with template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: template)
    }

    private static func isCJKIdeograph(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF,
             0x20000...0x2A6DF, 0x2A700...0x2EBEF, 0x30000...0x323AF:
            return true
        default:
            return false
        }
    }
}

/// 把持续增长的正文快照切成句子。
///
/// 只记住已经处理到的原文字符游标与围栏状态，因此同一前缀反复喂入不会重复，
/// 也不会把上一轮已经吐出的句子再吐一次。长句在逗号 / 顿号 / 空格处提前切开，
/// 没有标点时最多攒到 200 字硬切。
struct TtsSentenceFeeder {
    private static let terminators: Set<Character> = ["。", "！", "？", "!", "?", "；", ";", "…"]
    private static let softBreaks: Set<Character> = ["，", ",", "、", " "]
    private static let softBreakLookahead = 120
    private static let softBreakLookbehind = 40
    private static let hardLimit = 200

    private var cursor = 0
    private var inFence = false
    private var fenceMarker: Character?
    private var inInlineCode = false
    private var pending = ""
    /// 与 `pending` 逐字符对齐：`true` 表示该字符位于行内代码内，不作为断句点。
    private var pendingMask: [Bool] = []

    /// 喂入完整的最新正文快照，返回本轮新完成的句子（已清洗）。
    mutating func append(_ fullText: String) -> [String] {
        if fullText.count < cursor {
            reset()
        }
        guard let start = fullText.index(
            fullText.startIndex, offsetBy: cursor, limitedBy: fullText.endIndex
        ) else {
            return drain(final: false)
        }

        var index = start
        var fresh = ""
        var freshMask: [Bool] = []
        while index < fullText.endIndex {
            let character = fullText[index]
            if character == "`" || character == "~" {
                var runEnd = index
                var runLength = 0
                while runEnd < fullText.endIndex, fullText[runEnd] == character {
                    runLength += 1
                    runEnd = fullText.index(after: runEnd)
                }
                if runLength >= 3 {
                    if inFence {
                        if fenceMarker == character {
                            inFence = false
                            fenceMarker = nil
                        }
                    } else {
                        inFence = true
                        fenceMarker = character
                    }
                    inInlineCode = false
                    var lineEnd = runEnd
                    while lineEnd < fullText.endIndex, fullText[lineEnd] != "\n" {
                        lineEnd = fullText.index(after: lineEnd)
                    }
                    if lineEnd < fullText.endIndex {
                        lineEnd = fullText.index(after: lineEnd)
                    }
                    index = lineEnd
                    continue
                }
                if character == "`" {
                    if runEnd == fullText.endIndex {
                        // 行内代码标记可能被流式截断，留到下一次快照再判断。
                        break
                    }
                    // 1–2 个反引号是行内代码分隔符：去掉分隔符，保留内部文字。
                    inInlineCode.toggle()
                    index = runEnd
                    continue
                }
            }
            if !inFence {
                fresh.append(character)
                freshMask.append(inInlineCode)
            }
            index = fullText.index(after: index)
        }

        cursor = fullText.distance(from: fullText.startIndex, to: index)
        pending += fresh
        pendingMask += freshMask
        return drain(final: false)
    }

    /// 流结束时吐出剩余句子，并清空状态，方便下一条消息复用。
    mutating func finish() -> [String] {
        let chunks = drain(final: true)
        reset()
        return chunks
    }

    /// 丢弃未完成内容与围栏状态。
    mutating func reset() {
        cursor = 0
        inFence = false
        fenceMarker = nil
        inInlineCode = false
        pending = ""
        pendingMask = []
    }

    // MARK: - 断句

    private mutating func drain(final: Bool) -> [String] {
        var chunks: [String] = []
        while !pending.isEmpty {
            if let end = firstBoundaryEnd() {
                emit(String(pending[pending.startIndex..<end]), into: &chunks)
                removePrefix(through: end)
                continue
            }
            if final {
                if let cut = longCutIndex() {
                    emit(String(pending[pending.startIndex..<cut]), into: &chunks)
                    removePrefix(through: cut)
                } else {
                    emit(pending, into: &chunks)
                    pending = ""
                    pendingMask = []
                }
                continue
            }
            if pending.count >= Self.softBreakLookahead, let cut = longCutIndex() {
                emit(String(pending[pending.startIndex..<cut]), into: &chunks)
                removePrefix(through: cut)
                continue
            }
            break
        }
        return chunks
    }

    /// 移除已经吐出的前缀，同时同步逐字符遮罩。
    private mutating func removePrefix(through end: String.Index) {
        let count = pending.distance(from: pending.startIndex, to: end)
        pending.removeSubrange(pending.startIndex..<end)
        pendingMask.removeFirst(min(count, pendingMask.count))
    }

    /// 句末标点（连同连续标点）或空行之后的位置；行内代码内不断句。
    private func firstBoundaryEnd() -> String.Index? {
        var index = pending.startIndex
        var offset = 0
        while index < pending.endIndex {
            if offset < pendingMask.count, pendingMask[offset] {
                index = pending.index(after: index)
                offset += 1
                continue
            }
            let character = pending[index]
            if Self.terminators.contains(character) {
                var end = pending.index(after: index)
                while end < pending.endIndex, Self.terminators.contains(pending[end]) {
                    end = pending.index(after: end)
                }
                return end
            }
            if character == "\n", pending.index(after: index) < pending.endIndex {
                let next = pending.index(after: index)
                if pending[next] == "\n" {
                    var end = next
                    while end < pending.endIndex, pending[end] == "\n" {
                        end = pending.index(after: end)
                    }
                    return end
                }
            }
            index = pending.index(after: index)
            offset += 1
        }
        return nil
    }

    /// 长句的切点：先找 120 字附近的前向标点，再回看 40 字，最后 200 字硬切。
    private func longCutIndex() -> String.Index? {
        let count = pending.count
        guard count >= Self.softBreakLookahead else { return nil }

        let forwardStart = Self.softBreakLookahead
        let forwardEnd = min(Self.hardLimit, count)
        var offset = forwardStart
        var index = pending.index(pending.startIndex, offsetBy: offset)
        while offset < forwardEnd {
            if !pendingMask[offset], Self.softBreaks.contains(pending[index]) {
                return pending.index(after: index)
            }
            index = pending.index(after: index)
            offset += 1
        }

        let backwardFloor = max(0, forwardStart - Self.softBreakLookbehind)
        offset = forwardStart - 1
        while offset >= backwardFloor {
            let candidate = pending.index(pending.startIndex, offsetBy: offset)
            if !pendingMask[offset], Self.softBreaks.contains(pending[candidate]) {
                return pending.index(after: candidate)
            }
            offset -= 1
        }

        if count >= Self.hardLimit {
            return pending.index(pending.startIndex, offsetBy: Self.hardLimit)
        }
        return nil
    }

    private func emit(_ raw: String, into chunks: inout [String]) {
        let text = TtsSpeechText.cleaned(raw)
        guard !text.isEmpty, TtsSpeechText.hasSpeakableContent(text) else { return }
        chunks.append(text)
    }
}
