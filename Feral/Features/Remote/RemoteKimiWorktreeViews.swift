import FeralSharedCore
import KimiKit
import SwiftUI

// MARK: - Delete confirmation

struct WorktreeDeletionTarget: Identifiable {
    let id = UUID()
    let session: RemoteSession
    let inspection: KimiWorktreeInspection
    let path: String
}

struct WorktreeDeleteConfirmSheet: View {
    let target: WorktreeDeletionTarget
    let onDelete: (Bool) -> Void
    let onKeep: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var deleteBranch = false

    private var inspection: KimiWorktreeInspection { target.inspection }
    private var inUseByOther: Bool {
        KimiWorktreePresentation.isInUseByOtherSessions(inspection, sessionID: target.session.id)
    }

    var body: some View {
        NavigationStack {
            List {
                Section("工作树") {
                    Text(target.path)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                    if let branch = inspection.branch, !branch.isEmpty {
                        Text("分支：\(branch)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Section("风险提示") {
                    ForEach(KimiWorktreePresentation.riskLines(inspection), id: \.self) { line in
                        let hasRisk = (line.contains("未提交") && inspection.uncommittedFiles > 0)
                            || (line.contains("未推送") && inspection.unpushedCommits > 0)
                        Text(line)
                            .foregroundStyle(hasRisk ? .red : .secondary)
                    }
                    if inUseByOther {
                        Text("有其它会话正在使用该工作树；删除时会保留工作树目录")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
                Section {
                    Toggle("同时删除本地分支", isOn: $deleteBranch)
                        .disabled(inUseByOther)
                } footer: {
                    Text(inUseByOther
                        ? "其它会话仍在使用该工作树时不可删除本地分支。"
                        : "默认保留本地分支；删除后无法恢复。")
                }
                Section {
                    Button(role: .destructive) {
                        let branch = deleteBranch && !inUseByOther
                        dismiss()
                        onDelete(branch)
                    } label: {
                        Label("删除会话并清理工作树", systemImage: "trash")
                    }
                    Button {
                        dismiss()
                        onKeep()
                    } label: {
                        Label("保留工作树目录", systemImage: "folder")
                    }
                }
            }
            .navigationTitle("删除工作树会话")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    CloseButton { dismiss() }
                }
            }
        }
    }
}

// MARK: - In-session worktree status card

struct WorktreeStatusCard: View {
    let store: RemoteMonitorStore
    let session: RemoteSession
    let worktree: KimiWorktreeState
    var onRetractDraft: (String) -> Void = { _ in }

    @State private var expanded = false
    @State private var busy = false

    private var setup: KimiWorktreeSetup? { worktree.setup }
    private var status: String { worktree.missing == true ? "missing" : (setup?.status ?? "") }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .foregroundStyle(tint)
                Text(KimiWorktreePresentation.statusTitle(worktree))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(tint)
                Spacer(minLength: 6)
                if status == "running", let step = KimiWorktreePresentation.runningStepTitle(worktree) {
                    Text(step)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            if let path = worktree.path, !path.isEmpty {
                Text(path)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            if let held = worktree.heldPrompt {
                heldPromptSection(held)
            }
            switch status {
            case "running":
                runningSection
            case "failed":
                failedSection
            case "stopped":
                stoppedSection
            case "missing":
                missingSection
            default:
                EmptyView()
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.08), in: .rect(cornerRadius: 12))
    }

    private var icon: String {
        switch status {
        case "running": return "hammer"
        case "failed", "missing": return "exclamationmark.triangle.fill"
        case "stopped": return "stop.circle"
        default: return "arrow.triangle.branch"
        }
    }

    private var tint: Color {
        switch status {
        case "running": return .orange
        case "failed", "missing": return .red
        case "stopped": return .secondary
        default: return .accentColor
        }
    }

    @ViewBuilder
    private var runningSection: some View {
        if let steps = setup?.steps, !steps.isEmpty {
            Button {
                withAnimation(.snappy(duration: 0.18)) { expanded.toggle() }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                    Text("查看步骤")
                        .font(.caption2)
                }
                .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            if expanded {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(steps.enumerated()), id: \.offset) { _, step in
                        HStack(spacing: 6) {
                            Text(KimiWorktreePresentation.stepTitle(step.kind))
                            Spacer()
                            Text(KimiWorktreePresentation.stepStateTitle(step.state))
                                .foregroundStyle(step.state == "failed" ? .red : .secondary)
                        }
                        .font(.caption2)
                    }
                }
                .padding(.leading, 4)
            }
        }
        Text("创建工作树期间可点停止按钮终止；挂起指令会等待就绪后自动执行。")
            .font(.caption2)
            .foregroundStyle(.secondary)
    }

