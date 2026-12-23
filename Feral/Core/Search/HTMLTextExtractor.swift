import Foundation

/// 零外部依赖的轻量 HTML 正文提取器。
///
/// 手写 tokenizer：处理引号内含 `>` 的属性、`<!-- -->` 注释、`script/style` 原文块跳过，
/// 维护标签栈排除 `script/style/noscript/svg/nav/footer/header/aside/form/iframe/head` 等非正文容器；
/// 候选正文优先级 `article`（多个取文本最长）→ `main` → `body`/全文（再空回退 `<p>` 汇总）。
enum HTMLTextExtractor {
    static func extract(from html: String) -> (title: String?, text: String) {
        let tokens = tokenize(html)
        return parse(tokens)
    }

    // MARK: - 标签与规则表

    private static let excludedTags: Set<String> = [
        "script", "style", "noscript", "svg", "nav", "footer", "header",
        "aside", "form", "iframe", "head", "template",
    ]
    private static let voidTags: Set<String> = [
        "area", "base", "br", "col", "embed", "hr", "img", "input", "link",
        "meta", "param", "source", "track", "wbr",
    ]
    private static let headingTags: Set<String> = ["h1", "h2", "h3", "h4", "h5", "h6"]
    private static let blockBreakTags: Set<String> = [
        "p", "div", "section", "article", "main", "header", "footer", "aside",
        "ul", "ol", "dl", "dd", "dt", "li", "pre", "blockquote", "tr", "table",
        "thead", "tbody", "tfoot", "figure", "figcaption", "address", "details",
        "summary", "body", "html",
    ]
    private static let captureTags: Set<String> = ["article", "main", "body", "p"]
    /// 这些标签开启时会自动闭合未关闭的 `<p>`。
    private static let autoClosePTags: Set<String> = [
        "p", "div", "section", "article", "main", "ul", "ol", "blockquote",
        "pre", "table", "h1", "h2", "h3", "h4", "h5", "h6", "hr",
    ]

    private enum Piece {
        case text(String, isPre: Bool)
        case newline
        case blockBreak
        case space
        case prefix(String)
    }

    private struct StackEntry {
        let name: String
        let captureStart: Int?
    }

    private struct CapturedBlock {
        let name: String
        let text: String
    }

    private enum Token {
        case open(name: String, attrs: [String: String], isVoidOrSelfClosing: Bool)
        case close(name: String)
        case text(String)
    }

    // MARK: - Tokenizer

