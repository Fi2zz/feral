import Foundation

/// 把 KAP turns 映射为可渲染的 `KimiMessage` 列表（纯函数）。
/// 粒度：每个 `user_message` 一条 user/系统分隔行；连续 `reasoning`/`assistant_message`/`tool_call`
/// 按 `step_index`（无 `step_index` 归入当前连续块）聚合成一个 assistant 消息；`system`/`notification` 独立成行。
public enum KimiTranscriptMapper {
    public static func messages(from turns: [KimiTurn]) -> [KimiMessage] {
        var usedIDs: Set<String> = []
        var usedToolIDs: Set<String> = []
        let orderedTurns = turns.sorted { lhs, rhs in
            if lhs.ordinal != rhs.ordinal { return lhs.ordinal < rhs.ordinal }
            return lhs.turnId < rhs.turnId
        }
        var result: [KimiMessage] = []
        for turn in orderedTurns {
            var rows = mapTurn(turn, usedIDs: &usedIDs)
            annotate(rows: &rows, turn: turn)
            deduplicateToolIDs(in: &rows, usedToolIDs: &usedToolIDs)
            result.append(contentsOf: rows)
        }
        return result
    }

    /// 为映射结果填充 `completedAt`（ended turn 保证非 nil）与块级 `isBlockStreaming`。
    private static func annotate(rows: inout [KimiMessage], turn: KimiTurn) {
        var itemsByID: [String: KimiItem] = [:]
        for item in turn.items {
            if let id = item.itemId, !id.isEmpty, itemsByID[id] == nil {
                itemsByID[id] = item
            }
        }
        let turnMaxItemEnd = turn.items.compactMap(\.endedAt).max()
        let closedStatuses: Set<String> = [
            "ended", "completed", "succeeded", "success", "failed", "cancelled", "canceled",
            "denied", "killed", "timed_out", "lost", "interrupted",
        ]
        for idx in rows.indices {
            let blockItems = rows[idx].itemIDs.compactMap { itemsByID[$0] }
            if turn.status == "ended" {
                let blockMaxEnd = blockItems.compactMap(\.endedAt).max()
                rows[idx].completedAt = turn.endedAt
                    ?? blockMaxEnd
                    ?? turnMaxItemEnd
                    ?? turn.startedAt
                    ?? rows[idx].createdAt
                    ?? Date(timeIntervalSince1970: 0)
            } else {
                rows[idx].completedAt = nil
            }
            if turn.status == "running" {
                if blockItems.isEmpty {
                    rows[idx].isBlockStreaming = true
                } else {
                    rows[idx].isBlockStreaming = blockItems.contains { item in
                        if item.endedAt != nil { return false }
                        guard let rawStatus = item.status?.lowercased(), !rawStatus.isEmpty else { return true }
                        return !closedStatuses.contains(rawStatus)
                    }
                }
            } else {
                rows[idx].isBlockStreaming = false
            }
        }
    }

    /// 工具视图模型 id 全局去重：重复 id 追加 `#2` / `#3` 后缀，保证 ForEach 不因重复 id 崩溃。
    private static func deduplicateToolIDs(in rows: inout [KimiMessage], usedToolIDs: inout Set<String>) {
        for rowIdx in rows.indices {
            for toolIdx in rows[rowIdx].toolCalls.indices {
                let base = rows[rowIdx].toolCalls[toolIdx].id
                let safeBase = base.isEmpty ? "tool" : base
                if usedToolIDs.insert(safeBase).inserted {
                    if safeBase != base { rows[rowIdx].toolCalls[toolIdx].id = safeBase }
                    continue
                }
                var counter = 2
                while true {
                    let candidate = "\(safeBase)#\(counter)"
                    if usedToolIDs.insert(candidate).inserted {
                        rows[rowIdx].toolCalls[toolIdx].id = candidate
                        break
                    }
                    counter += 1
                }
            }
        }
    }

    // MARK: - Segments

    private struct StepChunk {
        var stepIndex: Int?
        var sequence: Int
        var items: [KimiItem]
    }

    private enum Segment {
        case user(KimiItem, Int)
        case step(StepChunk)
        case system(KimiItem, Int)
        case notification(KimiItem, Int)
    }

