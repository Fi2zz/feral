import Foundation

/// 把 KAP WebSocket 帧转成 provider 无关的 `RemoteEvent`。
nonisolated struct KimiFrameRouter {
    private var focused: String?
    private var items: [String: Item] = [:]
    private var toolOutputs: [String: String] = [:]

    private struct Item {
        var turnID: String
        var step: Int
        var name: String?
        var type: String
    }

    mutating func focus(_ sessionID: String?) {
        focused = sessionID
        items = [:]
        toolOutputs = [:]
    }

    mutating func handle(_ text: String) -> [RemoteEvent] {
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = object["type"] as? String
        else { return [] }

        switch type {
        case "turns":
            return handleTurns(data)
        case "item.delta":
            return handleDelta(object)
        case "item.started", "item.updated", "item.ended":
            return handleItem(object)
        case "turn.started":
            guard let session = sessionID(object), isFocused(session) else { return [] }
            return [.executionStarted(sessionID: session)]
        case "turn.ended":
            guard let session = sessionID(object), isFocused(session) else { return [] }
            return [.executionEnded(sessionID: session)]
        case "agent":
            guard let session = sessionID(object), isFocused(session) else { return [] }
            return [.agentState(
                sessionID: session,
                model: object["model"] as? String,
                thinking: object["thinking"] as? String,
                permissionMode: object["permission_mode"] as? String
            )]
        case "context":
            guard let session = sessionID(object), isFocused(session),
                  let tokens = object["context_tokens"] as? Int
            else { return [] }
            return [.contextUsage(RemoteContextUsage(
                tokens: tokens, modelProviderID: nil, modelID: nil
            ))]
        case "task.list":
            return handleTaskList(object)
        case "task":
            return handleTask(object)
        case "session", "session_event":
            return handleSessionEvent(object)
        case "interaction":
            guard let session = sessionID(object), isFocused(session) else { return [] }
            return (object["kind"] as? String) == "question"
                ? [.formCreated(sessionID: session)]
                : [.permissionAsked(sessionID: session)]
        default:
            return []
        }
    }

    private mutating func handleTurns(_ data: Data) -> [RemoteEvent] {
        guard let frame = try? JSONDecoder().decode(KimiTurnsFrame.self, from: data) else {
            return []
        }
        if let focused, frame.sessionID != focused { return [] }
        var messages: [RemoteMessage] = []
        for turn in frame.turns.sorted(by: { $0.ordinal < $1.ordinal }) {
            for item in turn.items {
                guard ["assistant_message", "reasoning", "tool_call"].contains(item.type) else {
                    continue
                }
                items[item.itemID] = Item(
                    turnID: turn.turnID,
                    step: item.stepIndex ?? 0,
                    name: item.name,
                    type: item.type
                )
                if item.type == "tool_call" {
                    toolOutputs[item.itemID] = item.output?.text ?? ""
                }
            }
            messages.append(contentsOf: KimiMapping.messages(turn: turn, sessionID: frame.sessionID))
        }
        return [.snapshot(
            sessionID: frame.sessionID,
            messages: messages,
            hasMore: frame.hasMore ?? true
        )]
    }

    private mutating func handleDelta(_ object: [String: Any]) -> [RemoteEvent] {
        guard let session = sessionID(object), isFocused(session),
              let itemID = object["item_id"] as? String,
              let field = object["field"] as? String,
              let delta = object["delta"] as? String,
              let info = items[itemID]
        else { return [] }
        let messageID = "\(info.turnID):\(info.step)"
        switch field {
        case "text":
            if info.type == "reasoning" {
                return [.reasoningDelta(
                    sessionID: session,
                    messageID: messageID,
                    ordinal: info.step,
                    delta: delta
                )]
            }
            return [.textDelta(
                sessionID: session,
                messageID: messageID,
                ordinal: info.step,
                delta: delta
            )]
        case "output":
            let output = (toolOutputs[itemID] ?? "") + delta
            toolOutputs[itemID] = output
            return [.tool(
                sessionID: session,
                messageID: messageID,
                toolID: itemID,
                name: info.name,
                status: .running,
                output: output,
                input: nil
            )]
        default:
            return []
        }
    }

    private mutating func handleItem(_ object: [String: Any]) -> [RemoteEvent] {
        guard let session = sessionID(object), isFocused(session),
              let raw = object["item"] as? [String: Any],
              let item = decode(KimiItemDTO.self, from: raw)
        else { return [] }
        let known = items[item.itemID]
        let turnID = object["turn_id"] as? String ?? known?.turnID ?? ""
        let step = item.stepIndex ?? known?.step ?? 0
        guard !turnID.isEmpty else { return [] }
        let messageID = "\(turnID):\(step)"

        switch item.type {
        case "tool_call":
            items[item.itemID] = Item(
                turnID: turnID, step: step, name: item.name, type: item.type
            )
            if item.output != nil {
                toolOutputs[item.itemID] = item.output?.text ?? ""
            }
            let tool = KimiMapping.tool(from: item)
            return [.tool(
                sessionID: session,
                messageID: messageID,
                toolID: item.itemID,
                name: tool.name,
                status: tool.status,
                output: tool.output,
                input: tool.input
            )]
        case "assistant_message", "reasoning":
            items[item.itemID] = Item(
                turnID: turnID, step: step, name: nil, type: item.type
            )
        default:
            break
        }
        return []
    }

    private mutating func handleTaskList(_ object: [String: Any]) -> [RemoteEvent] {
        guard let session = sessionID(object), isFocused(session),
              let raw = object["tasks"] as? [[String: Any]]
        else { return [] }
        return [.tasks(
            sessionID: session,
            shells: raw.compactMap { decode(KimiTaskDTO.self, from: $0)?.shell() }
                .filter { $0.status == "running" },
            jobs: raw.compactMap { decode(KimiTaskDTO.self, from: $0) }
                .filter { $0.kind != "shell" && $0.status == "running" }
                .map { RemoteJob(id: $0.taskID, kind: $0.kind ?? "task", sessionID: session, status: $0.status ?? "") }
        )]
    }

    private mutating func handleTask(_ object: [String: Any]) -> [RemoteEvent] {
        handleTaskList(["session_id": object["session_id"] as? String ?? "",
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
