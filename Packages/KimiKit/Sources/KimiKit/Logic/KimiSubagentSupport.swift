import Foundation

public struct KimiSubagentMember: Equatable, Sendable {
    public var agentID: String
    public var scopedKey: String?
    public var summary: String
    public var role: String?
    public var swarmIndex: Int?

    public init(
        agentID: String,
        scopedKey: String? = nil,
        summary: String = "",
        role: String? = nil,
        swarmIndex: Int? = nil
    ) {
        self.agentID = agentID
        self.scopedKey = scopedKey
        self.summary = summary
        self.role = role
        self.swarmIndex = swarmIndex
    }
}

public struct KimiSubagentInfo: Equatable, Sendable {
    public var isSubagentCall: Bool
    public var agent: String?
    public var description: String?
    public var prompt: String?
    public var sessionID: String?
    public var sessionIDs: [String]
    public var agentIDs: [String]
    public var itemSummaries: [String]

    public init(
        isSubagentCall: Bool = false,
        agent: String? = nil,
        description: String? = nil,
        prompt: String? = nil,
        sessionID: String? = nil,
        sessionIDs: [String] = [],
        agentIDs: [String] = [],
        itemSummaries: [String] = []
    ) {
        self.isSubagentCall = isSubagentCall
        self.agent = agent
        self.description = description
        self.prompt = prompt
        self.sessionID = sessionID
        self.sessionIDs = sessionIDs
        self.agentIDs = agentIDs
        self.itemSummaries = itemSummaries
    }
}

/// 子代理工具成员展开与纯解析逻辑（迁移自 Feral `KimiSubagentSupport` 并修复 `resume_agent_ids` 摘要为空问题）。
public enum KimiSubagentSupport {
    public static func subagentToolName(_ name: String?) -> Bool {
        let lowered = (name ?? "").lowercased()
        return lowered == "task" || lowered == "subagent" || lowered == "agent" || lowered == "agentswarm"
    }