    private static func mapTurn(_ turn: KimiTurn, usedIDs: inout Set<String>) -> [KimiMessage] {
        // 空 items 失败轮（hook 拦截 / 启动即失败）：合成错误卡，绝不凭空消失
        if turn.items.isEmpty {
            if turn.outcome == "failed" || turn.error != nil {
                return [makeTurnErrorMessage(turn: turn, suffix: "empty", usedIDs: &usedIDs)]
            }
            return []
        }

        var segments: [Segment] = []
        var currentStep: StepChunk?
        var nextStepSeq = 0

        for (index, item) in turn.items.enumerated() {
            switch item.type {
            case "reasoning", "assistant_message", "tool_call":
                if var chunk = currentStep {
                    if let step = item.stepIndex {
                        if chunk.stepIndex == nil {
                            chunk.stepIndex = step
                            chunk.items.append(item)
                            currentStep = chunk
                        } else if chunk.stepIndex == step {
                            chunk.items.append(item)
                            currentStep = chunk
                        } else {
                            segments.append(.step(chunk))
                            currentStep = StepChunk(stepIndex: step, sequence: nextStepSeq, items: [item])
                            nextStepSeq += 1
                        }
                    } else {
                        chunk.items.append(item)
                        currentStep = chunk
                    }
                } else {
                    currentStep = StepChunk(stepIndex: item.stepIndex, sequence: nextStepSeq, items: [item])
                    nextStepSeq += 1
                }

            case "user_message":
                if let chunk = currentStep {
                    segments.append(.step(chunk))
                    currentStep = nil
                }
                segments.append(.user(item, index))

            case "system":
                if let chunk = currentStep {
                    segments.append(.step(chunk))
                    currentStep = nil
                }
                segments.append(.system(item, index))

            case "notification":
                if let chunk = currentStep {
                    segments.append(.step(chunk))
                    currentStep = nil
                }
                segments.append(.notification(item, index))

            default:
                continue
            }
        }
        if let chunk = currentStep {
            segments.append(.step(chunk))
        }

        var rows: [KimiMessage] = []
        var stepChunkOccurrencesByBaseID: [String: Int] = [:]
        for segment in segments {
            switch segment {
            case let .user(item, index):
                rows.append(mapUserItem(item, index: index, turn: turn, usedIDs: &usedIDs))
            case let .step(chunk):
                let baseID = stepBaseID(turn: turn, chunk: chunk)
                let chunkIndex = stepChunkOccurrencesByBaseID[baseID, default: 0]
                stepChunkOccurrencesByBaseID[baseID] = chunkIndex + 1
                rows.append(contentsOf: mapStepChunk(
                    chunk, turn: turn, baseID: baseID, chunkIndex: chunkIndex, usedIDs: &usedIDs
                ))
            case let .system(item, index):
                rows.append(mapSystemItem(item, index: index, turn: turn, usedIDs: &usedIDs))
            case let .notification(item, index):
                rows.append(mapNotificationItem(item, index: index, turn: turn, usedIDs: &usedIDs))
            }
        }

        // 非空 failed turn 带错误信息：在末尾追加错误行让原因可见
        if turn.outcome == "failed", turn.error != nil {
            rows.append(makeTurnErrorMessage(turn: turn, suffix: "tail", usedIDs: &usedIDs))
        }
        return rows
    }

    private static func makeTurnErrorMessage(
        turn: KimiTurn,
        suffix: String,
        usedIDs: inout Set<String>
    ) -> KimiMessage {
        var badges: [String] = []
        if turn.endReason == "blocked" {
            badges.append("已被 Hook 拦截")
        }
        let id = uniqueID("\(turn.turnId):error:\(suffix)", usedIDs: &usedIDs)
        return KimiMessage(
            id: id,
            turnID: turn.turnId,
            turnNumber: turn.turnNumber,
            ordinal: turn.ordinal,
            role: "error",
            text: turn.error?.message ?? "本轮执行失败",
            createdAt: turn.startedAt,
            isStreaming: turn.status == "running",
            outcome: turn.outcome,
            endReason: turn.endReason,
            badges: badges,
            kindHint: "error",
            severity: "error",
            isFailed: true,
            canUndo: false,
            promptIDs: turn.promptIds ?? [],
            continuation: turn.continuation,
            durationMs: turn.durationMs
        )
    }

