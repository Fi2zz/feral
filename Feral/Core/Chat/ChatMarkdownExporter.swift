import Foundation

/// 本地对话 Markdown 导出：frontmatter + 按角色分节的干净正文 + 可选 `<details>` 思考折叠，过滤本地 failure 行。
enum ChatMarkdownExporter {
    static func markdown(
        title: String,
        messages: [KimiChatMessage],
        includeReasoning: Bool = true
    ) -> String {
        let nonFailure = messages.filter { $0.role != .failure }
        let messageCount = nonFailure.filter { !cleanedBody(for: $0).text.isEmpty }.count
        let cleanTitle = singleLine(title)

        var sections: [String] = []
        for message in nonFailure {
            let (body, stopped) = cleanedBody(for: message)
            var parts: [String] = []
            if !body.isEmpty { parts.append(body) }

            if !message.attachments.isEmpty {
                let names = message.attachments.map { attachment -> String in
                    let name = attachment.fileName.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !name.isEmpty { return name }
                    return attachment.kind == .image ? "图片" : "附件"
                }
                parts.append("*附件：\(names.joined(separator: "、"))*")
            }

            if stopped { parts.append("*（本轮已手动停止）*") }

            let reasoning = message.reasoning.trimmingCharacters(in: .whitespacesAndNewlines)
            if includeReasoning, message.role == .assistant, !reasoning.isEmpty {
                parts.append("<details><summary>思考过程</summary>\n\n\(reasoning)\n\n</details>")
            }

            guard !parts.isEmpty else { continue }
            let heading = message.role == .user ? "## 用户" : "## 助手"
            sections.append(heading + "\n\n" + parts.joined(separator: "\n\n"))
        }

        let escapedTitle = cleanTitle
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let exportedAt = ISO8601DateFormatter().string(from: Date())
        let header = """
        ---
        title: "\(escapedTitle)"
        exported_at: "\(exportedAt)"
        message_count: \(messageCount)
        ---

        # \(cleanTitle)
        """

        let body = sections.joined(separator: "\n\n")
        if body.isEmpty { return header + "\n" }
        return header + "\n\n" + body + "\n"
    }

    /// 写入临时目录独立 UUID 子目录下的 `<清洗后标题>.md`，保留干净文件名同时避免同名互相覆盖。
    static func writeTemporaryMarkdownFile(title: String, markdown: String) throws -> URL {
        let fileName = sanitizedFileName(from: title)
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fileURL = directory.appendingPathComponent(fileName, isDirectory: false)
        try markdown.write(to: fileURL, atomically: true, encoding: .utf8)
        return fileURL
    }

    /// 去掉 `/\:*?"<>|` 与控制换行等非法字符，空则回退 `"chat"`，统一补 `.md`。
    static func sanitizedFileName(from title: String) -> String {
        let illegal = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters).union(.newlines)
        var cleaned = String(String.UnicodeScalarView(title.unicodeScalars.filter { !illegal.contains($0) }))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.hasPrefix(".") { cleaned.removeFirst() }
        if cleaned.count > 60 { cleaned = String(cleaned.prefix(60)).trimmingCharacters(in: .whitespacesAndNewlines) }
        if cleaned.isEmpty { cleaned = "chat" }
        return cleaned + ".md"
    }

    private static func singleLine(_ text: String) -> String {
        text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private static func cleanedBody(for message: KimiChatMessage) -> (text: String, stopped: Bool) {
        var text = ContextCompactor.displayContent(for: message)
        var stopped = ContextCompactor.isStopped(message)
        var didStrip = true
        while didStrip {
            didStrip = false
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            for suffix in ["（已停止）", "(已停止)"] where trimmed.hasSuffix(suffix) {
                text = String(trimmed.dropLast(suffix.count))
                stopped = true
                didStrip = true
                break
            }
        }
        return (text.trimmingCharacters(in: .whitespacesAndNewlines), stopped)
    }
}
