import Foundation

/// 工具调用（`tool_call` item）的展示模型构建器：聚合 display / input / outcome / error / media / fields。
public enum KimiToolPresenter {
    public static let failedOutcomes: Set<String> = [
        "failed", "cancelled", "canceled", "denied", "killed", "timed_out", "lost", "interrupted",
    ]

    public static let fileMutationOperations: Set<String> = [
        "write", "edit", "create", "update", "append", "patch", "delete", "remove", "move", "rename",
    ]

    public static let notifyUserReceipt = "Update shown to the user."

    public static func viewModel(from item: KimiItem, sessionID: String? = nil) -> KimiToolViewModel {
        let display = item.display
        let status = status(for: item)
        let name = item.name ?? "工具"

        var outputText = item.output
        var errorText = nonBlank(item.errorMessage)
        if status == "failed" {
            if errorText == nil {
                errorText = nonBlank(item.output) ?? item.output
            }
            outputText = nil
        }

        let beforeText = display?.before ?? display?.oldText
        let afterText = display?.after ?? display?.newText
        let diff = diffText(for: item)

        let operation = display?.operation?.lowercased()
        let isWrite = (display?.kind == "file_io" && (operation == "write" || operation == "create"))
            || item.name == "Write"
        let writeContent: String?
        if isWrite {
            writeContent = display?.content ?? inputString(item.input, "content") ?? display?.after
        } else {
            writeContent = nil
        }

        let path = nonBlank(display?.path) ?? nonBlank(inputString(item.input, "path"))
        var files: [String] = []
        if let path { files = [path] }
        var changedFiles: [String] = []
        if let path {
            if display?.kind == "diff" {
                changedFiles = [path]
            } else if display?.kind == "file_io", let op = operation, fileMutationOperations.contains(op) {
                changedFiles = [path]
            } else if display == nil, let toolName = item.name?.lowercased(),
                      ["write", "edit", "notebookedit", "multiedit"].contains(toolName) {
                changedFiles = [path]
            }
        }

        let isSkill = item.name?.lowercased() == "skill" || display?.kind == "skill_call"
        let skillName = isSkill ? firstNonBlank(
            display?.skillName,
            inputString(item.input, "skill"),
            inputString(item.input, "skill_name"),
            inputString(item.input, "name")
        ) : nil
        let skillArgs = isSkill ? firstNonBlank(display?.args, inputString(item.input, "args")) : nil

        let isNotify = item.name?.lowercased() == "notifyuser"
        let notifyTitle = isNotify ? nonBlank(inputString(item.input, "title")) : nil
        let notifyMessage = isNotify ? firstNonBlank(
            inputString(item.input, "message"),
            inputString(item.input, "body")
        ) : nil

        let isPlan = KimiPlanReview.isPlanReview(for: item) || display?.plan != nil
        let planMarkdown = isPlan ? firstNonBlank(display?.plan, inputString(item.input, "plan")) : nil
        var planOptions: [KimiPlanOption]? = nil
        if isPlan {
            if let options = display?.options {
                planOptions = options
            } else if let rawOptions = item.input?["options"]?.arrayValue {
                planOptions = rawOptions.map { entry in
                    KimiPlanOption(
                        label: entry["label"]?.stringValue ?? "",
                        description: entry["description"]?.stringValue
                    )
                }
            }
        }

        let isGoal = display?.kind == "goal_start"
            || ["creategoal", "getgoal", "goal"].contains(item.name?.lowercased() ?? "")
            || display?.objective != nil
        let outputGoal = item.output.flatMap { KimiGoalLogic.parseGoalFromToolOutput($0) }
        let goalObjective = isGoal ? firstNonBlank(
            display?.objective,
            inputString(item.input, "goal_objective"),
            inputString(item.input, "objective"),
            outputGoal?.objective
        ) : nil
        let goalCompletionCriterion = isGoal ? firstNonBlank(
            display?.completionCriterion,
            inputString(item.input, "completionCriterion"),
            inputString(item.input, "completion_criterion"),
            outputGoal?.completionCriterion
        ) : nil

        let lowerTool = (item.name ?? "").lowercased()
        let cronJobs: [KimiCronJob]?
        if lowerTool == "croncreate" || lowerTool == "cronlist" {
            cronJobs = item.output.map { KimiCronParser.parse($0) } ?? []
        } else {
            cronJobs = nil
        }

        let isAgentLike = KimiSubagentSupport.subagentToolName(item.name) || display?.kind == "agent_call"
        let shortTitle: String?
        let detailPrompt: String?
        if isAgentLike {
            // 绝不使用长 display.prompt 当短标题
            shortTitle = firstNonBlank(
                inputString(item.input, "description"),
                display?.description,
                inputString(item.input, "subagent_type"),
                display?.agentName
            )
            detailPrompt = firstNonBlank(inputString(item.input, "prompt"), display?.prompt)
        } else {
            shortTitle = nil
            detailPrompt = nil
        }

        let subagentInfo = KimiSubagentSupport.info(for: item, sessionID: sessionID)
        let members = KimiSubagentSupport.members(from: item, sessionID: sessionID)
        let refTitleFallback = firstNonBlank(
            inputString(item.input, "description"),
            display?.description,
            shortTitle
        )
        var subagentRefs: [KimiSubagentReference] = []
        if let refs = item.agentRefs, !refs.isEmpty {
            subagentRefs = refs.map { ref in
                let memberSummary = members.first { $0.agentID == ref.agentId }?.summary
                return KimiSubagentReference(
                    agentId: ref.agentId,
                    role: ref.role,
                    swarmIndex: ref.swarmIndex,
                    taskId: ref.taskId,
                    title: firstNonBlank(memberSummary, refTitleFallback)
                )
            }
        } else if !members.isEmpty {
            subagentRefs = members.map { member in
                KimiSubagentReference(
                    agentId: member.agentID,
                    role: member.role,
                    swarmIndex: member.swarmIndex,
                    taskId: nil,
                    title: firstNonBlank(member.summary, refTitleFallback)
                )
            }
        }

        let id: String
        if let itemId = item.itemId, !itemId.isEmpty {
            id = itemId
        } else {
            let stepPart = item.stepIndex.map(String.init) ?? "-"
            id = "\(item.turnId ?? "turn"):tool:\(stepPart):\(item.name ?? "unknown"):\(item.taskId ?? item.interactionId ?? "")"
        }

        let durationMs: Double? = item.durationMs ?? {
            guard let start = item.startedAt, let end = item.endedAt, end >= start else { return nil }
            return end.timeIntervalSince(start) * 1000
        }()

        return KimiToolViewModel(
            id: id,
            name: name,
            status: status,
            isError: status == "failed",
            inputJSONText: inputJSONText(for: item),
            inputSummary: inputSummary(for: item),
            shortTitle: shortTitle,
            detailPrompt: detailPrompt,
            command: firstNonBlank(display?.command, inputString(item.input, "command")),
            commandCWD: firstNonBlank(display?.cwd, inputString(item.input, "cwd")),
            writeContent: writeContent,
            beforeText: beforeText,
            afterText: afterText,
            diffText: diff,
            outputText: outputText,
            errorText: errorText,
            note: item.note,
            media: (item.media ?? []).map { KimiToolMediaItem(from: $0) },
            fieldsJSON: encodeJSONString(item.fields),
            mcpOAuthURL: mcpOAuthURL(from: item.fields),
            taskID: item.taskId ?? display?.taskId,
            interactionID: item.interactionId,
            displayKind: display?.kind,
            todoItems: todoItems(for: item),
            skillName: skillName,
            skillArgs: skillArgs,
            notifyUserTitle: notifyTitle,
            notifyUserMessage: notifyMessage,
            planMarkdown: planMarkdown,
            planOptions: planOptions,
            planReviewState: display?.review?.state,
            planReviewSelectedOption: display?.review?.selectedOption,
            planReviewFeedback: display?.review?.feedback,
            goalObjective: goalObjective,
            goalCompletionCriterion: goalCompletionCriterion,
            cronJobs: cronJobs,
            subagentRefs: subagentRefs,
            durationMs: durationMs,
            stage: item.stage,
            files: files,
            changedFiles: changedFiles,
            subagentSessionIDs: subagentInfo.sessionIDs,
            subagentItemSummaries: subagentInfo.itemSummaries
        )
    }

