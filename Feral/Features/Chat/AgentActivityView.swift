import FeralSharedCore
import SwiftUI

/// 子代理运行时的粗略阶段。事件只来自主代理，足够画胶囊和面板。
enum AgentActivityPhase: Equatable, Sendable {
    case thinking
    case running
    case waiting
    case done
    case failed

    var title: String {
        switch self {
        case .thinking: "主代理正在工作"
        case .running: "子代理运行中"
        case .waiting: "等待你的回答"
        case .done: "已完成"
        case .failed: "有子代理失败"
        }
    }
}

struct AgentActivityItem: Identifiable, Equatable, Sendable {
    let id: Int
    let task: String
    let phase: AgentActivityPhase
    let name: String
    let avatar: String
}

struct AgentActivityModel: Equatable, Sendable {
    let mainPhase: AgentActivityPhase
    let subagents: [AgentActivityItem]

    var capsuleTitle: String {
        let running = subagents.filter { $0.phase == .running }.count
        if running > 0 {
            return "Agent 集群 | \(running) 个助手正在运行"
        }
        if !subagents.isEmpty {
            return "Agent 集群 | \(subagents.count) 个助手"
        }
        switch mainPhase {
        case .waiting: return "Agent 集群 | 等待你的回答"
        case .thinking: return "Agent 集群 | 主代理正在工作"
        case .done: return "Agent 集群 | 已完成"
        case .failed: return "Agent 集群 | 有助手失败"
        case .running: return "Agent 集群 | 子代理运行中"
        }
    }
}

enum AgentActivityBuilder {
    static func build(
        events: [AgentProgressEvent],
        pendingQuestion: AgentQuestion?,
        isSending: Bool
    ) -> AgentActivityModel {
        var subagents: [AgentActivityItem] = []
        var phase: AgentActivityPhase = isSending ? .thinking : .done

        for event in events {
            switch event {
            case .round:
                if phase != .waiting {
                    phase = subagents.contains { $0.phase == .running } ? .running : .thinking
                }
            case .toolStarted(let name, let task, let agentName, let avatar):
                guard name == "spawn_agent" else { continue }
                phase = .running
                subagents.append(AgentActivityItem(
                    id: subagents.count,
                    task: task ?? "子代理任务",
                    phase: .running,
                    name: Self.displayName(agentName),
                    avatar: Self.displayAvatar(avatar)
                ))
            case .toolFinished(let name, let ok, _):
                guard name == "spawn_agent" else { continue }
                if let index = subagents.lastIndex(where: { $0.phase == .running }) {
                    let item = subagents[index]
                    subagents[index] = AgentActivityItem(
                        id: item.id,
                        task: item.task,
                        phase: ok ? .done : .failed,
                        name: item.name,
                        avatar: item.avatar
                    )
                }
                phase = subagents.contains { $0.phase == .running } ? .running : .thinking
            case .finished:
                phase = .done
            }
        }

        if pendingQuestion != nil {
            phase = .waiting
        }
        if !isSending {
            phase = .done
        }
        return AgentActivityModel(mainPhase: phase, subagents: subagents)
    }

    private static func displayName(_ raw: String?) -> String {
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? "助手" : trimmed
    }

    private static func displayAvatar(_ raw: String?) -> String {
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? "🤖" : trimmed
    }
}

/// 详情页和招募卡片共用的展示数据。
struct SubAgentSummary: Identifiable, Equatable {
    let id: String
    let name: String
    let avatar: String
    let task: String
    let status: String
    let detail: String
    let rounds: Int
    let tools: [String]
    /// 历史快照里的思考/工具轨迹；实时状态下改读 `SubAgentLiveStore`。
    var trace: [SubAgentLiveStep] = []
    /// 运行中的子代理才有；用它去实时状态表里取思考 / 搜索 / 工具过程。
    var liveID: Int?
}

extension SubAgentSummary {
    static func live(_ item: AgentActivityItem) -> SubAgentSummary {
        SubAgentSummary(
            id: "live-\(item.id)",
            name: item.name,
            avatar: item.avatar,
            task: item.task,
            status: statusText(item.phase),
            detail: item.phase == .done ? "简报已生成，等待主代理汇总。" : "完成后显示子代理简报。",
            rounds: 0,
            tools: [],
            liveID: item.id
        )
    }

    static func live(_ state: SubAgentLiveState) -> SubAgentSummary {
        SubAgentSummary(
            id: "live-\(state.id)",
            name: state.name,
            avatar: state.avatar,
            task: state.task,
            status: state.phase.label,
            detail: state.output.isEmpty
                ? (state.phase == .running ? "子代理正在工作…" : "完成后显示子代理简报。")
                : state.output,
            rounds: state.rounds,
            tools: state.tools,
            trace: state.snapshot(),
            liveID: state.id
        )
    }

