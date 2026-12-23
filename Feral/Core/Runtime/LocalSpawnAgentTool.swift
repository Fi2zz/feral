import Foundation
import SwiftusAgent
import SwiftusCore
import SwiftusFoundation
import SwiftusLLM

/// 一次子任务委派的解析后输入。
struct LocalSubTaskRequest: Sendable {
    let id: Int
    let task: String
    let name: String
    let avatar: String
    let tools: [String]?
    let maxRounds: Int?
}

/// `spawn_agent` 的本地版本：和 SwiftusAgent 自带工具同样只回最终简报，
/// 但把子代理内部的轮次、思考、搜索、工具过程实时发出来，允许单独取消，
/// 并支持 `tasks` 数组一次并发最多 3 个相互隔离的子代理。
@ContextTreeActor
final class LocalSpawnAgentTool: Tool {
    /// 单次批量委派最多并发执行的子任务数。
    static let maxBatchTasks = 3

    let name = "spawn_agent"
    let description = "把自包含子任务委托给独立子 Agent 执行，只回四段简报；支持单 task 或 tasks 数组（最多 3 项并发）。"
    let riskLevel: ToolRisk = .medium

    let params: [ParamSpec] = [
        .string("task", description: "自包含的单个子任务描述（与 tasks 二选一）"),
        .string("name", description: "给这个子代理起的简短名字/人设，例如「资料员」「接口专家」"),
        .string("avatar", description: "一个 emoji 作为头像，例如 📚"),
        .array("tools", items: .string("item"), description: "允许子 Agent 使用的工具名（白名单）"),
        .integer("max_rounds", description: "子 Agent 最大步数"),
        .array(
            "tasks",
            items: .object(
                "item",
                properties: [
                    .string("task", description: "自包含的子任务描述（与 description 至少填一个）"),
                    .string("description", description: "子任务描述（task 的别名）"),
                    .string("name", description: "给这个子代理起的简短名字/人设"),
                    .string("avatar", description: "一个 emoji 作为头像"),
                    .array("tools", items: .string("item"), description: "允许子 Agent 使用的工具名（白名单）"),
                    .integer("max_rounds", description: "子 Agent 最大步数"),
                ],
                description: "单个子任务对象"
            ),
            description: "可选批量并行子任务数组，最多取前 3 项并发执行（与 task 二选一）"
        ),
    ]

    private let host: Context
    private let llm: any LlmProvider
    private let tools: ToolRegistry
    private let defaultTools: [String]?
    private let maxRounds: Int
    private let subAgentPrompt: String
    private let onLive: @Sendable (SubAgentLiveEvent) -> Void
    private let subTaskExecutor: (@ContextTreeActor (LocalSubTaskRequest, AgentCancel) async throws -> SubAgentResult)?

    private var seq = 0
    private var cancels: [Int: AgentCancel] = [:]

    init(
        host: Context,
        llm: any LlmProvider,
        tools: ToolRegistry,
        defaultTools: [String]? = nil,
        maxRounds: Int = 8,
        subAgentPrompt: String = kDefaultSubAgentPrompt,
        onLive: @escaping @Sendable (SubAgentLiveEvent) -> Void,
        subTaskExecutor: (@ContextTreeActor (LocalSubTaskRequest, AgentCancel) async throws -> SubAgentResult)? = nil
    ) {
        self.host = host
        self.llm = llm
        self.tools = tools
        self.defaultTools = defaultTools
        self.maxRounds = maxRounds
        self.subAgentPrompt = subAgentPrompt
        self.onLive = onLive
        self.subTaskExecutor = subTaskExecutor
    }

    func call(_ context: ToolContext) async throws -> ToolResult {
        let batchItems = (try context.array("tasks")) ?? []
        if !batchItems.isEmpty {
            return try await callBatch(batchItems, context: context)
        }

        // 单任务路径（并发 1，返回结构与历史完全一致）。
        guard let rawTask = try context.string("task") else {
            return .failure("缺少任务参数：请提供单任务 task，或非空批量 tasks 数组。")
        }
        let task = rawTask.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !task.isEmpty else {
            return .failure("task 不能为空；如需一次并行多个子任务请使用 tasks 数组。")
        }
        let rounds = try context.integer("max_rounds") ?? maxRounds
        let displayName = Self.displayName(try context.string("name"))
        let displayAvatar = Self.displayAvatar(try context.string("avatar"))
        let id = nextID()
        let cancel = AgentCancel()
        cancels[id] = cancel
        onLive(.started(id: id, task: task, name: displayName, avatar: displayAvatar))
        defer { cancels.removeValue(forKey: id) }

        let request = LocalSubTaskRequest(
            id: id,
            task: task,
            name: displayName,
            avatar: displayAvatar,
            tools: nil,
            maxRounds: rounds
        )
        let result = await execute(
            request: request,
            allowed: allowedTools(try context.array("tools")),
            maxRounds: rounds,
            cancel: cancel
        )
        onLive(.finished(
            id: id,
            status: result.status,
            output: result.output,
            rounds: result.rounds,
            tools: result.toolCalls
        ))
        return .success(result.output, value: Self.value(result, name: displayName, avatar: displayAvatar))
    }