    public static func status(for item: KimiItem) -> String {
        let outcome = item.outcome?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let status = item.status?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let stage = item.stage?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        // 1. 显式 interrupted 优先于 failedOutcomes（后者也包含 interrupted 供外部集合查询）
        if outcome == "interrupted" || status == "interrupted" {
            return "interrupted"
        }
        // 2. 显式失败状态 / 失败 outcome
        if let outcome, failedOutcomes.contains(outcome) {
            return "failed"
        }
        if let status, failedOutcomes.contains(status) {
            return "failed"
        }
        // 3. 显式成功 outcome（附带 error 对象时仍按成功容错）
        if let outcome, ["completed", "success", "succeeded"].contains(outcome) {
            return "succeeded"
        }
        // 4. 等待审批
        if stage == "awaiting_approval" {
            return "awaiting_approval"
        }
        // 5. 明确 error 字段（K1 解码：errorText/errorInfo 只来自 wire 的 error，不来自 output/note）
        if item.errorInfo != nil || nonBlank(item.errorText) != nil {
            return "failed"
        }
        // 6. 活跃 running 判断：status running/executing，或 stage executing 且无 outcome
        if status == "running" || status == "executing" || (stage == "executing" && outcome == nil) {
            return "running"
        }
        // 7. ended/completed 且无错误 → succeeded
        if status == "ended" || status == "completed" || status == "succeeded" || status == "success" {
            return "succeeded"
        }
        return "running"
    }

