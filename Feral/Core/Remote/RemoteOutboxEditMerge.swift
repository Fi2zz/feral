import Foundation

nonisolated enum RemoteOutboxEditMerge {
    static func text(existing: String, restored: String) -> String {
        if restored.isEmpty { return existing }
        if existing.isEmpty { return restored }
        return existing + "\n" + restored
    }
}
