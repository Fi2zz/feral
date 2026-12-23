import Foundation
import KimiKit

/// `KimiFeatureAPI` 实现：直接转发包内 `KimiRESTClient` / `KimiBridgeLive` / K7 `KimiUsageService` / `KimiDeviceService`。
/// 错误处理约定：包内 `KimiError`（含 code/details/data/undoUnavailableReason/isUnsupportedCapability/isInteractionGone）
/// 与 `KimiUsageError`、`KimiMetaGateError` 原样抛出；`CancellationError` 原样上抛，方便 K10–K15 按 code 精确分支处理。
extension KimiBridgeClient {
    // MARK: 1. 连接与门控

    func kimiGates(server: RemoteServer) async -> KimiKit.KimiGates {
        _ = await kimiMeta(server: server)
        return await rest.gates
    }

    func kimiMeta(server: RemoteServer) async -> KimiKit.KimiMeta? {
        if let cached = await rest.currentMeta() { return cached }
        guard let fetched = try? await rest.info() else { return nil }
        box.mutate { $0.meta = fetched }
        return fetched
    }

    func liveStatusSnapshot() async -> KimiKit.KimiLiveStatus {
        await liveBridge.statusSnapshot()
    }

    // MARK: 2. 会话模式与 profile

    private func normalizedThinkingValue(
        model: String?, thinking: String?, sessionID: String? = nil
    ) async -> String? {
        guard let clean = KimiScope.nonBlank(thinking) else { return nil }
        guard clean == "on" else { return clean }
        // Spec §9.3：绝不发 'on'，映射为模型 defaultThinkingSegment（查不到模型目录则不传 thinking）
        var resolvedModel = KimiScope.nonBlank(model)
        if resolvedModel == nil, let sessionID {
            let rootID = KimiScope.root(sessionID)
            resolvedModel = box.read { storage in
                storage.lastSessions.first { $0.id == rootID }?
                    .metadata?["model"]?.stringValue
            }.flatMap { KimiScope.nonBlank($0) }
        }
        guard let resolvedModel, let models = try? await rest.models() else { return nil }
        let matched = models.first {
            $0.model == resolvedModel || "\($0.provider)/\($0.model)" == resolvedModel
        }?.defaultThinkingSegment
        guard let matched, !matched.isEmpty, matched != "on" else { return nil }
        return matched
    }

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

    func updateProfile(
        server: RemoteServer, sessionID: String, model: String?, thinking: String?,
        permissionMode: String?, planMode: Bool?, swarmMode: Bool?, towerMode: Bool?
    ) async throws -> KimiProfileUpdateResult {
        var config: [String: Any] = [:]
        if let model = KimiScope.nonBlank(model) { config["model"] = model }
        if let thinking = await normalizedThinkingValue(
            model: model, thinking: thinking, sessionID: sessionID
        ) {
            config["thinking"] = thinking
        }
        if let permissionMode = KimiScope.nonBlank(permissionMode) { config["permission_mode"] = permissionMode }
        if let planMode { config["plan_mode"] = planMode }
        if let swarmMode { config["swarm_mode"] = swarmMode }
        if let towerMode { config["tower_mode"] = towerMode }
        // Plan / Swarm / Tower 互斥：开启任一方时显式关闭其它（不覆盖调用方显式传入值）。
        if swarmMode == true || planMode == true { config["tower_mode"] = false }
        if towerMode == true {
            if planMode == nil { config["plan_mode"] = false }
            if swarmMode == nil { config["swarm_mode"] = false }
        }
        return try await rest.updateProfile(
            sessionID: KimiScope.root(sessionID),
            agentConfig: config.isEmpty ? nil : config
        )
    }

    func compactSession(
        server: RemoteServer, sessionID: String, instruction: String?
    ) async throws -> (acceptedAs: String?, promptID: String) {
        try await rest.compactSession(sessionID: KimiScope.root(sessionID), instruction: instruction)
    }

    func continueSession(server: RemoteServer, sessionID: String) async throws {
        await ensureMetaLoaded()
        try await rest.continueSession(sessionID: KimiScope.root(sessionID))
    }

    func undoTurn(server: RemoteServer, sessionID: String, turnID: String) async throws -> [String] {
        try await rest.undo(sessionID: KimiScope.root(sessionID), turnID: turnID)
    }