    static func persisted(_ run: SubAgentRun, index: Int) -> SubAgentSummary {
        SubAgentSummary(
            id: run.id.uuidString,
            name: Self.displayName(run.name),
            avatar: Self.displayAvatar(run.avatar),
            task: run.task,
            status: Self.statusText(run.status),
            detail: run.output,
            rounds: run.rounds,
            tools: run.tools,
            trace: run.traceSteps
        )
    }

    static func statusText(_ phase: AgentActivityPhase) -> String {
        switch phase {
        case .thinking: "思考中"
        case .running: "执行任务中"
        case .waiting: "等待你的回答"
        case .done: "已完成"
        case .failed: "失败"
        }
    }

    static func statusText(_ status: String) -> String {
        switch status {
        case "success": "已完成"
        case "stopped": "已停止"
        default: "失败"
        }
    }

    static func displayName(_ raw: String?) -> String {
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? "助手" : trimmed
    }

    static func displayAvatar(_ raw: String?) -> String {
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? "🤖" : trimmed
    }
}

/// 输入框上方的玻璃胶囊：`Agent 集群 | 1 个助手正在运行`。
struct AgentActivityCapsule: View {
    let model: AgentActivityModel
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 7) {
                AgentActivityGlyph(phase: model.mainPhase)
                Text(model.capsuleTitle)
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                Image(systemName: "chevron.up")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .frame(height: 34)
        }
        .buttonStyle(.plain)
        .glassSurface(in: Capsule(), interactive: true)
        .accessibilityLabel(model.capsuleTitle)
        .accessibilityHint("打开工作过程")
    }
}

