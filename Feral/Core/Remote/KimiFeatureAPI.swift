import Foundation
import KimiKit

/// `KimiFeatureAPI.updateProfile` 返回类型（K4 包内 `KimiProfileResult`：`session`/`agent` 均可选）。
typealias KimiProfileUpdateResult = KimiKit.KimiProfileResult

/// 一轮中单个文件的改动汇总（来自 file-history，或工具记录兜底）。
nonisolated struct KimiTurnFileChange: Equatable, Identifiable, Sendable {
    var path: String
    var status: String
    var additions: Int
    var deletions: Int
    var isBinary: Bool
    var isOversize: Bool

    var id: String { path }

    init(
        path: String,
        status: String = "modified",
        additions: Int = 0,
        deletions: Int = 0,
        isBinary: Bool = false,
        isOversize: Bool = false
    ) {
        self.path = path
        self.status = status
        self.additions = additions
        self.deletions = deletions
        self.isBinary = isBinary
        self.isOversize = isOversize
    }
}

/// 一轮文件改动摘要。
nonisolated struct KimiTurnDiffSummary: Equatable, Sendable {
    var changes: [KimiTurnFileChange]
    var recorded: Bool
    var usedToolFallback: Bool
    var totalAdditions: Int
    var totalDeletions: Int

    init(
        changes: [KimiTurnFileChange],
        recorded: Bool,
        usedToolFallback: Bool
    ) {
        self.changes = changes
        self.recorded = recorded
        self.usedToolFallback = usedToolFallback
        self.totalAdditions = changes.reduce(0) { $0 + $1.additions }
        self.totalDeletions = changes.reduce(0) { $0 + $1.deletions }
    }
}

/// skill 激活结果：`held == true` 表示 worktree 未就绪、服务端暂存等待执行。
nonisolated struct KimiSkillActivationOutcome: Equatable, Sendable {
    var promptID: String
    var held: Bool

    init(promptID: String, held: Bool = false) {
        self.promptID = promptID
        self.held = held
    }
}

/// Kimi 专属高级能力门面。由 `KimiBridgeClient` 实现；调用方通过 `api.kimiFeature` 获取。
/// 所有协议返回/参数的 KimiKit 模型均直接来自 `KimiKit`（View 侧 `import KimiKit` 即可使用）。
protocol KimiFeatureAPI: Sendable {
    // 1. 连接与门控信息
    func kimiGates(server: RemoteServer) async -> KimiKit.KimiGates
    func kimiMeta(server: RemoteServer) async -> KimiKit.KimiMeta?
    func liveStatusSnapshot() async -> KimiKit.KimiLiveStatus

    // 2. 会话模式与 profile
    func updateProfile(
        server: RemoteServer, sessionID: String, model: String?, thinking: String?,
        permissionMode: String?, planMode: Bool?, swarmMode: Bool?, towerMode: Bool?
    ) async throws -> KimiProfileUpdateResult
    func compactSession(
        server: RemoteServer, sessionID: String, instruction: String?
    ) async throws -> (acceptedAs: String?, promptID: String)
    func continueSession(server: RemoteServer, sessionID: String) async throws
    func undoTurn(server: RemoteServer, sessionID: String, turnID: String) async throws -> [String]
    func forkSessionAtTurn(
        server: RemoteServer, sessionID: String, title: String?, turnIndex: Int?
    ) async throws -> RemoteSession
    func cancelScheduledCompaction(server: RemoteServer, sessionID: String, promptID: String) async throws
    func reloadSession(server: RemoteServer, sessionID: String) async throws -> RemoteSession
    func generateSessionTitle(
        server: RemoteServer, sessionID: String, force: Bool, source: String
    ) async throws -> String
    func setArchivedBatch(
        server: RemoteServer, ids: [String], archived: Bool
    ) async throws -> (succeeded: Int, failed: Int)
    /// 撤回任意已受理但未执行的 prompt（如 worktree held prompt），40402 幂等。
    func abortPrompt(server: RemoteServer, sessionID: String, promptID: String) async throws
    /// 本地未读：手动标为未读（清除已读并加入 manualUnreadIDs）。
    func markSessionUnread(server: RemoteServer, sessionID: String) async

