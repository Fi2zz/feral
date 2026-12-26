import Foundation
import KimiKit

/// Plan 审阅卡动作（对齐官方 `exitPlanModeReview.ts`；所有 body 绝无 `scope`）。
nonisolated enum RemotePlanReviewAction: Equatable, Sendable {
    case approve
    case approveOption(String)
    case revise(String?)
    case rejectAndExit
    case dismiss
}

/// `goal_start` 审批卡动作（所有 body 绝无 `scope`）。
nonisolated enum RemoteGoalStartAction: Equatable, Sendable {
    case approve
    case approveYolo
    case approveAuto
    case reject(String?)
}

nonisolated struct PlanCardModel: Equatable, Sendable {
    var title: String
    var planMarkdown: String
    var options: [RemotePlanOption]

    init(
        title: String = RemoteRequestPresentation.planTitle,
        planMarkdown: String,
        options: [RemotePlanOption] = []
    ) {
        self.title = title
        self.planMarkdown = planMarkdown
        self.options = options
    }
}

nonisolated struct GoalStartCardModel: Equatable, Sendable {
    var title: String
    var objective: String
    var criterion: String?
    var criterionText: String?

    init(
        title: String = RemoteRequestPresentation.goalStartTitle,
        objective: String,
        criterion: String?
    ) {
        self.title = title
        self.objective = objective
        self.criterion = criterion
        self.criterionText = criterion.map { "完成条件：\($0)" }
    }
}