    // MARK: - Step chunk

    private static func stepBaseID(turn: KimiTurn, chunk: StepChunk) -> String {
        let stepKey = chunk.stepIndex.map(String.init) ?? String(turn.ordinal)
        return "\(turn.turnId):step:\(stepKey)"
    }

    private static func mapStepChunk(
        _ chunk: StepChunk,
        turn: KimiTurn,
        baseID: String,
        chunkIndex: Int,
        usedIDs: inout Set<String>
    ) -> [KimiMessage] {
        var reasoning: [String] = []
        var reasoningDurationMs: Double?
        var textParts: [String] = []
        var tools: [KimiToolViewModel] = []
        var itemIDs: [String] = []
        var promptIDs: [String] = []
        var modelName: String?
        var usage: KimiTokenUsage?
        var createdAt: Date?
        var progressCards: [(title: String?, message: String, itemID: String?, model: String?)] = []

        for item in chunk.items {
            if let itemId = item.itemId, !itemId.isEmpty, !itemIDs.contains(itemId) {
                itemIDs.append(itemId)
            }
            if let pids = item.promptIds {
                for pid in pids where !promptIDs.contains(pid) {
                    promptIDs.append(pid)
                }
            }
            if modelName == nil, let model = nonEmpty(item.debug?.model) {
                modelName = model
            }
            if usage == nil, let u = item.debug?.usage {
                usage = u
            }
            if createdAt == nil {
                createdAt = item.createdAt ?? item.startedAt
            }

            switch item.type {
            case "reasoning":
                if let text = item.text, !text.isEmpty {
                    reasoning.append(text)
                }
                if reasoningDurationMs == nil || item.durationMs != nil {
                    reasoningDurationMs = item.durationMs ?? reasoningDurationMs
                }
            case "assistant_message":
                if let text = item.text, !text.isEmpty {
                    textParts.append(text)
                }
            case "tool_call":
                let vm = KimiToolPresenter.viewModel(from: item)
                if shouldRenderNotifyProgress(item: item, vm: vm) {
                    let message = vm.notifyUserMessage ?? ""
                    progressCards.append((vm.notifyUserTitle, message, item.itemId, item.debug?.model))
                } else {
                    tools.append(vm)
                }
            default:
                break
            }
        }

        // 仅当同一 baseID 被拆成多段时加后缀；后缀用 chunk 的结构序号（StepChunk.sequence），
        // 只取决于 item 顺序与切分位置，不受前段是否仅 NotifyUser 卡影响。
        let mainBaseID = chunkIndex == 0 ? baseID : "\(baseID)#chunk\(chunk.sequence)"
        let joinedText = textParts.joined(separator: "\n\n")
        var rows: [KimiMessage] = []

        if !joinedText.isEmpty || !reasoning.isEmpty || !tools.isEmpty {
            rows.append(KimiMessage(
                id: uniqueID(mainBaseID, usedIDs: &usedIDs),
                turnID: turn.turnId,
                turnNumber: turn.turnNumber,
                ordinal: turn.ordinal,
                role: "assistant",
                text: joinedText,
                reasoning: reasoning,
                reasoningDurationMs: reasoningDurationMs,
                modelName: modelName,
                usage: turn.usage ?? usage,
                createdAt: createdAt ?? turn.startedAt,
                isStreaming: turn.status == "running",
                outcome: turn.outcome,
                endReason: turn.endReason,
                toolCalls: tools,
                itemIDs: itemIDs,
                kindHint: "normal",
                isFailed: false,
                canUndo: false,
                promptIDs: promptIDs,
                continuation: turn.continuation,
                durationMs: turn.durationMs
            ))
        }

        for (index, card) in progressCards.enumerated() {
            let notifyBaseID = index == 0
                ? "\(turn.turnId):notify:\(chunk.sequence)"
                : "\(turn.turnId):notify:\(chunk.sequence):\(index)"
            rows.append(KimiMessage(
                id: uniqueID(notifyBaseID, usedIDs: &usedIDs),
                turnID: turn.turnId,
                turnNumber: turn.turnNumber,
                ordinal: turn.ordinal,
                role: "system",
                text: card.message,
                modelName: nonEmpty(card.model) ?? modelName,
                createdAt: createdAt ?? turn.startedAt,
                isStreaming: turn.status == "running",
                outcome: turn.outcome,
                endReason: turn.endReason,
                itemIDs: [card.itemID].compactMap { $0 },
                kindHint: "notify_user",
                severity: "info",
                isFailed: false,
                canUndo: false,
                progressTitle: card.title,
                continuation: turn.continuation
            ))
        }
        return rows
    }

