import Foundation

nonisolated enum KimiMapping {
    static func session(_ dto: KimiSessionDTO) -> RemoteSession {
        RemoteSession(
            id: dto.id,
            projectID: dto.workspaceID,
            title: dto.title ?? "",
            directory: dto.environmentCwd ?? dto.workspaceRoot ?? dto.cwd ?? "",
            updatedAt: KimiDate.parse(dto.updatedAt ?? dto.createdAt),
            idleMilliseconds: nil,
            viewedMilliseconds: nil,
            model: nil,
            agent: nil,
            cost: nil,
            parentID: nil
        )
    }

    static func project(_ dto: KimiWorkspaceDTO) -> RemoteProject {
        RemoteProject(
            id: dto.id,
            name: dto.name ?? URL(fileURLWithPath: dto.root).lastPathComponent,
            directory: dto.root
        )
    }

    static func model(_ dto: KimiModelDTO) -> RemoteModelInfo {
        RemoteModelInfo(
            providerID: dto.provider,
            modelID: dto.model,
            name: dto.displayName ?? dto.model,
            contextLimit: dto.maxContextSize
        )
    }

    static func mcp(_ dto: KimiMCPServerDTO) -> RemoteMCPServer {
        let status: String
        switch dto.config?.enabled {
        case true?: status = "connected"
        case false?: status = "disabled"
        case nil: status = "unknown"
        }
        return RemoteMCPServer(name: dto.name, status: status)
    }
}

extension KimiMapping {
    static func messages(turn: KimiTurnDTO, sessionID: String) -> [RemoteMessage] {
        var rows: [RemoteMessage] = []
        var step: StepAccumulator?

        func flush() {
            guard let current = step else { return }
            rows.append(current.message(turn: turn))
            step = nil
        }

        for item in turn.items {
            switch item.type {
            case "user_message":
                flush()
                rows.append(userMessage(item, sessionID: sessionID))
            case "reasoning", "assistant_message", "tool_call":
                let index = item.stepIndex ?? 0
                if step?.index != index {
                    flush()
                    step = StepAccumulator(index: index)
                }
                step?.add(item, sessionID: sessionID)
            case "notification":
                flush()
                let text = [item.title, item.body]
                    .compactMap { $0 }
                    .filter { !$0.isEmpty }
                    .joined(separator: "：")
                if !text.isEmpty {
                    rows.append(RemoteMessage(id: item.itemID, role: .system, text: text))
                }
            case "system":
                flush()
                let text = item.kind == "compaction" ? "上下文已压缩" : "系统消息"
                rows.append(RemoteMessage(id: item.itemID, role: .system, text: text))
            default:
                break
            }
        }
        flush()
        return rows
    }

    static func messageID(turnID: String, step: Int) -> String {
        "\(turnID):\(step)"
    }

    static func tool(from item: KimiItemDTO, sessionID: String? = nil) -> RemoteTool {
        let display = item.display
        let failedOutcomes: Set<String> = [
            "failed", "cancelled", "canceled", "denied", "killed", "timed_out", "lost",
        ]
        let status: RemoteTool.Status
        if let outcome = item.outcome, failedOutcomes.contains(outcome) {
            status = .failed
        } else if item.status == "ended" {
            status = .succeeded
        } else {
            status = .running
        }

        let input = displayInput(display) ?? item.input?.text
        let output = item.output?.text ?? item.error?.text
        let diff = displayDiff(display)
        let files = [display?.path].compactMap { $0 }
        let changedFiles: [String]
        if let display, display.kind == "diff"
            || (display.kind == "file_io" && isFileMutation(display.operation)) {
            changedFiles = [display.path].compactMap { $0 }
        } else {
            changedFiles = []
        }

        let name = item.name ?? "工具"
        let subagent = subagentFields(item: item, name: name, sessionID: sessionID)
        return RemoteTool(
            id: item.itemID,
            name: name,
            status: status,
            input: input,
            output: output,
            diff: diff,
            files: files,
            subagentSessionID: subagent.sessionID,
            subagentAgent: subagent.agent,
            subagentDescription: subagent.description,
            subagentSessionIDs: subagent.sessionIDs,
            subagentItemSummaries: KimiSubagentSupport.swarmItems(from: item.input),
            changedFiles: changedFiles
        )
    }

    private static func subagentFields(
        item: KimiItemDTO, name: String, sessionID: String?
    ) -> (sessionID: String?, agent: String?, description: String?, sessionIDs: [String]) {
        guard KimiSubagentSupport.subagentToolName(name) else { return (nil, nil, nil, []) }
        let keys = KimiSubagentSupport.childAgentIDs(from: item.agentRefs).compactMap { agentID -> String? in
            sessionID.map { KimiSubagentKey.make(sessionID: $0, agentID: agentID) }
        }
        let agent = KimiSubagentSupport.nonEmpty(item.display?.agentName)
        let description = KimiSubagentSupport.nonEmpty(item.display?.prompt)
        return (keys.first, agent, description, keys)
    }

    private static let fileMutationOperations: Set<String> = [
        "write", "edit", "create", "update", "append", "patch",
        "delete", "remove", "move", "rename",
    ]

