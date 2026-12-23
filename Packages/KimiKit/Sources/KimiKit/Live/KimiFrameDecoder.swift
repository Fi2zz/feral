import Foundation

/// 把 KAP WebSocket 平铺 JSON 文本解码为强类型 `KimiInboundFrame`。
///
/// - 非合法 JSON 对象、缺 `type` 或 `type` 非字符串返回 `nil`。
/// - 已知 `type` 的单个非核心字段形态异常时容错解码，不整帧丢弃，也不落入 `.unknown`。
public enum KimiFrameDecoder {
    public static func decode(_ text: String) -> KimiInboundFrame? {
        guard let data = text.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(Envelope.self, from: data).frame
    }

    private enum CodingKeys: String, CodingKey {
        case type, code, msg, task, turn, turns, step, retry, item, set, field, delta
        case level, title, detail, session, workspace, config, kind, revision, changed, install
        case goal, items, inputs, tasks, offset, text, change
        case requestId = "request_id"
        case hasMore = "has_more"
        case turnId = "turn_id"
        case itemId = "item_id"
        case taskId = "task_id"
        case turnIds = "turn_ids"
        case removedTurnIds = "removed_turn_ids"
        case sessionId = "session_id"
        case agentId = "agent_id"
        case contextTokens = "context_tokens"
        case maxContextTokens = "max_context_tokens"
        case canceledPromptIds = "canceled_prompt_ids"
        case clientId = "client_id"
        case capabilityId = "capability_id"
        case capabilityIdCamel = "capabilityId"
        case id, capability, installation
    }

    private struct Envelope: Decodable {
        let frame: KimiInboundFrame

