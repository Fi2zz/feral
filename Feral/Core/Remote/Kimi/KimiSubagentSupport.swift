import Foundation

nonisolated struct KimiAgentRefDTO: Decodable {
    var agentID: String
    var role: String?

    private enum CodingKeys: String, CodingKey {
        case agentID = "agent_id"
        case role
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

    static func childAgentIDs(from refs: [KimiAgentRefDTO]?) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for ref in refs ?? [] where !ref.agentID.isEmpty && ref.agentID != "main" {
            if seen.insert(ref.agentID).inserted { result.append(ref.agentID) }
        }
        return result
    }

    static func swarmItems(from input: KimiJSON?) -> [String] {
        guard case let .object(fields) = input,
              case let .array(items) = fields["items"] else { return [] }
        return items.compactMap { item -> String? in
            guard case let .string(text) = item else { return nil }
            return nonEmpty(text)
        }
    }

    static func nonEmpty(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