    /// 取消指定子代理；不存在的 id 静默忽略。
    func cancel(id: Int) {
        cancels[id]?.cancel()
    }

    /// 全局停止：主代理被取消时把还在跑的子代理一起停掉。
    func cancelAll() {
        for cancel in cancels.values {
            cancel.cancel()
        }
    }

    // MARK: - 批量并发委派

    private struct PreparedBatchItem {
        let index: Int
        let request: LocalSubTaskRequest
        let allowed: Set<String>
        let maxRounds: Int
        let cancel: AgentCancel
    }

    private func callBatch(_ rawItems: [JSONValue], context: ToolContext) async throws -> ToolResult {
        let batchDefaultTools = try context.array("tools")
        let ceiling = max(1, maxRounds)
        var prepared: [PreparedBatchItem] = []

        // 先按输入顺序分配 id / 取消句柄 / 发出 started，保证 id 与 UI 实时状态及快照顺序一致。
        for item in rawItems.prefix(Self.maxBatchTasks) {
            guard let spec = Self.parseBatchSpec(item, fallbackTools: batchDefaultTools?.compactMap(\.stringValue)) else {
                continue
            }
            let id = nextID()
            let cancel = AgentCancel()
            cancels[id] = cancel
            let allowed = allowedTools(spec.tools.map { $0.map(JSONValue.string) })
            let itemMaxRounds = min(max(spec.maxRounds ?? ceiling, 1), ceiling)
            onLive(.started(id: id, task: spec.task, name: spec.name, avatar: spec.avatar))
            prepared.append(PreparedBatchItem(
                index: prepared.count,
                request: LocalSubTaskRequest(
                    id: id,
                    task: spec.task,
                    name: spec.name,
                    avatar: spec.avatar,
                    tools: spec.tools,
                    maxRounds: itemMaxRounds
                ),
                allowed: allowed,
                maxRounds: itemMaxRounds,
                cancel: cancel
            ))
        }

        guard !prepared.isEmpty else {
            return .failure("tasks 中没有有效的任务描述（每项需含非空 task 或 description）。")
        }
        let batchIDs = prepared.map(\.request.id)
        defer {
            for id in batchIDs { cancels.removeValue(forKey: id) }
        }

        // withTaskGroup + 每个子任务内部捕获 Result，单个子任务失败/取消绝不向外抛出拖垮整组。
        let ordered: [(Int, SubAgentResult)] = await withTaskCancellationHandler {
            await withTaskGroup(of: (Int, SubAgentResult).self, returning: [(Int, SubAgentResult)].self) { group in
                for item in prepared {
                    group.addTask { [self] in
                        let result = await self.executePrepared(item)
                        return (item.index, result)
                    }
                }
                var collected: [(Int, SubAgentResult)] = []
                for await pair in group {
                    collected.append(pair)
                }
                return collected.sorted { $0.0 < $1.0 }
            }
        } onCancel: { [self] in
            _Concurrency.Task { @ContextTreeActor in self.cancelBatch(prepared) }
        }

        let text = Self.formatBatchText(ordered.map(\.1), prepared: prepared)
        let allOK = ordered.allSatisfy { $0.1.status == "success" }
        let anyOK = ordered.contains { $0.1.status == "success" }
        let overallStatus = allOK ? "success" : (anyOK ? "partial" : "failed")
        let jsonItems: [JSONValue] = ordered.map { pair in
            let subResult = pair.1
            let spec = prepared[pair.0]
            var object = Self.value(subResult, name: spec.request.name, avatar: spec.request.avatar).objectValue ?? [:]
            object["task"] = .string(spec.request.task)
            return .object(object)
        }
        let totalRounds = ordered.reduce(0) { $0 + $1.1.rounds }
        return .success(text, value: .object([
            "status": .string(overallStatus),
            "output": .string(text),
            "count": .int(Int64(ordered.count)),
            "rounds": .int(Int64(totalRounds)),
            "results": .array(jsonItems),
        ]))
    }

    private func cancelBatch(_ items: [PreparedBatchItem]) {
        for item in items { item.cancel.cancel() }
    }

    private func executePrepared(_ item: PreparedBatchItem) async -> SubAgentResult {
        let result = await execute(
            request: item.request,
            allowed: item.allowed,
            maxRounds: item.maxRounds,
            cancel: item.cancel
        )
        onLive(.finished(
            id: item.request.id,
            status: result.status,
            output: result.output,
            rounds: result.rounds,
            tools: result.toolCalls
        ))
        return result
    }

