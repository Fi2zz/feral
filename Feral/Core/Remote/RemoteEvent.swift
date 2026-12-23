import Foundation
import KimiKit

/// 服务端 SSE 事件。未知类型由解码层折叠成 `.ignored`，不打断事件流。
nonisolated enum RemoteEvent: Equatable, Sendable {
    case connected
    case executionStarted(sessionID: String)
    case executionEnded(sessionID: String)
    case textDelta(sessionID: String, messageID: String, ordinal: Int, delta: String)
    case reasoningDelta(sessionID: String, messageID: String, ordinal: Int, delta: String)
    case tool(
        sessionID: String, messageID: String, toolID: String,
        name: String?, status: RemoteTool.Status, output: String?, input: String?,
        subagent: RemoteSubagentToolInfo? = nil
    )
    case permissionAsked(sessionID: String)
    case permissionReplied(sessionID: String, requestID: String?)
    case formCreated(sessionID: String)
    case formReplied(sessionID: String, formID: String?)
    case formCancelled(sessionID: String, formID: String?)
    case inboxEnqueued(RemoteInboxItem)
    case inboxDelivered(sessionID: String, inputID: String)
    case inboxCancelled(sessionID: String, inputID: String)
    case inboxDeliveryChanged(sessionID: String, inputID: String, delivery: RemoteDelivery)
    case sessionCreated(sessionID: String, parentID: String? = nil)
    case sessionForked(sessionID: String)
    case sessionDeleted(sessionID: String)
    case sessionRenamed(sessionID: String, title: String)
    case sessionMoved(sessionID: String, directory: String)
    case sessionArchived(sessionID: String)
    case sessionUnarchived(sessionID: String)
    case sessionViewed(sessionID: String, idle: Int64)
    case snapshot(sessionID: String, messages: [RemoteMessage], hasMore: Bool)
    case contextUsage(RemoteContextUsage)
    case tasks(sessionID: String, shells: [RemoteShell], jobs: [RemoteJob])
    case agentState(sessionID: String, model: String?, thinking: String?, permissionMode: String?)
    case swarmModeUpdated(sessionID: String, enabled: Bool, revision: Int?)
    case ignored
    case inboxReplaced(sessionID: String, items: [RemoteInboxItem])
    case todoUpdated(sessionID: String, agentID: String, items: [KimiTodoItem])
    case goalUpdated(sessionID: String, goal: KimiGoal?)
    case kimiProfileUpdated(
        sessionID: String,
        model: String?,
        thinking: String?,
        permissionMode: String?,
        planMode: Bool?,
        compacting: Bool,
        pendingCompactionPromptID: String?,
        pendingCompactionInstruction: String?,
        towerMode: Bool?,
        missingModel: String?,
        profileRevision: Int?,
        agentStatus: String?
    )
    case turnRetryUpdated(sessionID: String, attempt: Int?, maxAttempts: Int?, delayMs: Int?, message: String?)
    case kimiNotice(sessionID: String, level: String, title: String, detail: String?, code: String?)
    case turnOutcome(
        sessionID: String,
        turnID: String?,
        outcome: String,
        endReason: String?,
        errorMessage: String?,
        continuation: String?,
        kind: String
    )
    case turnsRemoved(sessionID: String, turnIDs: [String])
    case interactionsChanged(sessionID: String, removedIDs: [String], hasPendingHint: Bool)
    case kimiAgentEnded(sessionID: String, agentID: String)
    case sessionUpserted(RemoteSession)
    case modelsInvalidated
    case uiPreferencesUpdated(revision: Int, pinnedSessionIDs: [String]?, clientID: String?)
}