    @ViewBuilder
    private var failedSection: some View {
        if let failure = setup?.failure,
           let text = KimiWorktreePresentation.failureText(failure) {
            Text(text)
                .font(.caption)
                .foregroundStyle(.red)
        }
        actionButtons([
            ("基于本地重试", { await worktreeAction("retry", useRemote: false, include: nil) }),
            ("基于远端重试", { await worktreeAction("retry", useRemote: true, include: false) }),
            ("在原目录继续", { await worktreeAction("use_local", useRemote: nil, include: nil) }),
        ])
    }

    @ViewBuilder
    private var stoppedSection: some View {
        let failure = setup?.failure
        if let text = KimiWorktreePresentation.failureText(failure) {
            Text(text)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        actionButtons([
            ("基于本地重试", { await worktreeAction("retry", useRemote: false, include: nil) }),
            ("基于远端重试", { await worktreeAction("retry", useRemote: true, include: false) }),
            ("在原目录继续", { await worktreeAction("use_local", useRemote: nil, include: nil) }),
        ])
    }

    @ViewBuilder
    private var missingSection: some View {
        Text("工作树目录已丢失，可尝试重建或回到原目录继续。")
            .font(.caption)
            .foregroundStyle(.secondary)
        actionButtons([
            ("重建", { await worktreeAction("recreate", useRemote: nil, include: nil) }),
            ("在原目录继续", { await worktreeAction("use_local", useRemote: nil, include: nil) }),
        ])
    }

    @ViewBuilder
    private func heldPromptSection(_ held: KimiWorktreeHeldPrompt) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if let failureText = KimiWorktreePresentation.heldPromptFailureText(held) {
                Text(failureText)
                    .font(.caption)
                    .foregroundStyle(.red)
                Button {
                    guard !busy else { return }
                    busy = true
                    _Concurrency.Task {
                        let text = await store.retractWorktreeHeldPrompt(sessionID: session.id)
                        await MainActor.run {
                            busy = false
                            if let text { onRetractDraft(text) }
                        }
                    }
                } label: {
                    Label("撤回并放回输入框", systemImage: "arrow.uturn.backward")
                        .font(.caption.weight(.semibold))
                }
                .disabled(busy)
            } else if let notice = KimiWorktreePresentation.heldPromptNotice(worktree) {
                Text(notice)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
    }

    @ViewBuilder
    private func actionButtons(
        _ items: [(String, () async -> Void)]
    ) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    Button(item.0) {
                        guard !busy else { return }
                        busy = true
                        _Concurrency.Task {
                            await item.1()
                            await MainActor.run { busy = false }
                        }
                    }
                    .font(.caption2.weight(.semibold))
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(busy)
                }
            }
        }
    }

    private func worktreeAction(
        _ action: String, useRemote: Bool?, include: Bool?
    ) async {
        _ = await store.worktreeAction(
            sessionID: session.id, action: action,
            useRemote: useRemote, includeLocalChanges: include
        )
    }
}

// MARK: - New session worktree options

enum KimiWorktreeMode: String, CaseIterable, Identifiable, Sendable {
    case local
    case worktree

    var id: String { rawValue }
    var title: String {
        switch self {
        case .local: return "本地目录"
        case .worktree: return "独立 Worktree（隔离实验）"
        }
    }
}

struct KimiWorktreeOptionsSection: View {
    let canUseWorktree: Bool
    let branches: KimiGitBranches?
    let loading: Bool
    let errorText: String?
    @Binding var mode: KimiWorktreeMode
    @Binding var branch: String
    @Binding var useRemote: Bool
    @Binding var includeLocalChanges: Bool

    private var selectedBranch: KimiGitBranch? {
        branches?.branches.first { $0.name == branch }
    }

    private var canRemote: Bool {
        guard let branches else { return false }
        return KimiWorktreePresentation.canUseRemote(branches, branch: branch)
    }

    private var canInclude: Bool {
        guard let branches else { return false }
        return KimiWorktreePresentation.canIncludeLocalChanges(branches, branch: branch)
    }

