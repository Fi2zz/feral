import Foundation
import Observation

/// 子代理自己的实时过程。和主代理的 `AgentProgressEvent` 分开：
/// 前者只关心「有几个子代理」，后者要还原每个子代理内部在想什么、搜了什么。
enum SubAgentLiveEvent: Sendable, Equatable {
    case started(id: Int, task: String, name: String = "助手", avatar: String = "🤖")
    case round(id: Int, round: Int)
    case toolStarted(id: Int, name: String, detail: String?)
    case toolFinished(id: Int, name: String, ok: Bool)
    case text(id: Int, delta: String, isReasoning: Bool)
    case finished(id: Int, status: String, output: String, rounds: Int, tools: [String])

    var id: Int {
        switch self {
        case .started(let id, _, _, _),
             .round(let id, _),
             .toolStarted(let id, _, _),
             .toolFinished(let id, _, _),
             .text(let id, _, _),
             .finished(let id, _, _, _, _):
            id
        }
    }
}

enum SubAgentLivePhase: Equatable, Sendable {
    case running
    case success
    case stopped
    case failed

    var label: String {
        switch self {
        case .running: "执行任务中"
        case .success: "已完成"
        case .stopped: "已停止"
        case .failed: "失败"
        }
    }
}

/// 详情页里的一行：思考 / 工具 / 回答。按事件到达顺序排列。
struct SubAgentLiveStep: Identifiable, Equatable, Sendable, Codable {
    enum Kind: Equatable, Sendable, Codable {
        case reasoning
        case tool
        case answer
    }

    let id: Int
    let kind: Kind
    var title: String
    var detail: String?
    var isRunning: Bool
    var toolName: String?
}

/// 一个子代理的实时状态。只活在内存里，最终仍用 `SubAgentRun` 落库。
struct SubAgentLiveState: Equatable, Sendable {
    let id: Int
    private(set) var task: String
    private(set) var name: String
    private(set) var avatar: String
    private(set) var phase: SubAgentLivePhase = .running
    private(set) var rounds = 0
    private(set) var tools: [String] = []
    private(set) var steps: [SubAgentLiveStep] = []
    private(set) var output = ""

    private var nextStepID = 0

    init(
        id: Int,
        task: String = "",
        name: String = "助手",
        avatar: String = "🤖"
    ) {
        self.id = id
        self.task = task
        self.name = name
        self.avatar = avatar
    }

    mutating func apply(_ event: SubAgentLiveEvent) {
        // 取消只停止等待，底层模型/工具任务可能还会吐迟到事件；结束后一律忽略，
        // 否则会在详情页留下一个永远转圈的幽灵步骤。
        guard event.id == id, phase == .running else { return }
        switch event {
        case .started(_, let task, let name, let avatar):
            self.task = task
            self.name = name
            self.avatar = avatar
        case .round(_, let round):
            rounds = max(rounds, round)
        case .toolStarted(_, let name, let detail):
            finishRunning(.reasoning)
            finishRunning(.answer)
            let title = Self.toolTitle(name: name, running: true, ok: true)
            appendStep(kind: .tool, title: title, detail: detail, isRunning: true, toolName: name)
        case .toolFinished(_, let name, let ok):
            if let index = steps.lastIndex(where: {
                $0.kind == .tool && $0.isRunning && $0.title.contains(Self.toolLabel(name))
            }) {
                steps[index].title = Self.toolTitle(name: name, running: false, ok: ok)
                steps[index].isRunning = false
            }
            tools.append(name)
        case .text(_, let delta, let isReasoning):
            if isReasoning {
                finishRunning(.answer)
                appendText(delta, kind: .reasoning, title: "思考中")
            } else {
                finishRunning(.reasoning)
                appendText(delta, kind: .answer, title: "回答")
            }
        case .finished(_, let status, let output, let rounds, let tools):
            phase = Self.phase(for: status)
            self.output = output
            self.rounds = max(self.rounds, rounds)
            if !tools.isEmpty {
                self.tools = tools
            }
            for index in steps.indices {
                if steps[index].isRunning {
                    steps[index].isRunning = false
                    if steps[index].kind == .reasoning {
                        steps[index].title = status == "stopped" ? "思考已停止" : "思考已完成"
                    } else if steps[index].kind == .tool {
                        let name = steps[index].toolName ?? ""
                        if status == "stopped" {
                            steps[index].title = "已停止"
                        } else {
                            steps[index].title = name.isEmpty
                                ? "使用工具"
                                : Self.toolTitle(
                                    name: name,
                                    running: false,
                                    ok: status == "success"
                                )
                        }
                    }
                }
            }
        }
    }