    // 3. 队列高级操作
    func moveQueueItem(
        server: RemoteServer, sessionID: String, promptID: String, beforePromptID: String?
    ) async throws
    func steerQueuedPrompts(server: RemoteServer, sessionID: String, promptIDs: [String]) async throws
    func abortQueueItem(server: RemoteServer, sessionID: String, promptID: String) async throws
    /// 轻量查询 `GET /prompts` 的 active + queued prompt_id（outbox 对账用，不翻历史 turns）。
    func queuePromptIDs(
        server: RemoteServer, sessionID: String
    ) async throws -> (activePromptID: String?, queuedPromptIDs: [String])

    // 4. 交互审批扩展
    func replyApprovalBody(
        server: RemoteServer, sessionID: String, interactionID: String, body: [String: Any]
    ) async throws
    func replyQuestionRaw(
        server: RemoteServer, sessionID: String, interactionID: String, body: [String: Any]
    ) async throws
    func replyPermissionFull(
        server: RemoteServer, sessionID: String, requestID: String,
        decision: RemotePermissionDecision, message: String?, cancelled: Bool
    ) async throws

    // 5. Goal 控制
    func createGoal(
        server: RemoteServer, sessionID: String, objective: String, initialPromptText: String?
    ) async throws
    func controlGoal(server: RemoteServer, sessionID: String, action: String) async throws
    func editGoal(server: RemoteServer, sessionID: String, objective: String) async throws

    // 6. 技能与工具
    func listSkills(
        server: RemoteServer, sessionID: String?, workspaceID: String?
    ) async throws -> [KimiSkill]
    func activateSkill(
        server: RemoteServer, sessionID: String, skill: KimiSkill, args: String?, promptID: String?
    ) async throws -> String
    /// 统一 skill 激活：无参走 `:activate`（可读 held）；带 args 走带 `skills` 的 prompt。
    func activateSkillResult(
        server: RemoteServer, sessionID: String, skill: KimiSkill, args: String?, promptID: String?
    ) async throws -> KimiSkillActivationOutcome
    /// 带 `skills` 数组提交普通 prompt（PUT 2.10.1+，content 由 K3 builder 保证含非空 text 块）。
    func promptWithSkills(
        server: RemoteServer, sessionID: String, text: String,
        skills: [KimiSkillRef], delivery: RemoteDelivery?
    ) async throws -> RemotePromptReceipt
    func sessionTools(server: RemoteServer, sessionID: String) async throws -> [KimiAgentToolInfo]

    // 7. 子代理补充与旁路 :btw
    func promptSubagent(
        server: RemoteServer, sessionID: String, agentID: String, text: String, messageID: String
    ) async throws -> RemotePromptReceipt
    func startBtw(server: RemoteServer, sessionID: String) async throws -> String
    func closeAgent(server: RemoteServer, sessionID: String, agentID: String) async throws
    func addLiveAgents(server: RemoteServer, sessionID: String, agentIDs: [String]) async
    func removeLiveAgents(server: RemoteServer, sessionID: String, agentIDs: [String]) async
    func subagentTurnsMessages(
        server: RemoteServer, sessionID: String, agentID: String, beforeOrdinal: Int?
    ) async throws -> (messages: [RemoteMessage], nextCursor: String?)

    // 8. 预测下一步建议
    func predictPrompt(
        server: RemoteServer, sessionID: String, expectedTurnID: Int
    ) async throws -> String?
    func cancelPredictPrompt(server: RemoteServer, sessionID: String, predictionID: String) async