    var body: some View {
        if canUseWorktree {
            Section("运行方式") {
                Picker("运行方式", selection: $mode) {
                    ForEach(KimiWorktreeMode.allCases) { item in
                        Text(item.title).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .onChange(of: mode) { _, newMode in
                    if newMode == .worktree, let branches,
                       branch.isEmpty || !branches.branches.contains(where: { $0.name == branch }) {
                        branch = KimiWorktreePresentation.defaultBranch(branches) ?? ""
                    }
                }
                if mode == .worktree {
                    if loading && branches == nil {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("正在检查 Git 仓库与分支…").foregroundStyle(.secondary)
                        }
                    } else if let errorText {
                        Text(errorText).font(.caption).foregroundStyle(.red)
                    } else if let branches {
                        if !branches.isRepo || branches.unavailableReason != nil {
                            Text(KimiWorktreePresentation.unavailableMessage(
                                branches.unavailableReason ?? "not_git_repo"
                            ))
                                .font(.caption)
                                .foregroundStyle(.red)
                        } else {
                            Picker("分支", selection: $branch) {
                                ForEach(branches.branches, id: \.name) { item in
                                    Text(item.name).tag(item.name)
                                }
                            }
                            .onChange(of: branch) { _, _ in
                                if !canRemote { useRemote = false }
                                if !canInclude { includeLocalChanges = false }
                            }
                            Toggle("基于远端最新代码", isOn: $useRemote)
                                .disabled(!canRemote)
                            if !canRemote {
                                Text("所选分支没有跟踪远端，将使用本地分支代码。")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            } else if let ref = selectedBranch?.remoteRef {
                                Text("将从 \(ref) 拉取最新代码（无远端时回退本地）。")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Toggle("带入本地未提交改动", isOn: $includeLocalChanges)
                                .disabled(!canInclude)
                            Text(canInclude
                                ? "带入本地未提交改动（不含暂存），原目录不受影响。"
                                : "仅当所选分支为当前分支且存在未提交改动时可开启。")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    /// 是否可提交创建：本地模式总是可以；worktree 模式要求可用且选好本地分支。
    static func canConfirm(
        mode: KimiWorktreeMode,
        branches: KimiGitBranches?,
        branch: String
    ) -> Bool {
        guard mode == .worktree else { return true }
        guard let branches, branches.isWorktreeAvailable else { return false }
        return branches.branches.contains { $0.name == branch }
    }
}

/// 已有项目的新建会话选项页（可选本地目录或独立 Worktree）。
struct KimiNewSessionOptionsView: View {
    let store: RemoteMonitorStore
    let workspaceID: String?
    let directory: String
    let title: String?
    let onCreated: (RemoteSession) -> Void

    @State private var mode: KimiWorktreeMode = .local
    @State private var branches: KimiGitBranches?
    @State private var loadingBranches = false
    @State private var branchError: String?
    @State private var branch = ""
    @State private var useRemote = false
    @State private var includeLocalChanges = false
    @State private var creating = false
    @State private var errorText: String?

    var body: some View {
        List {
            Section("项目") {
                Text(directory)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            KimiWorktreeOptionsSection(
                canUseWorktree: store.kimiGates.canUseWorktree,
                branches: branches,
                loading: loadingBranches,
                errorText: branchError,
                mode: $mode,
                branch: $branch,
                useRemote: $useRemote,
                includeLocalChanges: $includeLocalChanges
            )
            if let errorText {
                Section {
                    Text(errorText).font(.caption).foregroundStyle(.red)
                }
            }
        }
        .navigationTitle("新建会话")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            Button {
                create()
            } label: {
                Group {
                    if creating { ProgressView() } else { Text("创建并开始对话") }
                }
                .font(.headline)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .disabled(
                creating
                    || store.phase != .connected
                    || !KimiWorktreeOptionsSection.canConfirm(
                        mode: mode, branches: branches, branch: branch
                    )
            )
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.bar)
        }
        .task(id: workspaceID) {
            await loadBranchesIfNeeded()
        }
        .onChange(of: mode) { _, newMode in
            if newMode == .worktree {
                _Concurrency.Task { await loadBranchesIfNeeded() }
            }
        }
    }

    private func loadBranchesIfNeeded() async {
        guard mode == .worktree || store.kimiGates.canUseWorktree else { return }
        guard workspaceID != nil else { return }
        guard branches == nil, !loadingBranches else { return }
        loadingBranches = true
        branchError = nil
        defer { loadingBranches = false }
        guard let workspaceID else {
            branchError = "该目录需先作为项目注册，才能创建工作树"
            return
        }
        do {
            let loaded = try await store.loadWorktreeBranches(workspaceID: workspaceID)
            branches = loaded
            if !loaded.branches.contains(where: { $0.name == branch }) {
                branch = KimiWorktreePresentation.defaultBranch(loaded) ?? ""
            }
            if !KimiWorktreePresentation.canUseRemote(loaded, branch: branch) {
                useRemote = false
            }
            if !KimiWorktreePresentation.canIncludeLocalChanges(loaded, branch: branch) {
                includeLocalChanges = false
            }
        } catch {
            branchError = (error as? RemoteError)?.message ?? error.localizedDescription
        }
    }

    private func create() {
        guard !creating, store.phase == .connected else { return }
        let request: KimiWorktreeRequest?
        if mode == .worktree {
            guard let branches,
                  let built = KimiWorktreePresentation.worktreeRequest(
                      branches: branches, branch: branch,
                      useRemote: useRemote, includeLocalChanges: includeLocalChanges
                  )
            else { return }
            request = built
        } else {
            request = nil
        }
        creating = true
        errorText = nil
        _Concurrency.Task {
            let created = await store.createSessionInWorkspace(
                workspaceID: workspaceID, directory: directory,
                title: title, worktree: request
            )
            await MainActor.run {
                creating = false
                if let created {
                    onCreated(created)
                } else {
                    errorText = store.sessionActionError ?? "创建失败，请检查目录。"
                }
            }
        }
    }
}