    func forkSessionAtTurn(
        server: RemoteServer, sessionID: String, title: String?, turnIndex: Int?
    ) async throws -> RemoteSession {
        mapSession(try await rest.forkSession(
            id: KimiScope.root(sessionID), title: title, turnIndex: turnIndex
        ))
    }

    func cancelScheduledCompaction(server: RemoteServer, sessionID: String, promptID: String) async throws {
        // 计划中的 compaction 以 prompt_id 挂起在队列里，按 prompt :abort 撤回（40402 幂等）
        try await rest.abortPrompt(sessionID: KimiScope.root(sessionID), promptID: promptID)
    }

    func reloadSession(server: RemoteServer, sessionID: String) async throws -> RemoteSession {
        mapSession(try await rest.reloadSession(id: KimiScope.root(sessionID)))
    }

    func generateSessionTitle(
        server: RemoteServer, sessionID: String, force: Bool, source: String
    ) async throws -> String {
        try await rest.generateTitle(id: KimiScope.root(sessionID), force: force, source: source)
    }

    func setArchivedBatch(
        server: RemoteServer, ids: [String], archived: Bool
    ) async throws -> (succeeded: Int, failed: Int) {
        archived
            ? try await rest.archiveBatch(ids: ids)
            : try await rest.restoreBatch(ids: ids)
    }

    func abortPrompt(server: RemoteServer, sessionID: String, promptID: String) async throws {
        await ensureMetaLoaded()
        try await rest.abortPrompt(
            sessionID: KimiScope.root(sessionID), promptID: promptID
        )
    }

    // MARK: 3. 队列高级操作

    func moveQueueItem(
        server: RemoteServer, sessionID: String, promptID: String, beforePromptID: String?
    ) async throws {
        await ensureMetaLoaded()
        try await rest.moveQueueItem(
            sessionID: KimiScope.root(sessionID),
            promptID: promptID,
            beforePromptID: beforePromptID
        )
    }

    func steerQueuedPrompts(server: RemoteServer, sessionID: String, promptIDs: [String]) async throws {
        await ensureMetaLoaded()
        try await rest.steerQueuedPrompts(sessionID: KimiScope.root(sessionID), promptIDs: promptIDs)
    }

    func abortQueueItem(server: RemoteServer, sessionID: String, promptID: String) async throws {
        await ensureMetaLoaded()
        try await rest.abortQueueItem(
            sessionID: KimiScope.root(sessionID), promptID: promptID
        )
    }

    func queuePromptIDs(
        server: RemoteServer, sessionID: String
    ) async throws -> (activePromptID: String?, queuedPromptIDs: [String]) {
        let info = try await rest.queueInfo(sessionID: KimiScope.root(sessionID), agentID: "main")
        let active = info.active?.promptID.trimmingCharacters(in: .whitespacesAndNewlines)
        return (
            active?.isEmpty == true ? nil : active,
            info.queued.map(\.promptID).filter { !$0.isEmpty }
        )
    }

    // MARK: 5. Goal 控制

    func createGoal(
        server: RemoteServer, sessionID: String, objective: String, initialPromptText: String?
    ) async throws {
        await ensureMetaLoaded()
        let rootID = KimiScope.root(sessionID)
        _ = try await rest.createGoalProfile(sessionID: rootID, objective: objective)
        let trimmedPrompt = KimiScope.nonBlank(initialPromptText) ?? objective.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedPrompt.isEmpty {
            _ = try await rest.prompt(KimiPromptSubmission(
                sessionID: rootID,
                text: trimmedPrompt
            ))
        }
    }

    func controlGoal(server: RemoteServer, sessionID: String, action: String) async throws {
        _ = try await rest.controlGoal(sessionID: KimiScope.root(sessionID), control: action)
    }

    func editGoal(server: RemoteServer, sessionID: String, objective: String) async throws {
        _ = try await rest.editGoalProfile(sessionID: KimiScope.root(sessionID), objective: objective)
    }

    // MARK: 6. 技能与工具

    func listSkills(
        server: RemoteServer, sessionID: String?, workspaceID: String?
    ) async throws -> [KimiSkill] {
        try await rest.skills(
            sessionID: sessionID.map { KimiScope.root($0) },
            workspaceID: workspaceID
        )
    }

    func activateSkill(
        server: RemoteServer, sessionID: String, skill: KimiSkill, args: String?, promptID: String?
    ) async throws -> String {
        let result = try await rest.activateSkill(
            sessionID: KimiScope.root(sessionID),
            name: skill.name,
            path: skill.path.isEmpty ? nil : skill.path,
            args: args,
            promptID: promptID
        )
        return result.promptID.isEmpty ? (promptID ?? "") : result.promptID
    }