    private static func tokenize(_ html: String) -> [Token] {
        let chars = Array(html)
        let n = chars.count
        var tokens: [Token] = []
        var i = 0

        while i < n {
            if chars[i] != "<" {
                let start = i
                while i < n, chars[i] != "<" { i += 1 }
                tokens.append(.text(String(chars[start..<i])))
                continue
            }

            // chars[i] == "<"
            // 注释 <!-- ... -->
            if i + 3 < n, chars[i + 1] == "!", chars[i + 2] == "-", chars[i + 3] == "-" {
                var j = i + 4
                while j + 2 < n, !(chars[j] == "-" && chars[j + 1] == "-" && chars[j + 2] == ">") {
                    j += 1
                }
                i = (j + 2 < n) ? j + 3 : n
                continue
            }

            // DOCTYPE / 其它声明 <!...> 或处理指令 <?...>
            if i + 1 < n, chars[i + 1] == "!" || chars[i + 1] == "?" {
                while i < n, chars[i] != ">" { i += 1 }
                if i < n { i += 1 }
                continue
            }

            // 闭合标签 </name ...>
            if i + 1 < n, chars[i + 1] == "/" {
                var j = i + 2
                while j < n, chars[j].isWhitespace { j += 1 }
                let nameStart = j
                while j < n, isTagNameChar(chars[j]) { j += 1 }
                guard j > nameStart else {
                    tokens.append(.text("<"))
                    i += 1
                    continue
                }
                let name = String(chars[nameStart..<j]).lowercased()
                while j < n, chars[j] != ">" { j += 1 }
                i = (j < n) ? j + 1 : n
                tokens.append(.close(name: name))
                continue
            }

            // 开始标签 <name ...>：仅当 < 后紧跟 ASCII 字母时才是标签，否则 < 是正文普通字符
            if i + 1 < n, isASCIILetter(chars[i + 1]) {
                var j = i + 1
                while j < n, isTagNameChar(chars[j]) { j += 1 }
                let name = String(chars[i + 1..<j]).lowercased()
                var attrs: [String: String] = [:]
                var selfClosing = false

                while j < n {
                    while j < n, chars[j].isWhitespace { j += 1 }
                    if j >= n { break }
                    if chars[j] == ">" {
                        j += 1
                        break
                    }
                    if chars[j] == "/" {
                        if j + 1 < n, chars[j + 1] == ">" {
                            selfClosing = true
                            j += 2
                            break
                        }
                        j += 1
                        continue
                    }

                    // 属性名
                    let attrStart = j
                    while j < n, !chars[j].isWhitespace, chars[j] != ">", chars[j] != "=", chars[j] != "/" {
                        j += 1
                    }
                    guard j > attrStart else {
                        j += 1
                        continue
                    }
                    let attrName = String(chars[attrStart..<j]).lowercased()
                    while j < n, chars[j].isWhitespace { j += 1 }

                    var attrValue = ""
                    if j < n, chars[j] == "=" {
                        j += 1
                        while j < n, chars[j].isWhitespace { j += 1 }
                        if j < n, chars[j] == "\"" || chars[j] == "'" {
                            let quote = chars[j]
                            j += 1
                            let valueStart = j
                            while j < n, chars[j] != quote { j += 1 }
                            attrValue = String(chars[valueStart..<j])
                            if j < n { j += 1 } // 跳过结束引号
                        } else {
                            let valueStart = j
                            while j < n, chars[j] != ">", !chars[j].isWhitespace {
                                if chars[j] == "/", j + 1 < n, chars[j + 1] == ">" { break }
                                j += 1
                            }
                            attrValue = String(chars[valueStart..<j])
                        }
                    }
                    if attrs[attrName] == nil {
                        attrs[attrName] = attrValue
                    }
                }

                i = j
                let isVoidOrSelfClosing = selfClosing || voidTags.contains(name)
                tokens.append(.open(name: name, attrs: attrs, isVoidOrSelfClosing: isVoidOrSelfClosing))

                // script / style 为 RAWTEXT：直接跳到对应 </script / </style 闭合标签，内部 < > 不做标签解析。
                if !isVoidOrSelfClosing, name == "script" || name == "style" {
                    if let closeStart = findRawTextClose(chars, from: i, tagName: name) {
                        i = closeStart
                    } else {
                        i = n
                    }
                } else if !isVoidOrSelfClosing, name == "title" {
                    // title 为 RCDATA：整段作为文本交给 title 缓冲，遇到 </title 结束。
                    if let closeStart = findRawTextClose(chars, from: i, tagName: "title") {
                        if closeStart > i {
                            tokens.append(.text(String(chars[i..<closeStart])))
                        }
                        i = closeStart
                    } else {
                        if i < n { tokens.append(.text(String(chars[i..<n]))) }
                        i = n
                    }
                }
                continue
            }

            // 普通文本里的 '<'（如 a < b）
            tokens.append(.text("<"))
            i += 1
        }
        return tokens
    }

    private static func isASCIILetter(_ c: Character) -> Bool {
        guard let s = c.unicodeScalars.first, c.unicodeScalars.count == 1 else { return false }
        return (0x41...0x5A).contains(s.value) || (0x61...0x7A).contains(s.value)
    }

    private static func isTagNameChar(_ c: Character) -> Bool {
        isASCIILetter(c) || (c.isASCII && c.isNumber) || c == "-" || c == ":" || c == "_"
    }

    private static func findRawTextClose(_ chars: [Character], from start: Int, tagName: String) -> Int? {
        let target = Array("</" + tagName)
        let tCount = target.count
        guard start + tCount <= chars.count else { return nil }
        var i = start
        while i + tCount <= chars.count {
            if chars[i] == "<" {
                var matched = true
                for k in 0..<tCount {
                    if asciiLower(chars[i + k]) != asciiLower(target[k]) {
                        matched = false
                        break
                    }
                }
                if matched {
                    let after = i + tCount
                    if after >= chars.count || chars[after] == ">" || chars[after].isWhitespace {
                        return i
                    }
                }
            }
            i += 1
        }
        return nil
    }

