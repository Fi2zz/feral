import Foundation
import KimiKit

// MARK: - Item 1: Region support

nonisolated enum KimiRegionSupport {
    static let globalLoginRequiredMessage = "这是国际区（Global）电脑，请先登录 Global 区账号"

    static func region(forQRText text: String) -> KimiRegion? {
        guard let host = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines))?.host else {
            return nil
        }
        return KimiRegion.region(forRelayHost: host)
    }

    static func region(forServerURL raw: String) -> KimiRegion? {
        guard let host = URLComponents(string: raw.trimmingCharacters(in: .whitespacesAndNewlines))?.host else {
            return nil
        }
        return KimiRegion.region(forRelayHost: host)
    }

    static func displayName(_ region: KimiRegion) -> String {
        switch region {
        case .mainland: return "中国大陆"
        case .global: return "Global（国际区）"
        }
    }
}

// MARK: - Item 2: Device admin safety

nonisolated struct KimiDeviceAliasError: Error, Equatable, Sendable, LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

nonisolated struct KimiDeviceCurrentContext: Equatable, Sendable {
    var deviceID: String?
    var hasCurrentKimiConnection: Bool

    init(deviceID: String? = nil, hasCurrentKimiConnection: Bool = false) {
        self.deviceID = deviceID
        self.hasCurrentKimiConnection = hasCurrentKimiConnection
    }
}

nonisolated enum KimiDeviceAdminPolicy {
    static let aliasError = "名称长度需在 1–50 个字符之间"
    static let currentDeviceProtectedMessage = "当前连接中的电脑不可直接移除，以免断开连接"

    static func validatedAlias(_ raw: String) -> Result<String, KimiDeviceAliasError> {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...50).contains(trimmed.count) else {
            return .failure(KimiDeviceAliasError(message: aliasError))
        }
        return .success(trimmed)
    }

    /// fail-closed：已知存在当前 Kimi 连接但保护值缺失时拒绝操作，绝不放行。
    static func canRemove(
        deviceID: String?,
        currentDeviceID: String?,
        hasCurrentKimiConnection: Bool = false
    ) -> Bool {
        let target = deviceID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !target.isEmpty else { return false }
        let current = currentDeviceID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if current.isEmpty {
            return !hasCurrentKimiConnection
        }
        return target != current
    }

    static func resolvedCurrentDeviceID(
        currentComputerID: String?, servers: [RemoteServer]
    ) -> String? {
        resolvedCurrentDeviceID(
            currentComputerID: currentComputerID, primary: servers, fallback: []
        )
    }

    static func resolvedCurrentDeviceID(
        currentComputerID: String?, primary: [RemoteServer], fallback: [RemoteServer]
    ) -> String? {
        guard let currentComputerID else { return nil }
        let server = primary.first(where: { $0.id == currentComputerID })
            ?? fallback.first(where: { $0.id == currentComputerID })
        guard let server, server.provider == .kimiCode else { return nil }
        return server.deviceID
    }
}

// MARK: - Item 2: Deep link handoff

@MainActor
final class KimiPendingDeepLinkStore {
    static let shared = KimiPendingDeepLinkStore()

    private let defaults: UserDefaults
    private static let prefix = "feral.kimi.pendingSession."

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func set(serverID: String, sessionID: String) {
        let clean = sessionID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        defaults.set(clean, forKey: Self.prefix + serverID)
    }

    func peek(serverID: String) -> String? {
        defaults.string(forKey: Self.prefix + serverID)
    }

    /// 一次性消费：取出后立即清空，防止后续重连/切电脑重复跳转。
    func take(serverID: String) -> String? {
        let key = Self.prefix + serverID
        defer { defaults.removeObject(forKey: key) }
        return defaults.string(forKey: key)
    }

    func clear(serverID: String) {
        defaults.removeObject(forKey: Self.prefix + serverID)
    }
}

// MARK: - Item 5: Local unread storage