    func activateSkillResult(
        server: RemoteServer, sessionID: String, skill: KimiSkill, args: String?, promptID: String?
    ) async throws -> KimiSkillActivationOutcome {
        await ensureMetaLoaded()
        let trimmedArgs = args?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let rootID = KimiScope.root(sessionID)
        let path = skill.path.isEmpty ? nil : skill.path
        if trimmedArgs.isEmpty {
            let result = try await rest.activateSkill(
                sessionID: rootID, name: skill.name, path: path,
                args: nil, promptID: promptID
            )
            let resolved = result.promptID.isEmpty ? (promptID ?? "") : result.promptID
            return KimiSkillActivationOutcome(promptID: resolved, held: result.held == true)
        }
        let ref = KimiSkillRef(name: skill.name, path: path, args: trimmedArgs)
        let receipt = try await promptWithSkills(
            server: server, sessionID: rootID, text: trimmedArgs,
            skills: [ref], delivery: nil
        )
        return KimiSkillActivationOutcome(promptID: receipt.promptID, held: false)
    }

    func promptWithSkills(
        server: RemoteServer, sessionID: String, text: String,
        skills: [KimiSkillRef], delivery: RemoteDelivery?
    ) async throws -> RemotePromptReceipt {
        await ensureMetaLoaded()
        let rootID = KimiScope.root(sessionID)
        let promptID = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let receipt = try await rest.prompt(KimiPromptSubmission(
            sessionID: rootID,
            promptID: promptID,
            text: text,
            skills: skills,
            delivery: delivery?.rawValue
        ))
        return Self.remoteReceipt(receipt, fallbackID: promptID)
    }

    func sessionTools(server: RemoteServer, sessionID: String) async throws -> [KimiAgentToolInfo] {
        try await rest.tools(sessionID: KimiScope.root(sessionID))
    }

    // MARK: 7. 子代理补充与旁路 :btw

    func promptSubagent(
        server: RemoteServer, sessionID: String, agentID: String, text: String, messageID: String
    ) async throws -> RemotePromptReceipt {
        await ensureMetaLoaded()
        let scope = KimiScope.split(sessionID)
        let effectiveAgent = KimiScope.nonBlank(agentID).map { KimiScope.pureAgent($0) }
            ?? (scope.agent != "main" ? scope.agent : nil)
        let receipt = try await rest.prompt(KimiPromptSubmission(
            sessionID: scope.root,
            promptID: messageID,
            text: text,
            agentID: effectiveAgent
        ))
        return Self.remoteReceipt(receipt, fallbackID: messageID)
    }

    func startBtw(server: RemoteServer, sessionID: String) async throws -> String {
        let rootID = KimiScope.root(sessionID)
        let btwID = try await rest.btw(sessionID: rootID)
        if !btwID.isEmpty {
            await liveBridge.addAgents([btwID], sessionID: rootID)
        }
        return btwID
    }

    func closeAgent(server: RemoteServer, sessionID: String, agentID: String) async throws {
        await ensureMetaLoaded()
        let rootID = KimiScope.root(sessionID)
        let pureAgent = KimiScope.pureAgent(agentID)
        try await rest.closeAgent(sessionID: rootID, agentID: pureAgent)
        await liveBridge.removeAgents([pureAgent], sessionID: rootID)
    }

    func addLiveAgents(server: RemoteServer, sessionID: String, agentIDs: [String]) async {
        await liveBridge.addAgents(agentIDs, sessionID: KimiScope.root(sessionID))
    }

    func removeLiveAgents(server: RemoteServer, sessionID: String, agentIDs: [String]) async {
        await liveBridge.removeAgents(agentIDs, sessionID: KimiScope.root(sessionID))
    }

    func subagentTurnsMessages(
        server: RemoteServer, sessionID: String, agentID: String, beforeOrdinal: Int?
    ) async throws -> (messages: [RemoteMessage], nextCursor: String?) {
        let rootID = KimiScope.root(sessionID)
        let pureAgent = KimiScope.pureAgent(agentID)
        let page = try await rest.turns(
            sessionID: rootID, agentID: pureAgent, beforeOrdinal: beforeOrdinal
        )
        let sorted = page.turns.sorted { $0.ordinal < $1.ordinal }
        let next = page.hasMore ? sorted.map(\.ordinal).min().map(String.init) : nil
        return (KimiBridgeMapper.messages(from: sorted, rootSessionID: rootID), next)
    }