    public static func inputJSONText(for item: KimiItem) -> String? {
        if let input = item.input, input != .null {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            if let data = try? encoder.encode(input), let string = String(data: data, encoding: .utf8) {
                return string
            }
        }
        return nonBlank(item.inputText) ?? item.inputText
    }

    public static func inputSummary(for item: KimiItem) -> String {
        let input = item.input
        let display = item.display
        let lowerName = (item.name ?? "").lowercased()

        switch lowerName {
        case "bash", "shell", "bashcommand":
            if let cmd = firstNonBlank(inputString(input, "command"), display?.command) { return cmd }
        case "grep":
            if let pattern = firstNonBlank(inputString(input, "pattern"), display?.query) { return pattern }
        case "glob":
            if let pattern = firstNonBlank(inputString(input, "pattern"), display?.path) { return pattern }
        case "websearch", "web_search", "search":
            if let query = firstNonBlank(inputString(input, "query"), display?.query) { return query }
        case "fetchurl", "fetch_url", "webfetch", "web_fetch":
            if let url = firstNonBlank(inputString(input, "url"), display?.url) { return url }
        case "read", "readfile", "read_file":
            if let path = firstNonBlank(inputString(input, "path"), display?.path) { return path }
        case "write", "writefile", "write_file", "edit", "multiedit":
            if let path = firstNonBlank(inputString(input, "path"), display?.path), display == nil { return path }
        default:
            break
        }

        if display == nil {
            switch lowerName {
            case "agent", "task", "subagent", "agentswarm":
                if let desc = firstNonBlank(
                    inputString(input, "description"),
                    inputString(input, "subagent_type")
                ) { return desc }
            case "notifyuser":
                let title = inputString(input, "title")
                let message = inputString(input, "message")
                if let title, let message { return "\(title)：\(message)" }
                return firstNonBlank(title, message) ?? (item.name ?? "")
            case "todolist", "todowrite":
                if let todos = todoItems(for: item), !todos.isEmpty {
                    let done = todos.filter { ["done", "completed"].contains($0.status.lowercased()) }.count
                    return "Todo 清单（\(done)/\(todos.count)）"
                }
            default:
                break
            }
        }

        if let display {
            let text = KimiToolDisplayHelper.summaryText(for: display, toolName: item.name, input: input)
            if !text.isEmpty { return text }
        }

        if lowerName == "grep" || display?.operation?.lowercased() == "grep" {
            if let pattern = inputString(input, "pattern") { return pattern }
        }
        if let pattern = inputString(input, "pattern"), ["grep", "glob"].contains(lowerName) { return pattern }

        if let input, input != .null, let text = input.text {
            let compact = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !compact.isEmpty {
                return compact.count > 200 ? String(compact.prefix(200)) + "…" : compact
            }
        }
        if let fallback = firstNonBlank(inputTextSummary(item.inputText)) { return fallback }
        return item.name ?? ""
    }

