import Testing

@testable import Feral

/// 联网搜索的前置判断：本地先挡明显寒暄，剩下的再问模型。
@Suite("搜索意图")
struct SearchIntentTests {
    @Test(
        "明显寒暄不搜",
        arguments: [
            "你好啊", "你好", "您好！", "在吗？", "在不在", "谢谢", "谢谢你啦",
            "好的", "嗯嗯", "收到", "早", "早上好", "晚安", "再见", "拜拜",
            "hello", "Hi", "ok", "哈哈", "👍", "……", "  ",
        ]
    )
    func smallTalkSkipsSearch(text: String) {
        #expect(SearchIntent.isObviouslySmallTalk(text))
    }

    @Test(
        "带实际问题的句子不当作寒暄",
        arguments: [
            "你好，帮我查下今天的股价",
            "今天天气怎么样",
            "帮我写一个 Swift 排序",
            "1+1 等于几",
            "推荐几个北京好吃的餐厅",
            "在吗？帮我看看这段代码",
        ]
    )
    func realQuestionIsNotSmallTalk(text: String) {
        #expect(!SearchIntent.isObviouslySmallTalk(text))
    }

    @Test("分类回复解析：NO_SEARCH 优先，认不出返回 nil")
    func parsesReply() {
        #expect(SearchIntent.parse("NO_SEARCH") == false)
        #expect(SearchIntent.parse("no_search") == false)
        #expect(SearchIntent.parse("NO SEARCH") == false)
        #expect(SearchIntent.parse("SEARCH") == true)
        #expect(SearchIntent.parse("  需要联网：SEARCH  ") == true)
        #expect(SearchIntent.parse("说不准") == nil)
        #expect(SearchIntent.parse("") == nil)
    }
}