        init(from decoder: any Decoder) throws {
            guard let c = try? decoder.container(keyedBy: CodingKeys.self),
                  let type = c.decodeStrictString(forKey: .type)
            else {
                throw DecodingError.dataCorrupted(.init(
                    codingPath: decoder.codingPath,
                    debugDescription: "Expected JSON object with string type"
                ))
            }

            let rawSession = c.decodeLenientString(forKey: .sessionId) ?? ""
            let scope = KimiSubagentKey.resolveScope(rawSession)
            let session = scope.sessionID
            let rawAgent = c.decodeLenientString(forKey: .agentId)
            let agent: String
            if let rawAgent, !rawAgent.isEmpty {
                agent = rawAgent
            } else {
                agent = scope.agentID
            }

            switch type {
            case "response":
                let requestID = c.decodeLenientString(forKey: .requestId) ?? ""
                // 缺 code 不当作成功 0（与官方一致按非 0 失败处理，避免假 ack / 漏重试）。
                let code = c.decodeLenientInt(forKey: .code) ?? -1
                let msg = c.decodeStrictString(forKey: .msg)
                let task = (try? c.decode(KimiTask.self, forKey: .task))?
                    .assigningOwner(rawAgent, sessionID: session.isEmpty ? nil : session)
                frame = .response(requestID: requestID, code: code, msg: msg, task: task)

            case "ping":
                frame = .ping

            case "pong":
                frame = .pong

            case "turns":
                frame = .turns(
                    sessionID: session,
                    agentID: agent,
                    turns: c.decodeLossyArray(KimiTurn.self, forKey: .turns),
                    hasMore: c.decodeLenientBool(forKey: .hasMore) ?? false
                )

            case "turn.started":
                let turn = (try? c.decode(KimiTurn.self, forKey: .turn))
                    ?? (try? KimiTurn(from: decoder))
                    ?? KimiTurn()
                frame = .turnStarted(sessionID: session, agentID: agent, turn: turn)

            case "turn.ended":
                let turn = (try? c.decode(KimiTurn.self, forKey: .turn))
                    ?? (try? KimiTurn(from: decoder))
                    ?? KimiTurn()
                frame = .turnEnded(sessionID: session, agentID: agent, turn: turn)

            case "turn.updated":
                // 协议硬约束：turn.updated 未给新 retry（省略键或 null）即清除重试状态。
                frame = .turnUpdated(
                    sessionID: session,
                    agentID: agent,
                    turnID: c.decodeLenientString(forKey: .turnId) ?? "",
                    step: c.decodeLenientJSON(forKey: .step),
                    retry: try? c.decode(KimiRetryState.self, forKey: .retry)
                )

            case "item.started":
                let turnID = c.decodeLenientString(forKey: .turnId) ?? ""
                var item = (try? c.decode(KimiItem.self, forKey: .item)) ?? KimiItem()
                if item.turnId == nil, !turnID.isEmpty { item.turnId = turnID }
                frame = .itemStarted(sessionID: session, agentID: agent, turnID: turnID, item: item)

            case "item.ended":
                let turnID = c.decodeLenientString(forKey: .turnId) ?? ""
                var item = (try? c.decode(KimiItem.self, forKey: .item)) ?? KimiItem()
                if item.turnId == nil, !turnID.isEmpty { item.turnId = turnID }
                frame = .itemEnded(sessionID: session, agentID: agent, turnID: turnID, item: item)

            case "item.updated":
                frame = .itemUpdated(
                    sessionID: session,
                    agentID: agent,
                    turnID: c.decodeLenientString(forKey: .turnId) ?? "",
                    itemID: c.decodeLenientString(forKey: .itemId) ?? "",
                    set: c.decodeLenientJSON(forKey: .set)?.objectValue
                        ?? (try? c.decode([String: JSONValue].self, forKey: .set))
                        ?? [:]
                )

            case "item.delta":
                frame = .itemDelta(
                    sessionID: session,
                    agentID: agent,
                    turnID: c.decodeLenientString(forKey: .turnId) ?? "",
                    itemID: c.decodeLenientString(forKey: .itemId) ?? "",
                    field: c.decodeStrictString(forKey: .field) ?? "",
                    delta: c.decodeStrictString(forKey: .delta) ?? ""
                )

            case "item.removed":
                frame = .itemRemoved(
                    sessionID: session,
                    agentID: agent,
                    turnID: c.decodeLenientString(forKey: .turnId) ?? "",
                    itemID: c.decodeLenientString(forKey: .itemId) ?? ""
                )

            case "turns.removed":
                // 真实字段是 turn_ids；removed_turn_ids 仅作旧文档/老版本兼容兜底。
                let ids = c.decodeLenientStringArray(forKey: .turnIds)
                    ?? c.decodeLenientStringArray(forKey: .removedTurnIds)
                    ?? []
                frame = .turnsRemoved(sessionID: session, agentID: agent, turnIDs: ids)

            case "turns.failed":
                frame = .turnsFailed(
                    sessionID: session,
                    agentID: agent,
                    code: c.decodeLenientInt(forKey: .code) ?? 0,
                    msg: c.decodeStrictString(forKey: .msg) ?? ""
                )

            case "notice":
                frame = .notice(
                    sessionID: session,
                    agentID: agent,
                    level: c.decodeStrictString(forKey: .level) ?? "",
                    title: c.decodeStrictString(forKey: .title) ?? "",
                    detail: c.decodeStrictString(forKey: .detail),
                    code: c.decodeLenientString(forKey: .code)
                )

            case "agent":
                frame = .agent(
                    sessionID: session,
                    agentID: agent,
                    state: (try? KimiAgentState(from: decoder)) ?? KimiAgentState()
                )

            case "context":
                frame = .context(
                    sessionID: session,
                    agentID: agent,
                    contextTokens: c.decodeLenientInt(forKey: .contextTokens) ?? 0,
                    maxContextTokens: c.decodeLenientInt(forKey: .maxContextTokens)
                )

            case "goal":
                frame = .goal(
                    sessionID: session,
                    agentID: agent,
                    goal: try? c.decode(KimiGoal.self, forKey: .goal)
                )

            case "todo":
                frame = .todo(
                    sessionID: session,
                    agentID: agent,
                    items: c.decodeLossyArray(KimiTodoItem.self, forKey: .items)
                )

            case "queue":
                frame = .queue(
                    sessionID: session,
                    agentID: agent,
                    inputs: c.decodeLossyArray(KimiQueueItem.self, forKey: .inputs),
                    canceledPromptIDs: c.decodeLenientStringArray(forKey: .canceledPromptIds) ?? []
                )

            case "task.list":
                let tasks = c.decodeLossyArray(KimiTask.self, forKey: .tasks)
                    .map { $0.assigningOwner(agent, sessionID: session) }
                frame = .taskList(sessionID: session, agentID: agent, tasks: tasks)

            case "task":
                // 平铺 TaskState 字段在帧顶层；若顶层无 task_id 再兼容嵌套 "task" 字典。
                var task = (try? KimiTask(from: decoder)) ?? KimiTask()
                if task.taskId.isEmpty,
                   let nested = try? c.decode(KimiTask.self, forKey: .task),
                   !nested.taskId.isEmpty {
                    task = nested
                }
                frame = .task(
                    sessionID: session,
                    agentID: agent,
                    task: task.assigningOwner(agent, sessionID: session)
                )

            case "task.output":
                frame = .taskOutput(
                    sessionID: session,
                    agentID: agent,
                    taskID: c.decodeLenientString(forKey: .taskId) ?? "",
                    offset: c.decodeLenientInt(forKey: .offset) ?? 0,
                    text: c.decodeStrictString(forKey: .text) ?? ""
                )

            case "interaction":
                var interaction = (try? KimiInteraction(from: decoder)) ?? KimiInteraction()
                if interaction.sessionId.isEmpty {
                    interaction.sessionId = session
                } else if interaction.sessionId.contains("::") {
                    interaction.sessionId = KimiSubagentKey.resolveScope(interaction.sessionId).sessionID
                }
                frame = .interaction(interaction)

            case "session", "session_event":
                let sessionValue = (try? c.decode(KimiSession.self, forKey: .session))
                    ?? KimiSession(id: session)
                frame = .sessionEvent(
                    change: c.decodeStrictString(forKey: .change) ?? "",
                    session: sessionValue
                )

            case "workspace", "workspace_event":
                frame = .workspaceEvent(
                    change: c.decodeStrictString(forKey: .change) ?? "",
                    workspace: c.decodeLenientJSON(forKey: .workspace)
                )

            case "config", "config.changed":
                let payload = c.decodeLenientJSON(forKey: .config) ?? (try? JSONValue(from: decoder))
                frame = .configChanged(payload)

            case "invalidated":
                frame = .invalidated(kind: c.decodeStrictString(forKey: .kind) ?? "")

            case "ui_preferences":
                frame = .uiPreferences(
                    revision: c.decodeLenientInt(forKey: .revision) ?? 0,
                    changed: c.decodeLenientJSON(forKey: .changed)?.objectValue
                        ?? (try? c.decode([String: JSONValue].self, forKey: .changed))
                        ?? [:],
                    clientID: c.decodeStrictString(forKey: .clientId)
                )

            case "event.capability.changed", "capability.changed":
                let capabilityID = [
                    c.decodeLenientString(forKey: .capabilityId),
                    c.decodeLenientString(forKey: .capabilityIdCamel),
                    c.decodeLenientString(forKey: .id),
                    c.decodeLenientString(forKey: .capability),
                ].compactMap { $0 }.first(where: { !$0.isEmpty }) ?? ""
                frame = .capabilityChanged(
                    capabilityID: capabilityID,
                    install: c.decodeLenientJSON(forKey: .install)
                        ?? c.decodeLenientJSON(forKey: .installation)
                )

            case "event.host.changed", "host.changed":
                frame = .hostChanged

            default:
                frame = .unknown(type: type)
            }
        }
    }
}