    private static func shouldRenderNotifyProgress(item: KimiItem, vm: KimiToolViewModel) -> Bool {
        guard vm.notifyUserMessage != nil, vm.status != "failed", vm.status != "interrupted" else { return false }
        let trimmedOutput = item.output?.trimmingCharacters(in: .whitespacesAndNewlines)
        let receiptOrEmptyOrNormal = trimmedOutput == nil
            || trimmedOutput?.isEmpty == true
            || trimmedOutput == KimiToolPresenter.notifyUserReceipt
            || vm.status == "succeeded"
        return receiptOrEmptyOrNormal
    }

    // MARK: - User message

    private static func mapUserItem(
        _ item: KimiItem,
        index: Int,
        turn: KimiTurn,
        usedIDs: inout Set<String>
    ) -> KimiMessage {
        let originKind: String = {
            guard let raw = item.origin?.kind, !raw.isEmpty else { return "user" }
            return raw
        }()

        let (images, files) = splitAttachments(item: item, index: index)
        let baseCanUndo = turn.kind == "agent"
            && item.placement == "opener"
            && ["user", "skill", "plugin_command"].contains(originKind)
        let fallbackID = item.itemId.flatMap { nonEmpty($0) } ?? "\(turn.turnId):user:\(index)"
        let promptIDs = item.promptIds ?? []
        let skillsBadges = skillBadges(from: item.skills)
        let mediaItems = (item.media ?? []).map { KimiToolMediaItem(from: $0) }

        func appendSteerBadge(_ badges: inout [String]) {
            if item.placement == "steer", !badges.contains("插话") {
                badges.append("插话")
            }
        }

        var message: KimiMessage

        switch originKind {
        case "goal":
            if nonEmpty(item.text) == nil {
                message = KimiMessage(
                    id: uniqueID(fallbackID, usedIDs: &usedIDs),
                    turnID: turn.turnId,
                    turnNumber: turn.turnNumber,
                    ordinal: turn.ordinal,
                    role: "system",
                    text: "目标续跑",
                    createdAt: item.createdAt ?? turn.startedAt,
                    isStreaming: turn.status == "running",
                    outcome: turn.outcome,
                    endReason: turn.endReason,
                    badges: ["目标续跑"],
                    attachments: images,
                    media: mediaItems,
                    attachmentFiles: files,
                    itemIDs: [item.itemId].compactMap { $0 },
                    kindHint: "goal_continuation",
                    severity: "info",
                    isFailed: false,
                    canUndo: false,
                    promptIDs: promptIDs,
                    continuation: turn.continuation
                )
            } else {
                message = KimiMessage(
                    id: uniqueID(fallbackID, usedIDs: &usedIDs),
                    turnID: turn.turnId,
                    turnNumber: turn.turnNumber,
                    ordinal: turn.ordinal,
                    role: "user",
                    text: item.text ?? "",
                    createdAt: item.createdAt ?? turn.startedAt,
                    isStreaming: turn.status == "running",
                    outcome: turn.outcome,
                    endReason: turn.endReason,
                    badges: ["目标"],
                    attachments: images,
                    media: mediaItems,
                    attachmentFiles: files,
                    itemIDs: [item.itemId].compactMap { $0 },
                    kindHint: "normal",
                    isFailed: false,
                    canUndo: false,
                    promptIDs: promptIDs,
                    continuation: turn.continuation
                )
            }

        case "skill":
            let name = nonEmpty(item.origin?.name)
            let text = nonEmpty(item.origin?.args) ?? "/\(name ?? "skill")"
            var badges = name.map { ["Skill · \($0)"] } ?? ["Skill"]
            for b in skillsBadges where !badges.contains(b) { badges.append(b) }
            message = KimiMessage(
                id: uniqueID(fallbackID, usedIDs: &usedIDs),
                turnID: turn.turnId,
                turnNumber: turn.turnNumber,
                ordinal: turn.ordinal,
                role: "user",
                text: text,
                createdAt: item.createdAt ?? turn.startedAt,
                isStreaming: turn.status == "running",
                outcome: turn.outcome,
                endReason: turn.endReason,
                badges: badges,
                skillBadge: name,
                attachments: images,
                media: mediaItems,
                attachmentFiles: files,
                itemIDs: [item.itemId].compactMap { $0 },
                kindHint: "normal",
                isFailed: false,
                canUndo: baseCanUndo,
                promptIDs: promptIDs,
                continuation: turn.continuation
            )

        case "plugin_command":
            let rawCommand = nonEmpty(item.origin?.command)
            let text = nonEmpty(item.origin?.args)
                ?? rawCommand.map { "/\($0)" }
                ?? "（插件命令）"
            let badgeCommand = rawCommand ?? "command"
            var badges = ["/\(badgeCommand)"]
            for b in skillsBadges where !badges.contains(b) { badges.append(b) }
            message = KimiMessage(
                id: uniqueID(fallbackID, usedIDs: &usedIDs),
                turnID: turn.turnId,
                turnNumber: turn.turnNumber,
                ordinal: turn.ordinal,
                role: "user",
                text: text,
                createdAt: item.createdAt ?? turn.startedAt,
                isStreaming: turn.status == "running",
                outcome: turn.outcome,
                endReason: turn.endReason,
                badges: badges,
                attachments: images,
                media: mediaItems,
                attachmentFiles: files,
                itemIDs: [item.itemId].compactMap { $0 },
                kindHint: "normal",
                isFailed: false,
                canUndo: baseCanUndo,
                promptIDs: promptIDs,
                continuation: turn.continuation
            )

        case "cron":
            var badges = ["定时任务"]
            if let schedule = nonEmpty(item.origin?.schedule) {
                badges.append("定时 · \(schedule)")
            }
            if item.origin?.recurring == true {
                badges.append("周期")
            }
            if let count = item.origin?.coalescedCount, count > 1 {
                badges.append("合并触发 ×\(count)")
            }
            if item.origin?.stale == true {
                badges.append("7 天到期提醒")
            }
            message = KimiMessage(
                id: uniqueID(fallbackID, usedIDs: &usedIDs),
                turnID: turn.turnId,
                turnNumber: turn.turnNumber,
                ordinal: turn.ordinal,
                role: "system",
                text: item.text ?? "",
                createdAt: item.createdAt ?? turn.startedAt,
                isStreaming: turn.status == "running",
                outcome: turn.outcome,
                endReason: turn.endReason,
                badges: badges,
                attachments: images,
                media: mediaItems,
                attachmentFiles: files,
                itemIDs: [item.itemId].compactMap { $0 },
                kindHint: "cron",
                severity: "info",
                isFailed: false,
                canUndo: false,
                promptIDs: promptIDs,
                continuation: turn.continuation
            )

        case "hook":
            var badges = ["Hook"]
            appendSteerBadge(&badges)
            message = KimiMessage(
                id: uniqueID(fallbackID, usedIDs: &usedIDs),
                turnID: turn.turnId,
                turnNumber: turn.turnNumber,
                ordinal: turn.ordinal,
                role: "user",
                text: item.text ?? "",
                createdAt: item.createdAt ?? turn.startedAt,
                isStreaming: turn.status == "running",
                outcome: turn.outcome,
                endReason: turn.endReason,
                badges: badges,
                attachments: images,
                media: mediaItems,
                attachmentFiles: files,
                itemIDs: [item.itemId].compactMap { $0 },
                kindHint: "normal",
                isFailed: false,
                canUndo: false,
                promptIDs: promptIDs,
                continuation: turn.continuation
            )

        case "retry":
            var badges = ["重试"]
            appendSteerBadge(&badges)
            message = KimiMessage(
                id: uniqueID(fallbackID, usedIDs: &usedIDs),
                turnID: turn.turnId,
                turnNumber: turn.turnNumber,
                ordinal: turn.ordinal,
                role: "user",
                text: item.text ?? "",
                createdAt: item.createdAt ?? turn.startedAt,
                isStreaming: turn.status == "running",
                outcome: turn.outcome,
                endReason: turn.endReason,
                badges: badges,
                attachments: images,
                media: mediaItems,
                attachmentFiles: files,
                itemIDs: [item.itemId].compactMap { $0 },
                kindHint: "normal",
                isFailed: false,
                canUndo: false,
                promptIDs: promptIDs,
                continuation: turn.continuation
            )

        case "system":
            var badges = ["系统"]
            appendSteerBadge(&badges)
            message = KimiMessage(
                id: uniqueID(fallbackID, usedIDs: &usedIDs),
                turnID: turn.turnId,
                turnNumber: turn.turnNumber,
                ordinal: turn.ordinal,
                role: "user",
                text: item.text ?? "",
                createdAt: item.createdAt ?? turn.startedAt,
                isStreaming: turn.status == "running",
                outcome: turn.outcome,
                endReason: turn.endReason,
                badges: badges,
                attachments: images,
                media: mediaItems,
                attachmentFiles: files,
                itemIDs: [item.itemId].compactMap { $0 },
                kindHint: "normal",
                isFailed: false,
                canUndo: false,
                promptIDs: promptIDs,
                continuation: turn.continuation
            )

        default:
            var badges: [String] = []
            appendSteerBadge(&badges)
            for b in skillsBadges where !badges.contains(b) { badges.append(b) }
            let skillBadge = item.skills?.compactMap { nonEmpty($0.name) }.first
            message = KimiMessage(
                id: uniqueID(fallbackID, usedIDs: &usedIDs),
                turnID: turn.turnId,
                turnNumber: turn.turnNumber,
                ordinal: turn.ordinal,
                role: "user",
                text: item.text ?? "",
                createdAt: item.createdAt ?? turn.startedAt,
                isStreaming: turn.status == "running",
                outcome: turn.outcome,
                endReason: turn.endReason,
                badges: badges,
                skillBadge: skillBadge,
                attachments: images,
                media: mediaItems,
                attachmentFiles: files,
                itemIDs: [item.itemId].compactMap { $0 },
                kindHint: "normal",
                isFailed: false,
                canUndo: baseCanUndo,
                promptIDs: promptIDs,
                continuation: turn.continuation
            )
        }

        return message
    }