    // MARK: 8. 预测下一步建议

    func predictPrompt(
        server: RemoteServer, sessionID: String, expectedTurnID: Int
    ) async throws -> String? {
        await ensureMetaLoaded()
        let rootID = KimiScope.root(sessionID)
        let predictionID = UUID().uuidString
        box.mutate { $0.predictionIDs[rootID] = predictionID }
        return try await rest.predictPrompt(
            sessionID: rootID, predictionID: predictionID, expectedTurnID: expectedTurnID
        )
    }

    func cancelPredictPrompt(server: RemoteServer, sessionID: String, predictionID: String) async {
        let rootID = KimiScope.root(sessionID)
        let pid = KimiScope.nonBlank(predictionID) ?? box.read { $0.predictionIDs[rootID] }
        guard let pid else { return }
        try? await rest.cancelPromptPrediction(sessionID: rootID, predictionID: pid, reason: nil)
    }

    /// UI 取消按钮在未显式持有 predictionID 时可用它取最近一次预测 ID。
    func lastPredictionID(sessionID: String) -> String? {
        box.read { $0.predictionIDs[KimiScope.root(sessionID)] }
    }

    // MARK: 9. 文件、Git、代码搜索与 diff、上下文

    func gitStatus(server: RemoteServer, sessionID: String, root: String?) async throws -> KimiGitStatus {
        try await rest.gitStatus(sessionID: KimiScope.root(sessionID), root: root)
    }

    func fileGitDiff(
        server: RemoteServer, sessionID: String, path: String, root: String?
    ) async throws -> KimiFileDiff {
        try await rest.fileDiff(sessionID: KimiScope.root(sessionID), path: path, root: root)
    }

    func grepFiles(
        server: RemoteServer, sessionID: String, pattern: String, regex: Bool, caseSensitive: Bool
    ) async throws -> KimiGrepResult {
        await ensureMetaLoaded()
        return try await rest.grepFiles(
            sessionID: KimiScope.root(sessionID),
            pattern: pattern, regex: regex, caseSensitive: caseSensitive
        )
    }

    func fileHistoryChanges(
        server: RemoteServer, sessionID: String, turnNumber: Int
    ) async throws -> KimiFileHistoryChanges {
        try await rest.fileHistoryChanges(sessionID: KimiScope.root(sessionID), turnNumber: turnNumber)
    }

    func fileHistoryTextContent(
        server: RemoteServer, sessionID: String, turnNumber: Int, path: String, phase: String
    ) async throws -> (text: String?, isBinary: Bool, isUnavailable: Bool, fileExists: Bool) {
        let result = try await rest.fileHistoryContent(
            sessionID: KimiScope.root(sessionID), turnNumber: turnNumber, path: path, phase: phase
        )
        return (result.text, result.isBinary, result.isUnavailable, result.exists)
    }

    func turnFileChanges(
        server: RemoteServer, sessionID: String, turnNumber: Int
    ) async throws -> (changes: [KimiTurnFileChange], recorded: Bool) {
        let result = try await rest.fileHistoryChanges(
            sessionID: KimiScope.root(sessionID), turnNumber: turnNumber
        )
        let changes = result.changes.map { item in
            KimiTurnFileChange(
                path: item.path,
                status: item.status.isEmpty ? "modified" : item.status,
                additions: item.additions,
                deletions: item.deletions,
                isBinary: item.binary ?? false,
                isOversize: item.oversize ?? false
            )
        }
        return (changes, result.recorded)
    }

    func turnFileUnifiedDiff(
        server: RemoteServer, sessionID: String, turnNumber: Int, change: KimiTurnFileChange
    ) async throws -> String {
        let texts = try await fetchTurnFileTexts(
            server: server, sessionID: sessionID, turnNumber: turnNumber, change: change
        )
        return KimiDiff.unifiedString(before: texts.before, after: texts.after)
    }

    func turnFileDiffLines(
        server: RemoteServer, sessionID: String, turnNumber: Int, change: KimiTurnFileChange
    ) async throws -> [KimiDiffLine] {
        let texts = try await fetchTurnFileTexts(
            server: server, sessionID: sessionID, turnNumber: turnNumber, change: change
        )
        return KimiDiff.lines(before: texts.before, after: texts.after)
    }