    // 9. 文件、Git、代码搜索与 diff、上下文
    func gitStatus(server: RemoteServer, sessionID: String, root: String?) async throws -> KimiGitStatus
    func fileGitDiff(
        server: RemoteServer, sessionID: String, path: String, root: String?
    ) async throws -> KimiFileDiff
    func grepFiles(
        server: RemoteServer, sessionID: String, pattern: String, regex: Bool, caseSensitive: Bool
    ) async throws -> KimiGrepResult
    func fileHistoryChanges(
        server: RemoteServer, sessionID: String, turnNumber: Int
    ) async throws -> KimiFileHistoryChanges
    func fileHistoryTextContent(
        server: RemoteServer, sessionID: String, turnNumber: Int, path: String, phase: String
    ) async throws -> (text: String?, isBinary: Bool, isUnavailable: Bool, fileExists: Bool)
    /// 某轮文件改动（`turn_number` query）：changes + 是否有 checkpoint。
    func turnFileChanges(
        server: RemoteServer, sessionID: String, turnNumber: Int
    ) async throws -> (changes: [KimiTurnFileChange], recorded: Bool)
    /// 用 file-history 的 start/end 内容生成该文件的 unified diff 文本（`KimiDiff.unifiedString`）。
    func turnFileUnifiedDiff(
        server: RemoteServer, sessionID: String, turnNumber: Int, change: KimiTurnFileChange
    ) async throws -> String
    /// 用 file-history 的 start/end 内容生成红绿 diff 行（`async let` 并发拉两个 phase）。
    func turnFileDiffLines(
        server: RemoteServer, sessionID: String, turnNumber: Int, change: KimiTurnFileChange
    ) async throws -> [KimiDiffLine]
    func contextSummary(
        server: RemoteServer, sessionID: String, agentID: String?
    ) async throws -> KimiContextSummary
    func contextItemsPage(
        server: RemoteServer, sessionID: String, agentID: String?, roles: [String]?,
        offset: Int, limit: Int
    ) async throws -> (items: [KimiContextItemSummary], hasMore: Bool, total: Int)
    func contextItemDetailText(
        server: RemoteServer, sessionID: String, itemID: String, agentID: String?
    ) async throws -> String
    func sessionWarnings(server: RemoteServer, sessionID: String) async throws -> [String]
    func downloadFileData(
        server: RemoteServer, fileID: String, range: String?
    ) async throws -> (data: Data, mime: String?, filename: String?, etag: String?)
    func downloadWorkspaceFileData(
        server: RemoteServer, sessionID: String, relativePath: String, range: String?
    ) async throws -> (data: Data, statusCode: Int, mime: String?, etag: String?)
    /// 文本预览读取（会话级 `fs:read` 2MB；会话根外临时路径回退 `fs:content`）；保留 `truncated`。
    func readTextFile(
        server: RemoteServer, sessionID: String, directory: String, path: String, maxBytes: Int
    ) async throws -> RemoteFileTextRead
    /// 诊断包导出（POST `/sessions/{sid}/export`，校验 ZIP 魔数与 200 JSON 错误信封）。
    func exportDiagnosticZip(server: RemoteServer, sessionID: String) async throws -> Data

