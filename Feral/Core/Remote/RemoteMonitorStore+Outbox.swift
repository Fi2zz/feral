import Foundation

extension RemoteMonitorStore {
    func flushOutbox() async {
        guard phase == .connected else { return }
        let ids = outbox.filter {
            $0.state == .pending
                && $0.autoAttemptCount < RemoteMonitorStore.maxOutboxAutoAttempts
        }.map(\.id)
        for id in ids {
            await outboxCoordinator.run { [weak self] in
                _ = await self?.attemptOutbox(id, manual: false)
            }
        }
    }

    func retryOutbox(_ id: String) async {
        guard outbox.contains(where: { $0.id == id }) else { return }
        await outboxCoordinator.run { [weak self] in
            _ = await self?.attemptOutbox(id, manual: true)
        }
    }

    func cancelOutbox(_ id: String) {
        removeOutboxItem(id)
    }

    @discardableResult
    func attemptOutbox(_ id: String, manual: Bool) async -> RemotePromptReceipt? {
        guard let item = outbox.first(where: { $0.id == id }) else { return nil }
        guard manual || item.state == .pending else { return nil }
        guard item.submissionMode != .post || manual
                || item.autoAttemptCount < RemoteMonitorStore.maxOutboxAutoAttempts
        else { return nil }

        switch await reconcileIfDelivered(item) {
        case .confirmedDelivered:
            return nil
        case .inconclusive:
            handleInconclusiveReconcile(item)
            return nil
        case .confirmedNotDelivered:
            break
        }
        guard let current = outbox.first(where: { $0.id == id }) else { return nil }
        // 手动「重试 / 接管并重发」允许 conflict 项原 prompt_id + 原 contentData 重发（如 40931 接管后）。
        let manualConflictRetry = manual && current.state == .conflict
        if (current.state == .conflict || current.state == .attachmentExpired) && !manualConflictRetry {
            return nil
        }
        if server.provider == .kimiCode, current.contentData == nil {
            updateOutboxState(current, state: .uncertain, message: "旧版待发内容不完整，请编辑后重发。")
            return nil
        }
        if await expiredTemporaryFile(current) { return nil }
        guard let latest = outbox.first(where: { $0.id == id }), manual || latest.state == .pending else {
            return nil
        }

        let priorAttempted = latest.attemptedSubmission
        var working = latest
        working.attemptedSubmission = true
        if !manual {
            working.autoAttemptCount += 1
            working.nextRetryAt = nil
        }
        updateOutboxItem(working)
        do {
            let receipt = try await promptWithRouteFallback(working, priorAttempted: priorAttempted)
            await finishOutboxSuccess(working, receipt: receipt)
            return receipt
        } catch is CancellationError {
            return nil
        } catch {
            handlePromptFailure(working, error: error, manual: manual)
            return nil
        }
    }

    private func promptWithRouteFallback(
        _ item: RemoteOutboxItem, priorAttempted: Bool
    ) async throws -> RemotePromptReceipt {
        do {
            return try await api.prompt(promptRequest(item))
        } catch let error as RemoteError
            where server.provider == .kimiCode && item.submissionMode != .post
                && !priorAttempted && error.endpointUnavailable {
            kimiPutUnavailable = true
            var postItem = item
            postItem.submissionMode = .post
            updateOutboxItem(postItem)
            return try await api.prompt(promptRequest(postItem))
        }
    }

    private func promptRequest(_ item: RemoteOutboxItem) -> RemotePromptRequest {
        RemotePromptRequest(
            server: server, sessionID: item.sessionID, text: item.text,
            images: item.images, files: item.files, delivery: item.delivery,
            messageID: item.id, submissionMode: item.submissionMode,
            contentData: item.contentData, allowRouteFallback: false,
            skills: item.skills, metadata: item.metadata
        )
    }

    private func finishOutboxSuccess(_ item: RemoteOutboxItem, receipt: RemotePromptReceipt) async {
        if receipt.wasAborted {
            handleAbortedOutboxItem(item)
            return
        }
        switch receipt.status {
        case .running:
            completeOutboxItem(item, messageStatus: .sent)
            await recordPromptHistory(text: item.text, sessionID: item.sessionID)
        case .queued:
            completeOutboxItem(item, messageStatus: .sent)
            await recordPromptHistory(text: item.text, sessionID: item.sessionID)
            appendOutboxInbox(RemoteInboxItem(
                id: receipt.promptID.isEmpty ? item.id : receipt.promptID,
                sessionID: item.sessionID, text: item.text,
                delivery: item.delivery ?? .queue, isCompaction: false
            ))
        case .blocked, .failed:
            completeOutboxItem(item, messageStatus: .failed("已送达，但执行受阻或失败。"))
        }
    }

    /// 2.11 准备期被撤回：从未发给模型、服务端 transcript 也移除了该 prompt。
    private func handleAbortedOutboxItem(_ item: RemoteOutboxItem) {
        removeOutboxItem(item.id)
        if inbox.contains(where: { $0.id == item.id }) {
            removeInboxItem(item.id, sessionID: item.sessionID)
        }
        removeAbortedOptimisticMessage(item.id, sessionID: item.sessionID)
        if item.sessionID == selectedSessionID {
            showCommandNotice("该条消息已在准备阶段被撤回，未发送给模型")
            scheduleTurnsRemovedSync(item.sessionID)
        }
    }

