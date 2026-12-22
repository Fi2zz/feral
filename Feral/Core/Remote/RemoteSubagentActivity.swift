import Foundation

/// 把子代理最近一次工具事件压成一行「当前动作」，供根会话卡片直接展示。
nonisolated enum RemoteSubagentActivity {
    static func toolText(name: String, input: String?, files: [String]) -> String {
        let detail = detailText(input: input, files: files)
        let verb = verb(for: name)
        if let verb, let detail { return clipped("\(verb) · \(detail)") }
        if let verb { return verb }
        if let detail { return clipped("\(name) · \(detail)") }
        return "\(name) 运行中"
    }

    static func fallbackThinkingText(forToolCall tool: Bool) -> String {
        tool ? "正在准备工具调用…" : "思考中…"
    }

    private static func verb(for name: String) -> String? {
        switch RemoteActivitySummary.kind(for: name) {
        case .command: "执行命令"
        case .edit: "编辑文件"
        case .read: "读取文件"
        case .search: "搜索"
        case .fetch: "抓取网页"
        case .other, .thought: nil
        }
    }

    private static func detailText(input: String?, files: [String]) -> String? {
        if let file = files.first(where: { !$0.isEmpty }) { return lastPathOrFull(file) }
        guard let raw = input?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else { return nil }
        if raw.hasPrefix("{"), let value = jsonDetail(raw) { return value }
        let line = raw.split(separator: "\n", omittingEmptySubsequences: true).first.map(String.init)
        return line.map { clipped($0) }
    }

    private static func jsonDetail(_ raw: String) -> String? {
        guard let data = raw.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        let keys = ["command", "filePath", "file_path", "path", "pattern", "query", "url", "description"]
        for key in keys {
            if let value = object[key] as? String, !value.isEmpty {
                return clipped(value.replacingOccurrences(of: "\n", with: " "))
            }
        }
        return nil
    }

    private static func lastPathOrFull(_ path: String) -> String {
        clipped((path as NSString).lastPathComponent.isEmpty ? path : (path as NSString).lastPathComponent)
    }

    private static func clipped(_ text: String, limit: Int = 60) -> String {
        guard text.count > limit else { return text }
        return String(text.prefix(limit)) + "…"
    }
}
