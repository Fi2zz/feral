import Foundation

/// 普通工具审批动作。仅 `approveSession` 带 `scope: "session"`；其余绝不带 `scope`。
public enum KimiApprovalAction: Sendable, Equatable {
    case approveOnce(feedback: String? = nil)
    case approveSession(feedback: String? = nil)
    case reject(feedback: String? = nil)
    case cancel

    public func bodyObject() -> [String: Any] {
        switch self {
        case .approveOnce(let feedback):
            var body: [String: Any] = ["kind": "approval", "decision": "approved"]
            putFeedback(feedback, into: &body)
            return body
        case .approveSession(let feedback):
            var body: [String: Any] = [
                "kind": "approval", "decision": "approved", "scope": "session",
            ]
            putFeedback(feedback, into: &body)
            return body
        case .reject(let feedback):
            var body: [String: Any] = ["kind": "approval", "decision": "rejected"]
            putFeedback(feedback, into: &body)
            return body
        case .cancel:
            return ["kind": "approval", "decision": "cancelled"]
        }
    }

    /// 与 `bodyObject()` 等价的计算属性写法。
    public var body: [String: Any] {
        bodyObject()
    }

    public var bodyData: Data? {
        try? JSONSerialization.data(withJSONObject: bodyObject(), options: [])
    }

    private func putFeedback(_ feedback: String?, into body: inout [String: Any]) {
        guard let feedback else { return }
        let trimmed = feedback.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            body["feedback"] = trimmed
        }
    }
}

/// 审批卡与 transcript 共用的 `KimiToolDisplay` 文本与真 diff 辅助。
public enum KimiToolDisplayHelper {
    /// 各 `kind` 的简短摘要文本；`skill_call` 用 `skill_name`(+`args`)，绝不回退成原始 JSON。
    public static func summaryText(
        for display: KimiToolDisplay,
        toolName: String? = nil,
        input: JSONValue? = nil
    ) -> String {
        switch display.kind {
        case "command":
            return firstNonEmpty(display.command, input?["command"]?.stringValue) ?? ""
        case "file_io":
            let op = nonEmpty(display.operation)
            var pathOrPattern = nonEmpty(display.path)
            if pathOrPattern == nil, let op, ["glob", "grep"].contains(op.lowercased()) {
                pathOrPattern = nonEmpty(input?["pattern"]?.stringValue)
            }
            let parts = [op, pathOrPattern].compactMap { $0 }
            if !parts.isEmpty { return parts.joined(separator: " ") }
            return fallbackText(display: display, toolName: toolName, input: input)
        case "diff":
            if let path = nonEmpty(display.path) { return path }
            return fallbackText(display: display, toolName: toolName, input: input)
        case "search":
            return firstNonEmpty(
                display.query,
                input?["query"]?.stringValue,
                input?["pattern"]?.stringValue
            ) ?? fallbackText(display: display, toolName: toolName, input: input)
        case "url_fetch":
            return firstNonEmpty(display.url, input?["url"]?.stringValue)
                ?? fallbackText(display: display, toolName: toolName, input: input)
        case "agent_call":
            // Agent 短标题优先 input.description（3-5 词短描述），不是长 prompt
            return firstNonEmpty(
                input?["description"]?.stringValue,
                display.description,
                input?["subagent_type"]?.stringValue,
                display.agentName,
                display.prompt,
                display.summary
            ) ?? ""
        case "skill_call":
            let name = firstNonEmpty(
                display.skillName,
                input?["skill"]?.stringValue,
                input?["skill_name"]?.stringValue,
                input?["name"]?.stringValue
            ) ?? "Skill"
            let args = firstNonEmpty(display.args, input?["args"]?.stringValue)
            return args.map { "\(name) \($0)" } ?? name
        case "todo_list":
            let statuses = todoStatusList(display: display, input: input)
            let done = statuses.filter {
                let s = $0.lowercased()
                return s == "done" || s == "completed"
            }.count
            return "Todo 清单（\(done)/\(statuses.count)）"
        case "task":
            return firstNonEmpty(display.description, display.taskDescription, display.taskId) ?? ""
        case "task_stop":
            return firstNonEmpty(display.taskDescription, display.description, display.taskId) ?? ""
        case "plan_review":
            return "计划审阅"
        case "goal_start":
            return firstNonEmpty(display.objective, input?["goal_objective"]?.stringValue) ?? ""
        case "generic":
            return fallbackText(display: display, toolName: toolName, input: input)
        default:
            return firstNonEmpty(display.summary)
                ?? fallbackText(display: display, toolName: toolName, input: input)
        }
    }

