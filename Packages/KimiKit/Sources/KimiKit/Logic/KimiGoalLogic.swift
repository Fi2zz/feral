import Foundation

public enum KimiGoalLogic {
    /// 取消 Goal 二次确认官方文案。
    public static let cancelConfirmationMessage =
        "是否需要取消当前目标？取消后将无法恢复，同时会停止当前正在执行的目标轮次。"

    public static let maxObjectiveLength = 4000

    /// 创建 Goal 第一步 profile body：`agent_config` 带 `goal_objective` 并解除 Plan/Tower 互斥。
    /// 注意：创建 Goal 后还需再发一次 prompt 启动第一轮执行（见 Spec §9.4）。
    /// 校验失败抛 `KimiError`（`code == 40917` 空目标 / `40918` 超长，`kind == .goalConflict`）。
    public static func createProfileBody(objective: String) throws -> [String: Any] {
        let trimmed = try validatedObjective(objective)
        return [
            "agent_config": [
                "goal_objective": trimmed,
                "plan_mode": false,
                "tower_mode": false,
            ],
        ]
    }

    /// 编辑 Goal 的 profile body（`goal_control: "edit"`）。
    public static func editProfileBody(objective: String) throws -> [String: Any] {
        let trimmed = try validatedObjective(objective)
        return [
            "agent_config": [
                "goal_objective": trimmed,
                "goal_control": "edit",
                "plan_mode": false,
                "tower_mode": false,
            ],
        ]
    }

    /// `pause` / `resume` / `cancel` 控制 body；`resume` 额外带 `tower_mode: false`。
    public static func controlProfileBody(_ control: String) -> [String: Any] {
        let normalized = control.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var agentConfig: [String: Any] = ["goal_control": normalized]
        if normalized == "resume" {
            agentConfig["tower_mode"] = false
        }
        return ["agent_config": agentConfig]
    }

    /// 官方 Goal 错误码中文文案（40913–40918 + 40920 不支持 Goal）。`40919`（FS_ALREADY_EXISTS）等返回 `nil`。
    public static func errorMessage(for code: Int) -> String? {
        switch code {
        case 40913: return "当前会话已有一个进行中的目标，请先取消它再创建新目标。"
        case 40914: return "没有找到可操作的目标，可能它已经结束或被取消。"
        case 40915: return "当前目标状态不支持这个操作。"
        case 40916: return "这个目标无法恢复（可能已取消或已完成）。"
        case 40917: return "目标描述不能为空。"
        case 40918: return "目标描述太长了，请精简后重试。"
        case 40920: return "当前会话的 Agent 不支持目标（Goal）模式。"
        default: return nil
        }
    }

    /// `goal_start` 审批通过 body（`selectedLabel` 传 `"yolo"` / `"auto"` 切换批准后的权限模式，nil 表示按当前权限模式批准）。
    /// 绝不带 `scope`。
    public static func goalStartApprovalBody(
        selectedLabel: String? = nil,
        feedback: String? = nil
    ) -> [String: Any] {
        var body: [String: Any] = ["kind": "approval", "decision": "approved"]
        if let label = trimmedNonEmpty(selectedLabel) {
            body["selected_label"] = label
        }
        if let fb = trimmedNonEmpty(feedback) {
            body["feedback"] = fb
        }
        return body
    }

    /// `goalStartApprovalBody(selectedLabel:)` 的别名（兼容以 `goalStartAction` 命名的调用方）。
    public static func goalStartAction(selectedLabel: String? = nil) -> [String: Any] {
        goalStartApprovalBody(selectedLabel: selectedLabel)
    }

    /// `goal_start` 审批拒绝 body（不带 `selected_label`，绝不带 `scope`）。
    public static func goalStartRejectBody(feedback: String? = nil) -> [String: Any] {
        var body: [String: Any] = ["kind": "approval", "decision": "rejected"]
        if let fb = trimmedNonEmpty(feedback) {
            body["feedback"] = fb
        }
        return body
    }

    /// 解析 `CreateGoal` / `GetGoal` 工具文本输出中的 `{"goal": {...}}`。
    /// 官方工具 `serialize.ts` 输出 **camelCase**（`completionCriterion` / `turnsUsed` / `tokensUsed` / `wallClockMs`），
    /// 同时兼容 WS 风格的 snake_case；`goal` 为 `null`、非 JSON、缺 `objective` 或 `objective` 为空时返回 `nil`。
    public static func parseGoalFromToolOutput(_ text: String) -> KimiGoal? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return nil }

        let goalObject: [String: Any]?
        if let nested = root["goal"] {
            if nested is NSNull { return nil }
            goalObject = nested as? [String: Any]
        } else if root["objective"] != nil {
            goalObject = root
        } else {
            goalObject = nil
        }
        guard let obj = goalObject, let objective = obj["objective"] as? String,
              !objective.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }

        let criterion = (obj["completion_criterion"] as? String) ?? (obj["completionCriterion"] as? String)
        return KimiGoal(
            objective: objective,
            status: (obj["status"] as? String) ?? "",
            completionCriterion: criterion,
            turnsUsed: extractInt(obj["turns_used"]) ?? extractInt(obj["turnsUsed"]) ?? 0,
            tokensUsed: extractInt(obj["tokens_used"]) ?? extractInt(obj["tokensUsed"]) ?? 0,
            wallClockMs: extractInt(obj["wall_clock_ms"]) ?? extractInt(obj["wallClockMs"]) ?? 0
        )
    }

    private static func validatedObjective(_ objective: String) throws -> String {
        let trimmed = objective.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw KimiError(
                code: 40917,
                message: errorMessage(for: 40917) ?? "目标描述不能为空。",
                httpStatus: 400,
                kind: .goalConflict
            )
        }
        guard trimmed.count <= maxObjectiveLength else {
            throw KimiError(
                code: 40918,
                message: errorMessage(for: 40918) ?? "目标描述太长了，请精简后重试。",
                httpStatus: 400,
                kind: .goalConflict
            )
        }
        return trimmed
    }

    private static func trimmedNonEmpty(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func extractInt(_ value: Any?) -> Int? {
        if let int = value as? Int { return int }
        if let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() {
            return number.intValue
        }
        if let text = value as? String { return Int(text) }
        return nil
    }
}
