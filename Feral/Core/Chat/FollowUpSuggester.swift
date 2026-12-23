import Foundation

/// 追问建议 chips：一轮正常回答结束后用轻量模型预测 1–3 条用户接下来最可能输入的追问。
enum FollowUpSuggester {
    static let defaultsKey = "feral.chat.followup"

    static let systemPrompt = "预测用户接下来最可能想输入的 1–3 条追问或下一步指令，每条 ≤20 个汉字、具体不空泛、匹配用户语言与语气。绝不写客套话（如\"谢谢\"\"不错\"）、不写反问句、不代替助手说话、不编造用户没提过的大方向；若对话涉及敏感隐私/安全风险、或刚发生报错与误解，直接输出 `[]`。只输出 JSON 数组字符串，如 `[\"...\",\"...\"]`，不要代码块和多余解释。"

    static func isEnabled(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: defaultsKey) == nil ? true : defaults.bool(forKey: defaultsKey)
    }

    /// 只取最近 2 轮问答（最多 4 条非 failure 消息），每条文本截 600 字，省 token。
    static func userPrompt(messages: [KimiChatMessage]) -> String {
        let nonFailure = messages.filter { $0.role != .failure }
        let tail = nonFailure.suffix(4)
        let lines = tail.compactMap { message -> String? in
            let text = message.content.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            let excerpt = String(text.prefix(600))
            return (message.role == .user ? "用户：" : "助手：") + excerpt
        }
        return lines.joined(separator: "\n\n")
    }

    /// 宽松解析：去围栏/散文取第一个 `[` 到最后一个 `]`，JSONSerialization 解 `[String]`；
    /// trim 后滤掉空串与 >20 字超长条（与 system 的 ≤20 字规格一致），最多取 3 条；失败返回 `[]`。
    static func parse(_ raw: String) -> [String] {
        guard let start = raw.firstIndex(of: "["),
              let end = raw.lastIndex(of: "]"),
              start <= end
        else { return [] }

        let slice = String(raw[start...end])
        guard let data = slice.data(using: .utf8),
              let array = try? JSONSerialization.jsonObject(with: data) as? [String]
        else { return [] }

        let cleaned = array
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && $0.count <= 20 }
        return Array(cleaned.prefix(3))
    }
}
