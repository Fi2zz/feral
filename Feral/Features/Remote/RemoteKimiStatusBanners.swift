import FeralSharedCore
import KimiKit
import SwiftUI
import UIKit

/// Goal 状态配色（状态条与详情 sheet 共用）。
enum RemoteGoalUI {
    static func color(for status: String) -> Color {
        switch status.lowercased() {
        case "active": return .green
        case "paused": return .gray
        case "blocked": return .orange
        case "complete": return .blue
        default: return .secondary
        }
    }
}

/// Todo 进度胶囊：`1/3 已完成 · 当前任务`。
struct TodoProgressCapsule: View {
    let items: [KimiTodoItem]
    let onTap: () -> Void

    var body: some View {
        if let text = RemoteTodoFormatting.progressText(items) {
            Button(action: onTap) {
                Label(text, systemImage: "checklist")
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.secondary.opacity(0.1), in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(text)
            .accessibilityIdentifier("remote.todoCapsule")
        }
    }
}

/// 只读实时 Todo 清单 sheet。
struct TodoChecklistSheet: View {
    let items: [KimiTodoItem]
    @Environment(\.dismiss) private var dismiss

    init(items: [KimiTodoItem]) {
        self.items = items
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                        HStack(alignment: .top, spacing: 10) {
                            icon(for: item)
                                .frame(width: 22)
                            Text(item.title.isEmpty ? "未命名任务" : item.title)
                                .font(RemoteTodoFormatting.isInProgress(item)
                                    ? .body.weight(.semibold) : .body)
                                .foregroundStyle(RemoteTodoFormatting.isDone(item)
                                    ? Color.secondary : Color.primary)
                                .strikethrough(RemoteTodoFormatting.isDone(item), color: .secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
            .navigationTitle(RemoteTodoFormatting.listTitle(items))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    CloseButton { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    @ViewBuilder
    private func icon(for item: KimiTodoItem) -> some View {
        if RemoteTodoFormatting.isDone(item) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
        } else if RemoteTodoFormatting.isInProgress(item) {
            Image(systemName: "clock.fill")
                .foregroundStyle(.blue)
        } else {
            Image(systemName: "circle")
                .foregroundStyle(.secondary)
        }
    }
}

/// 紧凑 Goal 横条：状态色点 + 中文状态 + 单行 objective + 暂停/继续 + 详情。
struct GoalStatusBar: View {
    let goal: KimiGoal
    let onPause: () -> Void
    let onResume: () -> Void
    let onOpenDetail: () -> Void

    init(
        goal: KimiGoal,
        onPause: @escaping () -> Void,
        onResume: @escaping () -> Void,
        onOpenDetail: @escaping () -> Void
    ) {
        self.goal = goal
        self.onPause = onPause
        self.onResume = onResume
        self.onOpenDetail = onOpenDetail
    }

    private var status: String { goal.status.lowercased() }

    var body: some View {
        HStack(spacing: 8) {
            Button(action: onOpenDetail) {
                HStack(spacing: 8) {
                    Circle()
                        .fill(RemoteGoalUI.color(for: goal.status))
                        .frame(width: 8, height: 8)
                    Text(RemoteGoalFormatting.statusLabel(goal.status))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(RemoteGoalUI.color(for: goal.status))
                    Text(goal.objective)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(
                "目标 \(RemoteGoalFormatting.statusLabel(goal.status))：\(goal.objective)"
            )
            .accessibilityIdentifier("remote.goalBar")

            if status == "active" {
                Button(action: onPause) {
                    Image(systemName: "pause.circle")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("暂停目标")
                .accessibilityIdentifier("remote.goal.pause")
            } else if status == "paused" || status == "blocked" {
                Button(action: onResume) {
                    Image(systemName: "play.circle")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("继续目标")
                .accessibilityIdentifier("remote.goal.resume")
            }

            Button(action: onOpenDetail) {
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .frame(width: 24, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("目标详情")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
        .overlay {
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(.secondary.opacity(0.12), lineWidth: 0.5)
        }
    }
}

/// Goal 详情：完整目标、完成条件、三项统计、编辑目标与取消目标（官方确认文案与错误码文案）。
struct GoalDetailSheet: View {
    let goal: KimiGoal
    let onEdit: (String) async -> KimiGoalActionResult
    let onCancel: () async -> KimiGoalActionResult

    @Environment(\.dismiss) private var dismiss
    @State private var isEditing = false
    @State private var editText = ""
    @State private var isSubmitting = false
    @State private var localError: String?
    @State private var showCancelConfirm = false

    init(
        goal: KimiGoal,
        onEdit: @escaping (String) async -> KimiGoalActionResult,
        onCancel: @escaping () async -> KimiGoalActionResult
    ) {
        self.goal = goal
        self.onEdit = onEdit
        self.onCancel = onCancel
        _editText = State(initialValue: goal.objective)
    }

    private var trimmedText: String {
        editText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canSaveEdit: Bool {
        !trimmedText.isEmpty
            && editText.count <= KimiGoalLogic.maxObjectiveLength
            && trimmedText != goal.objective.trimmingCharacters(in: .whitespacesAndNewlines)
            && !isSubmitting
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    objectiveSection
                    if let criterion = goal.completionCriterion?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !criterion.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("完成条件")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Text(criterion)
                                .font(.callout)
                                .fixedSize(horizontal: false, vertical: true)
                                .textSelection(.enabled)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .background(.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
                    }
                    statsRow
                    if let localError {
                        Text(localError)
                            .font(.callout)
                            .foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                            .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                    }
                    actionButtons
                }
                .padding(16)
            }
            .background(FeralTheme.chatBackground)
            .navigationTitle("目标详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    CloseButton { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .confirmationDialog(
            "取消目标？",
            isPresented: $showCancelConfirm,
            titleVisibility: .visible
        ) {
            Button("确认取消", role: .destructive) {
                _Concurrency.Task { await performCancel() }
            }
            Button("保留目标", role: .cancel) {}
        } message: {
            Text(KimiGoalLogic.cancelConfirmationMessage)
        }
    }

    private var objectiveSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Circle()
                    .fill(RemoteGoalUI.color(for: goal.status))
                    .frame(width: 8, height: 8)
                Text(RemoteGoalFormatting.statusLabel(goal.status))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(RemoteGoalUI.color(for: goal.status))
            }
            if isEditing {
                TextField("目标描述", text: $editText, axis: .vertical)
                    .lineLimit(4...10)
                    .font(.callout)
                    .padding(8)
                    .background(.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                    .accessibilityIdentifier("remote.goal.editField")
                HStack {
                    Spacer()
                    Text("\(editText.count)/\(KimiGoalLogic.maxObjectiveLength)")
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(editText.count > KimiGoalLogic.maxObjectiveLength
                            ? Color.red : Color.secondary)
                }
                HStack(spacing: 10) {
                    Button("取消编辑") {
                        editText = goal.objective
                        isEditing = false
                        localError = nil
                    }
                    .font(.caption.weight(.semibold))
                    Button(isSubmitting ? "保存中…" : "保存") {
                        _Concurrency.Task { await performEdit() }
                    }
                    .font(.caption.weight(.semibold))
                    .disabled(!canSaveEdit)
                    .accessibilityIdentifier("remote.goal.editSave")
                }
            } else {
                Text(goal.objective)
                    .font(.body)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
    }

    private var statsRow: some View {
        HStack(spacing: 8) {
            statCell(title: "已用轮数", value: "\(goal.turnsUsed)")
            statCell(title: "累计 token", value: RemoteGoalFormatting.tokens(goal.tokensUsed))
            statCell(title: "运行时长", value: RemoteGoalFormatting.duration(goal.wallClockMs))
        }
    }

    private func statCell(title: String, value: String) -> some View {
        VStack(spacing: 4) {
            Text(value)
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .background(.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
    }

    private var actionButtons: some View {
        VStack(spacing: 10) {
            if !isEditing {
                Button {
                    editText = goal.objective
                    localError = nil
                    isEditing = true
                } label: {
                    Label("编辑目标", systemImage: "pencil")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(isSubmitting)
                .accessibilityIdentifier("remote.goal.edit")
            }
            Button(role: .destructive) {
                showCancelConfirm = true
            } label: {
                Label("取消目标", systemImage: "xmark.circle")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .tint(.red)
            .disabled(isSubmitting)
            .accessibilityIdentifier("remote.goal.cancel")
        }
    }

    private func performEdit() async {
        guard canSaveEdit else { return }
        isSubmitting = true
        let result = await onEdit(trimmedText)
        isSubmitting = false
        switch result {
        case .success:
            isEditing = false
            localError = nil
        case let .failure(message, _):
            localError = message
        }
    }

    private func performCancel() async {
        guard !isSubmitting else { return }
        isSubmitting = true
        let result = await onCancel()
        isSubmitting = false
        if result.isSuccess {
            dismiss()
        } else {
            localError = result.message
        }
    }
}

/// 新建 Goal：4000 字计数、manual 模式二次确认、40913 已有目标时提供「先取消现有目标」。
struct NewGoalSheet: View {
    let permissionMode: String?
    let onCreate: (String) async -> KimiGoalActionResult
    let onCancelExistingGoal: (() async -> KimiGoalActionResult)?

    @Environment(\.dismiss) private var dismiss
    @State private var objective = ""
    @State private var localError: String?
    @State private var conflictCode: Int?
    @State private var notice: String?
    @State private var isSubmitting = false
    @State private var showManualConfirm = false

    init(
        permissionMode: String?,
        onCreate: @escaping (String) async -> KimiGoalActionResult,
        onCancelExistingGoal: (() async -> KimiGoalActionResult)? = nil
    ) {
        self.permissionMode = permissionMode
        self.onCreate = onCreate
        self.onCancelExistingGoal = onCancelExistingGoal
    }

    private var trimmedObjective: String {
        objective.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isValid: Bool {
        !trimmedObjective.isEmpty && objective.count <= KimiGoalLogic.maxObjectiveLength
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("目标描述（必填）", text: $objective, axis: .vertical)
                        .lineLimit(4...10)
                        .accessibilityIdentifier("remote.goal.objective")
                    HStack {
                        Spacer()
                        Text("\(objective.count)/\(KimiGoalLogic.maxObjectiveLength)")
                            .font(.caption2)
                            .monospacedDigit()
                            .foregroundStyle(objective.count > KimiGoalLogic.maxObjectiveLength
                                ? Color.red : Color.secondary)
                    }
                } header: {
                    Text("目标")
                } footer: {
                    Text("写清可衡量的完成标准（例如：测试全部通过、发布说明已更新），Agent 会按标准持续推进直到完成或取消。")
                }

                if let localError {
                    Section {
                        Text(localError)
                            .font(.callout)
                            .foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                        if conflictCode == 40913, let onCancelExistingGoal {
                            Button("先取消现有目标") {
                                _Concurrency.Task { await cancelExistingGoal(onCancelExistingGoal) }
                            }
                            .accessibilityIdentifier("remote.goal.cancelExisting")
                        }
                    }
                }

                if let notice {
                    Section {
                        Text(notice)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("设定目标")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    CloseButton { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(isSubmitting ? "启动中…" : "启动") {
                        startTapped()
                    }
                    .fontWeight(.semibold)
                    .disabled(!isValid || isSubmitting)
                    .accessibilityIdentifier("remote.goal.create")
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .confirmationDialog(
            "启动 goal？",
            isPresented: $showManualConfirm,
            titleVisibility: .visible
        ) {
            Button("启动") {
                _Concurrency.Task { await submit() }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("Agent 将自主执行，期间可能按权限模式向你请求批准")
        }
    }

    private func startTapped() {
        guard isValid, !isSubmitting else { return }
        localError = nil
        conflictCode = nil
        notice = nil
        if (permissionMode ?? "manual").lowercased() == "manual" {
            showManualConfirm = true
        } else {
            _Concurrency.Task { await submit() }
        }
    }

    private func submit() async {
        guard isValid, !isSubmitting else { return }
        isSubmitting = true
        let result = await onCreate(trimmedObjective)
        isSubmitting = false
        switch result {
        case .success:
            dismiss()
        case let .failure(message, code):
            localError = message
            conflictCode = code
        }
    }

    private func cancelExistingGoal(
        _ action: () async -> KimiGoalActionResult
    ) async {
        guard !isSubmitting else { return }
        isSubmitting = true
        let result = await action()
        isSubmitting = false
        switch result {
        case .success:
            localError = nil
            conflictCode = nil
            notice = "已取消现有目标，可再次点击「启动」。"
        case let .failure(message, _):
            localError = message
        }
    }
}

/// Retry 自动重试横幅。
struct RemoteRetryBanner: View {
    let text: String

    init(text: String) {
        self.text = text
    }

    var body: some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.mini)
            Text(text)
                .font(.caption)
                .foregroundStyle(.orange)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("自动重试中：\(text)")
        .accessibilityIdentifier("remote.retryBanner")
    }
}

/// Notice 横幅：级别配色、可展开 detail、关闭、缺模型时「切换模型」。
struct RemoteNoticeBannerView: View {
    let notice: RemoteNoticeBanner
    let showsModelSwitch: Bool
    let onDismiss: () -> Void
    let onSwitchModel: () -> Void

    @State private var isExpanded = false

    init(
        notice: RemoteNoticeBanner,
        showsModelSwitch: Bool,
        onDismiss: @escaping () -> Void,
        onSwitchModel: @escaping () -> Void
    ) {
        self.notice = notice
        self.showsModelSwitch = showsModelSwitch
        self.onDismiss = onDismiss
        self.onSwitchModel = onSwitchModel
    }

    private var tint: Color {
        switch notice.level.lowercased() {
        case "error": return .red
        case "warning": return .orange
        default: return .blue
        }
    }

    private var icon: String {
        switch notice.level.lowercased() {
        case "error": return "xmark.octagon.fill"
        case "warning": return "exclamationmark.triangle.fill"
        default: return "info.circle.fill"
        }
    }

    private var detailText: String? {
        guard let detail = notice.detail?.trimmingCharacters(in: .whitespacesAndNewlines),
              !detail.isEmpty
        else { return nil }
        return notice.detail
    }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon)
                .font(.caption)
                .foregroundStyle(tint)
            VStack(alignment: .leading, spacing: 4) {
                Text(notice.title.isEmpty ? notice.displayText : notice.title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(tint)
                    .fixedSize(horizontal: false, vertical: true)
                if let detailText {
                    Text(detailText)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(isExpanded ? nil : 2)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                    if detailText.count > 60 || detailText.contains("\n") {
                        Button(isExpanded ? "收起" : "详情") {
                            withAnimation(.snappy(duration: 0.18)) { isExpanded.toggle() }
                        }
                        .font(.caption2.weight(.semibold))
                        .accessibilityIdentifier("remote.notice.expand")
                    }
                }
            }
            Spacer(minLength: 4)
            if showsModelSwitch {
                Button("切换模型") {
                    onSwitchModel()
                }
                .font(.caption.weight(.semibold))
                .lineLimit(1)
                .accessibilityIdentifier("remote.notice.switchModel")
            }
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭通知")
            .accessibilityIdentifier("remote.notice.dismiss")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(tint.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(tint.opacity(0.22), lineWidth: 0.5)
        }
    }
}

/// 会话警告黄条（AGENTS.md 过大 / 策略回落等）。
struct SessionWarningsBar: View {
    let warnings: [String]
    let onDismiss: () -> Void

    init(warnings: [String], onDismiss: @escaping () -> Void) {
        self.warnings = warnings
        self.onDismiss = onDismiss
    }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.caption2)
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(warnings.enumerated()), id: \.offset) { _, warning in
                    Text(warning)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 4)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭会话警告")
            .accessibilityIdentifier("remote.sessionWarnings.dismiss")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color.yellow.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(Color.yellow.opacity(0.25), lineWidth: 0.5)
        }
    }
}
