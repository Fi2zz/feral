import Foundation
import KimiKit

/// KimiKit 模型 → Feral 共享 Remote 模型的纯映射层。
nonisolated enum KimiBridgeMapper {
    static func session(_ s: KimiSession) -> RemoteSession {
        let updated = s.updatedAt ?? s.createdAt ?? .distantPast
        let idleMs: Int64? = (s.updatedAt ?? s.createdAt).map { Int64($0.timeIntervalSince1970 * 1_000) }
        return RemoteSession(
            id: s.id,
            projectID: s.workspaceId ?? s.workspaceRoot ?? s.directory,
            title: s.title,
            directory: s.directory,
            updatedAt: updated,
            idleMilliseconds: idleMs,
            viewedMilliseconds: nil,
            model: s.metadata?["model"]?.stringValue,
            agent: nil,
            cost: nil,
            parentID: nil,
            activity: s.activity,
            pendingInteraction: s.pendingInteraction,
            lastTurnOutcome: s.lastTurnOutcome,
            lastPrompt: s.lastPrompt,
            worktreeStatus: s.worktree?.missing == true ? "missing" : s.worktree?.setup?.status,
            worktreeBranch: s.worktree?.branch,
            worktreePath: s.worktree?.path,
            worktreeFailureSummary: worktreeFailureSummary(s.worktree?.setup?.failure),
            worktreeDetail: s.worktree
        )
    }

    private static func worktreeFailureSummary(_ failure: KimiWorktreeFailure?) -> String? {
        guard let failure else { return nil }
        var text = failure.kind.isEmpty ? "工作树准备失败" : failure.kind
        if let files = failure.conflictFiles, !files.isEmpty {
            text += "（\(files.count) 个冲突文件）"
        }
        return text
    }

    static func project(_ ws: KimiWorkspace) -> RemoteProject {
        RemoteProject(
            id: ws.id,
            name: ws.name ?? URL(fileURLWithPath: ws.root).lastPathComponent,
            directory: ws.root
        )
    }

    static func model(_ model: KimiModel) -> RemoteModelInfo {
        RemoteModelInfo(
            providerID: model.provider,
            modelID: model.model,
            name: model.displayName ?? model.model,
            catalogID: model.model,
            contextLimit: model.maxContextSize,
            variants: model.thinkingSegments,
            explicitID: model.model,
            defaultEffort: model.defaultThinkingSegment
        )
    }

    static func mcpStatus(enabled: Bool?) -> String {
        enabled == false ? "disabled" : "configured"
    }

    static func toolStatus(_ status: String) -> RemoteTool.Status {
        switch status {
        case "succeeded": return .succeeded
        case "failed", "interrupted": return .failed
        default: return .running
        }
    }

    static func subagentInfo(
        vm: KimiToolViewModel,
        sourceItem: KimiItem?,
        rootSessionID: String?
    ) -> RemoteSubagentToolInfo? {
        if let sourceItem {
            let info = KimiSubagentSupport.info(for: sourceItem, sessionID: rootSessionID)
            guard info.isSubagentCall || !info.sessionIDs.isEmpty else { return nil }
            // 短标题优先 input.description；避免 K6 fallback 把长 prompt 当标题。
            let infoDescription = KimiScope.nonBlank(info.description)
            let shortDescription: String? = {
                if let infoDescription, infoDescription != KimiScope.nonBlank(info.prompt) {
                    return infoDescription
                }
                return KimiScope.nonBlank(vm.shortTitle) ?? infoDescription
            }()
            return RemoteSubagentToolInfo(
                sessionID: info.sessionIDs.first,
                agent: info.agent,
                description: shortDescription,
                sessionIDs: info.sessionIDs,
                itemSummaries: info.itemSummaries
            )
        }
        let isSub = RemoteTool(id: "", name: vm.name, status: .running, input: nil, output: nil).isSubagentCall
            || !vm.subagentRefs.isEmpty
        guard isSub else { return nil }
        let ids: [String]
        if !vm.subagentSessionIDs.isEmpty {
            ids = vm.subagentSessionIDs
        } else if let rootSessionID {
            ids = vm.subagentRefs.map { KimiSubagentKey.make(sessionID: rootSessionID, agentID: $0.agentId) }
        } else {
            ids = []
        }
        let summaries = vm.subagentItemSummaries.isEmpty
            ? vm.subagentRefs.map { $0.title ?? "" }
            : vm.subagentItemSummaries
        return RemoteSubagentToolInfo(
            sessionID: ids.first,
            agent: nil,
            description: vm.shortTitle ?? vm.detailPrompt,
            sessionIDs: ids,
            itemSummaries: summaries
        )
    }

    static func tool(
        from vm: KimiToolViewModel,
        rootSessionID: String?,
        sourceItem: KimiItem? = nil
    ) -> RemoteTool {
        let sub = subagentInfo(vm: vm, sourceItem: sourceItem, rootSessionID: rootSessionID)
        let input = KimiScope.nonBlank(vm.inputSummary) ?? vm.inputJSONText
        let stage = vm.stage ?? (vm.status == "awaiting_approval" ? "awaiting_approval" : nil)
        let note = vm.note ?? (vm.status == "interrupted" ? "已中断" : nil)
        return RemoteTool(
            id: vm.id,
            name: vm.name,
            status: toolStatus(vm.status),
            input: input,
            output: vm.outputText,
            diff: vm.diffText,
            files: vm.files,
            subagentSessionID: sub?.sessionID,
            subagentAgent: sub?.agent,
            subagentDescription: sub?.description,
            subagentSessionIDs: sub?.sessionIDs ?? [],
            subagentItemSummaries: sub?.itemSummaries ?? [],
            changedFiles: vm.changedFiles,
            errorText: vm.errorText,
            stage: stage,
            media: vm.media,
            note: note,
            mcpOAuthURL: vm.mcpOAuthURL,
            displayKind: vm.displayKind,
            writeContent: vm.writeContent,
            skillName: vm.skillName,
            skillArgs: vm.skillArgs,
            todoItems: vm.todoItems,
            planMarkdown: vm.planMarkdown,
            planReviewState: vm.planReviewState,
            progressTitle: vm.notifyUserTitle,
            fieldsJSON: vm.fieldsJSON,
            isInterrupted: vm.status == "interrupted",
            beforeText: vm.beforeText,
            afterText: vm.afterText
        )
    }

    static func messages(
        from turns: [KimiTurn], rootSessionID: String,
        agentRefOverrides: [String: [KimiAgentRef]]? = nil
    ) -> [RemoteMessage] {
        var effectiveTurns = turns
        if let overrides = agentRefOverrides, !overrides.isEmpty {
            for tIdx in effectiveTurns.indices {
                for iIdx in effectiveTurns[tIdx].items.indices {
                    let id = effectiveTurns[tIdx].items[iIdx].itemId ?? ""
                    if let refs = overrides[id] {
                        effectiveTurns[tIdx].items[iIdx].agentRefs = refs
                    }
                }
            }
        }
        let turns = effectiveTurns
        let messages = KimiTranscriptMapper.messages(from: turns)
        var endedAtMs: [String: Double] = [:]
        var startedAtMs: [String: Double] = [:]
        var itemsByID: [String: KimiItem] = [:]
        for turn in turns {
            if let ended = turn.endedAt { endedAtMs[turn.turnId] = ended.timeIntervalSince1970 * 1_000 }
            if let started = turn.startedAt { startedAtMs[turn.turnId] = started.timeIntervalSince1970 * 1_000 }
            for item in turn.items {
                if let itemId = item.itemId, !itemId.isEmpty { itemsByID[itemId] = item }
            }
        }
        return messages.map { msg in
            message(
                from: msg,
                rootSessionID: rootSessionID,
                turnEndedMs: endedAtMs[msg.turnID],
                turnStartedMs: startedAtMs[msg.turnID],
                itemsByID: itemsByID
            )
        }
    }

    static func message(
        from msg: KimiMessage,
        rootSessionID: String,
        turnEndedMs: Double? = nil,
        turnStartedMs: Double? = nil,
        itemsByID: [String: KimiItem] = [:]
    ) -> RemoteMessage {
        let role: RemoteRole
        if msg.kindHint == "notify_user" {
            role = .system
        } else {
            switch msg.role {
            case "user": role = .user
            case "assistant": role = .assistant
            default: role = .system
            }
        }

        var seenToolIDs: Set<String> = []
        let tools: [RemoteTool] = msg.toolCalls.compactMap { vm in
            guard seenToolIDs.insert(vm.id).inserted else { return nil }
            return tool(from: vm, rootSessionID: rootSessionID, sourceItem: itemsByID[vm.id])
        }

        let images: [RemoteImage] = msg.attachments.enumerated().compactMap { index, att in
            let kind = att.kind.lowercased()
            guard kind == "image" || kind.isEmpty else { return nil }
            let imgID = "\(msg.id):image:\(att.ordinal ?? index)"
            let mime = KimiAttachmentMIME.infer(
                kind: "image", name: att.name, explicit: att.mediaType, url: att.url
            )
            // 有内联 data URL 时直接解码展示；只有 fileId 时才走带鉴权懒加载。
            if let url = att.url,
               let payload = KimiAttachmentMIME.base64Payload(fromDataURL: url),
               let data = Data(base64Encoded: payload, options: .ignoreUnknownCharacters),
               !data.isEmpty {
                return RemoteImage(id: imgID, data: data, mime: mime, name: att.name)
            }
            if let fileID = att.fileId, !fileID.isEmpty {
                return RemoteImage(
                    id: imgID,
                    remote: RemoteImageRef(
                        sessionID: rootSessionID, fileID: fileID, mime: mime, name: att.name
                    )
                )
            }
            return nil
        }

        let files: [RemoteFileReference] = msg.attachmentFiles.map { ref in
            let mime = ref.mime.isEmpty
                ? KimiAttachmentMIME.infer(kind: ref.kind, name: ref.name)
                : ref.mime
            return RemoteFileReference(
                name: ref.name,
                mime: mime,
                path: ref.path ?? "",
                fileID: ref.fileID,
                byteCount: ref.size.map { Int(clamping: $0) }
            )
        }

        let createdMs = msg.createdAt.map { $0.timeIntervalSince1970 * 1_000 }
        let completedMs: Double? = {
            guard role == .assistant else { return nil }
            if let completedAt = msg.completedAt {
                return completedAt.timeIntervalSince1970 * 1_000
            }
            guard !msg.isStreaming else { return nil }
            return turnEndedMs ?? createdMs ?? Date().timeIntervalSince1970 * 1_000
        }()

        return RemoteMessage(
            id: msg.id,
            role: role,
            text: msg.text,
            reasoning: msg.reasoning.joined(separator: "\n\n"),
            tools: tools,
            status: .sent,
            images: images,
            files: files,
            model: msg.modelName.map { RemoteMessageModel(providerID: nil, modelID: $0, catalogID: $0) },
            agent: nil,
            durationMilliseconds: msg.durationMs.map(Int64.init),
            createdMilliseconds: role == .assistant ? (turnStartedMs ?? createdMs) : nil,
            completedMilliseconds: completedMs,
            promptIDs: msg.promptIDs,
            sourceTurnID: msg.turnID,
            turnNumber: msg.turnNumber,
            ordinal: msg.ordinal,
            kindHint: msg.kindHint,
            badges: msg.badges,
            skillBadge: msg.skillBadge,
            progressTitle: msg.progressTitle,
            severity: msg.severity,
            previewText: msg.previewText,
            summaryMarkdown: msg.summaryMarkdown,
            tokenUsageText: tokenUsageText(msg.usage),
            canUndo: msg.canUndo,
            reasoningDurationMilliseconds: msg.reasoningDurationMs.map { Int64($0.rounded()) }
        )
    }

    static func tokenUsageText(_ usage: KimiTokenUsage?) -> String? {
        RemoteTokenUsageFormatter.text(for: usage)
    }

    /// 单 turn 内按 K6 `KimiTranscriptMapper` 相同分段与 uniqueID 规则求某 item 所在主 step 的 `KimiMessage.id`。
    /// 不做任何 JSON 编码，供流式 `.textDelta`/`.reasoningDelta`/`.tool` 使用，保证与 `.snapshot` 的 id 完全一致。
    /// 注意与 mapper 对齐：同一 baseID 被 `user`/`system`/`notification` 拆成多段时，第 2 段起使用
    /// `"\(baseID)#chunk\(chunk.sequence)"`（结构 chunk 序号，稳定不漂移）；NotifyUser 卡用
    /// `"\(turnID):notify:\(chunk.sequence)"`（同 chunk 第 2 张起再追加 `":\(index)"`）。
    static func stepMessageID(turn: KimiTurn, itemID: String) -> String? {
        guard !itemID.isEmpty else { return nil }

        struct StepChunk {
            var stepIndex: Int?
            var sequence: Int
            var items: [KimiItem]
        }
        enum Segment {
            case user(KimiItem, Int)
            case step(StepChunk)
            case system(KimiItem, Int)
            case notification(KimiItem, Int)
        }

        var segments: [Segment] = []
        var current: StepChunk?
        var nextStepSeq = 0
        for (index, item) in turn.items.enumerated() {
            switch item.type {
            case "reasoning", "assistant_message", "tool_call":
                if var chunk = current {
                    if let step = item.stepIndex {
                        if chunk.stepIndex == nil {
                            chunk.stepIndex = step
                            chunk.items.append(item)
                            current = chunk
                        } else if chunk.stepIndex == step {
                            chunk.items.append(item)
                            current = chunk
                        } else {
                            segments.append(.step(chunk))
                            current = StepChunk(stepIndex: step, sequence: nextStepSeq, items: [item])
                            nextStepSeq += 1
                        }
                    } else {
                        chunk.items.append(item)
                        current = chunk
                    }
                } else {
                    current = StepChunk(stepIndex: item.stepIndex, sequence: nextStepSeq, items: [item])
                    nextStepSeq += 1
                }
            case "user_message":
                if let chunk = current { segments.append(.step(chunk)); current = nil }
                segments.append(.user(item, index))
            case "system":
                if let chunk = current { segments.append(.step(chunk)); current = nil }
                segments.append(.system(item, index))
            case "notification":
                if let chunk = current { segments.append(.step(chunk)); current = nil }
                segments.append(.notification(item, index))
            default:
                continue
            }
        }
        if let chunk = current { segments.append(.step(chunk)) }

        var usedIDs: Set<String> = []
        func uniqueID(_ base: String) -> String {
            let safe = base.isEmpty ? "message" : base
            if usedIDs.insert(safe).inserted { return safe }
            var counter = 1
            while true {
                let candidate = "\(safe)#\(counter)"
                if usedIDs.insert(candidate).inserted { return candidate }
                counter += 1
            }
        }
        var stepChunkOccurrencesByBaseID: [String: Int] = [:]

        for segment in segments {
            switch segment {
            case let .step(chunk):
                let stepKey = chunk.stepIndex.map(String.init) ?? String(turn.ordinal)
                let baseID = "\(turn.turnId):step:\(stepKey)"
                let chunkIndex = stepChunkOccurrencesByBaseID[baseID, default: 0]
                stepChunkOccurrencesByBaseID[baseID] = chunkIndex + 1
                var hasText = false
                var hasReasoning = false
                var hasTool = false
                var notifyCount = 0
                for item in chunk.items {
                    switch item.type {
                    case "reasoning":
                        if let t = item.text, !t.isEmpty { hasReasoning = true }
                    case "assistant_message":
                        if let t = item.text, !t.isEmpty { hasText = true }
                    case "tool_call":
                        if isNotifyProgressItem(item) { notifyCount += 1 } else { hasTool = true }
                    default:
                        break
                    }
                }
                if hasText || hasReasoning || hasTool {
                    let mainBaseID = chunkIndex == 0 ? baseID : "\(baseID)#chunk\(chunk.sequence)"
                    let mainID = uniqueID(mainBaseID)
                    if chunk.items.contains(where: { $0.itemId == itemID }) {
                        return mainID
                    }
                }
                for i in 0..<notifyCount {
                    let notifyBaseID = i == 0
                        ? "\(turn.turnId):notify:\(chunk.sequence)"
                        : "\(turn.turnId):notify:\(chunk.sequence):\(i)"
                    _ = uniqueID(notifyBaseID)
                }
            case let .user(item, index):
                let base = item.itemId.flatMap { KimiScope.nonBlank($0) } ?? "\(turn.turnId):user:\(index)"
                _ = uniqueID(base)
            case let .system(item, index):
                let base = item.itemId.flatMap { KimiScope.nonBlank($0) } ?? "\(turn.turnId):system:\(index)"
                _ = uniqueID(base)
            case let .notification(item, index):
                let base = item.itemId.flatMap { KimiScope.nonBlank($0) } ?? "\(turn.turnId):notification:\(index)"
                _ = uniqueID(base)
            }
        }
        return nil
    }

    private static func isNotifyProgressItem(_ item: KimiItem) -> Bool {
        guard item.name?.lowercased() == "notifyuser" else { return false }
        if item.outcome?.lowercased() == "failed" || item.status?.lowercased() == "failed"
            || item.outcome?.lowercased() == "interrupted" || item.status?.lowercased() == "interrupted" {
            return false
        }
        let message = KimiScope.nonBlank(item.input?["message"]?.stringValue)
            ?? KimiScope.nonBlank(item.input?["body"]?.stringValue)
        guard message != nil else { return false }
        let trimmedOutput = item.output?.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmedOutput == nil || trimmedOutput?.isEmpty == true
            || trimmedOutput == KimiToolPresenter.notifyUserReceipt
            || item.outcome == "completed" || item.status == "ended"
    }
}
