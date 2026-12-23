import Foundation

/// 技能模板参数展开纯函数（改编自 Kimi `expandSkillParameters` 的规则，单趟扫描避免插入参数被二次展开）。
enum SkillExpander {
    /// 展开模板：
    /// - `$ARGUMENTS`：原始 `args` 全文；
    /// - `$ARGUMENTS[0]` / `$0`：按空白分词（支持单双引号成组）后的位置参数，越界为空串；
    /// - `$<name>`：`argumentNames` 中声明的命名参数，同样按位置分词下标取值；
    /// - 插入的参数值做 XML 转义（`&` `<` `>`），且不会被再次扫描成占位符；
    /// - 若模板没有任何参数占位符且 `args` trim 非空，末尾追加 `\n\nARGUMENTS: <转义后的 args>`。
    static func expand(template: String, argumentNames: [String] = [], args: String) -> String {
        let tokens = tokenize(args)
        let escapedArgs = escapeXML(args)
        let chars = Array(template)
        let rawArgumentsLiteral = Array("$ARGUMENTS")
        let bracketArgumentLiteral = Array("$ARGUMENTS[")

        var out = ""
        out.reserveCapacity(chars.count + 32)
        var hasPlaceholder = false
        var i = 0

        while i < chars.count {
            guard chars[i] == "$" else {
                out.append(chars[i])
                i += 1
                continue
            }

            // 1. $ARGUMENTS[n]
            if chars[i...].starts(with: bracketArgumentLiteral) {
                var j = i + bracketArgumentLiteral.count
                let digitsStart = j
                while j < chars.count, chars[j].isASCII, chars[j].isNumber {
                    j += 1
                }
                if j > digitsStart, j < chars.count, chars[j] == "]",
                   let index = Int(String(chars[digitsStart..<j])) {
                    out += escapedToken(at: index, in: tokens)
                    hasPlaceholder = true
                    i = j + 1
                    continue
                }
            }

            // 2. $ARGUMENTS
            if chars[i...].starts(with: rawArgumentsLiteral) {
                out += escapedArgs
                hasPlaceholder = true
                i += rawArgumentsLiteral.count
                continue
            }

            // 3. $0 / $1 或 $<name>：读取一段连续 \w（ASCII 字母数字下划线）
            var j = i + 1
            while j < chars.count, isWordCharacter(chars[j]) {
                j += 1
            }
            if j > i + 1 {
                let word = String(chars[(i + 1)..<j])
                if word.allSatisfy({ $0.isASCII && $0.isNumber }), let index = Int(word) {
                    // word 已吞掉全部 \w 字符，后面必满足 (?!\w)，与 Kimi /\$(\d+)(?!\w)/ 一致
                    out += escapedToken(at: index, in: tokens)
                    hasPlaceholder = true
                    i = j
                    continue
                }
                if let nameIndex = argumentNames.firstIndex(of: word) {
                    out += escapedToken(at: nameIndex, in: tokens)
                    hasPlaceholder = true
                    i = j
                    continue
                }
            }

            out.append("$")
            i += 1
        }

        if !hasPlaceholder, !args.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            out += "\n\nARGUMENTS: \(escapedArgs)"
        }
        return out
    }

    /// 按空白分词，支持单双引号成组（`fix "login error"` → `["fix", "login error"]`）。
    /// 空引号 `""` 产生空字符串 token；相邻引号与未加引号片段拼接成一个 token；未闭合引号读到末尾。
    static func tokenize(_ raw: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var quote: Character?
        var hasContent = false

        for char in raw {
            if let openQuote = quote {
                if char == openQuote {
                    quote = nil
                } else {
                    current.append(char)
                    hasContent = true
                }
                continue
            }
            if char == "\"" || char == "'" {
                quote = char
                hasContent = true
                continue
            }
            if char.isWhitespace {
                if hasContent {
                    tokens.append(current)
                    current = ""
                    hasContent = false
                }
                continue
            }
            current.append(char)
            hasContent = true
        }
        if hasContent { tokens.append(current) }
        return tokens
    }

    static func escapeXML(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    private static func escapedToken(at index: Int, in tokens: [String]) -> String {
        guard index >= 0, index < tokens.count else { return "" }
        return escapeXML(tokens[index])
    }

    private static func isWordCharacter(_ char: Character) -> Bool {
        char.isASCII && (char.isLetter || char.isNumber || char == "_")
    }
}