/// 「助手招募」卡片：头像、名字、任务、状态；点一行进详情。
struct AgentRecruitCard: View {
    let summaries: [SubAgentSummary]
    var title: String = "助手招募"
    let onSelect: (SubAgentSummary, [SubAgentSummary]) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "person.3")
                Text(title)
                Text("| 已招募 \(summaries.count) 个助手")
                    .foregroundStyle(.secondary)
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)

            ForEach(summaries) { summary in
                Button {
                    onSelect(summary, summaries)
                } label: {
                    HStack(alignment: .top, spacing: 10) {
                        Text(summary.avatar)
                            .font(.title3)
                            .frame(width: 28)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(summary.name)
                                .font(.subheadline.weight(.medium))
                            Text(summary.task)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        Spacer(minLength: 8)
                        Text(summary.status)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(10)
                    .background(.secondary.opacity(0.06), in: .rect(cornerRadius: 12))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(12)
        .background(.secondary.opacity(0.04), in: .rect(cornerRadius: 16))
        .overlay {
            RoundedRectangle(cornerRadius: 16)
                .strokeBorder(.secondary.opacity(0.12))
        }
    }
}

struct SubAgentSelection: Identifiable {
    let selected: SubAgentSummary
    let group: [SubAgentSummary]

    var id: String { selected.id }
}

/// 点开一个子代理后的详情：任务、状态、轮数、工具、简报；底部可切换。
struct SubAgentDetailSheet: View {
    let selection: SubAgentSelection
    let live: SubAgentLiveStore?
    let onStop: ((Int) -> Void)?

    @Environment(\.dismiss) private var dismiss
    @State private var selectedID: String

    init(
        selection: SubAgentSelection,
        live: SubAgentLiveStore? = nil,
        onStop: ((Int) -> Void)? = nil
    ) {
        self.selection = selection
        self.live = live
        self.onStop = onStop
        _selectedID = State(initialValue: selection.selected.id)
    }

    /// 实时详情用实时状态重建整组，Sheet 打开后新招募的助手也能出现；
    /// 历史详情用打开时的落库快照。
    private var group: [SubAgentSummary] {
        guard selection.selected.liveID != nil, let live else { return selection.group }
        let current = live.states.values
            .sorted { $0.id < $1.id }
            .map(SubAgentSummary.live)
        return current.isEmpty ? selection.group : current
    }

    private var current: SubAgentSummary {
        group.first { $0.id == selectedID } ?? selection.selected
    }

    private var liveState: SubAgentLiveState? {
        guard let id = current.liveID else { return nil }
        return live?.states[id]
    }

    private var statusText: String {
        liveState?.phase.label ?? current.status
    }

    private var rounds: Int {
        max(liveState?.rounds ?? 0, current.rounds)
    }

    private var tools: [String] {
        let liveTools = liveState?.tools ?? []
        return liveTools.isEmpty ? current.tools : liveTools
    }

    private var isRunning: Bool {
        liveState?.phase == .running
    }

    private var detailText: String {
        guard let liveState else { return current.detail }
        if !liveState.output.isEmpty { return liveState.output }
        if let answer = liveState.steps.last(where: { $0.kind == .answer })?.detail,
           !answer.isEmpty {
            return answer
        }
        return liveState.phase == .running ? "子代理正在工作…" : current.detail
    }

    private var traceSteps: [SubAgentLiveStep] {
        if let liveState {
            return liveState.steps.filter { $0.kind != .answer }
        }
        return current.trace.filter { $0.kind != .answer }
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 12) {
                    Text(current.avatar)
                        .font(.largeTitle)
                        .frame(width: 48, height: 48)
                        .background(.secondary.opacity(0.08), in: .circle)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(current.name)
                            .font(.headline)
                        Text(statusText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Text(current.task)
                    .font(.body)

                if !traceSteps.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(traceSteps) { step in
                            SubAgentLiveStepRow(step: step)
                        }
                        if rounds > 0 || !tools.isEmpty {
                            HStack(spacing: 12) {
                                if rounds > 0 {
                                    Label("\(rounds) 轮", systemImage: "arrow.triangle.2.circlepath")
                                }
                                if !tools.isEmpty {
                                    Label("使用 \(tools.count) 个工具", systemImage: "wrench.and.screwdriver")
                                }
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                    }
                    .padding(12)
                    .background(.secondary.opacity(0.06), in: .rect(cornerRadius: 12))
                } else if rounds > 0 || !tools.isEmpty {
                    HStack(spacing: 12) {
                        if rounds > 0 {
                            Label("\(rounds) 轮", systemImage: "arrow.triangle.2.circlepath")
                        }
                        if !tools.isEmpty {
                            Label(tools.joined(separator: "、"), systemImage: "wrench.and.screwdriver")
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }

                Text(detailText)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(.secondary.opacity(0.06), in: .rect(cornerRadius: 12))

                if isRunning {
                    Text("停止会立即结束这个助手；已经发出的请求可能稍后返回。")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }

                Spacer(minLength: 0)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(group) { summary in
                            Button {
                                selectedID = summary.id
                            } label: {
                                VStack(spacing: 4) {
                                    Text(summary.avatar)
                                        .font(.title3)
                                    Text(summary.name)
                                        .font(.caption2)
                                        .lineLimit(1)
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(
                                    summary.id == selectedID
                                        ? Color.accentColor.opacity(0.14)
                                        : Color.secondary.opacity(0.06),
                                    in: .rect(cornerRadius: 12)
                                )
                                .overlay {
                                    RoundedRectangle(cornerRadius: 12)
                                        .strokeBorder(
                                            summary.id == selectedID
                                                ? Color.accentColor.opacity(0.5)
                                                : Color.clear
                                        )
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(16)
            .navigationTitle("子代理")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
                if let liveID = current.liveID, isRunning {
                    ToolbarItem(placement: .bottomBar) {
                        Button("停止这个助手", role: .destructive) {
                            onStop?(liveID)
                            dismiss()
                        }
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

private struct SubAgentLiveStepRow: View {
    let step: SubAgentLiveStep

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon)
                .font(.caption)
                .foregroundStyle(step.isRunning ? Color.accentColor : Color.secondary)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 2) {
                Text(step.title)
                    .font(.caption.weight(.medium))
                if let detail = step.detail, !detail.isEmpty {
                    Text(detail)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(step.kind == .reasoning ? 3 : 2)
                }
            }
            Spacer(minLength: 0)
            if step.isRunning {
                ProgressView()
                    .controlSize(.mini)
            }
        }
    }

    private var icon: String {
        switch step.kind {
        case .reasoning: "sparkles"
        case .tool: "magnifyingglass"
        case .answer: "text.bubble"
        }
    }
}

/// 点开胶囊后的面板：主代理阶段 + 每个子代理的状态。
struct AgentActivityPanel: View {
    let model: AgentActivityModel
    let onStop: () -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("主代理") {
                    HStack(spacing: 10) {
                        AgentActivityGlyph(phase: model.mainPhase)
                        Text(model.mainPhase.title)
                    }
                }

                if !model.subagents.isEmpty {
                    Section("子代理") {
                        ForEach(model.subagents) { item in
                            HStack(alignment: .top, spacing: 10) {
                                Text(item.avatar)
                                    .font(.title3)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.name)
                                        .font(.subheadline.weight(.medium))
                                    Text(item.task)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    Text(SubAgentSummary.statusText(item.phase))
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("工作过程")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
                ToolbarItem(placement: .bottomBar) {
                    Button("停止全部", role: .destructive) {
                        onStop()
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

struct AgentActivityGlyph: View {
    let phase: AgentActivityPhase

    var body: some View {
        switch phase {
        case .thinking, .running:
            ProgressView()
                .controlSize(.mini)
        case .waiting:
            Image(systemName: "questionmark.circle.fill")
                .foregroundStyle(.orange)
        case .done:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .failed:
            Image(systemName: "xmark.circle.fill")
                .foregroundStyle(.red)
        }
    }
}