/// 审批/提问卡片的纯展示与动作构造（可单测，不依赖 SwiftUI）。
nonisolated enum RemoteRequestPresentation {
    static let planTitle = "按这份 plan 开始实现?"
    static let goalStartTitle = "启动目标?"

    // MARK: - 判断

    static func isPlanReview(_ request: RemotePermissionRequest) -> Bool {
        if request.displayKind == "plan_review" { return true }
        if request.action.contains("ExitPlanMode") { return true }
        if request.planMarkdown != nil { return true }
        return false
    }

    static func isGoalStart(_ request: RemotePermissionRequest) -> Bool {
        request.isGoalStart || request.displayKind == "goal_start"
    }

    static func isSubagentRequest(_ request: RemotePermissionRequest) -> Bool {
        if let agent = nonBlank(request.sourceAgentID), agent != "main" { return true }
        return KimiSubagentKey.parse(request.sessionID) != nil
    }

    // MARK: - 展示模型

    static func planCardModel(for request: RemotePermissionRequest) -> PlanCardModel {
        PlanCardModel(
            planMarkdown: request.planMarkdown ?? "",
            options: request.planOptions ?? []
        )
    }

    static func goalStartCardModel(for request: RemotePermissionRequest) -> GoalStartCardModel {
        let objective = nonBlank(request.goalObjective) ?? nonBlank(request.action) ?? ""
        return GoalStartCardModel(
            objective: objective,
            criterion: nonBlank(request.goalCriterion)
        )
    }

    // MARK: - 动作 body

    static func planBody(for action: RemotePlanReviewAction) -> [String: Any] {
        switch action {
        case .approve:
            return ["kind": "approval", "decision": "approved"]
        case let .approveOption(label):
            return [
                "kind": "approval",
                "decision": "approved",
                "selected_label": label,
            ]
        case let .revise(feedback):
            var body: [String: Any] = [
                "kind": "approval",
                "decision": "rejected",
                "selected_label": "Revise",
            ]
            if let feedback = nonBlank(feedback) {
                body["feedback"] = feedback
            }
            return body
        case .rejectAndExit:
            return [
                "kind": "approval",
                "decision": "rejected",
                "selected_label": "Reject and Exit",
            ]
        case .dismiss:
            return ["kind": "approval", "decision": "cancelled"]
        }
    }

    static func goalStartBody(for action: RemoteGoalStartAction) -> [String: Any] {
        switch action {
        case .approve:
            return ["kind": "approval", "decision": "approved"]
        case .approveYolo:
            return [
                "kind": "approval",
                "decision": "approved",
                "selected_label": "yolo",
            ]
        case .approveAuto:
            return [
                "kind": "approval",
                "decision": "approved",
                "selected_label": "auto",
            ]
        case let .reject(feedback):
            var body: [String: Any] = ["kind": "approval", "decision": "rejected"]
            if let feedback = nonBlank(feedback) {
                body["feedback"] = feedback
            }
            return body
        }
    }

    /// 普通审批（非 Plan/goal_start）的 body 语义；Kimi 桥 `KimiApprovalAction` 与此保持一致。
    static func normalApprovalBody(
        decision: RemotePermissionDecision,
        message: String?,
        cancelled: Bool = false,
        supportsSessionScope: Bool = true
    ) -> [String: Any] {
        if cancelled {
            return ["kind": "approval", "decision": "cancelled"]
        }
        var body: [String: Any] = ["kind": "approval"]
        switch decision {
        case .once:
            body["decision"] = "approved"
        case .always:
            body["decision"] = "approved"
            if supportsSessionScope { body["scope"] = "session" }
        case .reject:
            body["decision"] = "rejected"
        }
        if let message = nonBlank(message) {
            body["feedback"] = message
        }
        return body
    }

    // MARK: - 普通审批展示辅助

    static func riskLabel(_ risk: String?) -> String? {
        guard let raw = nonBlank(risk) else { return nil }
        switch raw.lowercased() {
        case "high": return "高"
        case "medium": return "中"
        case "low": return "低"
        default: return raw
        }
    }

    /// `other_label` 仅用于显示，非空时替代默认「其他」。
    static func otherLabel(for field: RemoteFormField) -> String {
        nonBlank(field.otherLabel) ?? "其他"
    }

    /// 外层标题与字段题干重复（如 Kimi 首题题干作 form.title）时不重复展示；折叠胶囊仍用 form.title。
    static func showsFormTitle(_ form: RemoteFormRequest) -> Bool {
        guard let title = nonBlank(form.title) else { return false }
        return !form.fields.contains { nonBlank($0.title) == title }
    }

    /// Kimi 提问可单题跳过、部分作答即可提交，不标「必填」；OpenCode 表单保持原语义。
    static func showsRequiredBadge(form: RemoteFormRequest, field: RemoteFormField) -> Bool {
        !form.isQuestion && field.required == true
    }

    /// 最小化提问 sheet 后：新提问到达或全部清空时重置最小化状态，重新弹出 sheet。
    static func formSheetDismissalResets(oldIDs: [String], newIDs: [String]) -> Bool {
        newIDs.isEmpty || !Set(newIDs).isSubset(of: Set(oldIDs))
    }

    /// 提取完整命令文本（Kimi `command` display 的 `command`）；非命令类返回 nil。
    static func commandText(for request: RemotePermissionRequest) -> String? {
        if let raw = request.originalToolInput,
           let data = raw.data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let command = object["command"] as? String,
           let value = nonBlank(command) {
            return value
        }
        guard request.displayKind == "command" else { return nil }
        let candidates = request.resources.filter { item in
            let trimmed = item.trimmingCharacters(in: .whitespacesAndNewlines)
            return !trimmed.isEmpty && trimmed != request.action
        }
        if candidates.count > 1 { return candidates.last }
        return candidates.first
    }

    /// 卡片上需要展示的路径/资源列表：Kimi 富展示去掉工具名/action/已展示的 command，OpenCode 保持原样。
    static func detailResources(for request: RemotePermissionRequest) -> [String] {
        let items = request.resources.filter {
            !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        let isKimiRich = request.displayKind != nil
            || request.commandCWD != nil
            || request.writeContent != nil
            || request.planMarkdown != nil
            || request.isGoalStart
        guard isKimiRich else { return items }
        let command = commandText(for: request)
        let action = request.action
        var result: [String] = []
        for (index, item) in items.enumerated() {
            if index == 0 { continue }
            if item == action || item == command { continue }
            if action.contains(item) { continue }
            if command?.contains(item) == true { continue }
            if !result.contains(item) { result.append(item) }
        }
        return result
    }

    // MARK: - 提问表单

    static func formSubmissionAnswers(
        form: RemoteFormRequest,
        answers: [String: RemoteFormValue],
        skippedKeys: Set<String>
    ) -> [String: RemoteFormValue] {
        guard form.isQuestion else { return answers }
        var result: [String: RemoteFormValue] = [:]
        for field in form.fields {
            if skippedKeys.contains(field.key) { continue }
            guard let value = answers[field.key] else { continue }
            switch value {
            case let .selection(ids, other):
                let cleanIDs = ids.filter {
                    !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                }
                let cleanOther = other?.trimmingCharacters(in: .whitespacesAndNewlines)
                let hasOther = !(cleanOther ?? "").isEmpty
                if cleanIDs.isEmpty && !hasOther { continue }
                result[field.key] = .selection(cleanIDs, hasOther ? cleanOther : nil)
            case let .string(text):
                guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    continue
                }
                result[field.key] = .string(text)
            case let .strings(ids):
                let clean = ids.filter {
                    !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                }
                guard !clean.isEmpty else { continue }
                result[field.key] = .strings(clean)
            case .number, .boolean:
                result[field.key] = value
            }
        }
        return result
    }

    static func formSubmissionAllowed(
        form: RemoteFormRequest,
        answers: [String: RemoteFormValue],
        skippedKeys: Set<String>
    ) -> Bool {
        if form.isQuestion {
            return canSubmitQuestion(form: form, answers: answers, skippedKeys: skippedKeys)
        }
        return legacyFormSubmissionAllowed(form: form, answers: answers)
    }

    static func formSheetSubmissionAllowed(
        forms: [RemoteFormRequest],
        answersByForm: [String: [String: RemoteFormValue]],
        skippedKeysByForm: [String: Set<String>]
    ) -> Bool {
        guard !forms.isEmpty else { return false }
        return forms.allSatisfy { form in
            formSubmissionAllowed(
                form: form,
                answers: answersByForm[form.id] ?? form.defaultAnswers,
                skippedKeys: skippedKeysByForm[form.id] ?? []
            )
        }
    }

    /// OpenCode 表单保持原有必填校验语义。
    private static func legacyFormSubmissionAllowed(
        form: RemoteFormRequest,
        answers: [String: RemoteFormValue]
    ) -> Bool {
        form.fields.allSatisfy { field in
            guard field.required == true else { return true }
            switch field.type {
            case .string, .multiselect:
                guard let value = answers[field.key] else { return false }
                switch value {
                case let .string(text):
                    return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                case let .strings(values):
                    return !values.isEmpty
                case let .selection(ids, other):
                    return !ids.isEmpty
                        || !(other ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                default:
                    return true
                }
            case .number, .integer, .boolean, .external:
                return answers[field.key] != nil
            }
        }
    }

    /// Kimi 提问：至少有一题已作答或明确跳过即可提交；未答题目由桥编码为 `skipped`。
    static func canSubmitQuestion(
        form: RemoteFormRequest,
        answers: [String: RemoteFormValue],
        skippedKeys: Set<String>
    ) -> Bool {
        guard form.isQuestion else { return false }
        guard !form.fields.isEmpty else { return true }
        for field in form.fields {
            if skippedKeys.contains(field.key) { return true }
            if let value = answers[field.key], isMeaningfulFormValue(value) { return true }
        }
        return false
    }

    static func isMeaningfulFormValue(_ value: RemoteFormValue) -> Bool {
        switch value {
        case let .string(text):
            return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case let .strings(ids):
            return ids.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        case let .selection(ids, other):
            if ids.contains(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
                return true
            }
            return !(other ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .number, .boolean:
            return true
        }
    }

    private static func nonBlank(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
