import Foundation

extension RemoteMonitorStore {
    func reconcileIfDelivered(_ item: RemoteOutboxItem) async -> Bool {
        guard item.attemptedSubmission else { return false }
        if server.provider == .opencode { return await openCodeHasPrompt(item) }
        guard let found = await kimiHasPrompt(item) else {
            if item.state != .conflict {
                updateOutboxState(item, state: .uncertain, message: "暂时无法核对送达状态。")
            }
            return true
        }
        if found {
            completeOutboxItem(item, messageStatus: .sent)
            return true
        }
        return false
    }

    private func openCodeHasPrompt(_ item: RemoteOutboxItem) async -> Bool {
        if let message = try? await api.message(
            server: server, sessionID: item.sessionID, messageID: item.id
        ), message != nil {
            completeOutboxItem(item, messageStatus: .sent)
            return true
        }
        guard let inbox = try? await api.inbox(server: server, sessionID: item.sessionID),
              inbox.contains(where: { $0.id == item.id })
        else { return false }
        completeOutboxItem(item, messageStatus: .sent)
        return true
    }

    private func kimiHasPrompt(_ item: RemoteOutboxItem) async -> Bool? {
        do {
            let inbox = try await api.inbox(server: server, sessionID: item.sessionID)
            if inbox.contains(where: { $0.id == item.id }) { return true }
            var cursor: String?
            var visited: Set<String> = []
            while true {
                let page = try await api.messagesPage(
                    server: server, sessionID: item.sessionID, cursor: cursor
                )
                if page.messages.contains(where: { $0.promptIDs.contains(item.id) || $0.id == item.id }) {
                    return true
                }
                guard let next = page.nextCursor else { return false }
                guard next != cursor, visited.insert(next).inserted else { return nil }
                cursor = next
            }
        } catch { return nil }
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