nonisolated enum RemoteEventDecoder {
    static func decode(_ text: String) throws -> RemoteEvent? {
        try decode(Data(text.utf8))
    }

    static func decode(_ data: Data) throws -> RemoteEvent? {
        guard let envelope = try? JSONDecoder().decode(Envelope.self, from: data) else {
            return nil
        }
        if envelope._tag != nil {
            throw RemoteError("事件流报告了服务器错误。")
        }
        guard let type = envelope.type else { return nil }
        let payload = envelope.data

        switch type {
        case "server.connected":
            return .connected
        case "session.execution.started":
            guard let id = payload?.sessionID else { return .ignored }
            return .executionStarted(sessionID: id)
        case "session.execution.succeeded", "session.execution.failed":
            guard let id = payload?.sessionID else { return .ignored }
            return .executionEnded(sessionID: id)
        case "session.execution.interrupted":
            guard payload?.reason != "superseded", let id = payload?.sessionID else { return .ignored }
            return .executionEnded(sessionID: id)
        case "session.text.delta":
            guard let p = payload, let sessionID = p.sessionID,
                  let messageID = p.assistantMessageID, let ordinal = p.ordinal,
                  let delta = p.delta
            else { return .ignored }
            return .textDelta(sessionID: sessionID, messageID: messageID, ordinal: ordinal, delta: delta)
        case "session.reasoning.delta":
            guard let p = payload, let sessionID = p.sessionID,
                  let messageID = p.assistantMessageID, let ordinal = p.ordinal,
                  let delta = p.delta
            else { return .ignored }
            return .reasoningDelta(sessionID: sessionID, messageID: messageID, ordinal: ordinal, delta: delta)
        case "session.tool.input.started", "session.tool.called", "session.tool.progress",
             "session.tool.success", "session.tool.failed":
            guard let p = payload, let sessionID = p.sessionID,
                  let messageID = p.assistantMessageID, let toolID = p.id
            else { return .ignored }
            let status: RemoteTool.Status
            let output: String?
            switch type {
            case "session.tool.success":
                status = .succeeded
                output = (p.content ?? []).compactMap(\.text).joined(separator: "\n").nonEmpty
            case "session.tool.failed":
                status = .failed
                output = p.error?.message
            case "session.tool.progress":
                status = .running
                output = (p.content ?? []).compactMap(\.text).joined(separator: "\n").nonEmpty
            default:
                status = .running
                output = nil
            }
            let inputAgent = Self.nonEmpty(p.input?.agent ?? p.input?.subagentType)
            let inputDescription = Self.nonEmpty(p.input?.description)
            let input: RemoteSubagentToolInfo?
            if inputAgent == nil, inputDescription == nil {
                input = nil
            } else {
                input = RemoteSubagentToolInfo(
                    sessionID: nil, agent: inputAgent, description: inputDescription
                )
            }
            let metadata = Self.nonEmpty(p.metadata?.sessionID)
            let subagent: RemoteSubagentToolInfo?
            if input == nil, metadata == nil {
                subagent = nil
            } else {
                subagent = RemoteSubagentToolInfo(
                    sessionID: metadata ?? input?.sessionID,
                    agent: input?.agent,
                    description: input?.description
                )
            }
            return .tool(
                sessionID: sessionID, messageID: messageID, toolID: toolID,
                name: p.name, status: status, output: output, input: nil,
                subagent: subagent
            )
        case "permission.asked":
            guard let id = payload?.sessionID else { return .ignored }
            return .permissionAsked(sessionID: id)
        case "form.created":
            guard let id = payload?.sessionID ?? payload?.form?.sessionID else { return .ignored }
            return .formCreated(sessionID: id)
        case "permission.replied":
            guard let id = payload?.sessionID else { return .ignored }
            return .permissionReplied(sessionID: id, requestID: payload?.id)
        case "form.replied":
            guard let id = payload?.sessionID else { return .ignored }
            return .formReplied(sessionID: id, formID: payload?.id)
        case "form.cancelled":
            guard let id = payload?.sessionID else { return .ignored }
            return .formCancelled(sessionID: id, formID: payload?.id)
        case "session.inbox.enqueued":
            guard let p = payload, let sessionID = p.sessionID,
                  let item = p.item
            else { return .ignored }
            return .inboxEnqueued(RemoteInboxItem(
                id: item.id ?? p.inboxID ?? UUID().uuidString,
                sessionID: sessionID,
                text: item.payload?.text ?? "",
                delivery: RemoteDelivery(rawValue: item.delivery ?? "") ?? .steer,
                isCompaction: item.type == "compaction"
            ))
        case "session.inbox.delivered":
            guard let id = payload?.sessionID, let inputID = payload?.inboxID else { return .ignored }
            return .inboxDelivered(sessionID: id, inputID: inputID)
        case "session.inbox.cancelled":
            guard let id = payload?.sessionID, let inputID = payload?.inboxID else { return .ignored }
            return .inboxCancelled(sessionID: id, inputID: inputID)
        case "session.inbox.delivery.changed":
            guard let id = payload?.sessionID, let inputID = payload?.inboxID,
                  let raw = payload?.item?.delivery, let delivery = RemoteDelivery(rawValue: raw)
            else { return .ignored }
            return .inboxDeliveryChanged(sessionID: id, inputID: inputID, delivery: delivery)
        case "session.created":
            guard let id = payload?.sessionID else { return .ignored }
            return .sessionCreated(
                sessionID: id, parentID: payload?.parentID.flatMap { Self.nonEmpty($0) }
            )
        case "session.forked":
            guard let id = payload?.sessionID else { return .ignored }
            return .sessionForked(sessionID: id)
        case "session.deleted":
            guard let id = payload?.sessionID else { return .ignored }
            return .sessionDeleted(sessionID: id)
        case "session.renamed":
            guard let id = payload?.sessionID, let title = payload?.title else { return .ignored }
            return .sessionRenamed(sessionID: id, title: title)
        case "session.moved":
            guard let id = payload?.sessionID, let directory = payload?.location?.directory
            else { return .ignored }
            return .sessionMoved(sessionID: id, directory: directory)
        case "session.archived":
            guard let id = payload?.sessionID else { return .ignored }
            return .sessionArchived(sessionID: id)
        case "session.unarchived":
            guard let id = payload?.sessionID else { return .ignored }
            return .sessionUnarchived(sessionID: id)
        case "session.viewed":
            guard let id = payload?.sessionID, let idle = payload?.idle else { return .ignored }
            return .sessionViewed(sessionID: id, idle: Int64(idle))
        default:
            return .ignored
        }
    }

    private struct Envelope: Decodable {
        var type: String?
        var data: Payload?
        var _tag: String?

        struct Payload: Decodable {
            var sessionID: String?
            var parentID: String?
            var assistantMessageID: String?
            var ordinal: Int?
            var delta: String?
            var text: String?
            var id: String?
            var name: String?
            var inboxID: String?
            var title: String?
            var reason: String?
            var idle: Double?
            var form: Form?
            var item: Item?
            var location: Location?
            var content: [Content]?
            var error: ErrorPayload?
            var input: ToolInput?
            var metadata: ToolMetadata?

            struct Form: Decodable { var sessionID: String }
            struct Location: Decodable { var directory: String? }
            struct Content: Decodable { var text: String? }
            struct ErrorPayload: Decodable { var message: String? }
            struct ToolInput: Decodable {
                var description: String?
                var agent: String?
                var subagentType: String?
                private enum CodingKeys: String, CodingKey {
                    case description, agent
                    case subagentType = "subagent_type"
                }
            }
            struct ToolMetadata: Decodable { var sessionID: String? }
            struct Item: Decodable {
                var id: String?
                var type: String?
                var payload: Input?
                var delivery: String?
                struct Input: Decodable { var text: String? }
            }
        }
    }
}

private extension RemoteEventDecoder {
    static func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