    private struct BatchSpec {
        let task: String
        let name: String
        let avatar: String
        let tools: [String]?
        let maxRounds: Int?
    }

    private static func parseBatchSpec(_ item: JSONValue, fallbackTools: [String]?) -> BatchSpec? {
        if let text = item.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
            return BatchSpec(
                task: text,
                name: "助手",
                avatar: "🤖",
                tools: fallbackTools,
                maxRounds: nil
            )
        }
        guard let object = item.objectValue else { return nil }
        let rawTask = object["task"]?.stringValue ?? object["description"]?.stringValue ?? ""
        let task = rawTask.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !task.isEmpty else { return nil }
        return BatchSpec(
            task: task,
            name: displayName(object["name"]?.stringValue),
            avatar: displayAvatar(object["avatar"]?.stringValue ?? object["emoji"]?.stringValue),
            tools: object["tools"]?.arrayValue?.compactMap(\.stringValue) ?? fallbackTools,
            maxRounds: object["max_rounds"]?.intValue
        )
    }

    private static func formatBatchText(_ results: [SubAgentResult], prepared: [PreparedBatchItem]) -> String {
        var lines: [String] = [
            "本次并发委派了 \(results.count) 个子代理（按任务顺序排列；这些简报只有你能看到，请核对整合后附来源链接回答用户）：",
        ]
        for (index, result) in results.enumerated() where index < prepared.count {
            let item = prepared[index]
            let label: String
            switch result.status {
            case "success": label = "已完成（success）"
            case "stopped": label = "已停止（stopped）"
            default: label = "失败（\(result.status)）"
            }
            lines.append("")
            lines.append("### \(index + 1). \(item.request.name) \(item.request.avatar)")
            lines.append("- 状态：\(label)")
            lines.append("- 任务：\(item.request.task)")
            lines.append("- 简报：")
            lines.append(result.output.isEmpty ? "（无输出）" : result.output)
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - 执行与取消

    private func nextID() -> Int {
        let id = seq
        seq += 1
        return id
    }

    /// 跑一次委派：注入 `subTaskExecutor` 时走注入执行器（测试/定制），否则跑真实隔离子 `AgentLoop`。
    /// 所有失败与取消都收敛为 `SubAgentResult`，不向主循环抛。
    private func execute(
        request: LocalSubTaskRequest,
        allowed: Set<String>,
        maxRounds: Int,
        cancel: AgentCancel
    ) async -> SubAgentResult {
        if let subTaskExecutor {
            do {
                return try await subTaskExecutor(request, cancel)
            } catch is AgentCancelled {
                return SubAgentResult(status: "stopped", output: "子代理已停止。", rounds: 0, toolCalls: [])
            } catch is CancellationError {
                return SubAgentResult(
                    status: cancel.cancelled ? "stopped" : "failed",
                    output: cancel.cancelled ? "子代理已停止。" : "子 Agent 失败：任务被取消。",
                    rounds: 0,
                    toolCalls: []
                )
            } catch {
                let message = (error as NSError).localizedDescription
                return SubAgentResult(
                    status: "failed",
                    output: "子 Agent 失败：\(message)（\(String(describing: error))）",
                    rounds: 0,
                    toolCalls: []
                )
            }
        }
        return await withTaskCancellationHandler {
            await run(
                task: request.task,
                allowed: allowed,
                maxRounds: maxRounds,
                id: request.id,
                name: request.name,
                cancel: cancel
            )
        } onCancel: {
            _Concurrency.Task { @ContextTreeActor in cancel.cancel() }
        }
    }

    /// 跑一次真实子 Agent 循环。子代理的失败和取消都收敛为 `SubAgentResult`，不向主循环抛。
    private func run(
        task: String,
        allowed: Set<String>,
        maxRounds: Int,
        id: Int,
        name: String,
        cancel: AgentCancel
    ) async -> SubAgentResult {
        let childTools = ToolRegistry()
        for name in allowed {
            if let tool = tools.get(name) {
                _ = try? childTools.register(tool)
            }
        }

        // 模型可能按 token 回调；攒到 80ms 或关键节点再发给 UI，避免每个 token 一次主线程跳转。
        var reasoningBuffer = ""
        var answerBuffer = ""
        var streamedAnswer = ""
        var lastFlush = Date()
        var isDone = false
        func flush(_ force: Bool) {
            guard !isDone else { return }
            let now = Date()
            guard force || now.timeIntervalSince(lastFlush) >= 0.08 else { return }
            if !reasoningBuffer.isEmpty {
                onLive(.text(id: id, delta: reasoningBuffer, isReasoning: true))
                reasoningBuffer = ""
            }
            if !answerBuffer.isEmpty {
                onLive(.text(id: id, delta: answerBuffer, isReasoning: false))
                answerBuffer = ""
            }
            lastFlush = now
        }

        // 实时过程中间件挂外层（缓存命中也会短暂显示工具开始/结束），每个子代理独立一份去重状态挂内层。
        childTools.use { [onLive] call, next in
            guard !isDone else { return try await next() }
            flush(true)
            let detail = Self.detail(for: call.arguments)
            onLive(.toolStarted(id: id, name: call.name, detail: detail))
            let result = try await next()
            guard !isDone else { return result }
            onLive(.toolFinished(id: id, name: call.name, ok: !result.failed))
            return result
        }
        ToolDedupeMiddleware(toolNames: ["web_search", "web_fetch"]).install(on: childTools)

        let childSession: Session
        do {
            childSession = try Session(
                id: "subagent-\(id)-\(UUID().uuidString)"
            )
        } catch {
            return SubAgentResult(
                status: "failed",
                output: "子 Agent 失败：\(error)",
                rounds: 0,
                toolCalls: []
            )
        }
        let child = host.plugin("subagent\(id)-\(UUID().uuidString.prefix(8))") { ctx in
            ctx.onDispose { childSession.close() }
        }
        defer { child.dispose() }

        do {
            var config = AgentLoop.Config()
            config.session = childSession
            config.defaultSystemPrompt = "\(subAgentPrompt)\n你这次的角色/名字是：\(name)。"
            config.maxSteps = maxRounds
            config.onEvent = { [onLive] event, data in
                switch event {
                case "agent.round":
                    flush(true)
                    onLive(.round(id: id, round: Int(data["step"]?.intValue ?? 0) + 1))
                default:
                    break
                }
            }
            config.onStream = { event in
                guard !isDone else { return }
                switch event {
                case .textDelta(let delta):
                    streamedAnswer += delta
                    answerBuffer += delta
                    flush(false)
                case .reasoningDelta(let delta):
                    reasoningBuffer += delta
                    flush(false)
                case .done:
                    flush(true)
                }
            }

            let turn = try await AgentLoop(llm: llm, tools: childTools, config: config)
                .run(task, cancel: cancel)
            flush(true)
            isDone = true
            return SubAgentResult(
                status: "success",
                output: turn.reply,
                rounds: turn.steps.count,
                toolCalls: turn.steps.map { $0.call.name }
            )
        } catch is AgentCancelled {
            flush(true)
            isDone = true
            let partial = streamedAnswer.trimmingCharacters(in: .whitespacesAndNewlines)
            return SubAgentResult(
                status: "stopped",
                output: partial.isEmpty ? "子代理已停止。" : "子代理已停止。已收集的部分简报：\n\(partial)",
                rounds: 0,
                toolCalls: []
            )
        } catch {
            flush(true)
            isDone = true
            let partial = streamedAnswer.trimmingCharacters(in: .whitespacesAndNewlines)
            let base = "子 Agent 失败：\(error)"
            return SubAgentResult(
                status: "failed",
                output: partial.isEmpty ? base : "\(base)。已收集的部分简报：\n\(partial)",
                rounds: 0,
                toolCalls: []
            )
        }
    }

    /// 白名单解析：显式 tools → defaultTools → 主注册表非 high 且非本工具。
    private func allowedTools(_ requested: [JSONValue]?) -> Set<String> {
        if let requested, !requested.isEmpty {
            return Set(requested.compactMap { item in
                guard let name = item.stringValue, name != self.name, tools.get(name) != nil else {
                    return nil
                }
                return name
            })
        }
        if let defaultTools {
            return Set(defaultTools.filter { name in
                name != self.name && tools.get(name) != nil
            })
        }
        return Set(tools.names.filter { name in
            guard name != self.name, let tool = tools.get(name) else { return false }
            return tool.riskLevel != .high
        })
    }

    private static func detail(for arguments: [String: JSONValue]) -> String? {
        arguments["query"]?.stringValue
            ?? arguments["task"]?.stringValue
            ?? arguments["url"]?.stringValue
    }

    private static func displayName(_ raw: String?) -> String {
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? "助手" : trimmed
    }

    private static func displayAvatar(_ raw: String?) -> String {
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? "🤖" : trimmed
    }

    /// 在 `SubAgentResult` 的 JSON 里补上展示用的名字/头像，供主代理落库时还原。
    private static func value(_ result: SubAgentResult, name: String, avatar: String) -> JSONValue {
        guard case .object(var object) = result.jsonValue else { return result.jsonValue }
        object["name"] = .string(name)
        object["avatar"] = .string(avatar)
        return .object(object)
    }
}