    private static func asciiLower(_ c: Character) -> Character {
        guard let scalar = c.unicodeScalars.first, c.unicodeScalars.count == 1 else { return c }
        if (0x41...0x5A).contains(scalar.value), let lower = Unicode.Scalar(scalar.value + 32) {
            return Character(lower)
        }
        return c
    }

    // MARK: - 解析与候选选择

    private static func parse(_ tokens: [Token]) -> (title: String?, text: String) {
        var stack: [StackEntry] = []
        var pieces: [Piece] = []
        var captures: [CapturedBlock] = []
        var titleParts: [String] = []
        var ogTitle: String?
        var twitterTitle: String?

        func isStackExcluded(_ s: [StackEntry]) -> Bool {
            s.contains { excludedTags.contains($0.name) }
        }

        func closeStack(from index: Int, inOut stack: inout [StackEntry]) {
            var idx = stack.count - 1
            while idx >= index {
                let entry = stack[idx]
                if let start = entry.captureStart, start <= pieces.count {
                    let slice = start == pieces.count ? [] : Array(pieces[start..<pieces.count])
                    let text = renderPieces(slice)
                    captures.append(CapturedBlock(name: entry.name, text: text))
                }
                stack.remove(at: idx)
                idx -= 1
            }
        }

        for token in tokens {
            switch token {
            case .open(let name, let attrs, let isVoidOrSelfClosing):
                if name == "meta" {
                    let prop = attrs["property"]?.lowercased()
                    let attrName = attrs["name"]?.lowercased()
                    let content = decodeEntities(attrs["content"] ?? "")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if !content.isEmpty {
                        if prop == "og:title", ogTitle == nil { ogTitle = content }
                        if attrName == "og:title", ogTitle == nil { ogTitle = content }
                        if attrName == "twitter:title", twitterTitle == nil { twitterTitle = content }
                    }
                }

                // HTML 容错：新的块级标签自动关闭未显式闭合的 <p>。
                if autoClosePTags.contains(name) {
                    var k = stack.count - 1
                    while k >= 0 {
                        let tag = stack[k].name
                        if tag == "p" {
                            closeStack(from: k, inOut: &stack)
                            break
                        }
                        if blockBreakTags.contains(tag) || tag == "article" || tag == "main" { break }
                        k -= 1
                    }
                }

                let excludedBeforePush = isStackExcluded(stack)
                let isExcludedTag = excludedTags.contains(name)

                if !excludedBeforePush, !isExcludedTag {
                    if headingTags.contains(name) {
                        pieces.append(.blockBreak)
                        let level = Int(name.dropFirst()) ?? 2
                        pieces.append(.prefix(String(repeating: "#", count: max(1, min(level, 6))) + " "))
                    } else if name == "li" {
                        pieces.append(.blockBreak)
                        pieces.append(.prefix("- "))
                    } else if name == "br" || name == "hr" {
                        pieces.append(name == "br" ? .newline : .blockBreak)
                    } else if name == "td" || name == "th" {
                        pieces.append(.space)
                    } else if blockBreakTags.contains(name) {
                        pieces.append(.blockBreak)
                    }
                }

                if !isVoidOrSelfClosing {
                    let captureStart: Int? = (!excludedBeforePush && !isExcludedTag && captureTags.contains(name))
                        ? pieces.count
                        : nil
                    stack.append(StackEntry(name: name, captureStart: captureStart))
                }

            case .close(let name):
                if voidTags.contains(name) { continue }
                guard let idx = stack.lastIndex(where: { $0.name == name }) else { continue }
                closeStack(from: idx, inOut: &stack)

                let stillExcluded = isStackExcluded(stack)
                if !stillExcluded {
                    if blockBreakTags.contains(name) || headingTags.contains(name) {
                        pieces.append(.blockBreak)
                    } else if name == "td" || name == "th" {
                        pieces.append(.space)
                    }
                }

            case .text(let raw):
                let inTitle = stack.contains { $0.name == "title" }
                if inTitle {
                    // 只收文档 head 区（或无 body 片段）的 <title>，忽略 <svg><title> 图标名与 <body> 内杂散标签。
                    let isSvgOrBodyTitle = stack.contains { $0.name == "svg" || $0.name == "body" }
                    if !isSvgOrBodyTitle { titleParts.append(raw) }
                    continue
                }
                if isStackExcluded(stack) { continue }
                let decoded = decodeEntities(raw)
                let isPre = stack.contains { $0.name == "pre" }
                pieces.append(.text(decoded, isPre: isPre))
            }
        }

        // 未闭合的标签收尾：栈里剩余的捕获块同样计入候选。
        if !stack.isEmpty {
            closeStack(from: 0, inOut: &stack)
        }

        let titleFromTag = normalizeSingleLine(decodeEntities(titleParts.joined(separator: " ")))
        let title = titleFromTag.isEmpty
            ? (ogTitle.map { normalizeSingleLine($0) }.flatMap { $0.isEmpty ? nil : $0 }
               ?? twitterTitle.map { normalizeSingleLine($0) }.flatMap { $0.isEmpty ? nil : $0 })
            : titleFromTag

        let text = selectBodyText(captures: captures, fullPieces: pieces)
        return (title, text)
    }