    private static func isFileMutation(_ operation: String?) -> Bool {
        guard let operation else { return false }
        return fileMutationOperations.contains(operation.lowercased())
    }

    private static func userMessage(_ item: KimiItemDTO, sessionID: String) -> RemoteMessage {
        let images = (item.attachments ?? []).enumerated().compactMap { index, attachment -> RemoteImage? in
            guard attachment.kind == "image" else { return nil }
            let id = "\(item.itemID):\(index)"
            if let fileID = attachment.fileID {
                return RemoteImage(
                    id: id,
                    remote: RemoteImageRef(
                        sessionID: sessionID,
                        fileID: fileID,
                        mime: attachment.mediaType ?? "image/jpeg",
                        name: attachment.name
                    )
                )
            }
            // Kimi 的历史消息通常把图片内联成 data URL，不再走 media 接口。
            if let url = attachment.url, let data = inlineImageData(url) {
                return RemoteImage(
                    id: id,
                    data: data,
                    mime: attachment.mediaType ?? mimeType(of: url) ?? "image/jpeg",
                    name: attachment.name
                )
            }
            return nil
        }
        let files = (item.attachments ?? []).compactMap { attachment -> RemoteFileReference? in
            guard attachment.kind != "image", let fileID = attachment.fileID else { return nil }
            return RemoteFileReference(
                name: attachment.name ?? fileID,
                mime: attachment.mediaType ?? "application/octet-stream",
                path: "", fileID: fileID
            )
        }
        return RemoteMessage(
            id: item.itemID,
            role: .user,
            text: item.text ?? "",
            images: images,
            files: files,
            promptIDs: item.promptIDs ?? []
        )
    }


    private static func inlineImageData(_ url: String) -> Data? {
        guard url.hasPrefix("data:"),
              let comma = url.firstIndex(of: ","),
              url[url.startIndex..<comma].hasSuffix(";base64")
        else { return nil }
        return Data(
            base64Encoded: String(url[url.index(after: comma)...]),
            options: .ignoreUnknownCharacters
        )
    }

    private static func mimeType(of url: String) -> String? {
        guard url.hasPrefix("data:"),
              let semicolon = url.firstIndex(of: ";")
        else { return nil }
        let start = url.index(url.startIndex, offsetBy: 5)
        guard start < semicolon else { return nil }
        return String(url[start..<semicolon])
    }

    private static func displayInput(_ display: KimiToolDisplayDTO?) -> String? {
        guard let display else { return nil }
        switch display.kind {
        case "command":
            return display.command.map { "$ \($0)" }
        case "file_io":
            return [display.operation, display.path].compactMap { $0 }.joined(separator: " ")
        case "diff":
            return display.path.map { "diff \($0)" }
        case "search":
            return display.query.map { "搜索 \($0)" }
        case "url_fetch":
            return display.url.map { "抓取 \($0)" }
        case "agent_call":
            return display.prompt ?? display.summary
        case "skill_call":
            return display.summary
        default:
            return display.summary ?? display.path ?? display.command
        }
    }

    static func displayDiff(_ display: KimiToolDisplayDTO?) -> String? {
        guard let display else { return nil }
        guard display.kind == "diff" || display.kind == "file_io" else { return nil }
        guard let before = display.before, let after = display.after else { return nil }
        let path = display.path ?? ""
        var lines = ["--- a/\(path)", "+++ b/\(path)"]
        lines.append(contentsOf: before.split(separator: "\n", omittingEmptySubsequences: false).map { "-\($0)" })
        lines.append(contentsOf: after.split(separator: "\n", omittingEmptySubsequences: false).map { "+\($0)" })
        return lines.joined(separator: "\n")
    }

    private struct StepAccumulator {
        var index: Int
        var reasoning: [String] = []
        var tools: [RemoteTool] = []
        var text: [String] = []
        var created: Date?
        var completed: Date?

        mutating func add(_ item: KimiItemDTO, sessionID: String) {
            switch item.type {
            case "reasoning":
                if let text = item.text, !text.isEmpty { reasoning.append(text) }
            case "assistant_message":
                if let value = item.text, !value.isEmpty { text.append(value) }
            case "tool_call":
                tools.append(KimiMapping.tool(from: item, sessionID: sessionID))
            default:
                break
            }
            if created == nil {
                created = KimiDate.optional(item.createdAt)
            }
            if let endedAt = KimiDate.optional(item.endedAt) {
                completed = endedAt
            }
        }

        func message(turn: KimiTurnDTO) -> RemoteMessage {
            let createdMilliseconds = created?.timeIntervalSince1970
            let completedMilliseconds = (completed ?? (turn.status == "ended"
                ? KimiDate.optional(turn.endedAt) : nil))?.timeIntervalSince1970
            return RemoteMessage(
                id: KimiMapping.messageID(turnID: turn.turnID, step: index),
                role: .assistant,
                text: text.joined(separator: "\n\n"),
                reasoning: reasoning.joined(separator: "\n\n"),
                tools: tools,
                model: nil,
                agent: nil,
                durationMilliseconds: turn.durationMS.map(Int64.init),
                createdMilliseconds: createdMilliseconds.map { $0 * 1_000 },
                completedMilliseconds: completedMilliseconds.map { $0 * 1_000 }
            )
        }
    }
}
