import Foundation

nonisolated struct KimiAgentRefDTO: Decodable {
    var agentID: String
    var role: String?
    var swarmIndex: Int?

    private enum CodingKeys: String, CodingKey {
        case agentID = "agent_id"
        case role
        case swarmIndex = "swarm_index"
    }
}

/// Kimi 子代理在同一 KAP session 下以独立 agent_id 运行；
/// 这里把它编码成 store/UI 可区分的子作用域 key，避免与根会话 selectedSessionID 混淆。
nonisolated enum KimiSubagentKey {
    private static let separator = "::"

    static func make(sessionID: String, agentID: String) -> String {
        "\(sessionID)\(separator)\(agentID)"
    }

    static func parse(_ value: String) -> (sessionID: String, agentID: String)? {
        guard let range = value.range(of: separator, options: .backwards) else { return nil }
        let sessionID = String(value[..<range.lowerBound])
        let agentID = String(value[range.upperBound...])
        guard !sessionID.isEmpty, !agentID.isEmpty else { return nil }
        return (sessionID, agentID)
    }

    static func scopeKey(sessionID: String, agentID: String?) -> String {
        guard let agentID, agentID != "main", !agentID.isEmpty else { return sessionID }
        return make(sessionID: sessionID, agentID: agentID)
    }

    static func mainAgentID(_ agentID: String?) -> Bool {
        agentID == nil || agentID == "main"
    }
}

nonisolated enum KimiSubagentSupport {
    static func subagentToolName(_ name: String?) -> Bool {
        let lowered = (name ?? "").lowercased()
        return lowered == "task" || lowered == "subagent" || lowered == "agent"
            || lowered == "agentswarm"
    }

    /// 返回与 ids 严格同下标的任务项摘要（按 1-based swarm_index 对齐 items），无对应项用空串占位。
    static func swarmLayout(
        refs: [KimiAgentRefDTO]?, sessionID: String?, input: KimiJSON?
    ) -> (ids: [String], summaries: [String]) {
        guard let sessionID else { return ([], []) }
        let values = positionalItems(from: input)
        var seen: Set<String> = []
        var ids: [String] = []
        var summaries: [String] = []
        for (position, ref) in (refs ?? []).enumerated() where !ref.agentID.isEmpty && ref.agentID != "main" {
            guard seen.insert(ref.agentID).inserted else { continue }
            ids.append(KimiSubagentKey.make(sessionID: sessionID, agentID: ref.agentID))
            let preferred = ref.swarmIndex.map { $0 - 1 }
            let itemIndex = preferred.flatMap { values.indices.contains($0) ? $0 : nil } ?? position
            summaries.append(values.indices.contains(itemIndex) ? nonEmpty(values[itemIndex]) ?? "" : "")
        }
        return (ids, summaries)
    }

    private static func positionalItems(from input: KimiJSON?) -> [String] {
        guard case let .object(fields) = input,
              case let .array(items) = fields["items"] else { return [] }
        return items.map { item in
            if case let .string(text) = item { return text }
            return ""
        }
    }

    static func nonEmpty(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
