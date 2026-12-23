import Foundation

enum OutboxReconcileResult: Equatable, Sendable {
    case confirmedDelivered
    case confirmedNotDelivered
    case inconclusive
}

extension RemoteMonitorStore {
    func reconcileIfDelivered(_ item: RemoteOutboxItem) async -> OutboxReconcileResult {
        guard item.attemptedSubmission else { return .confirmedNotDelivered }
        if server.provider == .opencode {
            return await openCodeHasPrompt(item) ? .confirmedDelivered : .confirmedNotDelivered
        }
        return await kimiPromptStatus(item)
    }

    private func openCodeHasPrompt(_ item: RemoteOutboxItem) async -> Bool {
        if (try? await api.message(
            server: server, sessionID: item.sessionID, messageID: item.id
        )) != nil {
            completeOutboxItem(item, messageStatus: .sent)
            return true
        }
        guard let inbox = try? await api.inbox(server: server, sessionID: item.sessionID),
              inbox.contains(where: { $0.id == item.id })
        else { return false }
        completeOutboxItem(item, messageStatus: .sent)
        return true
    }

    /// 只做轻量对账：1 次 `GET /prompts`（active+queued）+ 1 次最新一页 turns。
    private func kimiPromptStatus(_ item: RemoteOutboxItem) async -> OutboxReconcileResult {
        do {
            if let kimi = api.kimiFeature {
                let queue = try await kimi.queuePromptIDs(
                    server: server, sessionID: item.sessionID
                )
                if queue.activePromptID == item.id
                    || queue.queuedPromptIDs.contains(item.id) {
                    completeOutboxItem(item, messageStatus: .sent)
                    return .confirmedDelivered
                }
            } else {
                let inbox = try await api.inbox(server: server, sessionID: item.sessionID)
                if inbox.contains(where: { $0.id == item.id || $0.promptID == item.id }) {
                    completeOutboxItem(item, messageStatus: .sent)
                    return .confirmedDelivered
                }
            }
            let page = try await api.messagesPage(
                server: server, sessionID: item.sessionID, cursor: nil
            )
            if page.messages.contains(where: {
                $0.promptIDs.contains(item.id) || $0.id == item.id
            }) {
                completeOutboxItem(item, messageStatus: .sent)
                return .confirmedDelivered
            }
            return .confirmedNotDelivered
        } catch {
            return .inconclusive
        }
    }

    func expiredTemporaryFile(_ item: RemoteOutboxItem) async -> Bool {
        guard server.provider == .opencode else { return false }
        for file in item.files where file.fileID == nil {
            do {
                _ = try await api.fileSize(server: server, directory: item.directory, path: file.path)
            } catch let error as RemoteError where error.statusCode == 404 {
                updateOutboxState(item, state: .attachmentExpired, message: "文件已过期，请重新选择。")
                return true
            } catch { continue }
        }
        return false
    }
}