    private func handleInconclusiveReconcile(_ original: RemoteOutboxItem) {
        let item = outbox.first { $0.id == original.id } ?? original
        if item.state == .conflict || item.state == .attachmentExpired { return }
        var updated = item
        updated.autoAttemptCount += 1
        if updated.autoAttemptCount < RemoteMonitorStore.maxOutboxAutoAttempts {
            let message = "暂时无法核对送达状态。"
            updated.state = .pending
            updated.lastError = message
            let index = min(
                max(updated.autoAttemptCount - 1, 0),
                max(outboxRetryDelays.count - 1, 0)
            )
            let delay = outboxRetryDelays.isEmpty ? 1 : outboxRetryDelays[index]
            updated.nextRetryAt = Date().addingTimeInterval(delay)
            updateOutboxItem(updated)
            updateMessageIfPresent(item.id, message: message)
            outboxCoordinator.schedule(id: item.id, delay: delay) { [weak self] in
                await self?.flushOutbox()
            }
        } else {
            updated.state = .uncertain
            updated.lastError = "重试已达上限，仍未确认送达状态。"
            updated.nextRetryAt = nil
            updateOutboxItem(updated)
            updateMessageIfPresent(item.id, message: updated.lastError ?? "")
        }
    }

    func completeOutboxItem(_ item: RemoteOutboxItem, messageStatus: RemoteMessageStatus) {
        removeOutboxItem(item.id)
        setOutboxMessageStatus(item.id, status: messageStatus)
    }

    private func handlePromptFailure(
        _ original: RemoteOutboxItem, error: any Error, manual: Bool
    ) {
        let item = outbox.first { $0.id == original.id } ?? original
        let message = (error as? RemoteError)?.message ?? error.localizedDescription
        if error is CancellationError { return }
        if let remote = error as? RemoteError, let code = remote.code {
            switch code {
            case 40927:
                updateOutboxState(item, state: .conflict, message: "内容与首次提交冲突，请编辑后重发。", code: code)
                return
            case 40931:
                updateOutboxState(item, state: .conflict, message: "会话被其它实例占用，请重试或接管。", code: code)
                return
            case 40932:
                updateOutboxState(item, state: .conflict, message: "会话状态已过期，请刷新后重试。", code: code)
                return
            case 41307:
                updateOutboxState(item, state: .uncertain, message: message, code: code)
                return
            default:
                break
            }
        }
        if isAttachmentFailure(item, error: error) {
            updateOutboxState(item, state: .attachmentExpired, message: "附件已过期，请重新选择。")
            return
        }
        if manual || !retryablePromptError(error) {
            updateOutboxState(item, state: .uncertain, message: message)
            return
        }
        var updated = item
        updated.lastError = message
        guard updated.autoAttemptCount < RemoteMonitorStore.maxOutboxAutoAttempts else {
            updateOutboxState(updated, state: .uncertain, message: "重试已达上限，仍未确认：\(message)")
            return
        }
        updated.state = .pending
        let index = min(max(updated.autoAttemptCount - 1, 0), max(outboxRetryDelays.count - 1, 0))
        let delay = outboxRetryDelays.isEmpty ? 1 : outboxRetryDelays[index]
        updated.nextRetryAt = Date().addingTimeInterval(delay)
        updateOutboxItem(updated)
        updateMessageIfPresent(item.id, message: message)
        outboxCoordinator.schedule(id: item.id, delay: delay) { [weak self] in
            await self?.flushOutbox()
        }
    }

    private func isAttachmentFailure(_ item: RemoteOutboxItem, error: any Error) -> Bool {
        guard item.files.contains(where: { $0.fileID != nil }),
              let remote = error as? RemoteError,
              let code = remote.code
        else { return false }
        return code == 41003 || code == 40407
    }

    private func retryablePromptError(_ error: any Error) -> Bool {
        if error is URLError { return true }
        guard let remote = error as? RemoteError else { return true }
        if remote.endpointUnavailable { return false }
        if let status = remote.statusCode, (500..<600).contains(status) { return true }
        if remote.code != nil, remote.code != 50001 { return false }
        if remote.urlErrorCode != nil { return true }
        if let status = remote.statusCode, (400..<500).contains(status) { return false }
        return true
    }

    func updateOutboxState(
        _ item: RemoteOutboxItem, state: RemoteOutboxState, message: String, code: Int? = nil
    ) {
        guard outbox.contains(where: { $0.id == item.id }) else { return }
        var updated = outbox.first { $0.id == item.id } ?? item
        updated.state = state
        updated.lastError = message
        updated.lastErrorCode = code
        updated.nextRetryAt = nil
        updateOutboxItem(updated)
        updateMessageIfPresent(item.id, message: message)
    }

    private func updateMessageIfPresent(_ id: String, message: String) {
        setOutboxMessageStatus(id, status: .failed(message))
    }
}

@MainActor
final class OutboxAttemptResultBox {
    var receipt: RemotePromptReceipt?
}
