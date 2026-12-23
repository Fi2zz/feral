import Foundation

/// `ExitPlanMode`（`plan_review`）审阅动作（对齐官方 `exitPlanModeReview.ts`）。
/// 所有 body 均为 `kind: "approval"`，且**绝不包含 `scope`**（Plan `reviewable: 'never'`）。
public enum KimiPlanAction: Sendable, Equatable {
    case approve
    case approveOption(String)
    case revise(String)
    case rejectAndExit
    case dismiss

    public func bodyObject() -> [String: Any] {
        switch self {
        case .approve:
            return ["kind": "approval", "decision": "approved"]
        case .approveOption(let label):
            return ["kind": "approval", "decision": "approved", "selected_label": label]
        case .revise(let feedback):
            var body: [String: Any] = [
                "kind": "approval",
                "decision": "rejected",
                "selected_label": "Revise",
            ]
            let trimmed = feedback.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                body["feedback"] = trimmed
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

    /// 与 `bodyObject()` 等价的计算属性写法（非存储属性，不影响 `Equatable`/`Sendable` 合成）。
    public var body: [String: Any] {
        bodyObject()
    }

    public var bodyData: Data? {
        try? JSONSerialization.data(withJSONObject: bodyObject(), options: [])
    }
}

public enum KimiPlanReview {
    public static func isPlanReview(toolName: String?, display: KimiToolDisplay?) -> Bool {
        toolName == "ExitPlanMode" || display?.kind == "plan_review"
    }

    public static func options(from display: KimiToolDisplay?) -> [KimiPlanOption] {
        display?.options ?? []
    }

    public static func isPlanReview(for item: KimiItem) -> Bool {
        isPlanReview(toolName: item.name, display: item.display)
    }
}