    /// 并发拉取 start/end 两个 phase 的文本内容；区分「快照不可用（`content:null`）」与「文件不存在（空串）」。
    private func fetchTurnFileTexts(
        server: RemoteServer, sessionID: String, turnNumber: Int, change: KimiTurnFileChange
    ) async throws -> (before: String, after: String) {
        if change.isBinary {
            throw KimiError(message: "二进制文件已修改，无法显示文本差异。")
        }
        if change.isOversize {
            throw KimiError(message: "文件过大（超过 4 MB），无法内联显示差异。")
        }
        let rootID = KimiScope.root(sessionID)
        async let startRequest = fileHistoryTextContent(
            server: server, sessionID: rootID, turnNumber: turnNumber,
            path: change.path, phase: "start"
        )
        async let endRequest = fileHistoryTextContent(
            server: server, sessionID: rootID, turnNumber: turnNumber,
            path: change.path, phase: "end"
        )
        let start = try await startRequest
        let end = try await endRequest
        if start.isUnavailable || end.isUnavailable {
            // `content:null` 是快照不可用，绝不能当空文件做 diff。
            throw KimiError(message: "该文件快照不可用，无法显示差异。")
        }
        if start.isBinary || end.isBinary {
            throw KimiError(message: "二进制文件已修改，无法显示文本差异。")
        }
        let status = change.status.lowercased()
        let before = (status == "added" || !start.fileExists) ? "" : (start.text ?? "")
        let after = (status == "deleted" || !end.fileExists) ? "" : (end.text ?? "")
        return (before, after)
    }

    func contextSummary(
        server: RemoteServer, sessionID: String, agentID: String?
    ) async throws -> KimiContextSummary {
        await ensureMetaLoaded()
        let scope = KimiScope.split(sessionID)
        let pure = agentID.map { KimiScope.pureAgent($0) }
        return try await rest.contextSummary(
            sessionID: scope.root, agentID: pure ?? (scope.agent != "main" ? scope.agent : nil)
        )
    }

    func contextItemsPage(
        server: RemoteServer, sessionID: String, agentID: String?, roles: [String]?,
        offset: Int, limit: Int
    ) async throws -> (items: [KimiContextItemSummary], hasMore: Bool, total: Int) {
        await ensureMetaLoaded()
        let scope = KimiScope.split(sessionID)
        let pure = agentID.map { KimiScope.pureAgent($0) }
        let page = try await rest.contextItems(
            sessionID: scope.root,
            agentID: pure ?? (scope.agent != "main" ? scope.agent : nil),
            roles: roles, offset: offset, limit: limit
        )
        return (page.dedupedItems, page.hasMore, page.total)
    }

    func contextItemDetailText(
        server: RemoteServer, sessionID: String, itemID: String, agentID: String?
    ) async throws -> String {
        await ensureMetaLoaded()
        let scope = KimiScope.split(sessionID)
        let pure = agentID.map { KimiScope.pureAgent($0) }
        let detail = try await rest.contextItemDetail(
            sessionID: scope.root,
            itemID: itemID,
            agentID: pure ?? (scope.agent != "main" ? scope.agent : nil)
        )
        return detail.parts.compactMap(\.text).filter { !$0.isEmpty }.joined(separator: "\n")
    }

    func sessionWarnings(server: RemoteServer, sessionID: String) async throws -> [String] {
        try await rest.warnings(sessionID: KimiScope.root(sessionID))
            .map(\.message)
            .filter { !$0.isEmpty }
    }

    func downloadFileData(
        server: RemoteServer, fileID: String, range: String?
    ) async throws -> (data: Data, mime: String?, filename: String?, etag: String?) {
        let response = try await rest.downloadFile(fileID: fileID, range: range)
        return (
            response.body,
            response.value(forHeader: "content-type"),
            Self.filename(fromContentDisposition: response.value(forHeader: "content-disposition")),
            response.value(forHeader: "etag")
        )
    }

    func downloadWorkspaceFileData(
        server: RemoteServer, sessionID: String, relativePath: String, range: String?
    ) async throws -> (data: Data, statusCode: Int, mime: String?, etag: String?) {
        let response = try await rest.downloadWorkspaceFile(
            sessionID: KimiScope.root(sessionID), relPath: relativePath, range: range
        )
        return (
            response.body,
            response.statusCode,
            response.value(forHeader: "content-type"),
            response.value(forHeader: "etag")
        )
    }