    private static func skillBadges(from skills: [KimiSkillRef]?) -> [String] {
        var out: [String] = []
        for skill in skills ?? [] {
            guard let name = nonEmpty(skill.name) else { continue }
            let badge = "Skill · \(name)"
            if !out.contains(badge) { out.append(badge) }
        }
        return out
    }

    private static func splitAttachments(
        item: KimiItem,
        index: Int
    ) -> ([KimiAttachment], [KimiFileAttachmentRef]) {
        let attachments = item.attachments ?? []
        var images: [KimiAttachment] = []
        var files: [KimiFileAttachmentRef] = []
        var usedFileIDs: Set<String> = []

        let metadataPaths: [(name: String?, path: String?)] = {
            guard let arr = item.metadata?["feral_file_paths"]?.arrayValue else { return [] }
            return arr.map { ($0["name"]?.stringValue, $0["path"]?.stringValue) }
        }()

        var nonImagePosition = 0
        for (offset, att) in attachments.enumerated() {
            if att.kind == "image" {
                images.append(KimiAttachment(
                    kind: att.kind,
                    fileId: att.fileId,
                    url: att.url,
                    name: att.name,
                    mediaType: KimiAttachmentMIME.infer(kind: "image", name: att.name, explicit: att.mediaType, url: att.url),
                    size: att.size,
                    ordinal: att.ordinal ?? offset
                ))
            } else {
                let filePosition = nonImagePosition
                nonImagePosition += 1
                let lowerKind = att.kind.lowercased()
                let chipKind = lowerKind == "video" ? "video" : (lowerKind == "audio" ? "audio" : "file")
                let fileID = nonEmpty(att.fileId)
                let matchedPath: String? = {
                    if let fileName = att.name,
                       let hit = metadataPaths.first(where: { $0.name == fileName })?.path {
                        return hit
                    }
                    if filePosition < metadataPaths.count, let path = metadataPaths[filePosition].path {
                        return path
                    }
                    if let url = att.url, url.hasPrefix("/") { return url }
                    return nil
                }()
                let name = nonEmpty(att.name) ?? fileID ?? matchedPath.map { ($0 as NSString).lastPathComponent } ?? "附件"
                let baseID: String
                if let fileID {
                    baseID = fileID
                } else if let matchedPath {
                    baseID = matchedPath
                } else {
                    baseID = "\(name)#\(index)-\(offset)"
                }
                var finalID = baseID
                var counter = 1
                while usedFileIDs.contains(finalID) {
                    finalID = "\(baseID):\(counter)"
                    counter += 1
                }
                usedFileIDs.insert(finalID)

                files.append(KimiFileAttachmentRef(
                    id: finalID,
                    name: name,
                    fileID: att.fileId,
                    path: matchedPath,
                    mime: KimiAttachmentMIME.infer(kind: chipKind, name: att.name, explicit: att.mediaType, url: att.url),
                    size: att.size,
                    kind: chipKind
                ))
            }
        }
        return (images, files)
    }