nonisolated final class KimiLocalUnreadStore: @unchecked Sendable {
    private let defaults: UserDefaults
    private let serverID: String
    private let lock = NSLock()

    init(defaults: UserDefaults = .standard, serverID: String) {
        self.defaults = defaults
        self.serverID = serverID
    }

    private var viewedKey: String { "feral.kimi.viewed.\(serverID)" }
    private var manualKey: String { "feral.kimi.manualUnread.\(serverID)" }

    func viewedAtMillisMap() -> [String: Int64] {
        lock.lock()
        defer { lock.unlock() }
        return loadViewedLocked()
    }

    func manualUnreadIDs() -> Set<String> {
        lock.lock()
        defer { lock.unlock() }
        return loadManualLocked()
    }

    func viewedMilliseconds(for sessionID: String) -> Int64 {
        lock.lock()
        defer { lock.unlock() }
        if loadManualLocked().contains(sessionID) { return 0 }
        return loadViewedLocked()[sessionID] ?? 0
    }

    func markViewed(sessionID: String, atMillis millis: Int64) {
        lock.lock()
        defer { lock.unlock() }
        var map = loadViewedLocked()
        map[sessionID] = max(millis, map[sessionID] ?? 0)
        saveViewedLocked(map)
        var manual = loadManualLocked()
        if manual.remove(sessionID) != nil {
            saveManualLocked(manual)
        }
    }

    func markUnread(sessionID: String) {
        lock.lock()
        defer { lock.unlock() }
        var manual = loadManualLocked()
        manual.insert(sessionID)
        saveManualLocked(manual)
        var map = loadViewedLocked()
        if map.removeValue(forKey: sessionID) != nil {
            saveViewedLocked(map)
        }
    }

    func clear() {
        lock.lock()
        defer { lock.unlock() }
        defaults.removeObject(forKey: viewedKey)
        defaults.removeObject(forKey: manualKey)
    }

    private func loadViewedLocked() -> [String: Int64] {
        guard let raw = defaults.dictionary(forKey: viewedKey) else { return [:] }
        var result: [String: Int64] = [:]
        for (key, value) in raw {
            if let number = value as? NSNumber {
                result[key] = number.int64Value
            } else if let int = value as? Int64 {
                result[key] = int
            } else if let string = value as? String, let int = Int64(string) {
                result[key] = int
            }
        }
        return result
    }

    private func saveViewedLocked(_ map: [String: Int64]) {
        defaults.set(map.mapValues { NSNumber(value: $0) }, forKey: viewedKey)
    }

    private func loadManualLocked() -> Set<String> {
        Set(defaults.stringArray(forKey: manualKey) ?? [])
    }

    private func saveManualLocked(_ ids: Set<String>) {
        if ids.isEmpty {
            defaults.removeObject(forKey: manualKey)
        } else {
            defaults.set(Array(ids).sorted(), forKey: manualKey)
        }
    }
}

// MARK: - Item 5: UI preferences

nonisolated enum KimiUIPreferencesSupport {
    static let pinnedKey = "sidebar.pinned_sessions"

    static func pinnedSessionIDs(from values: [String: JSONValue]) -> Set<String>? {
        guard let raw = values[pinnedKey] else { return nil }
        guard let array = raw.arrayValue else { return [] }
        return Set(array.compactMap(\.stringValue).filter { !$0.isEmpty })
    }

    static func mergedPinned(local: Set<String>, remote: Set<String>) -> Set<String> {
        local.union(remote)
    }

    static func patchOps(local: Set<String>, remote: Set<String>) -> [[String: Any]] {
        local.subtracting(remote).sorted().map { sessionID in
            [
                "op": "add",
                "key": pinnedKey,
                "value": sessionID,
            ]
        }
    }

    static func toggleOp(sessionID: String, pinned: Bool) -> [String: Any] {
        [
            "op": pinned ? "add" : "remove",
            "key": pinnedKey,
            "value": sessionID,
        ]
    }

    static func shouldApply(
        revision: Int, current: Int, clientID: String?, ownClientID: String
    ) -> Bool {
        if let clientID, !clientID.isEmpty, clientID == ownClientID { return false }
        return revision > current
    }
}

// MARK: - Item 5: Import & batch presentation

