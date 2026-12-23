import Foundation

/// KAP WebSocket 下行帧（平铺 JSON，无 `data` 包裹层、外层 `type` 即业务类型）。
public enum KimiInboundFrame: Sendable, Equatable {
    case response(requestID: String, code: Int, msg: String?, task: KimiTask?)
    case ping
    case pong
    case turns(sessionID: String, agentID: String, turns: [KimiTurn], hasMore: Bool)
    case turnStarted(sessionID: String, agentID: String, turn: KimiTurn)
    case turnEnded(sessionID: String, agentID: String, turn: KimiTurn)
    /// `retry` 为 `nil` 表示**清除重试状态**（`turn.updated` 省略 `retry` 或显式 `retry: null` 都是清除语义）。
    case turnUpdated(sessionID: String, agentID: String, turnID: String, step: JSONValue?, retry: KimiRetryState?)
    case itemStarted(sessionID: String, agentID: String, turnID: String, item: KimiItem)
    case itemEnded(sessionID: String, agentID: String, turnID: String, item: KimiItem)
    case itemUpdated(sessionID: String, agentID: String, turnID: String, itemID: String, set: [String: JSONValue])
    case itemDelta(sessionID: String, agentID: String, turnID: String, itemID: String, field: String, delta: String)
    case itemRemoved(sessionID: String, agentID: String, turnID: String, itemID: String)
    case turnsRemoved(sessionID: String, agentID: String, turnIDs: [String])
    case turnsFailed(sessionID: String, agentID: String, code: Int, msg: String)
    case notice(sessionID: String, agentID: String, level: String, title: String, detail: String?, code: String?)
    case agent(sessionID: String, agentID: String, state: KimiAgentState)
    case context(sessionID: String, agentID: String, contextTokens: Int, maxContextTokens: Int?)
    case goal(sessionID: String, agentID: String, goal: KimiGoal?)
    case todo(sessionID: String, agentID: String, items: [KimiTodoItem])
    case queue(sessionID: String, agentID: String, inputs: [KimiQueueItem], canceledPromptIDs: [String])
    case taskList(sessionID: String, agentID: String, tasks: [KimiTask])
    case task(sessionID: String, agentID: String, task: KimiTask)
    case taskOutput(sessionID: String, agentID: String, taskID: String, offset: Int, text: String)
    case interaction(KimiInteraction)
    case sessionEvent(change: String, session: KimiSession)
    case workspaceEvent(change: String, workspace: JSONValue?)
    case configChanged(JSONValue?)
    case invalidated(kind: String)
    case uiPreferences(revision: Int, changed: [String: JSONValue], clientID: String?)
    case capabilityChanged(capabilityID: String, install: JSONValue?)
    case hostChanged
    case unknown(type: String)

    /// 会话作用域帧的根 `session_id`（全局帧与 response/ping 为 nil）。
    public var sessionID: String? {
        switch self {
        case let .turns(sessionID, _, _, _),
             let .turnStarted(sessionID, _, _),
             let .turnEnded(sessionID, _, _),
             let .turnUpdated(sessionID, _, _, _, _),
             let .itemStarted(sessionID, _, _, _),
             let .itemEnded(sessionID, _, _, _),
             let .itemUpdated(sessionID, _, _, _, _),
             let .itemDelta(sessionID, _, _, _, _, _),
             let .itemRemoved(sessionID, _, _, _),
             let .turnsRemoved(sessionID, _, _),
             let .turnsFailed(sessionID, _, _, _),
             let .notice(sessionID, _, _, _, _, _),
             let .agent(sessionID, _, _),
             let .context(sessionID, _, _, _),
             let .goal(sessionID, _, _),
             let .todo(sessionID, _, _),
             let .queue(sessionID, _, _, _),
             let .taskList(sessionID, _, _),
             let .task(sessionID, _, _),
             let .taskOutput(sessionID, _, _, _, _):
            return sessionID
        case let .interaction(interaction):
            return interaction.sessionId.isEmpty ? nil : interaction.sessionId
        default:
            return nil
        }
    }

    /// 会话作用域帧的 `agent_id`（解码时缺省已回填 `"main"` 或 scoped 拆分出的 agent；全局帧为 nil）。
    public var agentID: String? {
        switch self {
        case let .turns(_, agentID, _, _),
             let .turnStarted(_, agentID, _),
             let .turnEnded(_, agentID, _),
             let .turnUpdated(_, agentID, _, _, _),
             let .itemStarted(_, agentID, _, _),
             let .itemEnded(_, agentID, _, _),
             let .itemUpdated(_, agentID, _, _, _),
             let .itemDelta(_, agentID, _, _, _, _),
             let .itemRemoved(_, agentID, _, _),
             let .turnsRemoved(_, agentID, _),
             let .turnsFailed(_, agentID, _, _),
             let .notice(_, agentID, _, _, _, _),
             let .agent(_, agentID, _),
             let .context(_, agentID, _, _),
             let .goal(_, agentID, _),
             let .todo(_, agentID, _),
             let .queue(_, agentID, _, _),
             let .taskList(_, agentID, _),
             let .task(_, agentID, _),
             let .taskOutput(_, agentID, _, _, _):
            return agentID
        case let .interaction(interaction):
            return interaction.agentId
        default:
            return nil
        }
    }
}
