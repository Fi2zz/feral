import Foundation

/// 渲染前处理模型输出里的图片。
///
/// 块级图片（独占一行）留给占位卡片，由用户点按后才加载；行内图片在
/// MarkdownUI 里会被 `Text` 自动请求，无法拦截，所以改写成链接。
/// 围栏代码块和缩进代码块里的内容原样保留，避免改坏示例代码。
enum MarkdownImagePreprocessor {
    private static let imagePattern = try! NSRegularExpression(
        pattern: #"!\[([^\]]*)\]\(([^)\s]+)\)"#
    )
    private static let blockPattern = try! NSRegularExpression(
        pattern: #"^\s*!\[([^\]]*)\]\(([^)\s]+)\)\s*$"#
    )

    /// 围栏的标记字符与长度：四个反引号不能被里面的三个反引号提前关掉。
    private struct Fence {
        let marker: Character
        let length: Int
    }

    static func process(_ markdown: String) -> String {
        var lines: [String] = []
        var fence: Fence?

        for line in markdown.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if let current = fence {
                lines.append(line)
                if closes(trimmed, fence: current) { fence = nil }
                continue
            }
            if let opening = openingFence(trimmed) {
                fence = opening
                lines.append(line)
                continue
            }
            if isIndentedCode(line) {
                lines.append(line)
                continue
            }
            lines.append(rewrite(line))
        }

        return lines.joined(separator: "\n")
    }

    private static func openingFence(_ trimmed: String) -> Fence? {
        guard let first = trimmed.first, first == "`" || first == "~" else { return nil }
        let run = trimmed.prefix { $0 == first }
        guard run.count >= 3 else { return nil }
        return Fence(marker: first, length: run.count)
    }

    private static func closes(_ trimmed: String, fence: Fence) -> Bool {
        guard trimmed.first == fence.marker else { return false }
        let run = trimmed.prefix { $0 == fence.marker }
        return run.count >= fence.length
    }

    private static func isIndentedCode(_ line: String) -> Bool {
        line.hasPrefix("    ") || line.hasPrefix("\t")
    }

    private static func rewrite(_ line: String) -> String {
        let source = line as NSString
        let fullRange = NSRange(location: 0, length: source.length)

        // 独占一行的图片交给占位卡片，保持 Markdown 原样。
        if blockPattern.firstMatch(in: line, range: fullRange) != nil { return line }

        let matches = imagePattern.matches(in: line, range: fullRange)
        guard !matches.isEmpty else { return line }

        let output = NSMutableString(string: line)
        for match in matches.reversed() {
            let alt = source.substring(with: match.range(at: 1))
            let url = source.substring(with: match.range(at: 2))
            let label = alt.isEmpty ? "图片" : alt
            let replacement = isRemoteHTTP(url) ? "[🖼 \(label)](\(url))" : label
            output.replaceCharacters(in: match.range, with: replacement)
        }
        return output as String
    }

    private static func isRemoteHTTP(_ url: String) -> Bool {
        let lower = url.lowercased()
        return lower.hasPrefix("http://") || lower.hasPrefix("https://")
    }
}