    // 10. 设备/用量/账号/设置/管理
    func authServerStatus(server: RemoteServer) async throws -> KimiAuthServerStatus
    func urlMetadata(server: RemoteServer, url: String) async throws -> (title: String?, siteName: String?)
    func uiPreferences(server: RemoteServer) async throws -> (revision: Int, values: [String: JSONValue])
    func patchUIPreferences(server: RemoteServer, ops: [[String: Any]], clientID: String) async throws -> Int
    func importableSessions(
        server: RemoteServer, target: String, query: String?
    ) async throws -> [KimiSession]
    func importSessions(server: RemoteServer, ids: [String], target: String) async throws
    func globalAgentsMD(server: RemoteServer) async throws -> (path: String, content: String, revision: String)
    func saveGlobalAgentsMD(
        server: RemoteServer, path: String, content: String, revision: String
    ) async throws -> String
    func mcpConfigEntries(server: RemoteServer) async throws -> [KimiMCPServerInfo]
    func mcpEntries(server: RemoteServer) async throws -> [KimiMCPEntry]
    func setMCPEntryEnabled(
        server: RemoteServer, target: [String: Any], name: String, enabled: Bool
    ) async throws
    func trustWorkspace(server: RemoteServer, workspaceID: String) async throws
    func worktreeBranches(server: RemoteServer, workspaceID: String) async throws -> KimiGitBranches
    func createSessionInWorkspace(
        server: RemoteServer, workspaceID: String?, directory: String, title: String?,
        model: String?, thinking: String?, planMode: Bool?, swarmMode: Bool?,
        worktree: KimiWorktreeRequest?
    ) async throws -> RemoteSession
    func worktreeAction(
        server: RemoteServer, sessionID: String, action: String, useRemote: Bool?, includeLocalChanges: Bool?
    ) async throws -> RemoteSession
    func inspectWorktrees(server: RemoteServer, paths: [String]) async throws -> [KimiWorktreeInspection]
    func deleteSessionWithWorktree(
        server: RemoteServer, sessionID: String, removeWorktree: Bool, deleteBranch: Bool
    ) async throws -> String?
    func quotaCards(
        server: RemoteServer, pageSize: Int, pageToken: String?
    ) async throws -> KimiQuotaResetCardsPage
    func quotaEligibility(server: RemoteServer, cardID: String) async throws -> KimiQuotaCardEligibility
    func useQuotaCard(server: RemoteServer, cardID: String) async throws -> KimiQuotaResetUseResult
    func feedbackUpDown(
        server: RemoteServer, sessionID: String, turnID: String, rating: String, replyID: String?
    ) async throws -> Int
    func feedbackCancel(server: RemoteServer, feedbackID: Int) async throws
    func feedbackDetails(
        server: RemoteServer, feedbackID: Int, reasons: [String], content: String
    ) async throws
    func fetchKAPUsageSnapshot(server: RemoteServer) async throws -> KimiUsageSnapshot
    func takeoverSession(server: RemoteServer, sessionID: String) async throws
    func stopSessionWithResult(
        server: RemoteServer, sessionID: String, includeBackground: Bool
    ) async throws -> Bool

    // 设备管理（内部强制 currentDeviceID = server.deviceID 且 force: false 保护当前连接）
    func listManagedDevices(server: RemoteServer) async throws -> KimiDeviceList
    func renameDevice(server: RemoteServer, id: String, alias: String) async throws
    func deactivateDevice(server: RemoteServer, id: String) async throws
    func deleteDevice(server: RemoteServer, id: String) async throws
}

extension KimiFeatureAPI {
    /// K8 兼容 7 参数调用：不修改 tower。
    func updateProfile(
        server: RemoteServer, sessionID: String, model: String?, thinking: String?,
        permissionMode: String?, planMode: Bool?, swarmMode: Bool?
    ) async throws -> KimiProfileUpdateResult {
        try await updateProfile(
            server: server, sessionID: sessionID, model: model, thinking: thinking,
            permissionMode: permissionMode, planMode: planMode, swarmMode: swarmMode,
            towerMode: nil
        )
    }

    func activateSkillResult(
        server: RemoteServer, sessionID: String, skill: KimiSkill, args: String?, promptID: String?
    ) async throws -> KimiSkillActivationOutcome {
        let pid = try await activateSkill(
            server: server, sessionID: sessionID, skill: skill, args: args, promptID: promptID
        )
        return KimiSkillActivationOutcome(promptID: pid, held: false)
    }

    func promptWithSkills(
        server: RemoteServer, sessionID: String, text: String,
        skills: [KimiSkillRef], delivery: RemoteDelivery?
    ) async throws -> RemotePromptReceipt {
        throw KimiError(message: "当前连接不支持带技能发送。")
    }

    func feedbackUpDown(
        server: RemoteServer, sessionID: String, turnID: String, rating: String
    ) async throws -> Int {
        try await feedbackUpDown(
            server: server, sessionID: sessionID, turnID: turnID, rating: rating, replyID: nil
        )
    }

    func quotaCards(server: RemoteServer) async throws -> KimiQuotaResetCardsPage {
        try await quotaCards(server: server, pageSize: 50, pageToken: nil)
    }
}