    private static func selectBodyText(captures: [CapturedBlock], fullPieces: [Piece]) -> String {
        // 1) 有非空 article 取最长 article
        let articles = captures.filter { $0.name == "article" && !$0.text.isEmpty }
        if let best = articles.max(by: { $0.text.count < $1.text.count }) {
            return best.text
        }

        // 2) 其次非空 main
        let mains = captures.filter { $0.name == "main" && !$0.text.isEmpty }
        if let best = mains.max(by: { $0.text.count < $1.text.count }) {
            return best.text
        }

        // 3) 非空 body
        let bodies = captures.filter { $0.name == "body" && !$0.text.isEmpty }
        if let best = bodies.max(by: { $0.text.count < $1.text.count }) {
            // 若 body 过短而独立 <p> 更充实（如无 body 结构混乱），交给下面 p 汇总比较。
            if best.text.count >= 120 { return best.text }
            let pJoined = paragraphFallback(captures)
            if !pJoined.isEmpty, pJoined.count > best.text.count { return pJoined }
            return best.text
        }

        // 4) body 为空/缺失时回退 <p> 汇总与全文清理结果
        let full = renderPieces(fullPieces)
        let pJoined = paragraphFallback(captures)
        if full.isEmpty { return pJoined }
        if pJoined.count > full.count { return pJoined }
        return full
    }

    private static func paragraphFallback(_ captures: [CapturedBlock]) -> String {
        let paragraphs = captures.filter { $0.name == "p" && !$0.text.isEmpty }.map(\.text)
        return paragraphs.joined(separator: "\n\n")
    }

