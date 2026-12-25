import FeralSharedUI
import MarkdownUI
import SwiftUI

/// Plan 完整审阅卡（ExitPlanMode / plan_review）：绝不渲染「始终允许」。
struct PlanReviewCard: View {
    let request: RemotePermissionRequest
    var isSubagent = false
    let onAction: (RemotePlanReviewAction) async -> Void
    var onCollapse: () -> Void = {}

    @State private var isSubmitting = false
    @State private var showingRevise = false
    @State private var reviseText = ""
    @State private var showingRejectConfirm = false
    @State private var showingFullPlan = false

    private var model: PlanCardModel {
        RemoteRequestPresentation.planCardModel(for: request)
    }

    private var showsSubagentBadge: Bool {
        isSubagent || RemoteRequestPresentation.isSubagentRequest(request)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            planContent
            if !model.options.isEmpty { optionsSection }
            if showingRevise { reviseEditor }
            controls
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(.thinMaterial, in: .rect(cornerRadius: 16))
        .confirmationDialog(
            "退出计划模式？",
            isPresented: $showingRejectConfirm,
            titleVisibility: .visible
        ) {
            Button("拒绝并退出", role: .destructive) { submit(.rejectAndExit) }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将退出计划模式并结束本轮执行")
        }
        .sheet(isPresented: $showingFullPlan) {
            fullPlanSheet
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Label(model.title, systemImage: "list.bullet.clipboard")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.blue)
            if showsSubagentBadge {
                Label("子代理请求", systemImage: "person.2")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.purple)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.purple.opacity(0.15), in: .capsule)
            }
            Spacer(minLength: 4)
            Button("稍后") { submit(.dismiss) }
                .font(.caption)
                .buttonStyle(.plain)
                .foregroundStyle(.tint)
                .disabled(isSubmitting)
                .accessibilityLabel("稍后决定")
            Button("收起", action: onCollapse)
                .font(.caption)
                .buttonStyle(.plain)
                .accessibilityLabel("收起计划卡")
        }
    }

    @ViewBuilder
    private var planContent: some View {
        let markdown = model.planMarkdown
        if markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            Text("（没有计划正文）")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else if markdown.count > 600 {
            VStack(alignment: .leading, spacing: 6) {
                ScrollView {
                    planMarkdownView(markdown)
                }
                .frame(maxHeight: 300)
                Button {
                    showingFullPlan = true
                } label: {
                    Label("全屏查看完整计划", systemImage: "arrow.up.left.and.arrow.down.right")
                        .font(.caption2)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.tint)
            }
        } else {
            planMarkdownView(markdown)
        }
    }

    private func planMarkdownView(_ text: String) -> some View {
        Markdown(MarkdownContent(MarkdownImagePreprocessor.process(text)))
            .markdownTheme(FeralMarkdownTheme.theme)
            .markdownImageProvider(TapToLoadImageProvider())
            .markdownInlineImageProvider(PlaceholderInlineImageProvider())
            .markdownSoftBreakMode(.lineBreak)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var fullPlanSheet: some View {
        NavigationStack {
            ScrollView {
                planMarkdownView(model.planMarkdown)
                    .padding()
            }
            .navigationTitle("计划全文")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { showingFullPlan = false }
                }
            }
        }
    }

    private var optionsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("选择方案开始实现")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            ForEach(model.options) { option in
                Button {
                    submit(.approveOption(option.label))
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(option.label)
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(.primary)
                        if let detail = option.detail?.trimmingCharacters(
                            in: .whitespacesAndNewlines
                        ), !detail.isEmpty {
                            Text(detail)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(
                        Color.accentColor.opacity(0.12),
                        in: .rect(cornerRadius: 10)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: 10)
                            .strokeBorder(Color.accentColor.opacity(0.35), lineWidth: 1)
                    }
                }
                .buttonStyle(.plain)
                .disabled(isSubmitting)
            }
        }
    }

    private var reviseEditor: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextEditor(text: $reviseText)
                .font(.callout)
                .frame(minHeight: 72, maxHeight: 120)
                .padding(4)
                .background(Color.secondary.opacity(0.08), in: .rect(cornerRadius: 8))
                .overlay(alignment: .topLeading) {
                    if reviseText.isEmpty {
                        Text("告诉 Kimi 怎么改这份计划…")
                            .font(.callout)
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 12)
                            .allowsHitTesting(false)
                    }
                }
            HStack(spacing: 8) {
                Button("提交修改意见") {
                    submit(.revise(reviseText))
                }
                .buttonStyle(.borderedProminent)
                .disabled(isSubmitting)
                Button("取消输入") {
                    showingRevise = false
                    reviseText = ""
                }
                .buttonStyle(.bordered)
            }
            .font(.caption)
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 8) {
            if model.options.isEmpty {
                Button {
                    submit(.approve)
                } label: {
                    Text("批准 plan")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(isSubmitting)
            }
            HStack(spacing: 8) {
                Button(showingRevise ? "收起修改" : "修改") {
                    showingRevise.toggle()
                }
                .buttonStyle(.bordered)
                .disabled(isSubmitting)
                Button("拒绝并退出", role: .destructive) {
                    showingRejectConfirm = true
                }
                .buttonStyle(.bordered)
                .disabled(isSubmitting)
            }
            .font(.caption)
            if isSubmitting {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("正在提交…")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func submit(_ action: RemotePlanReviewAction) {
        guard !isSubmitting else { return }
        isSubmitting = true
        _Concurrency.Task {
            await onAction(action)
            isSubmitting = false
        }
    }
}

/// `goal_start` 审批卡：批准按当前/切换权限模式，或拒绝；绝不渲染「始终允许」。
struct GoalStartApprovalCard: View {
    let request: RemotePermissionRequest
    var isSubagent = false
    let onAction: (RemoteGoalStartAction) async -> Void
    var onCollapse: () -> Void = {}

    @State private var isSubmitting = false
    @State private var showingAutoConfirm = false
    @State private var showingReject = false
    @State private var rejectNote = ""

    private var model: GoalStartCardModel {
        RemoteRequestPresentation.goalStartCardModel(for: request)
    }

    private var showsSubagentBadge: Bool {
        isSubagent || RemoteRequestPresentation.isSubagentRequest(request)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header

            VStack(alignment: .leading, spacing: 4) {
                Text(model.objective.isEmpty ? request.action : model.objective)
                    .font(.callout.weight(.medium))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if let criterionText = model.criterionText {
                    Text(criterionText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Button {
                    submit(.approve)
                } label: {
                    VStack(spacing: 2) {
                        Text("批准启动")
                            .font(.callout.weight(.semibold))
                        Text("按当前权限模式")
                            .font(.caption2)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
                }
                .buttonStyle(.borderedProminent)
                .disabled(isSubmitting)

                Button {
                    submit(.approveYolo)
                } label: {
                    VStack(spacing: 2) {
                        Text("以 必要时询问 开始")
                        Text("权限会切为「必要时询问」，高危操作仍会问你")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 3)
                }
                .buttonStyle(.bordered)
                .disabled(isSubmitting)

                Button {
                    showingAutoConfirm = true
                } label: {
                    VStack(spacing: 2) {
                        Text("以 完全自动 开始")
                        Text("所有操作自动完成，敏感文件与危险命令不再询问")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 3)
                }
                .buttonStyle(.bordered)
                .disabled(isSubmitting)

                Button("拒绝", role: .destructive) {
                    showingReject.toggle()
                }
                .buttonStyle(.bordered)
                .disabled(isSubmitting)
            }
            .font(.caption)

            if showingReject { rejectEditor }

            if isSubmitting {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("正在提交…")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(.thinMaterial, in: .rect(cornerRadius: 16))
        .confirmationDialog(
            "以完全自动开始？",
            isPresented: $showingAutoConfirm,
            titleVisibility: .visible
        ) {
            Button("以完全自动开始", role: .destructive) { submit(.approveAuto) }
            Button("取消", role: .cancel) {}
        } message: {
            Text("所有操作和判断将自动完成；敏感文件、危险命令和提问都不再询问，只有计划模式下的计划仍会等你审阅。")
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Label(model.title, systemImage: "target")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.orange)
            if showsSubagentBadge {
                Label("子代理请求", systemImage: "person.2")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.purple)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.purple.opacity(0.15), in: .capsule)
            }
            Spacer()
            Button("收起", action: onCollapse)
                .font(.caption)
                .buttonStyle(.plain)
                .accessibilityLabel("收起目标启动卡")
        }
    }

    private var rejectEditor: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField("拒绝原因（可选）", text: $rejectNote)
                .textFieldStyle(.roundedBorder)
            HStack(spacing: 8) {
                Button("确认拒绝", role: .destructive) {
                    let note = rejectNote.trimmingCharacters(in: .whitespacesAndNewlines)
                    submit(.reject(note.isEmpty ? nil : note))
                }
                .buttonStyle(.borderedProminent)
                .disabled(isSubmitting)
                Button("取消") {
                    showingReject = false
                    rejectNote = ""
                }
                .buttonStyle(.bordered)
            }
        }
        .font(.caption)
    }

    private func submit(_ action: RemoteGoalStartAction) {
        guard !isSubmitting else { return }
        isSubmitting = true
        _Concurrency.Task {
            await onAction(action)
            isSubmitting = false
        }
    }
}
