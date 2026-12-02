import Foundation

/// 渲染前处理模型输出里的图片。
///
/// 块级图片（独占一行）留给占位卡片，由用户点按后才加载；行内图片在
/// MarkdownUI 里会被 `Text` 自动请求，无法拦截，所以改写成链接。
/// 围栏代码块里的内容原样保留，避免改坏示例代码。
enum MarkdownImagePreprocessor {
    private static let imagePattern = try! NSRegularExpression(
        pattern: #"!\[([^\]]*)\]\(([^)\s]+)\)"#
    )
    private static let blockPattern = try! NSRegularExpression(
        pattern: #"^\s*!\[([^\]]*)\]\(([^)\s]+)\)\s*$"#
    )

    static func process(_ markdown: String) -> String {
        var lines: [String] = []
        var fenceMarker: String?

        for line in markdown.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if let marker = fenceMarker {
                lines.append(line)
                if trimmed.hasPrefix(marker) { fenceMarker = nil }
                continue
            }
            if let marker = openingFence(trimmed) {
                fenceMarker = marker
                lines.append(line)
                continue
            }
            lines.append(rewrite(line))
        }

        return lines.joined(separator: "\n")
    }

    private static func openingFence(_ trimmed: String) -> String? {
        for marker in ["```", "~~~"] where trimmed.hasPrefix(marker) {
            return marker
        }
        return nil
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