    func readTextFile(
        server: RemoteServer, sessionID: String, directory: String, path: String, maxBytes: Int
    ) async throws -> RemoteFileTextRead {
        let limit = min(2 * 1024 * 1024, max(1, maxBytes))
        let rootID = KimiScope.root(sessionID)
        let resolved = RemoteFileTree.resolvedReadPath(
            path, directory: directory, provider: .kimiCode
        )
        let base = RemoteFileTree.normalizedPath(directory)
        let outsideRoot = base.hasPrefix("/") && !RemoteFileTree.isWithinRoot(resolved, root: base)
        if base.hasPrefix("/"), outsideRoot, !RemoteFileTree.isTemporaryExternalPath(resolved) {
            throw RemoteError("这个文件超出项目目录。")
        }
        let useGlobal = rootID.isEmpty
            || (outsideRoot && RemoteFileTree.isTemporaryExternalPath(resolved))
        if useGlobal {
            let response = try await rest.httpClient.raw(
                "/api/v1/fs:content",
                query: [URLQueryItem(name: "path", value: resolved)],
                headers: ["Range": "bytes=0-\(limit - 1)"],
                allowedStatuses: [200, 206]
            )
            let slice = Data(response.body.prefix(limit))
            let text = String(data: slice, encoding: .utf8)
                ?? String(decoding: slice, as: UTF8.self)
            var total: Int64?
            if let range = response.value(forHeader: "content-range"),
               let slash = range.lastIndex(of: "/") {
                let tail = range[range.index(after: slash)...]
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                total = Int64(tail)
            }
            if total == nil, response.statusCode == 200 {
                total = Int64(response.body.count)
            }
            let truncated = (total ?? Int64(slice.count)) > Int64(slice.count)
            return RemoteFileTextRead(text: text, truncated: truncated, size: total)
        }
        let result = try await rest.readFile(sessionID: rootID, path: resolved, length: limit)
        let text: String
        if result.encoding == "base64" || result.isBinary {
            if let data = Data(base64Encoded: result.content),
               let decoded = String(data: data, encoding: .utf8) {
                text = decoded
            } else {
                text = result.content
            }
        } else {
            text = result.content
        }
        return RemoteFileTextRead(
            text: text,
            truncated: result.truncated,
            size: result.size > 0 ? result.size : nil
        )
    }

    func exportDiagnosticZip(server: RemoteServer, sessionID: String) async throws -> Data {
        let rootID = KimiScope.root(sessionID)
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        let encoded = rootID.addingPercentEncoding(withAllowedCharacters: allowed) ?? rootID
        let body = try JSONSerialization.data(
            withJSONObject: ["web_log": "", "desktop": false]
        )
        let response = try await rest.httpClient.raw(
            "/api/v1/sessions/\(encoded)/export",
            method: "POST",
            body: body,
            contentType: "application/json",
            timeout: 55,
            allowedStatuses: [200],
            expectErrorEnvelopeOn200: false
        )
        return try RemoteKimiExport.validateDiagnosticResponse(
            status: response.statusCode,
            contentType: response.value(forHeader: "content-type"),
            body: response.body
        )
    }

    private static func filename(fromContentDisposition header: String?) -> String? {
        guard let header, !header.isEmpty else { return nil }
        for part in header.split(separator: ";").map({ $0.trimmingCharacters(in: .whitespaces) }) {
            let lower = part.lowercased()
            if lower.hasPrefix("filename*=") {
                let value = String(part.dropFirst("filename*=".count))
                let raw = value.split(separator: "'", maxSplits: 2).last.map(String.init) ?? value
                return raw.removingPercentEncoding ?? raw
            }
            if lower.hasPrefix("filename=") {
                var value = String(part.dropFirst("filename=".count))
                if value.hasPrefix("\""), value.hasSuffix("\""), value.count >= 2 {
                    value = String(value.dropFirst().dropLast())
                }
                return value.isEmpty ? nil : value
            }
        }
        return nil
    }

    // MARK: 10. 设备/用量/账号/设置/管理

    func authServerStatus(server: RemoteServer) async throws -> KimiAuthServerStatus {
        try await rest.authStatus()
    }

    func urlMetadata(server: RemoteServer, url: String) async throws -> (title: String?, siteName: String?) {
        await ensureMetaLoaded()
        let result = try await rest.urlMetadata(url: url)
        return (result.title, result.siteName)
    }