    // MARK: - System / Notification

    private static func mapSystemItem(
        _ item: KimiItem,
        index: Int,
        turn: KimiTurn,
        usedIDs: inout Set<String>
    ) -> KimiMessage {
        let fallbackID = item.itemId.flatMap { nonEmpty($0) } ?? "\(turn.turnId):system:\(index)"
        let itemIDs = [item.itemId].compactMap { $0 }

        if item.kind == "compaction" {
            let isFailure = item.outcome == "failed"
                || (item.outcome == nil && (item.status == "failed" || item.errorMessage != nil))
            if isFailure {
                let reason = nonEmpty(item.errorInfo?.message) ?? nonEmpty(item.errorText) ?? "未知原因"
                return KimiMessage(
                    id: uniqueID(fallbackID, usedIDs: &usedIDs),
                    turnID: turn.turnId,
                    turnNumber: turn.turnNumber,
                    ordinal: turn.ordinal,
                    role: "system",
                    text: "上下文压缩失败：\(reason)",
                    createdAt: item.createdAt ?? turn.startedAt,
                    isStreaming: turn.status == "running",
                    outcome: turn.outcome,
                    endReason: turn.endReason,
                    badges: ["压缩失败"],
                    itemIDs: itemIDs,
                    kindHint: "compaction",
                    severity: "error",
                    isFailed: true,
                    canUndo: false,
                    continuation: turn.continuation
                )
            }
            let triggerLabel = item.trigger == "auto" ? "自动" : "手动"
            var text = "上下文已压缩（\(triggerLabel)）"
            if let before = item.tokensBefore, let after = item.tokensAfter {
                text += " · \(before) → \(after) tokens"
            }
            return KimiMessage(
                id: uniqueID(fallbackID, usedIDs: &usedIDs),
                turnID: turn.turnId,
                turnNumber: turn.turnNumber,
                ordinal: turn.ordinal,
                role: "system",
                text: text,
                createdAt: item.createdAt ?? turn.startedAt,
                isStreaming: turn.status == "running",
                outcome: turn.outcome,
                endReason: turn.endReason,
                badges: [triggerLabel],
                itemIDs: itemIDs,
                kindHint: "compaction",
                severity: "info",
                summaryMarkdown: item.summary,
                isFailed: false,
                canUndo: false,
                continuation: turn.continuation
            )
        }

        if item.kind == "fork_boundary" {
            let source = item.sourceString ?? item.sourceKindString
            let text = source == "btw" ? "旁路对话起点" : "分叉对话起点"
            return KimiMessage(
                id: uniqueID(fallbackID, usedIDs: &usedIDs),
                turnID: turn.turnId,
                turnNumber: turn.turnNumber,
                ordinal: turn.ordinal,
                role: "system",
                text: text,
                createdAt: item.createdAt ?? turn.startedAt,
                isStreaming: turn.status == "running",
                outcome: turn.outcome,
                endReason: turn.endReason,
                itemIDs: itemIDs,
                kindHint: "fork_boundary",
                severity: "info",
                isFailed: false,
                canUndo: false,
                continuation: turn.continuation
            )
        }

        return KimiMessage(
            id: uniqueID(fallbackID, usedIDs: &usedIDs),
            turnID: turn.turnId,
            turnNumber: turn.turnNumber,
            ordinal: turn.ordinal,
            role: "system",
            text: item.text ?? item.summary ?? "系统消息",
            createdAt: item.createdAt ?? turn.startedAt,
            isStreaming: turn.status == "running",
            outcome: turn.outcome,
            endReason: turn.endReason,
            itemIDs: itemIDs,
            kindHint: "normal",
            isFailed: false,
            canUndo: false,
            continuation: turn.continuation
        )
    }