nonisolated enum KimiImportTarget {
    static func target(product: String?) -> String {
        let clean = product?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        return clean == "kimi-code-desktop" ? "desktop" : "cli"
    }

    static func importSummary(count: Int) -> String {
        "已导入 \(count) 个会话"
    }

    static func batchMessage(archived: Bool, succeeded: Int, failed: Int) -> String {
        if failed > 0 { return "成功 \(succeeded) 个，失败 \(failed) 个" }
        return archived ? "已归档 \(succeeded) 个" : "已恢复 \(succeeded) 个"
    }
}

// MARK: - Item 4: MCP status / errors

nonisolated enum KimiMCPToggleOutcome: Equatable, Sendable {
    case updated
    case readOnly
    case needsTrust(workspaceID: String?)
    case failed(String)
}

nonisolated enum KimiMCPSupport {
    static let readOnlyMessage = "该 MCP 属于插件或托管配置，请在对应插件管理中开关"
    static let needsTrustMessage = "该项目尚未信任，需要先信任此项目才能开启项目 MCP"
    static let successNotice = "已更新配置，重载会话或新开会话后生效"

    static func statusLabel(_ status: String) -> String {
        switch status.lowercased() {
        case "configured", "connected":
            return "已启用（配置）"
        case "disabled":
            return "已停用"
        case "unknown":
            return "状态未知"
        default:
            return "已停用"
        }
    }

    static func target(scope: String, projectID: String?) -> [String: Any] {
        if scope == "project", let projectID, !projectID.isEmpty {
            return ["scope": "project", "project_id": projectID]
        }
        return ["scope": "global"]
    }

    static func target(for entry: KimiMCPEntry) -> [String: Any] {
        target(scope: entry.scope, projectID: entry.projectId)
    }

    static func errorMessage(for error: any Error, entry: KimiMCPEntry?) -> String? {
        let code = errorCode(error)
        switch code {
        case 40945:
            return readOnlyMessage
        case 40946:
            return needsTrustMessage
        default:
            break
        }
        if let kimi = error as? KimiError { return kimi.message }
        if let remote = error as? RemoteError { return remote.message }
        return error.localizedDescription
    }

    static func errorCode(_ error: any Error) -> Int? {
        if let kimi = error as? KimiError { return kimi.code }
        if let remote = error as? RemoteError { return remote.code }
        return nil
    }

    static func needsTrust(_ error: any Error) -> Bool {
        errorCode(error) == 40946
    }

    static func outcome(for error: any Error, entry: KimiMCPEntry?) -> KimiMCPToggleOutcome {
        switch errorCode(error) {
        case 40945:
            return .readOnly
        case 40946:
            return .needsTrust(workspaceID: entry?.projectId)
        default:
            return .failed(errorMessage(for: error, entry: entry) ?? "操作失败")
        }
    }
}

// MARK: - Item 4: AGENTS.md

nonisolated struct KimiAgentsMDDocument: Equatable, Sendable {
    var path = ""
    var content = ""
    var revision = ""

    static let empty = KimiAgentsMDDocument()
}

