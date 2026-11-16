import Foundation

/// 「这条消息要不要联网搜」的前置判断。
///
/// 开关打开不等于每条都搜：先本地挡掉明显的寒暄（零成本），剩下的再问一次模型。
/// 模型判不出来时当作要搜——宁可多搜，不可漏搜。
enum SearchIntent {
    /// 分类请求的 system prompt。只让它回一个词，别展开。
    static let systemPrompt = """
    你是联网搜索的意图分类器。判断用户这句话是否需要联网获取实时或外部信息，\
    比如新闻、价格、天气、赛果、最新事件、具体事实查证。\
    闲聊、寒暄、观点、写作、翻译、代码、数学计算等不需要联网。
    只回答 SEARCH 或 NO_SEARCH，不要解释，不要加标点。
    """

    /// 整句就是寒暄/应答时直接跳过联网。去掉空白和标点、再剥掉句尾语气词后做精确匹配，
    /// 避免「你好，帮我查下股价」这种被开头带偏，也不用为「谢谢你啦」这类枚举组合。
    static func isObviouslySmallTalk(_ text: String) -> Bool {
        var normalized = text
            .lowercased()
            .filter { !$0.isWhitespace && !$0.isPunctuation && !$0.isSymbol }
        while let last = normalized.last, trailingParticles.contains(last) {
            normalized.removeLast()
        }
        if normalized.isEmpty { return true }
        return smallTalkPhrases.contains(normalized)
    }

    /// 解析模型的回复。`NO_SEARCH` 必须先判，否则会被 `SEARCH` 前缀误命中。
    static func parse(_ reply: String) -> Bool? {
        let upper = reply.uppercased()
        if upper.contains("NO_SEARCH") || upper.contains("NO SEARCH") { return false }
        if upper.contains("SEARCH") { return true }
        return nil
    }

    private static let trailingParticles: Set<Character> = ["啦", "呀", "啊", "哦", "噢", "哈", "嘛", "呢"]

    private static let smallTalkPhrases: Set<String> = [
        "你好", "您好", "你们好", "大家好", "你好呀", "你好啊", "hello", "hi", "hey", "哈喽", "嗨",
        "在吗", "在嘛", "在么", "在不在",
        "早", "早安", "早上好", "中午好", "下午好", "晚上好", "晚安",
        "谢谢", "谢谢你", "谢谢啦", "多谢", "感谢", "感谢感谢",
        "好", "好的", "好嘞", "好滴", "行", "可以", "嗯", "嗯嗯", "哦", "噢", "ok", "okay",
        "收到", "明白", "了解",
        "再见", "拜拜", "回头聊",
        "哈哈", "哈哈哈", "嘿嘿", "笑死",
    ]
}
