import Foundation

extension RemoteMonitorStore {
    func flushOutbox() async {
        guard phase == .connected else { return }
        let now = Date()
        let ids = outbox.filter {
            $0.state == .pending && $0.autoAttemptCount < 5
        }.map(\.id)
        for id in ids {
            await outboxCoordinator.run { [weak self] in
                await self?.attemptOutbox(id, manual: false)
            }
        }
    }

    func retryOutbox(_ id: String) async {
        guard outbox.contains(where: { $0.id == id }) else { return }
        await outboxCoordinator.run { [weak self] in
            await self?.attemptOutbox(id, manual: true)
        }
    }

    func cancelOutbox(_ id: String) {
        removeOutboxItem(id)
    }

    func attemptOutbox(_ id: String, manual: Bool) async {
        guard let item = outbox.first(where: { $0.id == id }) else { return }
        guard manual || item.state == .pending else { return }
        guard item.submissionMode != .post || manual || item.autoAttemptCount < 5 else { return }

        if await reconcileIfDelivered(item) { return }
        guard let current = outbox.first(where: { $0.id == id }) else { return }
        if current.state == .conflict || current.state == .attachmentExpired { return }
        if server.provider == .kimiCode, current.contentData == nil {
            updateOutboxState(current, state: .uncertain, message: "旧版待发内容不完整，请编辑后重发。")
            return
        }
        if await expiredTemporaryFile(current) { return }
        guard let latest = outbox.first(where: { $0.id == id }), manual || latest.state == .pending else {
            return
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
            finishOutboxSuccess(working, receipt: receipt)
        } catch is CancellationError {
            return
        } catch {
            handlePromptFailure(working, error: error, manual: manual)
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
            contentData: item.contentData, allowRouteFallback: false
        )
    }

    private func finishOutboxSuccess(_ item: RemoteOutboxItem, receipt: RemotePromptReceipt) {
        switch receipt.status {
        case .running:
            completeOutboxItem(item, messageStatus: .sent)
        case .queued:
            completeOutboxItem(item, messageStatus: .sent)
            appendOutboxInbox(RemoteInboxItem(
                id: item.id, sessionID: item.sessionID, text: item.text,
                delivery: item.delivery ?? .queue, isCompaction: false
            ))
        case .blocked, .failed:
            completeOutboxItem(item, messageStatus: .failed("已送达，但执行受阻或失败。"))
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
        if let remote = error as? RemoteError, remote.code == 40927 {
            updateOutboxState(item, state: .conflict, message: "内容与首次提交冲突，请编辑后重发。")
            return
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
        guard updated.autoAttemptCount < 5 else {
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
        _ item: RemoteOutboxItem, state: RemoteOutboxState, message: String
    ) {
        guard outbox.contains(where: { $0.id == item.id }) else { return }
        var updated = outbox.first { $0.id == item.id } ?? item
        updated.state = state
        updated.lastError = message
        updated.nextRetryAt = nil
        updateOutboxItem(updated)
        updateMessageIfPresent(item.id, message: message)
    }

    private func updateMessageIfPresent(_ id: String, message: String) {
        setOutboxMessageStatus(id, status: .failed(message))
    }
}