nonisolated enum KimiAgentsMDSupport {
    static let conflictMessage = "文件在电脑上已被其它进程修改"
    static let footer = "此文件为这台电脑上所有 Kimi Code 会话共享的全局指令，保存后对新对话生效"
    static let noServerMessage = "还没有已保存的 Kimi 电脑，请先添加电脑"
    static let reloadTitle = "重新加载"
    static let overwriteTitle = "强制覆盖"

    static func isConflict(_ error: any Error) -> Bool {
        if let kimi = error as? KimiError {
            return kimi.httpStatus == 412 || kimi.code == 41201
        }
        if let remote = error as? RemoteError {
            return remote.statusCode == 412 || remote.code == 41201 || remote.code == 412
        }
        return false
    }

    static func errorMessage(_ error: any Error) -> String {
        if isConflict(error) { return conflictMessage }
        return (error as? KimiError)?.message
            ?? (error as? RemoteError)?.message
            ?? error.localizedDescription
    }

    static func canSave(content: String, revision: String, saving: Bool) -> Bool {
        !saving && !revision.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

nonisolated enum RemoteKimiDiagnosticsPresentation {
    static func modelAccountReport(
        _ result: Result<KimiAuthServerStatus, any Error>
    ) -> KimiLayerReport {
        let base = KimiLayerBuilder.modelAccountLayer(authStatusResult: result)
        if case let .success(status) = result,
           status.managedProviderStatus?.lowercased() == "expired" {
            return KimiLayerReport(
                id: base.id,
                title: base.title,
                kind: .failed,
                detail: "电脑端模型账号凭证已过期，请在电脑上重新登录 Kimi Code",
                needsRepair: false
            )
        }
        return base
    }
}

// MARK: - Item 3: Quota reset cards

nonisolated struct KimiQuotaCardHost: Equatable, Sendable {
    let server: RemoteServer
    let displayName: String
}

nonisolated enum KimiQuotaResetCardAvailability {
    static let versionHint = "需电脑 Kimi Code ≥ 2.11"

    static func hint(displayName: String) -> String {
        "通过 \(displayName) 查询，\(versionHint)"
    }

    static func resolve(
        servers: [RemoteServer],
        onlineDeviceIDs: @escaping @Sendable (RemoteServer) async -> Set<String>?,
        gatesProvider: @escaping @Sendable (RemoteServer) async -> KimiGates?
    ) async -> KimiQuotaCardHost? {
        for server in servers where server.provider == .kimiCode {
            guard let deviceID = server.deviceID, !deviceID.isEmpty else { continue }
            guard let online = await onlineDeviceIDs(server), online.contains(deviceID) else {
                continue
            }
            guard let gates = await gatesProvider(server), gates.canUseQuotaResetCards else {
                continue
            }
            return KimiQuotaCardHost(server: server, displayName: server.displayName)
        }
        return nil
    }
}

nonisolated enum KimiQuotaCardPresentation {
    static let resetSuccessMessage = "额度已重置"
    static let resetAcceptedMessage = "已使用重置卡，额度将在稍后刷新"

    static func statusLabel(card: KimiQuotaResetCard, isAvailable: Bool) -> String {
        let status = card.status.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if status == "expired" { return "已过期" }
        if status == "used" { return "已使用" }
        if isAvailable { return "可使用" }
        if status == "available" || status == "usable" { return "可使用" }
        return status.isEmpty ? "已使用" : card.status
    }

    static func expiryText(_ date: Date?) -> String? {
        guard let date else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return "有效期至 \(formatter.string(from: date))"
    }

    static func useResultMessage(_ result: KimiQuotaResetUseResult) -> String {
        result.quotaRefreshed ? resetSuccessMessage : resetAcceptedMessage
    }
}

// MARK: - Item 6: Worktree presentation

nonisolated enum KimiWorktreePresentation {
    static func stepTitle(_ kind: String) -> String {
        switch kind {
        case "fetch": return "拉取远端代码"
        case "create": return "创建工作树目录"
        case "changes": return "带入本地改动"
        case "include": return "复制包含文件"
        case "prune": return "清理记录"
        default: return kind.isEmpty ? "准备工作树" : kind
        }
    }

    static func stepStateTitle(_ state: String) -> String {
        switch state.lowercased() {
        case "pending", "waiting": return "等待中"
        case "running", "in_progress": return "进行中"
        case "done", "succeeded", "completed": return "已完成"
        case "failed": return "失败"
        case "skipped": return "已跳过"
        default: return state
        }
    }

    static func failureText(_ failure: KimiWorktreeFailure?) -> String? {
        guard let failure else { return nil }
        switch failure.kind {
        case "fetch_failed":
            return "拉取远端失败"
        case "fetch_timeout":
            return "拉取远端超时"
        case "conflict":
            let files = (failure.conflictFiles ?? []).prefix(3)
            if files.isEmpty { return "本地改动与远端冲突" }
            return "本地改动与远端冲突（\(files.joined(separator: "、"))）"
        case "disk_full":
            return "磁盘空间不足"
        case "create_failed":
            return "工作树创建失败"
        case "":
            return "工作树准备失败"
        default:
            return "工作树准备失败（\(failure.kind)）"
        }
    }

    static func unavailableMessage(_ reason: String?) -> String {
        switch reason ?? "" {
        case "not_git_repo":
            return "当前目录不是 Git 仓库，暂不能创建工作树"
        case "repo_subdirectory":
            return "工作区根目录不是 Git 根目录，无法创建工作树"
        case "invalid_git_metadata":
            return "Git 元数据无效，无法创建工作树"
        case "empty_repo":
            return "Git 仓库还没有提交，无法创建工作树"
        case "git_unavailable":
            return "电脑上未安装或无法运行 Git"
        case "git_check_failed":
            return "检查 Git 仓库状态失败"
        case "":
            return "当前目录暂不能创建工作树"
        default:
            return "当前目录暂不能创建工作树（\(reason ?? "")）"
        }
    }

    static func isRunning(_ worktree: KimiWorktreeState?) -> Bool {
        worktree?.setup?.status == "running"
    }

    static func isMissing(_ worktree: KimiWorktreeState?) -> Bool {
        worktree?.missing == true
    }

    static func isFailedOrStopped(_ worktree: KimiWorktreeState?) -> Bool {
        guard let status = worktree?.setup?.status else { return false }
        return status == "failed" || status == "stopped"
    }

    static func statusTitle(_ worktree: KimiWorktreeState) -> String {
        if worktree.missing == true { return "工作树目录不存在" }
        switch worktree.setup?.status ?? "" {
        case "running": return "正在创建工作树"
        case "failed":
            return "工作树创建失败" + (failureText(worktree.setup?.failure).map { "：\($0)" } ?? "")
        case "stopped": return "已终止创建工作树"
        case "ready": return "工作树已就绪"
        default: return "工作树"
        }
    }

    static func runningStepTitle(_ worktree: KimiWorktreeState) -> String? {
        let steps = worktree.setup?.steps ?? []
        guard let running = steps.first(where: {
            let state = $0.state.lowercased()
            return state == "running" || state == "in_progress"
        }) else {
            return steps.first(where: { $0.state.lowercased() == "pending" }).map { stepTitle($0.kind) }
        }
        return stepTitle(running.kind)
    }

    static func heldPromptNotice(_ worktree: KimiWorktreeState) -> String? {
        guard let held = worktree.heldPrompt else { return nil }
        if let failureText = heldPromptFailureText(held) {
            return "有 1 条指令挂起失败：\(failureText)"
        }
        return "有 1 条指令已挂起，等待工作树就绪后自动执行"
    }

    static func heldPromptFailureText(_ prompt: KimiWorktreeHeldPrompt?) -> String? {
        guard let msg = prompt?.failure?.msg?.trimmingCharacters(in: .whitespacesAndNewlines),
              !msg.isEmpty
        else { return nil }
        return msg
    }

    static func isHeldPromptFailed(_ prompt: KimiWorktreeHeldPrompt?) -> Bool {
        prompt?.failure != nil
    }

    static func heldPromptText(_ prompt: KimiWorktreeHeldPrompt) -> String {
        var parts: [String] = []
        for block in prompt.content ?? [] {
            switch block {
            case let .string(text):
                if !text.isEmpty { parts.append(text) }
            case let .object(dict):
                if let text = dict["text"]?.stringValue, !text.isEmpty {
                    parts.append(text)
                }
            case let .number(value):
                parts.append(String(value))
            default:
                break
            }
        }
        return parts.joined(separator: "\n")
    }

    static func defaultBranch(_ branches: KimiGitBranches) -> String? {
        if let head = branches.headBranch,
           branches.branches.contains(where: { $0.name == head }) {
            return head
        }
        return branches.branches.first?.name
    }

    private static func branch(
        _ branches: KimiGitBranches, named name: String
    ) -> KimiGitBranch? {
        branches.branches.first { $0.name == name }
    }

    static func canUseRemote(_ branches: KimiGitBranches, branch name: String) -> Bool {
        guard let branch = branch(branches, named: name) else { return false }
        let ref = branch.remoteRef?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return !ref.isEmpty
    }

    static func canIncludeLocalChanges(_ branches: KimiGitBranches, branch name: String) -> Bool {
        let head = branches.headBranch?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return !head.isEmpty && head == name && branches.dirty
    }

    static func worktreeRequest(
        branches: KimiGitBranches, branch name: String,
        useRemote: Bool, includeLocalChanges: Bool
    ) -> KimiWorktreeRequest? {
        guard branches.isRepo,
              (branches.unavailableReason?.isEmpty ?? true),
              branch(branches, named: name) != nil
        else { return nil }
        return KimiWorktreeRequest(
            sourceBranch: name,
            includeLocalChanges: includeLocalChanges && canIncludeLocalChanges(branches, branch: name),
            useRemote: useRemote && canUseRemote(branches, branch: name)
        )
    }

    static func isInUseByOtherSessions(
        _ inspection: KimiWorktreeInspection, sessionID: String
    ) -> Bool {
        inspection.sessions.contains { $0.id != sessionID }
    }

    static func riskLines(_ inspection: KimiWorktreeInspection) -> [String] {
        [
            "未提交文件 \(inspection.uncommittedFiles) 个",
            "未推送提交 \(inspection.unpushedCommits) 个",
        ]
    }
}

// MARK: - Item 7: Long paste & message limits

nonisolated struct KimiLongPasteNotice: Equatable, Sendable {
    let characters: Int
    let lines: Int

    var message: String {
        "已粘贴长文本（\(lines) 行 / \(characters) 字），发送时将发送完整原文"
    }
}

nonisolated enum KimiLongTextPolicy {
    static let characterThreshold = 2_000
    static let lineThreshold = 40
    static let overLimitMessage = "文本过大（超出服务器单次消息上限），建议将长文本保存为 .txt 文件作为附件发送"
    static let bodyOverheadReserve = 64 * 1_024

    static func notice(for text: String) -> KimiLongPasteNotice? {
        guard !text.isEmpty else { return nil }
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        let characters = normalized.count
        let lines = normalized.components(separatedBy: "\n").count
        guard characters >= characterThreshold || lines >= lineThreshold else { return nil }
        return KimiLongPasteNotice(characters: characters, lines: lines)
    }

    static func maxPromptBodyBytes(gates: KimiGates) -> Int {
        gates.maxPromptBodyBytes
    }

    static func overLimitMessage(for text: String, gates: KimiGates) -> String? {
        let limit = maxPromptBodyBytes(gates: gates)
        let threshold = max(1, limit - bodyOverheadReserve)
        let bytes = text.utf8.count
        return bytes > threshold ? overLimitMessage : nil
    }
}

// MARK: - Item 7.4: Feedback

nonisolated struct KimiFeedbackReason: Equatable, Identifiable, Sendable {
    let id: String
    let label: String
}

nonisolated enum KimiFeedbackSupport {
    static let maxContentLength = 2_000
    static let defaultReasons: [KimiFeedbackReason] = [
        KimiFeedbackReason(id: "incorrect", label: "结果不正确或不完整"),
        KimiFeedbackReason(id: "missed_instructions", label: "没有遵循我的指示"),
        KimiFeedbackReason(id: "off_topic", label: "偏题或超出范围"),
        KimiFeedbackReason(id: "lost_context", label: "丢失上下文"),
        KimiFeedbackReason(id: "slow", label: "速度慢或卡住"),
        KimiFeedbackReason(id: "other", label: "其他"),
    ]

    static func details(
        reasons: [String], content: String
    ) -> (reasons: [String], content: String)? {
        var seen: Set<String> = []
        var cleanReasons: [String] = []
        for reason in reasons {
            let trimmed = reason.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { continue }
            cleanReasons.append(trimmed)
        }
        var trimmedContent = content.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedContent.count > maxContentLength {
            trimmedContent = String(trimmedContent.prefix(maxContentLength))
        }
        guard !cleanReasons.isEmpty || !trimmedContent.isEmpty else { return nil }
        return (cleanReasons, trimmedContent)
    }

    static func isAvailable(gates: KimiGates, authStatus: KimiAuthServerStatus?) -> Bool {
        gates.canUseFeedback && authStatus?.isManagedAuthenticated == true
    }
}

nonisolated enum KimiFeedbackState: Equatable, Sendable {
    case up(feedbackID: Int)
    case down(feedbackID: Int)

    var feedbackID: Int {
        switch self {
        case let .up(id), let .down(id): return id
        }
    }

    var rating: String {
        switch self {
        case .up: return "up"
        case .down: return "down"
        }
    }
}

nonisolated enum KimiFeedbackActionResult: Equatable, Sendable {
    case up(feedbackID: Int)
    case down(feedbackID: Int)
    case cancelled
    case failed(String)
}