    private mutating func appendText(
        _ delta: String,
        kind: SubAgentLiveStep.Kind,
        title: String
    ) {
        if let index = steps.lastIndex(where: { $0.kind == kind && $0.isRunning }) {
            steps[index].detail = (steps[index].detail ?? "") + delta
            return
        }
        appendStep(kind: kind, title: title, detail: delta, isRunning: true)
    }

    private mutating func finishRunning(_ kind: SubAgentLiveStep.Kind) {
        guard let index = steps.lastIndex(where: { $0.kind == kind && $0.isRunning }) else {
            return
        }
        steps[index].isRunning = false
        if kind == .reasoning {
            steps[index].title = "思考已完成"
        }
    }

    private mutating func appendStep(
        kind: SubAgentLiveStep.Kind,
        title: String,
        detail: String?,
        isRunning: Bool,
        toolName: String? = nil
    ) {
        steps.append(SubAgentLiveStep(
            id: nextStepID,
            kind: kind,
            title: title,
            detail: detail,
            isRunning: isRunning,
            toolName: toolName
        ))
        nextStepID += 1
    }

    private static func toolLabel(_ name: String) -> String {
        name == "web_search" ? "搜索网页" : "使用 \(name)"
    }

    private static func phase(for status: String) -> SubAgentLivePhase {
        switch status {
        case "success": .success
        case "stopped": .stopped
        default: .failed
        }
    }

    /// 落库用的紧凑轨迹：去掉回答行（简报已经单独存），截断过长文本。
    func snapshot() -> [SubAgentLiveStep] {
        steps
            .filter { $0.kind != .answer }
            .map { step in
                var step = step
                step.isRunning = false
                if let detail = step.detail, detail.count > 400 {
                    step.detail = String(detail.prefix(400)) + "…"
                }
                return step
            }
    }

    private static func toolTitle(name: String, running: Bool, ok: Bool) -> String {
        let label = toolLabel(name)
        if running { return "正在\(label)" }
        return ok ? "已\(label)" : "\(label)失败"
    }
}

/// `@Observable` 的实时状态表；详情 Sheet 直接读它，事件到了就刷新。
///
/// 每轮对话有一个 generation：取消后的旧任务可能继续吐事件，靠它把迟到事件丢掉，
/// 避免污染下一轮同名（id 从 0 重新开始）的子代理。
@MainActor
@Observable
final class SubAgentLiveStore {
    private(set) var states: [Int: SubAgentLiveState] = [:]
    private var generation = UUID()

    /// 开始新一轮：清空上一轮状态并换 generation，返回给本轮事件打标。
    @discardableResult
    func beginTurn() -> UUID {
        states = [:]
        generation = UUID()
        return generation
    }

    func reset() {
        beginTurn()
    }

    func ingest(_ event: SubAgentLiveEvent, generation: UUID) {
        guard generation == self.generation else { return }
        var state = states[event.id] ?? SubAgentLiveState(id: event.id)
        state.apply(event)
        states[event.id] = state
    }

    /// 按子代理稳定 id 取落库快照（states 以 agent id 为键，与数组下标无关）。
    func snapshotForAgent(id: Int) -> [SubAgentLiveStep]? {
        states[id]?.snapshot()
    }
}
