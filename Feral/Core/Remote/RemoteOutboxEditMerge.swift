import Foundation

nonisolated enum RemoteOutboxEditMerge {
    static func text(existing: String, restored: String) -> String {
        if restored.isEmpty { return existing }
        if existing.isEmpty { return restored }
        return existing + "\n" + restored
    }

    /// `typeBelow` 语义：放回编辑/撤销原文时追加在已有草稿下方，空一行，绝不覆盖。
    static func textBelow(existing: String, restored: String) -> String {
        if restored.isEmpty { return existing }
        if existing.isEmpty { return restored }
        return existing + "\n\n" + restored
    }
}