    private static func normalizeSingleLine(_ raw: String) -> String {
        raw
            .split(whereSeparator: { $0.isWhitespace || $0 == "\u{00A0}" })
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Piece 渲染

    private static func renderPieces(_ slice: [Piece]) -> String {
        var out = ""
        var pendingNewlines = 0
        var needSpace = false
        var pendingPrefix = ""

        @discardableResult
        func flushBreaks() -> Bool {
            while let last = out.unicodeScalars.last, last == " " || last == "\t" {
                out.removeLast()
            }
            var atLineStart = false
            if !out.isEmpty {
                if pendingNewlines >= 2 {
                    if out.hasSuffix("\n\n") {
                        atLineStart = true
                    } else if out.hasSuffix("\n") {
                        out.append("\n")
                        atLineStart = true
                    } else {
                        out.append("\n\n")
                        atLineStart = true
                    }
                } else if pendingNewlines == 1 {
                    if !out.hasSuffix("\n") { out.append("\n") }
                    atLineStart = true
                }
            } else if pendingNewlines > 0 {
                atLineStart = true
            }
            if !pendingPrefix.isEmpty {
                out.append(contentsOf: pendingPrefix)
                pendingPrefix = ""
            }
            pendingNewlines = 0
            return atLineStart || out.hasSuffix("\n")
        }

        for piece in slice {
            switch piece {
            case .newline:
                pendingNewlines = max(pendingNewlines, 1)
                pendingPrefix = ""
                needSpace = false
            case .blockBreak:
                pendingNewlines = max(pendingNewlines, 2)
                pendingPrefix = ""
                needSpace = false
            case .space:
                if pendingNewlines == 0 { needSpace = true }
            case .prefix(let p):
                if pendingNewlines > 0 || out.isEmpty {
                    pendingPrefix = p
                }
            case .text(let text, let isPre):
                if isPre {
                    let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
                        .replacingOccurrences(of: "\r", with: "\n")
                    if normalized.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        continue
                    }
                    let atLineStart = flushBreaks()
                    if !atLineStart, !out.isEmpty, !out.hasSuffix(" ") {
                        out.append(" ")
                    }
                    out.append(contentsOf: normalized)
                    needSpace = false
                    continue
                }

                let words = text.split(whereSeparator: { $0.isWhitespace || $0 == "\u{00A0}" })
                if words.isEmpty {
                    if pendingNewlines == 0 { needSpace = true }
                    continue
                }
                let collapsed = words.joined(separator: " ")
                let hasLeadingSpace = text.first.map { $0.isWhitespace || $0 == "\u{00A0}" } ?? false
                let hasTrailingSpace = text.last.map { $0.isWhitespace || $0 == "\u{00A0}" } ?? false

                let atLineStart = flushBreaks()
                if !atLineStart, !out.isEmpty, !out.hasSuffix("\n"), !out.hasSuffix(" "), (needSpace || hasLeadingSpace) {
                    out.append(" ")
                }
                out.append(contentsOf: collapsed)
                needSpace = hasTrailingSpace
            }
        }

        // 每行 trim 首尾空白 + 连续超过 2 个换行压成 2 个（即最多 1 个空行）。
        let lines = out.split(separator: "\n", omittingEmptySubsequences: false)
            .map { String($0).trimmingCharacters(in: .whitespaces) }

        var compressed: [String] = []
        compressed.reserveCapacity(lines.count)
        var blankRun = 0
        for line in lines {
            if line.isEmpty {
                blankRun += 1
                if blankRun <= 1 { compressed.append("") }
            } else {
                blankRun = 0
                compressed.append(line)
            }
        }
        return compressed.joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - HTML Entity 解码

    private static let namedEntities: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'",
        "nbsp": "\u{00A0}",
        "mdash": "—", "ndash": "–", "hellip": "…",
        "ldquo": "“", "rdquo": "”", "lsquo": "‘", "rsquo": "’",
        "copy": "©", "reg": "®", "trade": "™", "bull": "•", "middot": "·",
        "laquo": "«", "raquo": "»", "deg": "°", "plusmn": "±",
    ]

    static func decodeEntities(_ string: String) -> String {
        guard string.contains("&") else { return string }
        var result = ""
        result.reserveCapacity(string.count)
        var i = string.startIndex
        let end = string.endIndex

        while i < end {
            guard string[i] == "&" else {
                let next = string[i...].firstIndex(of: "&") ?? end
                result.append(contentsOf: string[i..<next])
                i = next
                continue
            }

            let afterAmp = string.index(after: i)
            let lookaheadLimit = string.index(afterAmp, offsetBy: 32, limitedBy: end) ?? end
            guard let semi = string[afterAmp..<lookaheadLimit].firstIndex(of: ";"), semi > afterAmp else {
                result.append("&")
                i = afterAmp
                continue
            }

            let body = String(string[afterAmp..<semi])
            if let decoded = decodeEntityBody(body) {
                result.append(contentsOf: decoded)
                i = string.index(after: semi)
            } else {
                result.append("&")
                i = afterAmp
            }
        }
        return result
    }

    private static func decodeEntityBody(_ body: String) -> String? {
        if body.hasPrefix("#") {
            let isHex = body.hasPrefix("#x") || body.hasPrefix("#X")
            let digits = isHex ? String(body.dropFirst(2)) : String(body.dropFirst())
            guard !digits.isEmpty, digits.count <= 8 else { return nil }
            let radix = isHex ? 16 : 10
            let validChars = isHex
                ? CharacterSet(charactersIn: "0123456789abcdefABCDEF")
                : CharacterSet(charactersIn: "0123456789")
            guard digits.unicodeScalars.allSatisfy({ validChars.contains($0) }) else { return nil }

            guard let value = UInt32(digits, radix: radix) else { return "" }
            // 0 与 surrogate / 超 Unicode 上限等非法 scalar 安全忽略（不 crash、不原样漏出乱码）。
            guard value != 0, let scalar = Unicode.Scalar(value) else { return "" }
            return String(scalar)
        }
        return namedEntities[body]
    }
}
