import Foundation

public struct KimiTodoItem: Codable, Equatable, Sendable {
    public var title: String
    public var status: String

    public init(title: String = "", status: String = "") {
        self.title = title
        self.status = status
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            title: c.decodeStrictString(forKey: .title) ?? "",
            status: c.decodeStrictString(forKey: .status) ?? ""
        )
    }

    private enum CodingKeys: String, CodingKey {
        case title, status
    }
}

public struct KimiPlanOption: Codable, Equatable, Sendable {
    public var label: String
    public var description: String?

    public init(label: String = "", description: String? = nil) {
        self.label = label
        self.description = description
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            label: c.decodeLenientString(forKey: .label) ?? "",
            description: c.decodeStrictString(forKey: .description)
        )
    }

    private enum CodingKeys: String, CodingKey {
        case label, description
    }
}

public struct KimiPlanReviewState: Codable, Equatable, Sendable {
    public var state: String?
    public var selectedOption: String?
    public var feedback: String?

    public init(state: String? = nil, selectedOption: String? = nil, feedback: String? = nil) {
        self.state = state
        self.selectedOption = selectedOption
        self.feedback = feedback
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            state: c.decodeStrictString(forKey: .state),
            selectedOption: c.decodeStrictString(forKey: .selectedOption),
            feedback: c.decodeStrictString(forKey: .feedback)
        )
    }

    private enum CodingKeys: String, CodingKey {
        case state
        case selectedOption = "selected_option"
        case feedback
    }
}

/// `ToolInputDisplay` 13 种 kind 的平铺容错模型；所有非 `kind` 字段 Optional，未知字段忽略。
public struct KimiToolDisplay: Codable, Equatable, Sendable {
    public var kind: String
    public var command: String?
    public var cwd: String?
    public var description: String?
    public var operation: String?
    public var path: String?
    public var detail: JSONValue?
    public var content: String?
    public var before: String?
    public var after: String?
    public var oldText: String?
    public var newText: String?
    public var hunks: JSONValue?
    public var query: String?
    public var scope: String?
    public var url: String?
    public var method: String?
    public var agentName: String?
    public var prompt: String?
    public var background: Bool?
    public var skillName: String?
    public var args: String?
    public var items: [KimiTodoItem]?
    public var taskId: String?
    public var taskDescription: String?
    public var task: JSONValue?
    public var status: String?
    public var taskKind: String?
    public var plan: String?
    public var options: [KimiPlanOption]?
    public var review: KimiPlanReviewState?
    public var objective: String?
    public var completionCriterion: String?
    public var mode: String?
    public var summary: String?

    public init(
        kind: String = "generic",
        command: String? = nil,
        cwd: String? = nil,
        description: String? = nil,
        operation: String? = nil,
        path: String? = nil,
        detail: JSONValue? = nil,
        content: String? = nil,
        before: String? = nil,
        after: String? = nil,
        oldText: String? = nil,
        newText: String? = nil,
        hunks: JSONValue? = nil,
        query: String? = nil,
        scope: String? = nil,
        url: String? = nil,
        method: String? = nil,
        agentName: String? = nil,
        prompt: String? = nil,
        background: Bool? = nil,
        skillName: String? = nil,
        args: String? = nil,
        items: [KimiTodoItem]? = nil,
        taskId: String? = nil,
        taskDescription: String? = nil,
        task: JSONValue? = nil,
        status: String? = nil,
        taskKind: String? = nil,
        plan: String? = nil,
        options: [KimiPlanOption]? = nil,
        review: KimiPlanReviewState? = nil,
        objective: String? = nil,
        completionCriterion: String? = nil,
        mode: String? = nil,
        summary: String? = nil
    ) {
        self.kind = kind
        self.command = command
        self.cwd = cwd
        self.description = description
        self.operation = operation
        self.path = path
        self.detail = detail
        self.content = content
        self.before = before
        self.after = after
        self.oldText = oldText
        self.newText = newText
        self.hunks = hunks
        self.query = query
        self.scope = scope
        self.url = url
        self.method = method
        self.agentName = agentName
        self.prompt = prompt
        self.background = background
        self.skillName = skillName
        self.args = args
        self.items = items
        self.taskId = taskId
        self.taskDescription = taskDescription
        self.task = task
        self.status = status
        self.taskKind = taskKind
        self.plan = plan
        self.options = options
        self.review = review
        self.objective = objective
        self.completionCriterion = completionCriterion
        self.mode = mode
        self.summary = summary
    }

    private enum CodingKeys: String, CodingKey {
        case kind, command, cwd, description, operation, path, detail, content, before, after
        case oldText = "old_text"
        case newText = "new_text"
        case hunks, query, scope, url, method
        case agentName = "agent_name"
        case prompt, background
        case skillName = "skill_name"
        case args, items
        case taskId = "task_id"
        case taskDescription = "task_description"
        case task, status
        case taskKind = "task_kind"
        case plan, options, review, objective
        case completionCriterion = "completionCriterion"
        case mode, summary
    }

    private enum ExtraKeys: String, CodingKey {
        case snakeCompletionCriterion = "completion_criterion"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let extra = try? decoder.container(keyedBy: ExtraKeys.self)
        self.init(
            kind: c.decodeStrictString(forKey: .kind) ?? "generic",
            command: c.decodeStrictString(forKey: .command),
            cwd: c.decodeStrictString(forKey: .cwd),
            description: c.decodeStrictString(forKey: .description),
            operation: c.decodeStrictString(forKey: .operation),
            path: c.decodeStrictString(forKey: .path),
            detail: c.decodeLenientJSON(forKey: .detail),
            content: c.decodeStrictString(forKey: .content),
            before: c.decodeStrictString(forKey: .before),
            after: c.decodeStrictString(forKey: .after),
            oldText: c.decodeStrictString(forKey: .oldText),
            newText: c.decodeStrictString(forKey: .newText),
            hunks: c.decodeLenientJSON(forKey: .hunks),
            query: c.decodeStrictString(forKey: .query),
            scope: c.decodeStrictString(forKey: .scope),
            url: c.decodeStrictString(forKey: .url),
            method: c.decodeStrictString(forKey: .method),
            agentName: c.decodeStrictString(forKey: .agentName),
            prompt: c.decodeStrictString(forKey: .prompt),
            background: c.decodeLenientBool(forKey: .background),
            skillName: c.decodeStrictString(forKey: .skillName),
            args: c.decodeStrictString(forKey: .args),
            items: c.decodeLenientArray(KimiTodoItem.self, forKey: .items),
            taskId: c.decodeStrictString(forKey: .taskId),
            taskDescription: c.decodeStrictString(forKey: .taskDescription),
            task: c.decodeLenientJSON(forKey: .task),
            status: c.decodeStrictString(forKey: .status),
            taskKind: c.decodeStrictString(forKey: .taskKind),
            plan: c.decodeStrictString(forKey: .plan),
            options: c.decodeLenientArray(KimiPlanOption.self, forKey: .options),
            review: try? c.decode(KimiPlanReviewState.self, forKey: .review),
            objective: c.decodeStrictString(forKey: .objective),
            completionCriterion: c.decodeStrictString(forKey: .completionCriterion)
                ?? extra?.decodeStrictString(forKey: .snakeCompletionCriterion),
            mode: c.decodeStrictString(forKey: .mode),
            summary: c.decodeStrictString(forKey: .summary)
        )
    }
}