    func uiPreferences(server: RemoteServer) async throws -> (revision: Int, values: [String: JSONValue]) {
        await ensureMetaLoaded()
        return try await rest.uiPreferences()
    }

    func patchUIPreferences(server: RemoteServer, ops: [[String: Any]], clientID: String) async throws -> Int {
        await ensureMetaLoaded()
        return try await rest.patchUIPreferences(ops: ops, clientID: clientID)
    }

    func importableSessions(
        server: RemoteServer, target: String, query: String?
    ) async throws -> [KimiSession] {
        await ensureMetaLoaded()
        let result = try await rest.importableSessions(target: target, query: query)
        return result.items.map(\.asSession)
    }

    func importSessions(server: RemoteServer, ids: [String], target: String) async throws {
        await ensureMetaLoaded()
        try await rest.importSessions(ids: ids, target: target)
    }

    func globalAgentsMD(server: RemoteServer) async throws -> (path: String, content: String, revision: String) {
        await ensureMetaLoaded()
        return try await rest.agentsMDFile()
    }

    func saveGlobalAgentsMD(
        server: RemoteServer, path: String, content: String, revision: String
    ) async throws -> String {
        await ensureMetaLoaded()
        return try await rest.saveAgentsMD(path: path, content: content, expectedRevision: revision)
    }

    func mcpConfigEntries(server: RemoteServer) async throws -> [KimiMCPServerInfo] {
        try await rest.mcpServersConfig()
    }

    func mcpEntries(server: RemoteServer) async throws -> [KimiMCPEntry] {
        await ensureMetaLoaded()
        return try await rest.mcpEntries()
    }

    func setMCPEntryEnabled(
        server: RemoteServer, target: [String: Any], name: String, enabled: Bool
    ) async throws {
        await ensureMetaLoaded()
        try await rest.setMCPEntryEnabled(target: target, name: name, enabled: enabled)
    }

    func trustWorkspace(server: RemoteServer, workspaceID: String) async throws {
        try await rest.trustWorkspace(id: workspaceID)
    }

    func worktreeBranches(server: RemoteServer, workspaceID: String) async throws -> KimiGitBranches {
        await ensureMetaLoaded()
        return try await rest.worktreeBranches(workspaceID: workspaceID)
    }

    func createSessionInWorkspace(
        server: RemoteServer, workspaceID: String?, directory: String, title: String?,
        model: String?, thinking: String?, planMode: Bool?, swarmMode: Bool?,
        worktree: KimiWorktreeRequest?
    ) async throws -> RemoteSession {
        await ensureMetaLoaded()
        var agentConfig: [String: String] = [:]
        if let model = KimiScope.nonBlank(model) { agentConfig["model"] = model }
        if let thinking = await normalizedThinkingValue(model: model, thinking: thinking) {
            agentConfig["thinking"] = thinking
        }
        if let planMode { agentConfig["plan_mode"] = planMode ? "true" : "false" }
        if let swarmMode { agentConfig["swarm_mode"] = swarmMode ? "true" : "false" }

        let normalizedDir = Self.normalizedDir(directory)
        let effectiveWorkspaceID: String?
        if let workspaceID = KimiScope.nonBlank(workspaceID) {
            let workspaces = try? await rest.workspaces()
            if let match = workspaces?.first(where: { $0.id == workspaceID }) {
                let wsRoot = Self.normalizedDir(match.root)
                // K4-fix I1：仅当 directory == workspace root 时显式传 workspaceID，子目录传 nil 走 workspace_root
                effectiveWorkspaceID = (wsRoot == normalizedDir || directory.isEmpty) ? workspaceID : nil
            } else {
                effectiveWorkspaceID = nil
            }
        } else {
            effectiveWorkspaceID = nil
        }

        let created = try await rest.createSession(
            workspaceID: effectiveWorkspaceID,
            directory: directory,
            title: title,
            agentConfig: agentConfig.isEmpty ? nil : agentConfig,
            worktree: worktree
        )
        return mapSession(created)
    }

    private static func normalizedDir(_ raw: String) -> String {
        URL(fileURLWithPath: raw).standardizedFileURL.path
    }

    func worktreeAction(
        server: RemoteServer, sessionID: String, action: String, useRemote: Bool?, includeLocalChanges: Bool?
    ) async throws -> RemoteSession {
        await ensureMetaLoaded()
        var body: [String: Any] = [:]
        if let useRemote { body["use_remote"] = useRemote }
        if let includeLocalChanges { body["include_local_changes"] = includeLocalChanges }
        return mapSession(try await rest.worktreeAction(
            sessionID: KimiScope.root(sessionID), action: action, body: body
        ))
    }