    /// unified 风格纯文本真 diff（`-`/`+`/` ` 前缀，LCS 算法）。
    /// - `file_io` `edit`：`before`/`after`（或 `oldText`/`newText`）任一非 nil 时计算；两者皆 nil 返回 nil。
    /// - `file_io` `write`：有 `content` 时，`before` 非空则做真 LCS diff，否则生成全 `+` 全绿 diff。
    /// - `diff`：支持 `before`/`after` 与 `oldText`/`newText`。
    /// - 其余 kind/operation 返回 `nil`。
    public static func editDiff(for display: KimiToolDisplay) -> String? {
        guard let pair = beforeAfterPair(for: display) else { return nil }
        return KimiDiff.unifiedString(before: pair.before, after: pair.after)
    }

    /// 与 `editDiff` 同源的 `[KimiDiffLine]`（带 LCS 行号与 kind），方便 UI 直接画红绿行号视图。
    public static func editDiffLines(for display: KimiToolDisplay) -> [KimiDiffLine]? {
        guard let pair = beforeAfterPair(for: display) else { return nil }
        return KimiDiff.lines(before: pair.before, after: pair.after)
    }

    private static func beforeAfterPair(for display: KimiToolDisplay) -> (before: String, after: String)? {
        let before = display.before ?? display.oldText
        let after = display.after ?? display.newText

        if display.kind == "diff" {
            guard before != nil || after != nil else { return nil }
            return (before ?? "", after ?? "")
        }

        guard display.kind == "file_io" else { return nil }
        let operation = (display.operation ?? "").lowercased()
        switch operation {
        case "edit", "patch", "update":
            guard before != nil || after != nil else { return nil }
            return (before ?? "", after ?? "")
        case "write", "create":
            if let content = display.content ?? after {
                if content.isEmpty, (before ?? "").isEmpty { return nil }
                return (before ?? "", content)
            }
            guard before != nil || after != nil else { return nil }
            return (before ?? "", after ?? "")
        default:
            if before != nil, after != nil {
                return (before ?? "", after ?? "")
            }
            return nil
        }
    }

    private static func fallbackText(
        display: KimiToolDisplay,
        toolName: String?,
        input: JSONValue?
    ) -> String {
        if toolName == "NotifyUser" {
            let title = nonEmpty(input?["title"]?.stringValue)
            let message = nonEmpty(input?["message"]?.stringValue)
            if let title, let message { return "\(title)：\(message)" }
            if let title { return title }
            if let message { return message }
        }
        if toolName == "Grep", let pattern = nonEmpty(input?["pattern"]?.stringValue) {
            return pattern
        }
        if let summary = nonEmpty(display.summary) {
            return summary
        }
        if let input, input != .null, let text = input.text {
            let compact = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !compact.isEmpty {
                return compact.count > 200 ? String(compact.prefix(200)) + "…" : compact
            }
        }
        return toolName ?? ""
    }

    private static func todoStatusList(display: KimiToolDisplay, input: JSONValue?) -> [String] {
        if let items = display.items {
            return items.map(\.status)
        }
        let rawArray = input?["todos"]?.arrayValue ?? input?["items"]?.arrayValue ?? []
        return rawArray.map { element in
            element["status"]?.stringValue ?? ""
        }
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func firstNonEmpty(_ values: String?...) -> String? {
        for value in values {
            if let result = nonEmpty(value) { return result }
        }
        return nil
    }
}
