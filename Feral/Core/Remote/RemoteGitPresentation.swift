import Foundation
import KimiKit

/// Git 面板里的一行文件状态。
nonisolated struct RemoteGitEntry: Equatable, Identifiable, Sendable {
    var path: String
    var status: String
    var id: String { path }
}

/// 工作区 Git 与代码搜索的纯展示/错误判定逻辑。
nonisolated enum RemoteGitPresentation {
    enum BadgeKind: Equatable, Sendable {
        case modified
        case added
        case deleted
        case renamed
        case untracked
        case conflicted
        case unknown
    }

    static let grepTimeoutMessage = "搜索超时，请尝试缩小目录或加 glob 过滤"

    static func isConflicted(status: String) -> Bool {
        let value = status.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if value == "!" || value == "conflicted" || value == "unmerged" { return true }
        if value.hasPrefix("both") || value.contains("conflict") { return true }
        return false
    }

    static func badgeKind(_ status: String) -> BadgeKind {
        if isConflicted(status: status) { return .conflicted }
        switch status.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "modified", "modify", "m", "changed":
            return .modified
        case "added", "add", "a", "created", "new":
            return .added
        case "deleted", "delete", "d", "removed":
            return .deleted
        case "renamed", "rename", "r":
            return .renamed
        case "untracked", "??", "?", "u":
            return .untracked
        default:
            return .unknown
        }
    }

    static func badgeText(_ status: String) -> String {
        switch badgeKind(status) {
        case .modified: return "M"
        case .added: return "A"
        case .deleted: return "D"
        case .renamed: return "R"
        case .untracked: return "??"
        case .conflicted: return "!"
        case .unknown: return "?"
        }
    }

    /// 冲突文件置顶，其余按路径升序。
    static func sortEntries(_ entries: [String: String]) -> [RemoteGitEntry] {
        entries.map { RemoteGitEntry(path: $0.key, status: $0.value) }
            .sorted { lhs, rhs in
                let leftConflict = isConflicted(status: lhs.status)
                let rightConflict = isConflicted(status: rhs.status)
                if leftConflict != rightConflict { return leftConflict }
                return lhs.path.localizedStandardCompare(rhs.path) == .orderedAscending
            }
    }

    static func pullRequestStateLabel(_ state: String) -> String {
        let normalized = state.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch normalized {
        case "open": return "开放"
        case "draft": return "草稿"
        case "merged": return "已合并"
        case "closed": return "已关闭"
        default: return state
        }
    }

    static func isNotGitRepo(_ error: any Error) -> Bool {
        let code = (error as? KimiError)?.code ?? (error as? RemoteError)?.code
        return code == 40_908
    }

    static func grepErrorMessage(_ error: any Error) -> String? {
        let text = rawErrorText(error).uppercased()
        if text.contains("FS_GREP_TIMEOUT") { return grepTimeoutMessage }
        return nil
    }

    static func errorMessage(_ error: any Error) -> String {
        if let kimi = error as? KimiError, !kimi.message.isEmpty { return kimi.message }
        if let remote = error as? RemoteError, !remote.message.isEmpty { return remote.message }
        let description = error.localizedDescription
        return description.isEmpty ? "操作失败" : description
    }

    private static func rawErrorText(_ error: any Error) -> String {
        if let kimi = error as? KimiError {
            return [
                kimi.message,
                kimi.kind.rawValue,
                kimi.detailsJSON ?? "",
                kimi.dataJSON ?? "",
                String(describing: error),
            ].joined(separator: " ")
        }
        if let remote = error as? RemoteError {
            return [
                remote.message,
                remote.detailsJSON ?? "",
                remote.errorDataJSON ?? "",
            ].joined(separator: " ")
        }
        return "\(error.localizedDescription) \(String(describing: error))"
    }
}