    func inspectWorktrees(server: RemoteServer, paths: [String]) async throws -> [KimiWorktreeInspection] {
        await ensureMetaLoaded()
        return try await rest.worktreeInspect(paths: paths)
    }

    func deleteSessionWithWorktree(
        server: RemoteServer, sessionID: String, removeWorktree: Bool, deleteBranch: Bool
    ) async throws -> String? {
        try await rest.deleteSession(
            id: KimiScope.root(sessionID), removeWorktree: removeWorktree, deleteBranch: deleteBranch
        )
    }

    func quotaCards(
        server: RemoteServer, pageSize: Int, pageToken: String?
    ) async throws -> KimiQuotaResetCardsPage {
        await ensureMetaLoaded()
        let gates = await rest.gates
        return try await usageService.listQuotaResetCards(
            kap: rest.httpClient, gates: gates, pageSize: pageSize, pageToken: pageToken
        )
    }

    func quotaEligibility(server: RemoteServer, cardID: String) async throws -> KimiQuotaCardEligibility {
        await ensureMetaLoaded()
        let gates = await rest.gates
        return try await usageService.quotaCardEligibility(
            kap: rest.httpClient, cardID: cardID, gates: gates
        )
    }

    func useQuotaCard(server: RemoteServer, cardID: String) async throws -> KimiQuotaResetUseResult {
        await ensureMetaLoaded()
        let gates = await rest.gates
        return try await usageService.useQuotaResetCard(
            kap: rest.httpClient, cardID: cardID, gates: gates
        )
    }

    func feedbackUpDown(
        server: RemoteServer, sessionID: String, turnID: String, rating: String, replyID: String?
    ) async throws -> Int {
        try await rest.feedbackCreateTurn(
            sessionID: KimiScope.root(sessionID), turnID: turnID, replyID: replyID, rating: rating
        )
    }

    func feedbackCancel(server: RemoteServer, feedbackID: Int) async throws {
        try await rest.feedbackCancel(id: feedbackID)
    }

    func feedbackDetails(
        server: RemoteServer, feedbackID: Int, reasons: [String], content: String
    ) async throws {
        try await rest.feedbackDetails(id: feedbackID, reasons: reasons, content: content)
    }

    func fetchKAPUsageSnapshot(server: RemoteServer) async throws -> KimiUsageSnapshot {
        do {
            return try await usageService.fetchKAP(using: rest)
        } catch is CancellationError {
            throw CancellationError()
        } catch let usageError as KimiUsageError {
            throw usageError
        } catch {
            throw KimiUsageError.mapped(from: error)
        }
    }

    func takeoverSession(server: RemoteServer, sessionID: String) async throws {
        try await rest.takeoverSession(sessionID: KimiScope.root(sessionID))
    }

    func stopSessionWithResult(
        server: RemoteServer, sessionID: String, includeBackground: Bool
    ) async throws -> Bool {
        let scope = KimiScope.split(sessionID)
        return try await rest.cancelSession(
            sessionID: scope.root,
            agentID: scope.agent != "main" ? scope.agent : nil,
            includeBackground: includeBackground
        )
    }

    // MARK: 设备管理（强制当前设备保护）

    private func deviceService() -> KimiDeviceService {
        KimiDeviceService(
            auth: auth,
            httpTransport: URLSessionKimiHTTPTransport(session: session)
        )
    }

    func listManagedDevices(server: RemoteServer) async throws -> KimiDeviceList {
        try await deviceService().listManagedDevices(using: rest)
    }

    func renameDevice(server: RemoteServer, id: String, alias: String) async throws {
        try await deviceService().renameDevice(id: id, alias: alias, using: rest)
    }

    func deactivateDevice(server: RemoteServer, id: String) async throws {
        try await deviceService().deactivateDevice(
            id: id, using: rest, currentDeviceID: server.deviceID, force: false
        )
    }

    func deleteDevice(server: RemoteServer, id: String) async throws {
        try await deviceService().deleteDevice(
            id: id, using: rest, currentDeviceID: server.deviceID, force: false
        )
    }

    func cloudDevices(server: RemoteServer) async throws -> KimiDeviceList {
        try await deviceService().devices()
    }
}