    public static func nonEmpty(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    public static func positionalItems(from input: JSONValue?) -> [String] {
        guard let items = input?["items"]?.arrayValue else { return [] }
        return items.map { item in
            if let text = item.stringValue { return text }
            if let desc = item["description"]?.stringValue { return desc }
            if let prompt = item["prompt"]?.stringValue { return prompt }
            return ""
        }
    }

    /// 返回与 ids 严格同下标的任务项摘要（1-based `swarm_index` 对齐 `items`，resume 成员优先用 resume prompt）。
    public static func swarmLayout(
        refs: [KimiAgentRef]?,
        sessionID: String?,
        input: JSONValue?
    ) -> (ids: [String], summaries: [String]) {
        guard let sessionID else { return ([], []) }
        let members = buildMembers(
            refs: refs,
            input: input,
            fieldsTask: nil,
            displayPrompt: nil,
            sessionID: sessionID
        )
        return (members.map { $0.scopedKey ?? "" }, members.map(\.summary))
    }

    /// 从 `KimiItem` 提取成员列表（`agent_refs` + `resume_agent_ids` + `fields.task.agentId` + `input.resume`）。
    public static func members(from item: KimiItem, sessionID: String? = nil) -> [KimiSubagentMember] {
        let fieldsTask = taskFields(from: item)
        guard subagentToolName(item.name) || fieldsTask != nil else { return [] }
        return buildMembers(
            refs: item.agentRefs,
            input: item.input,
            fieldsTask: fieldsTask,
            displayPrompt: item.display?.prompt,
            sessionID: sessionID
        )
    }

    /// 供 K6 mapper / 子代理卡片直接消费的聚合信息（含 scoped session key、agent type、短标题、成员摘要）。
    public static func info(for item: KimiItem, sessionID: String? = nil) -> KimiSubagentInfo {
        let isSub = subagentToolName(item.name)
        let fieldsTask = taskFields(from: item)
        guard isSub || fieldsTask != nil else {
            return KimiSubagentInfo(isSubagentCall: false)
        }
        let input = item.input
        let members = members(from: item, sessionID: sessionID)

        let agent = firstNonEmpty(
            input?["subagent_type"]?.stringValue,
            fieldsTask?["subagentType"]?.stringValue,
            fieldsTask?["subagent_type"]?.stringValue,
            item.display?.agentName
        )
        let shortDescription = firstNonEmpty(
            input?["description"]?.stringValue,
            fieldsTask?["description"]?.stringValue,
            item.display?.description,
            item.display?.prompt,
            members.first?.summary
        )
        let prompt = firstNonEmpty(input?["prompt"]?.stringValue, item.display?.prompt)

        let agentIDs = members.map(\.agentID)
        let sessionIDs = members.compactMap(\.scopedKey)
        let summaries = members.map(\.summary)
        return KimiSubagentInfo(
            isSubagentCall: isSub,
            agent: agent,
            description: shortDescription,
            prompt: prompt,
            sessionID: sessionIDs.first,
            sessionIDs: sessionIDs,
            agentIDs: agentIDs,
            itemSummaries: summaries
        )
    }

    // MARK: - Private

    private static func taskFields(from item: KimiItem) -> JSONValue? {
        let raw = item.fields?["task"] ?? item.display?.task
        return raw?.objectValue != nil ? raw : nil
    }

    private static func buildMembers(
        refs: [KimiAgentRef]?,
        input: JSONValue?,
        fieldsTask: JSONValue?,
        displayPrompt: String?,
        sessionID: String?
    ) -> [KimiSubagentMember] {
        let values = positionalItems(from: input)
        let resumeMap = resumePromptMap(from: input)
        let resumeCount = resumeMap.count
        var members: [KimiSubagentMember] = []
        var seen: Set<String> = []
        var spawnPosition = 0

        func scoped(_ raw: String) -> String? {
            sessionID.map { KimiSubagentKey.make(sessionID: $0, agentID: raw) }
        }

        for ref in refs ?? [] where !ref.agentId.isEmpty && ref.agentId != "main" {
            guard seen.insert(ref.agentId).inserted else { continue }
            let isResumed = resumeMap[ref.agentId] != nil
            let summary = resolveSummary(
                agentID: ref.agentId,
                spawnPosition: spawnPosition,
                swarmIndex: ref.swarmIndex,
                values: values,
                resumeMap: resumeMap,
                resumeCount: resumeCount
            )
            if !isResumed {
                spawnPosition += 1
            }
            members.append(KimiSubagentMember(
                agentID: ref.agentId,
                scopedKey: scoped(ref.agentId),
                summary: summary,
                role: ref.role,
                swarmIndex: ref.swarmIndex
            ))
        }

        // resume_agent_ids 中未出现在 agent_refs 里的 key 也补齐成成员项（字典按 key 排序保证确定性）
        for key in resumeMap.keys.sorted() where !seen.contains(key) {
            guard !key.isEmpty, key != "main" else { continue }
            seen.insert(key)
            let summary = nonEmpty(resumeMap[key]) ?? ""
            members.append(KimiSubagentMember(
                agentID: key,
                scopedKey: scoped(key),
                summary: summary,
                role: "resume",
                swarmIndex: nil
            ))
        }

        // 早期还没有 agent_refs 时的兜底：fields.task.agentId 与 input.resume
        if members.isEmpty {
            let fallbackSummary = firstNonEmpty(
                fieldsTask?["description"]?.stringValue,
                input?["prompt"]?.stringValue,
                displayPrompt,
                input?["description"]?.stringValue
            ) ?? ""

            if let taskAgentID = firstNonEmpty(
                fieldsTask?["agentId"]?.stringValue,
                fieldsTask?["agent_id"]?.stringValue
            ), taskAgentID != "main", seen.insert(taskAgentID).inserted {
                members.append(KimiSubagentMember(
                    agentID: taskAgentID,
                    scopedKey: scoped(taskAgentID),
                    summary: fallbackSummary,
                    role: "task",
                    swarmIndex: nil
                ))
            }

            if let resumeID = nonEmpty(input?["resume"]?.stringValue),
               resumeID != "main", seen.insert(resumeID).inserted {
                members.append(KimiSubagentMember(
                    agentID: resumeID,
                    scopedKey: scoped(resumeID),
                    summary: nonEmpty(input?["prompt"]?.stringValue) ?? fallbackSummary,
                    role: "resume",
                    swarmIndex: nil
                ))
            }
        }

        return members
    }

    private static func resolveSummary(
        agentID: String,
        spawnPosition: Int,
        swarmIndex: Int?,
        values: [String],
        resumeMap: [String: String],
        resumeCount: Int
    ) -> String {
        if let resumeText = nonEmpty(resumeMap[agentID]) {
            return resumeText
        }
        var candidates: [Int] = []
        if let swarmIndex {
            if resumeCount > 0 {
                candidates.append(swarmIndex - 1 - resumeCount)
            }
            candidates.append(swarmIndex - 1)
        }
        candidates.append(spawnPosition)

        var visited: Set<Int> = []
        for idx in candidates where visited.insert(idx).inserted {
            if values.indices.contains(idx), let text = nonEmpty(values[idx]) {
                return text
            }
        }
        return ""
    }

    private static func resumePromptMap(from input: JSONValue?) -> [String: String] {
        let raw = input?["resume_agent_ids"] ?? input?["resumeAgentIds"]
        guard let obj = raw?.objectValue else { return [:] }
        var result: [String: String] = [:]
        for (key, value) in obj {
            if let text = value.stringValue {
                result[key] = text
            }
        }
        return result
    }

    private static func firstNonEmpty(_ values: String?...) -> String? {
        for value in values {
            if let result = nonEmpty(value) { return result }
        }
        return nil
    }
}