    public static func diffText(for item: KimiItem) -> String? {
        let display = item.display
        if let display, let diff = KimiToolDisplayHelper.editDiff(for: display) {
            return diff
        }
        if let input = item.input {
            let oldText = firstNonBlank(inputString(input, "old_string"), inputString(input, "oldText"), inputString(input, "before"))
            let newText = firstNonBlank(inputString(input, "new_string"), inputString(input, "newText"), inputString(input, "after"))
            if oldText != nil || newText != nil {
                let kind = display?.kind
                let op = display?.operation?.lowercased()
                if kind == "diff" || op == "edit" || item.name == "Edit" {
                    return KimiDiff.unifiedString(before: oldText ?? "", after: newText ?? "")
                }
            }
        }
        return nil
    }

    public static func todoItems(for item: KimiItem) -> [KimiTodoItem]? {
        if let items = item.display?.items, !items.isEmpty {
            return items
        }
        let rawArray = item.input?["todos"]?.arrayValue ?? item.input?["items"]?.arrayValue
        guard let rawArray else { return item.display?.items }
        return rawArray.map { element in
            KimiTodoItem(
                title: element["title"]?.stringValue ?? element["content"]?.stringValue ?? "",
                status: element["status"]?.stringValue ?? ""
            )
        }
    }

    public static func mcpOAuthURL(from fields: [String: JSONValue]?) -> String? {
        guard let fields, !fields.isEmpty else { return nil }

        func extract(from value: JSONValue) -> String? {
            switch value {
            case let .string(raw):
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return nil }
                if trimmed.lowercased().hasPrefix("http://") || trimmed.lowercased().hasPrefix("https://") {
                    return trimmed
                }
                if trimmed.contains("authorizationUrl") || trimmed.contains("authorization_url"),
                   let data = trimmed.data(using: .utf8),
                   let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    if let url = (obj["authorizationUrl"] as? String) ?? (obj["authorization_url"] as? String) {
                        return url
                    }
                }
                // 容错从文本中正则提取 authorizationUrl 对应的 URL
                let pattern = #"["']?authorization[_Uu]rl["']?\s*[:=]\s*["']?(https?://[^"'\s,}]+)"#
                if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
                    let ns = trimmed as NSString
                    if let match = regex.firstMatch(in: trimmed, range: NSRange(location: 0, length: ns.length)),
                       match.numberOfRanges > 1 {
                        return ns.substring(with: match.range(at: 1))
                    }
                }
                return nil
            case let .object(obj):
                for key in ["authorizationUrl", "authorization_url", "url"] {
                    if let url = nonBlank(obj[key]?.stringValue) { return url }
                }
                for (_, nested) in obj.sorted(by: { $0.key < $1.key }) {
                    if let url = extract(from: nested) { return url }
                }
                return nil
            default:
                return nil
            }
        }

        let sortedKeys = fields.keys.sorted()
        // 1. 键名精确或包含 mcp.oauth.authorization_url
        for key in sortedKeys where key.lowercased().contains("mcp.oauth.authorization_url") {
            if let url = extract(from: fields[key]!) { return url }
        }
        // 2. 键名含 authorization_url / authorizationurl
        for key in sortedKeys {
            let lower = key.lowercased()
            if lower.contains("authorization_url") || lower.contains("authorizationurl"),
               let url = extract(from: fields[key]!) {
                return url
            }
        }
        // 3. 值里含 authorizationUrl / authorization_url 字段
        for key in sortedKeys {
            guard case let .object(obj) = fields[key],
                  obj["authorizationUrl"] != nil || obj["authorization_url"] != nil
            else { continue }
            if let url = extract(from: fields[key]!) {
                if url.lowercased().hasPrefix("http") { return url }
            }
        }
        // 4. 字符串值内部编码了 authorizationUrl
        for key in sortedKeys {
            if case .string(let s) = fields[key], s.contains("authorizationUrl") || s.contains("authorization_url"),
               let url = extract(from: fields[key]!) {
                return url
            }
        }
        return nil
    }

    // MARK: - Private helpers

    private static func inputString(_ input: JSONValue?, _ key: String) -> String? {
        nonBlank(input?[key]?.stringValue)
    }

    private static func inputTextSummary(_ text: String?) -> String? {
        nonBlank(text)
    }

    private static func nonBlank(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : value
    }

    private static func firstNonBlank(_ values: String?...) -> String? {
        for value in values {
            if let result = nonBlank(value) { return result }
        }
        return nil
    }

    private static func encodeJSONString<T: Encodable>(_ value: T?) -> String? {
        guard let value else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(value) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
