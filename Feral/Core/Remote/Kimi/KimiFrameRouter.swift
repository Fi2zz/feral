import Foundation

/// 把 KAP WebSocket 帧转成 provider 无关的 `RemoteEvent`。
nonisolated struct KimiFrameRouter {
    private var focused: String?
    private var items: [String: Item] = [:]
    private var toolOutputs: [String: String] = [:]
    private var toolInputs: [String: String] = [:]
    private var rawToolItems: [String: [String: Any]] = [:]
    private var discoveredAgentIDs: Set<String> = []

    private struct Item {
        var turnID: String
        var step: Int
        var name: String?
        var type: String
    }

    private struct FrameContext {
        var rawSession: String
        var scope: String
        var turnID: String
    }

    mutating func focus(_ sessionID: String?) {
        focused = sessionID
        items = [:]
        toolOutputs = [:]
        toolInputs = [:]
        rawToolItems = [:]
        discoveredAgentIDs = []
    }

    mutating func drainDiscoveredAgentIDs() -> Set<String> {
        let result = discoveredAgentIDs
        discoveredAgentIDs = []
        return result
    }

    mutating func handle(_ text: String) -> [RemoteEvent] {
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = object["type"] as? String
        else { return [] }

        switch type {
        case "turns":
            return handleTurns(data, object: object)
        case "item.delta":
            return handleDelta(object)
        case "item.started", "item.updated", "item.ended":
            return handleItem(object)
        case "turn.started", "turn.ended":
            return handleTurnBoundary(object, started: type == "turn.started")
        case "agent":
            return handleAgentState(object)
        case "context":
            return handleContext(object)
        case "task.list":
            return handleTaskList(object)
        case "task":
            return handleTask(object)
        case "session", "session_event":
            return handleSessionEvent(object)
        case "interaction":
            return handleInteraction(object)
        default:
            return []
        }
    }

    private mutating func handleTurns(_ data: Data, object: [String: Any]) -> [RemoteEvent] {
        guard let frame = try? JSONDecoder().decode(KimiTurnsFrame.self, from: data),
              isFocused(frame.sessionID)
        else { return [] }
        let scope = KimiSubagentKey.scopeKey(sessionID: frame.sessionID, agentID: frame.agentID)
        let rawTurns = object["turns"] as? [[String: Any]] ?? []
        var messages: [RemoteMessage] = []
        let sorted = frame.turns.sorted { $0.ordinal < $1.ordinal }
        for turn in sorted {
            let rawItems = rawItems(in: rawTurns, turnID: turn.turnID)
            for item in turn.items {
                trackItem(item, raw: rawItems[item.itemID], turnID: turn.turnID)
            }
            messages.append(contentsOf: KimiMapping.messages(turn: turn, sessionID: frame.sessionID))
        }
        var events: [RemoteEvent] = [.snapshot(
            sessionID: scope, messages: messages, hasMore: frame.hasMore ?? true
        )]
        if !KimiSubagentKey.mainAgentID(frame.agentID), frame.turns.last?.status == "running" {
            events.append(.executionStarted(sessionID: scope))
        }
        return events
    }

    private func rawItems(
        in rawTurns: [[String: Any]], turnID: String
    ) -> [String: [String: Any]] {
        for turn in rawTurns where (turn["turn_id"] as? String) == turnID {
            let items = (turn["items"] as? [[String: Any]]) ?? []
            return Dictionary(items.compactMap { raw -> (String, [String: Any])? in
                guard let id = raw["item_id"] as? String else { return nil }
                return (id, raw)
            }, uniquingKeysWith: { _, new in new })
        }
        return [:]
    }

    private mutating func trackItem(_ item: KimiItemDTO, raw: [String: Any]?, turnID: String) {
        items[item.itemID] = Item(
            turnID: turnID,
            step: item.stepIndex ?? items[item.itemID]?.step ?? 0,
            name: item.name ?? items[item.itemID]?.name,
            type: item.type
        )
        if item.type == "tool_call" {
            if let raw { rawToolItems[item.itemID] = raw }
            toolOutputs[item.itemID] = item.output?.text ?? toolOutputs[item.itemID] ?? ""
            collectAgentRefs(item.agentRefs)
        }
    }

    private mutating func collectAgentRefs(_ refs: [KimiAgentRefDTO]?) {
        for ref in refs ?? [] where ref.agentID != "main" && !ref.agentID.isEmpty {
            discoveredAgentIDs.insert(ref.agentID)
        }
    }

    private mutating func handleDelta(_ object: [String: Any]) -> [RemoteEvent] {
        guard let rawSession = sessionID(object), isFocused(rawSession),
              let itemID = object["item_id"] as? String,
              let field = object["field"] as? String,
              let delta = object["delta"] as? String,
              let info = items[itemID]
        else { return [] }
        let scope = KimiSubagentKey.scopeKey(
            sessionID: rawSession, agentID: object["agent_id"] as? String
        )
        let messageID = "\(info.turnID):\(info.step)"
        switch field {
        case "text":
            if info.type == "reasoning" {
                return [.reasoningDelta(
                    sessionID: scope, messageID: messageID, ordinal: info.step, delta: delta
                )]
            }
            return [.textDelta(
                sessionID: scope, messageID: messageID, ordinal: info.step, delta: delta
            )]
        case "output":
            let output = (toolOutputs[itemID] ?? "") + delta
            toolOutputs[itemID] = output
            rawToolItems[itemID]?["output"] = output
            return [.tool(
                sessionID: scope, messageID: messageID, toolID: itemID,
                name: info.name, status: .running, output: output, input: nil
            )]
        case "input_text":
            let input = (toolInputs[itemID] ?? "") + delta
            toolInputs[itemID] = input
            return [.tool(
                sessionID: scope, messageID: messageID, toolID: itemID,
                name: info.name, status: .running, output: toolOutputs[itemID], input: input
            )]
        default:
            return []
        }
    }

    private mutating func handleItem(_ object: [String: Any]) -> [RemoteEvent] {
        if object["type"] as? String == "item.updated" {
            return handleItemUpdate(object)
        }
        guard let rawSession = sessionID(object), isFocused(rawSession),
              let raw = object["item"] as? [String: Any],
              let item = decode(KimiItemDTO.self, from: raw)
        else { return [] }
        let known = items[item.itemID]
        let turnID = object["turn_id"] as? String ?? known?.turnID ?? ""
        guard !turnID.isEmpty else { return [] }
        let context = FrameContext(
            rawSession: rawSession,
            scope: KimiSubagentKey.scopeKey(
                sessionID: rawSession, agentID: object["agent_id"] as? String
            ),
            turnID: turnID
        )
        return handleTrackedItem(item, raw: raw, context: context)
    }

    private mutating func handleItemUpdate(_ object: [String: Any]) -> [RemoteEvent] {
        guard let rawSession = sessionID(object), isFocused(rawSession),
              let itemID = object["item_id"] as? String,
              let set = object["set"] as? [String: Any]
        else { return [] }
        var merged = rawToolItems[itemID] ?? ["type": "tool_call", "item_id": itemID]
        for (key, value) in set { merged[key] = value }
        rawToolItems[itemID] = merged
        guard let item = decode(KimiItemDTO.self, from: merged) else { return [] }
        let turnID = object["turn_id"] as? String ?? items[itemID]?.turnID ?? ""
        guard !turnID.isEmpty else { return [] }
        let context = FrameContext(
            rawSession: rawSession,
            scope: KimiSubagentKey.scopeKey(
                sessionID: rawSession, agentID: object["agent_id"] as? String
            ),
            turnID: turnID
        )
        return handleTrackedItem(item, raw: merged, context: context)
    }

    private mutating func handleTrackedItem(
        _ item: KimiItemDTO, raw: [String: Any], context: FrameContext
    ) -> [RemoteEvent] {
        let step = item.stepIndex ?? items[item.itemID]?.step ?? 0
        items[item.itemID] = Item(turnID: context.turnID, step: step, name: item.name, type: item.type)
        guard item.type == "tool_call" else { return [] }
        rawToolItems[item.itemID] = raw
        if let output = item.output?.text { toolOutputs[item.itemID] = output }
        collectAgentRefs(item.agentRefs)
        let tool = KimiMapping.tool(from: item, sessionID: context.rawSession)
        let subagent = KimiSubagentSupport.subagentToolName(tool.name)
            ? RemoteSubagentToolInfo(
                sessionID: tool.subagentSessionID,
                agent: tool.subagentAgent,
                description: tool.subagentDescription,
                sessionIDs: tool.subagentSessionIDs,
                itemSummaries: tool.subagentItemSummaries
            )
            : nil
        return [.tool(
            sessionID: context.scope,
            messageID: "\(context.turnID):\(step)",
            toolID: item.itemID,
            name: tool.name,
            status: tool.status,
            output: tool.output,
            input: tool.input,
            subagent: subagent
        )]
    }

    private func handleTurnBoundary(_ object: [String: Any], started: Bool) -> [RemoteEvent] {
        guard let rawSession = sessionID(object), isFocused(rawSession) else { return [] }
        let scope = KimiSubagentKey.scopeKey(
            sessionID: rawSession, agentID: object["agent_id"] as? String
        )
        return [started ? .executionStarted(sessionID: scope) : .executionEnded(sessionID: scope)]
    }

    private func handleAgentState(_ object: [String: Any]) -> [RemoteEvent] {
        guard let rawSession = sessionID(object), isFocused(rawSession),
              KimiSubagentKey.mainAgentID(object["agent_id"] as? String)
        else { return [] }
        var events: [RemoteEvent] = [.agentState(
            sessionID: rawSession,
            model: object["model"] as? String,
            thinking: object["thinking"] as? String,
            permissionMode: object["permission_mode"] as? String
        )]
        if let swarm = object["swarm_mode"] as? Bool {
            events.append(.swarmModeUpdated(
                sessionID: rawSession,
                enabled: swarm,
                revision: object["profile_revision"] as? Int
            ))
        }
        return events
    }

    private func handleContext(_ object: [String: Any]) -> [RemoteEvent] {
        guard let rawSession = sessionID(object), isFocused(rawSession),
              KimiSubagentKey.mainAgentID(object["agent_id"] as? String),
              let tokens = object["context_tokens"] as? Int
        else { return [] }
        return [.contextUsage(RemoteContextUsage(
            tokens: tokens, modelProviderID: nil, modelID: nil
        ))]
    }

    private func handleInteraction(_ object: [String: Any]) -> [RemoteEvent] {
        guard let rawSession = sessionID(object), isFocused(rawSession) else { return [] }
        return (object["kind"] as? String) == "question"
            ? [.formCreated(sessionID: rawSession)]
            : [.permissionAsked(sessionID: rawSession)]
    }

    private mutating func handleTaskList(_ object: [String: Any]) -> [RemoteEvent] {
        guard let rawSession = sessionID(object), isFocused(rawSession),
              KimiSubagentKey.mainAgentID(object["agent_id"] as? String),
              let raw = object["tasks"] as? [[String: Any]]
        else { return [] }
        return [.tasks(
            sessionID: rawSession,
            shells: raw.compactMap { decode(KimiTaskDTO.self, from: $0)?.shell() }
                .filter { $0.status == "running" },
            jobs: raw.compactMap { decode(KimiTaskDTO.self, from: $0) }
                .filter { $0.kind != "shell" && $0.status == "running" }
                .map { RemoteJob(id: $0.taskID, kind: $0.kind ?? "task", sessionID: rawSession, status: $0.status ?? "") }
        )]
    }

    private mutating func handleTask(_ object: [String: Any]) -> [RemoteEvent] {
        handleTaskList(["session_id": object["session_id"] as? String ?? "",
                        "agent_id": object["agent_id"] as? String ?? "main",
                        "tasks": [object]])
    }

    private mutating func handleSessionEvent(_ object: [String: Any]) -> [RemoteEvent] {
        guard let session = object["session"] as? [String: Any],
              let id = session["id"] as? String
        else { return [] }
        let change = object["change"] as? String
        var events: [RemoteEvent] = []

        if change == "deleted" {
            events.append(.sessionDeleted(sessionID: id))
            return events
        }
        if change == "archived" || session["archived"] as? Bool == true {
            events.append(.sessionArchived(sessionID: id))
        } else if change == "restored" {
            events.append(.sessionUnarchived(sessionID: id))
        } else if change == "created" {
            events.append(.sessionCreated(sessionID: id))
        }

        if let title = session["title"] as? String {
            events.append(.sessionRenamed(sessionID: id, title: title))
        }
        if let directory = (session["environment_cwd"] as? String) ?? (session["workspace_root"] as? String) {
            events.append(.sessionMoved(sessionID: id, directory: directory))
        }
        if let activity = session["activity"] as? String {
            events.append(activity == "turn"
                ? .executionStarted(sessionID: id)
                : .executionEnded(sessionID: id))
        }
        return events
    }

    private func sessionID(_ object: [String: Any]) -> String? {
        object["session_id"] as? String
    }

    private func isFocused(_ session: String) -> Bool {
        focused == nil || focused == session
    }

    private func decode<T: Decodable>(_ type: T.Type, from object: Any) -> T? {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }
}
