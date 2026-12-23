import Foundation

/// Kimi 子代理在同一 KAP session 下以独立 `agent_id` 运行；
/// 编码为 `sessionID::agentID` 仅作本地作用域 key，不能拼进 HTTP URL（回复请求仍用根 sessionID）。
public enum KimiSubagentKey {
    private static let separator = "::"

    public static func make(sessionID: String, agentID: String) -> String {
        "\(sessionID)\(separator)\(agentID)"
    }

    /// 解析非 main 的子代理作用域 key。
    /// - 与 Feral 一致按最后一个 `::`（`.backwards`）拆分，两边均非空才有效。
    /// - 按 Plan K1 约定：`agentID == "main"`（如 `"s::main"`）返回 `nil`，仅返回非 main 子代理 scope；
    ///   调用方对 `nil` 回退为根会话 + `"main"` 即可。
    public static func parse(_ value: String) -> (sessionID: String, agentID: String)? {
        guard let range = value.range(of: separator, options: .backwards) else { return nil }
        let sessionID = String(value[..<range.lowerBound])
        let agentID = String(value[range.upperBound...])
        guard !sessionID.isEmpty, !agentID.isEmpty, agentID != "main" else { return nil }
        return (sessionID, agentID)
    }

    /// 始终解析出 `(纯 sessionID, agentID)`：保证返回的 `sessionID` 不含 `::` 分隔符。
    public static func resolveScope(_ value: String) -> (sessionID: String, agentID: String) {
        if let parsed = parse(value) { return parsed }
        if let range = value.range(of: separator, options: .backwards) {
            let sessionID = String(value[..<range.lowerBound])
            let tail = String(value[range.upperBound...])
            if !sessionID.isEmpty, tail == "main" || tail.isEmpty {
                return (sessionID, "main")
            }
        }
        return (value, "main")
    }

    public static func scopeKey(sessionID: String, agentID: String?) -> String {
        guard let agentID, agentID != "main", !agentID.isEmpty else { return sessionID }
        return make(sessionID: sessionID, agentID: agentID)
    }

    public static func mainAgentID(_ agentID: String?) -> Bool {
        agentID == nil || agentID == "main"
    }
}
