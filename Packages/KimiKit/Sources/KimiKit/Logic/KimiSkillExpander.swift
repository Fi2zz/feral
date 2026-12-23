import Foundation

/// Skill Markdown 正文参数展开（参考官方 `skill/catalog/registry.ts` 并做单遍不递归替换）。
public enum KimiSkillExpander {
    /// 展开模板参数：
    /// - `$ARGUMENTS`：原始未 trim 的 `args`（XML 转义后）。
    /// - `$ARGUMENTS[i]` / `$i`：第 `i` 个分词（**0 起**，越界替换为空串）。
    /// - `$name`：`argumentNames` 中 `name` 的下标对应分词（0 起，越界为空串；不含尖括号，词尾不得紧跟字母数字下划线或 `[`）。
    /// - 插入参数值转义 `&` `<` `>`；替换值本身不再被二次展开。
    /// - 若原模板没有任何参数占位符且 `args` trim 后非空，末尾追加 `\n\nARGUMENTS: \(转义后的 args)`。
    public static func expand(template: String, argumentNames: [String] = [], args: String) -> String {
        let tokens = tokenizeArgs(args)
        var seenNames: Set<String> = []
        var indexedNames: [(index: Int, name: String)] = []
        for (idx, raw) in argumentNames.enumerated() {
            let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, !name.allSatisfy({ $0.isNumber }), seenNames.insert(name).inserted else { continue }
            indexedNames.append((idx, name))
        }
        let names = indexedNames.map(\.name)

        var alternatives = [
            #"(?<argItem>\$ARGUMENTS\[(?<argItemIdx>\d+)\])"#,
            #"(?<argAll>\$ARGUMENTS)"#,
        ]
        if !names.isEmpty {
            let sortedNames = names.sorted { $0.count > $1.count }
                .map { NSRegularExpression.escapedPattern(for: $0) }
            alternatives.append(#"(?<named>\$(?:"# + sortedNames.joined(separator: "|") + #")(?![\[\w]))"#)
        }
        alternatives.append(#"(?<pos>\$(?<posIdx>\d+)(?!\w))"#)
        let pattern = alternatives.joined(separator: "|")

        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else {
            return template
        }

        let nsTemplate = template as NSString
        let fullRange = NSRange(location: 0, length: nsTemplate.length)
        let matches = regex.matches(in: template, options: [], range: fullRange)

        var result = ""
        result.reserveCapacity(template.count + args.count + 32)
        var cursor = 0
        var matchedAnyPlaceholder = false

        func group(_ name: String, of match: NSTextCheckingResult) -> String? {
            let r = match.range(withName: name)
            guard r.location != NSNotFound else { return nil }
            return nsTemplate.substring(with: r)
        }

        for match in matches {
            matchedAnyPlaceholder = true
            let prefixRange = NSRange(location: cursor, length: match.range.location - cursor)
            result += nsTemplate.substring(with: prefixRange)
            cursor = match.range.location + match.range.length

            if let indexText = group("argItemIdx", of: match), let index = Int(indexText), index >= 0 {
                result += escapeXML(index < tokens.count ? tokens[index] : "")
            } else if group("argAll", of: match) != nil {
                result += escapeXML(args)
            } else if let nameToken = group("named", of: match) {
                let bareName = String(nameToken.dropFirst())
                let idx = indexedNames.first { $0.name == bareName }?.index
                let token: String
                if let idx, idx >= 0, idx < tokens.count {
                    token = tokens[idx]
                } else {
                    token = ""
                }
                result += escapeXML(token)
            } else if let posText = group("posIdx", of: match), let index = Int(posText), index >= 0 {
                result += escapeXML(index < tokens.count ? tokens[index] : "")
            } else {
                result += nsTemplate.substring(with: match.range)
            }
        }

        if cursor < nsTemplate.length {
            result += nsTemplate.substring(from: cursor)
        }

        if !matchedAnyPlaceholder && !args.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            result += "\n\nARGUMENTS: \(escapeXML(args))"
        }
        return result
    }

    /// 与官方 `tokenizeArgs` 一致：按空白分词，单双引号分组并去掉引号，`""` 产生一个空 token。
    public static func tokenizeArgs(_ raw: String) -> [String] {
        var out: [String] = []
        var current = ""
        var quote: Character?
        var hasContent = false

        for ch in raw {
            if let activeQuote = quote {
                if ch == activeQuote {
                    quote = nil
                } else {
                    current.append(ch)
                    hasContent = true
                }
                continue
            }
            if ch == "\"" || ch == "'" {
                quote = ch
                hasContent = true
                continue
            }
            if ch.isWhitespace {
                if hasContent {
                    out.append(current)
                    current = ""
                    hasContent = false
                }
                continue
            }
            current.append(ch)
            hasContent = true
        }

        if hasContent {
            out.append(current)
        }
        return out
    }

    private static func escapeXML(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
}
