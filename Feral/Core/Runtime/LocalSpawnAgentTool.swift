import Foundation
import SwiftusAgent
import SwiftusCore
import SwiftusFoundation
import SwiftusLLM

/// `spawn_agent` 的本地版本：和 SwiftusAgent 自带工具同样只回最终简报，
/// 但把子代理内部的轮次、思考、搜索、工具过程实时发出来，并允许单独取消。
///
/// 自带工具不暴露子 `AgentLoop` 的事件和取消句柄；复制这一小段比改依赖更直接。
@ContextTreeActor
final class LocalSpawnAgentTool: Tool {
    let name = "spawn_agent"
    let description = "把一个自包含的子任务委托给独立的子 Agent 执行，只回结论。"
    let riskLevel: ToolRisk = .medium

    let params: [ParamSpec] = [
        .string("task", description: "自包含的子任务描述", required: true),
        .string("name", description: "给这个子代理起的简短名字/人设，例如「资料员」「接口专家」"),
        .string("avatar", description: "一个 emoji 作为头像，例如 📚"),
        .array("tools", items: .string("item"), description: "允许子 Agent 使用的工具名（白名单）"),
        .integer("max_rounds", description: "子 Agent 最大步数"),
    ]

    private let host: Context
    private let llm: any LlmProvider
    private let tools: ToolRegistry
    private let defaultTools: [String]?
    private let maxRounds: Int
    private let subAgentPrompt: String
    private let onLive: @Sendable (SubAgentLiveEvent) -> Void

    private var seq = 0
    private var cancels: [Int: AgentCancel] = [:]

    init(
        host: Context,
        llm: any LlmProvider,
        tools: ToolRegistry,
        defaultTools: [String]? = nil,
        maxRounds: Int = 8,
        subAgentPrompt: String = kDefaultSubAgentPrompt,
        onLive: @escaping @Sendable (SubAgentLiveEvent) -> Void
    ) {
        self.host = host
        self.llm = llm
        self.tools = tools
        self.defaultTools = defaultTools
        self.maxRounds = maxRounds
        self.subAgentPrompt = subAgentPrompt
        self.onLive = onLive
    }

    func call(_ context: ToolContext) async throws -> ToolResult {
        let task = try context.requireString("task")
        let rounds = try context.integer("max_rounds") ?? maxRounds
        let displayName = Self.displayName(try context.string("name"))
        let displayAvatar = Self.displayAvatar(try context.string("avatar"))
        let id = seq
        seq += 1
        let cancel = AgentCancel()
        cancels[id] = cancel
        onLive(.started(id: id, task: task, name: displayName, avatar: displayAvatar))
        defer { cancels.removeValue(forKey: id) }

        let result = await run(
            task: task,
            allowed: allowedTools(try context.array("tools")),
            maxRounds: rounds,
            id: id,
            name: displayName,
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

    /// 跑一次委托。子代理的失败和取消都收敛为 `SubAgentResult`，不向主循环抛。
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
                try? childTools.register(tool)
            }
        }

        // 模型可能按 token 回调；攒到 80ms 或关键节点再发给 UI，避免每个 token 一次主线程跳转。
        var reasoningBuffer = ""
        var answerBuffer = ""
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

        let childSession: Session
        do {
            childSession = try Session(
                id: "subagent-\(id)-\(Int(Date().timeIntervalSince1970 * 1_000_000))"
            )
        } catch {
            return SubAgentResult(
                status: "failed",
                output: "子 Agent 失败：\(error)",
                rounds: 0,
                toolCalls: []
            )
        }
        let child = host.plugin("subagent\(id)") { ctx in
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
            return SubAgentResult(
                status: "stopped",
                output: "子代理已停止。",
                rounds: 0,
                toolCalls: []
            )
        } catch {
            flush(true)
            isDone = true
            return SubAgentResult(
                status: "failed",
                output: "子 Agent 失败：\(error)",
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