    private static func mapNotificationItem(
        _ item: KimiItem,
        index: Int,
        turn: KimiTurn,
        usedIDs: inout Set<String>
    ) -> KimiMessage {
        let fallbackID = item.itemId.flatMap { nonEmpty($0) } ?? "\(turn.turnId):notification:\(index)"
        let itemIDs = [item.itemId].compactMap { $0 }

        var badges: [String] = []
        let sourceKind = item.notificationSourceKind ?? item.notificationType ?? item.sourceKindString
        switch sourceKind {
        case "task": badges.append("后台任务")
        case "agent", "subagent": badges.append("子代理")
        case "cron": badges.append("定时任务")
        case let raw?: if !raw.isEmpty { badges.append(raw) }
        case nil: break
        }
        if item.notificationOutput?.truncated == true {
            badges.append("预览已截断")
        }

        var summaryParts: [String] = []
        if let file = nonEmpty(item.notificationOutput?.file) {
            var fileLine = "完整输出文件：\(file)"
            if let bytes = item.notificationOutput?.bytes {
                fileLine += "（\(bytes) bytes）"
            }
            summaryParts.append(fileLine)
        }
        if item.notificationOutput?.truncated == true {
            summaryParts.append("预览内容已截断，可查看完整输出文件。")
        }

        var answerText: String? = nil
        if let answer = item.answer {
            var lines: [String] = answer.answers.keys.sorted().compactMap { key in
                guard let value = answer.answers[key] else { return nil }
                let rendered = value.stringValue ?? value.text ?? ""
                return "\(key)：\(rendered)"
            }
            if let note = nonEmpty(answer.note) {
                lines.append(note)
            }
            if !lines.isEmpty {
                answerText = lines.joined(separator: "\n")
            }
        }
        if let answerText {
            summaryParts.append(answerText)
        }

        return KimiMessage(
            id: uniqueID(fallbackID, usedIDs: &usedIDs),
            turnID: turn.turnId,
            turnNumber: turn.turnNumber,
            ordinal: turn.ordinal,
            role: "system",
            text: item.body ?? "",
            createdAt: item.createdAt ?? turn.startedAt,
            isStreaming: turn.status == "running",
            outcome: turn.outcome,
            endReason: turn.endReason,
            badges: badges,
            media: (item.media ?? []).map { KimiToolMediaItem(from: $0) },
            itemIDs: itemIDs,
            kindHint: "notification",
            severity: item.severity ?? "info",
            previewText: item.notificationOutput?.preview,
            summaryMarkdown: summaryParts.isEmpty ? nil : summaryParts.joined(separator: "\n"),
            isFailed: false,
            canUndo: false,
            progressTitle: item.title,
            continuation: turn.continuation,
            answerText: answerText
        )
    }

    // MARK: - Helpers

    private static func uniqueID(_ base: String, usedIDs: inout Set<String>) -> String {
        let safeBase = base.isEmpty ? "message" : base
        if usedIDs.insert(safeBase).inserted {
            return safeBase
        }
        var counter = 1
        while true {
            let candidate = "\(safeBase)#\(counter)"
            if usedIDs.insert(candidate).inserted {
                return candidate
            }
            counter += 1
        }
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : value
    }
}
