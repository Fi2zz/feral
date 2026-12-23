import Foundation
import SwiftData
import SwiftUI
import SwiftusLLM
import Testing
import UIKit

@testable import Feral

// MARK: - 标题清洗与标题存储一致性

@MainActor
@Suite("本地 Chat 语义标题与存储", .serialized)
struct LocalChatTitleTests {
    @Test("清洗脏输入：引号/书名号/#/换行/句末标点/超长截断与空结果")
    func sanitizeDirtyInputs() {
        let cases: [(String, String?)] = [
            ("\"SwiftUI 并发入门\"\n补充说明第二行", "SwiftUI 并发入门"),
            ("《Swift 并发编程》。", "Swift 并发编程"),
            ("### 「快速了解 SwiftUI」", "快速了解 SwiftUI"),
            ("\n\n  “数据结构与算法”：  \n", "数据结构与算法"),
            ("'Rust 生命周期'：\n正文忽略", "Rust 生命周期"),
            ("**核心主题总结。**", "核心主题总结"),
            ("`命令行工具`", "命令行工具"),
            ("标题：\n副标题", "标题"),
            (String(repeating: "长", count: 55) + "。", String(repeating: "长", count: 40)),
            ("", nil),
            ("   \n\n  \n", nil),
            ("\"\"\"\"。", nil),
            ("#「」。", nil),
        ]
        for (raw, expected) in cases {
            #expect(ChatTitleGenerator.sanitize(raw) == expected, "清洗结果不符：\(raw)")
        }
    }

    @Test("generatedTitles 与手动 titles 分离且优先级与回退正确")
    func generatedTitlesSeparateFromManual() throws {
        let defaults = try isolatedDefaults()
        let id = UUID()

        ConversationMetadataStore.setGeneratedTitle("智能标题", for: id, in: defaults)
        #expect(ConversationMetadataStore.generatedTitle(for: id, in: defaults) == "智能标题")
        #expect(ConversationMetadataStore.manualTitle(for: id, in: defaults) == nil)
        #expect(ConversationMetadataStore.title(for: id, in: defaults) == "智能标题")

        ConversationMetadataStore.setTitle("手改标题", for: id, in: defaults)
        #expect(ConversationMetadataStore.title(for: id, in: defaults) == "手改标题")
        #expect(ConversationMetadataStore.manualTitle(for: id, in: defaults) == "手改标题")
        #expect(ConversationMetadataStore.generatedTitle(for: id, in: defaults) == "智能标题", "手改不清空已生成的智能标题")

        ConversationMetadataStore.setTitle(nil, for: id, in: defaults)
        #expect(ConversationMetadataStore.title(for: id, in: defaults) == "智能标题", "删掉手动标题后回退 generatedTitles")

        ConversationMetadataStore.setGeneratedTitle("   ", for: id, in: defaults)
        #expect(ConversationMetadataStore.generatedTitle(for: id, in: defaults) == nil, "空白生成标题与 setTitle 一致按清除处理")

        ConversationMetadataStore.setGeneratedTitle("恢复智能标题", for: id, in: defaults)
        ConversationMetadataStore.removeGeneratedTitle(for: id, in: defaults)
        #expect(ConversationMetadataStore.title(for: id, in: defaults) == nil)
        #expect(ConversationMetadataStore.displayTitle(for: id, fallback: "首条兜底", in: defaults) == "首条兜底")

        ConversationMetadataStore.setGeneratedTitle("另一标题", for: id, in: defaults)
        ConversationMetadataStore.setTitle("手动", for: id, in: defaults)
        ConversationMetadataStore.remove(id, in: defaults)
        #expect(ConversationMetadataStore.manualTitle(for: id, in: defaults) == nil)
        #expect(ConversationMetadataStore.generatedTitle(for: id, in: defaults) == nil, "删会话一并清理 generatedTitles")
    }

    @Test("列表摘要、搜索、ChatStore 与 displayTitle 三处标题完全一致")
    func threePlacesShareTitlePriority() throws {
        let context = try freshContext()
        let defaults = try isolatedDefaults()
        let cid = UUID()
        let id1 = UUID()
        let id2 = UUID()
        let messages = [
            KimiChatMessage(id: id1, role: .user, content: "第一条用户原始问题", createdAt: Date(timeIntervalSince1970: 100), conversationID: cid),
            KimiChatMessage(id: id2, role: .assistant, content: "包含暗号关键词的回答", createdAt: Date(timeIntervalSince1970: 200), conversationID: cid),
        ]
        for m in messages {
            context.insert(m)
        }
        try context.save()

        // 1) 纯函数层：无标题时回退首条 user 24 字
        #expect(ConversationLog.displayTitle(for: cid, in: messages) == "第一条用户原始问题")
        #expect(ConversationLog.summaries(from: messages).first?.title == "第一条用户原始问题")
        #expect(ConversationSearch.results(for: "暗号", in: messages).first?.conversationTitle == "第一条用户原始问题")

        // 2) 只有 generatedTitles：三处一致
        ConversationMetadataStore.setGeneratedTitle("智能生成题", for: cid, in: defaults)
        let gen = ConversationMetadataStore.generatedTitles(in: defaults)
        #expect(ConversationLog.displayTitle(for: cid, in: messages, generatedTitles: gen) == "智能生成题")
        #expect(ConversationLog.summaries(from: messages, generatedTitles: gen).first?.title == "智能生成题")
        #expect(ConversationSearch.results(for: "暗号", in: messages, generatedTitles: gen).first?.conversationTitle == "智能生成题")

        // 3) ChatStore 缓存与搜索也一致（含改名与清空回退）
        let store = ChatStore(modelContext: context, runtime: RuntimeStore(), defaults: defaults)
        store.reload()
        #expect(store.conversations.first?.title == "智能生成题")
        #expect(store.searchMessages("暗号").first?.conversationTitle == "智能生成题")
        #expect(store.markdownForConversation(cid).contains("# 智能生成题"))

        store.renameConversation(cid, to: "用户手改题")
        let manual = ConversationMetadataStore.titles(in: defaults)
        #expect(ConversationLog.displayTitle(for: cid, in: messages, titles: manual, generatedTitles: gen) == "用户手改题")
        #expect(store.conversations.first?.title == "用户手改题")
        #expect(store.searchMessages("暗号").first?.conversationTitle == "用户手改题")
        #expect(store.markdownForConversation(cid).contains("# 用户手改题"))

        store.renameConversation(cid, to: "   ")
        #expect(store.conversations.first?.title == "智能生成题")
        #expect(store.searchMessages("暗号").first?.conversationTitle == "智能生成题")
    }

    @Test("ConversationLog.summaries 默认 limit 已调大到 500")
    func summariesDefaultLimitIs500() {
        let base = Date(timeIntervalSince1970: 1_000)
        let messages = (0..<120).map { index in
            KimiChatMessage(role: .user, content: "会话 \(index)", createdAt: base.addingTimeInterval(TimeInterval(index)), conversationID: UUID())
        }
        #expect(ConversationLog.summaries(from: messages).count == 120, "默认不再只返回 50 条")

        let many = (0..<530).map { index in
            KimiChatMessage(role: .user, content: "会话 \(index)", createdAt: base.addingTimeInterval(TimeInterval(index)), conversationID: UUID())
        }
        #expect(ConversationLog.summaries(from: many).count == 500, "默认上限恰好 500")
        #expect(ConversationLog.summaries(from: many, limit: 10).count == 10, "显式 limit 仍生效")
    }

    @Test("标题生成截断 400/300、清洗后落盘，图片空文本补占位")
    func generateTruncatesAndPersists() async throws {
        let defaults = try isolatedDefaults()
        let cid = UUID()
        let userMsg = KimiChatMessage(role: .user, content: String(repeating: "问", count: 500), createdAt: Date(timeIntervalSince1970: 1), conversationID: cid)
        let assistantMsg = KimiChatMessage(role: .assistant, content: String(repeating: "答", count: 400), createdAt: Date(timeIntervalSince1970: 2), conversationID: cid)

        let box = RunnerBox()
        let result = await ChatTitleGenerator.generateAndStore(
            for: cid,
            messages: [userMsg, assistantMsg],
            defaults: defaults,
            runner: { system, prompt, sessionID in
                box.system = system
                box.prompt = prompt
                box.sessionID = sessionID
                return "《Swift 并发指南》。\n这是解释行"
            }
        )

        #expect(result == "Swift 并发指南")
        #expect(box.sessionID == cid)
        #expect(box.system == ChatTitleGenerator.systemPrompt)
        let prompt = box.prompt ?? ""
        #expect(prompt.contains(String(repeating: "问", count: 400)))
        #expect(!prompt.contains(String(repeating: "问", count: 401)))
        #expect(prompt.contains(String(repeating: "答", count: 300)))
        #expect(!prompt.contains(String(repeating: "答", count: 301)))
        #expect(ConversationMetadataStore.generatedTitle(for: cid, in: defaults) == "Swift 并发指南")
        #expect(ConversationMetadataStore.manualTitle(for: cid, in: defaults) == nil)

        // 图片无文字占位
        let cid2 = UUID()
        let imageOnly = KimiChatMessage(role: .user, content: "  ", createdAt: Date(timeIntervalSince1970: 3), conversationID: cid2)
        imageOnly.attachments = [ChatAttachment(kind: .image, fileName: "pic.png")]
        let imageReply = KimiChatMessage(role: .assistant, content: "这是一张图", createdAt: Date(timeIntervalSince1970: 4), conversationID: cid2)
        let promptBox = RunnerBox()
        _ = await ChatTitleGenerator.generateAndStore(
            for: cid2,
            messages: [imageOnly, imageReply],
            defaults: defaults,
            runner: { _, prompt, _ in
                promptBox.prompt = prompt
                return "图片内容分析"
            }
        )
        #expect(promptBox.prompt?.contains("[图片/附件]") == true)
        #expect(ConversationMetadataStore.generatedTitle(for: cid2, in: defaults) == "图片内容分析")

        // 模型抛错静默返回，不写标题
        let cid3 = UUID()
        let failed = await ChatTitleGenerator.generateAndStore(
            for: cid3,
            messages: [userMsg, assistantMsg],
            defaults: defaults,
            runner: { _, _, _ in throw URLError(.timedOut) }
        )
        #expect(failed == nil)
        #expect(ConversationMetadataStore.generatedTitle(for: cid3, in: defaults) == nil)
    }

    @Test("生成期间手动改名不被迟到自动标题覆盖；并发生成不重复覆盖；force 只写 generatedTitles")
    func concurrencyAndManualTitleProtection() async throws {
        let defaults = try isolatedDefaults()

        // A. 自动标题在飞，用户手动改名：写回前二次检查拦截
        let cidA = UUID()
        let gateA = ContinuationGate()
        let messagesA = samplePair(in: cidA)
        let taskA = _Concurrency.Task {
            await ChatTitleGenerator.generateAndStore(
                for: cidA,
                messages: messagesA,
                defaults: defaults,
                runner: { _, _, _ in
                    await gateA.wait()
                    return "迟到的自动标题"
                }
            )
        }
        try await waitUntil { gateA.waitingCount == 1 }
        ConversationMetadataStore.setTitle("用户手改标题", for: cidA, in: defaults)
        gateA.release()
        let resultA = await taskA.value
        #expect(resultA == nil)
        #expect(ConversationMetadataStore.generatedTitle(for: cidA, in: defaults) == nil)
        #expect(ConversationMetadataStore.title(for: cidA, in: defaults) == "用户手改标题")

        // B. 两个并发自动标题同时过初检，先完成者落盘，后到者不得覆盖
        let cidB = UUID()
        let gateB1 = ContinuationGate()
        let gateB2 = ContinuationGate()
        let messagesB = samplePair(in: cidB)
        let b1 = _Concurrency.Task {
            await ChatTitleGenerator.generateAndStore(
                for: cidB,
                messages: messagesB,
                defaults: defaults,
                runner: { _, _, _ in await gateB1.wait(); return "标题甲" }
            )
        }
        let b2 = _Concurrency.Task {
            await ChatTitleGenerator.generateAndStore(
                for: cidB,
                messages: messagesB,
                defaults: defaults,
                runner: { _, _, _ in await gateB2.wait(); return "标题乙" }
            )
        }
        try await waitUntil { gateB1.waitingCount == 1 && gateB2.waitingCount == 1 }
        gateB1.release()
        #expect(await b1.value == "标题甲")
        gateB2.release()
        #expect(await b2.value == nil)
        #expect(ConversationMetadataStore.generatedTitle(for: cidB, in: defaults) == "标题甲")

        // C. force（重新生成标题）覆盖旧 generatedTitles，但绝不碰手动 titles；删手动后回退到新 generated
        let forced = await ChatTitleGenerator.generateAndStore(
            for: cidB,
            messages: messagesB,
            force: true,
            defaults: defaults,
            runner: { _, _, _ in "重新生成的标题" }
        )
        #expect(forced == "重新生成的标题")
        #expect(ConversationMetadataStore.generatedTitle(for: cidB, in: defaults) == "重新生成的标题")
        #expect(ConversationMetadataStore.manualTitle(for: cidB, in: defaults) == nil)

        ConversationMetadataStore.setTitle("保留手动", for: cidB, in: defaults)
        let forcedWithManual = await ChatTitleGenerator.generateAndStore(
            for: cidB,
            messages: messagesB,
            force: true,
            defaults: defaults,
            runner: { _, _, _ in "手改期间重生的标题" }
        )
        #expect(forcedWithManual == "手改期间重生的标题")
        #expect(ConversationMetadataStore.title(for: cidB, in: defaults) == "保留手动")
        ConversationMetadataStore.setTitle(nil, for: cidB, in: defaults)
        #expect(ConversationMetadataStore.title(for: cidB, in: defaults) == "手改期间重生的标题", "删掉手改后回退最新 generatedTitles")
    }

    @Test("ChatStore 首答成功落库后非阻塞触发自动标题；切会话/停止/失败不触发追问")
    func chatStoreAutoTitleNonBlockingAndFollowUpGating() async throws {
        let defaults = try isolatedDefaults()
        let context = try freshContext()
        let titleGate = ContinuationGate()
        let box = RunnerBox()
        let titleCalls = LockedCounter()
        let store = ChatStore(
            modelContext: context,
            runtime: RuntimeStore(),
            stream: { _, _, _, _, _ in textStream("这是完整助手回答") },
            defaults: defaults,
            titleGenerationRunner: { system, prompt, _ in
                box.system = system
                box.prompt = prompt
                titleCalls.increment()
                if titleCalls.value == 1 {
                    return await titleGate.waitReturning("首答智能标题")
                }
                return "重生后的智能标题"
            },
            followUpRunner: { _, _, _ in "[\"继续深入\"]" }
        )
        store.reload()
        let cid = store.conversationID

        // send 必须在自动标题仍卡在 gate 上时就完成并落库回答（不阻塞 UI/流式收尾）
        await store.send("讨论一下 Swift 结构化并发")
        #expect(!store.isSending)
        #expect(store.messages.contains { $0.role == .assistant && $0.content == "这是完整助手回答" })
        try await waitUntil { titleGate.waitingCount == 1 }

        titleGate.release()
        try await waitUntil { ConversationMetadataStore.generatedTitle(for: cid, in: defaults) != nil }
        try await waitUntil { store.conversations.first(where: { $0.id == cid })?.title == "首答智能标题" }
        #expect(store.customTitle(for: cid) == nil, "自动标题不写入 manual titles")
        #expect(store.conversations.first?.title == "首答智能标题")

        // 追问建议在非手动停止、非失败完成后异步生成
        try await waitUntil { store.followUpSuggestions == ["继续深入"] }

        // 第二轮回答不重复触发自动标题（已有 generatedTitles）；手动 regenerateTitle 会重跑
        await store.send("第二轮问题")
        #expect(titleCalls.value == 1, "已有 generatedTitles 时第二轮不再自动生成")
        await store.regenerateTitle(for: cid)
        #expect(titleCalls.value == 2, "手动重新生成即使已有 generatedTitles 也会执行")
        #expect(ConversationMetadataStore.generatedTitle(for: cid, in: defaults) == "重生后的智能标题")
        #expect(store.conversations.first(where: { $0.id == cid })?.title == "重生后的智能标题")

        // 手动停止不触发追问 chips
        let stopDefaults = try isolatedDefaults()
        let streamGate = StreamSuspendGate()
        let followCalls = LockedCounter()
        let stopStore = ChatStore(
            modelContext: context,
            runtime: RuntimeStore(),
            stream: { _, _, _, _, _ in streamGate.makeStream() },
            defaults: stopDefaults,
            titleGenerationRunner: { _, _, _ in "不应触发" },
            followUpRunner: { _, _, _ in
                followCalls.increment()
                return "[\"不该出现\"]"
            }
        )
        stopStore.reload()
        let sendTask = _Concurrency.Task { await stopStore.send("写长文") }
        try await waitUntil { !stopStore.streamingText.isEmpty }
        stopStore.stop()
        await sendTask.value
        streamGate.finish()
        #expect(stopStore.messages.last?.wasStopped == true)
        #expect(followCalls.value == 0, "手动停止不生成追问建议")
        #expect(stopStore.followUpSuggestions.isEmpty)

        // 失败不触发追问 chips
        let failStore = ChatStore(
            modelContext: context,
            runtime: RuntimeStore(),
            stream: { _, _, _, _, _ in
                AsyncThrowingStream { cont in
                    cont.finish(throwing: URLError(.notConnectedToInternet))
                }
            },
            defaults: try isolatedDefaults(),
            titleGenerationRunner: { _, _, _ in "不应触发" },
            followUpRunner: { _, _, _ in
                followCalls.increment()
                return "[\"不该出现\"]"
            }
        )
        failStore.reload()
        await failStore.send("会失败的请求")
        #expect(failStore.messages.contains { $0.role == .failure })
        #expect(followCalls.value == 0, "失败不生成追问建议")
        #expect(failStore.followUpSuggestions.isEmpty)
    }

    @Test("agent 模式首答成功同样触发自动标题与追问建议")
    func agentModeTriggersTitleAndFollowUp() async throws {
        let defaults = try isolatedDefaults()
        let titleCalls = LockedCounter()
        let store = ChatStore(
            modelContext: try freshContext(),
            runtime: RuntimeStore(),
            defaults: defaults,
            agentRunner: { _, _, _, _, _, _ in
                AgentRunResult(reply: "子代理汇总回答", subagents: [], steps: 1)
            },
            titleGenerationRunner: { _, _, _ in
                titleCalls.increment()
                return "子代理调研标题"
            },
            followUpRunner: { _, _, _ in "[\"再看看细节\"]" }
        )
        store.setAgentEnabled(true)
        store.reload()
        let cid = store.conversationID

        await store.send("帮我调研一个主题")
        try await waitUntil { ConversationMetadataStore.generatedTitle(for: cid, in: defaults) == "子代理调研标题" }
        try await waitUntil { store.followUpSuggestions == ["再看看细节"] }
        #expect(titleCalls.value == 1)
    }

    @Test("autoTitle 与 followup 开关默认开启，关闭时不发请求")
    func featureTogglesDefaultTrueAndDisableRequests() async throws {
        let defaults = try isolatedDefaults()
        #expect(ChatTitleGenerator.isEnabled(in: defaults) == true)
        #expect(FollowUpSuggester.isEnabled(in: defaults) == true)

        defaults.set(false, forKey: ChatTitleGenerator.defaultsKey)
        defaults.set(false, forKey: FollowUpSuggester.defaultsKey)
        #expect(ChatTitleGenerator.isEnabled(in: defaults) == false)
        #expect(FollowUpSuggester.isEnabled(in: defaults) == false)

        let titleCalls = LockedCounter()
        let followCalls = LockedCounter()
        let store = ChatStore(
            modelContext: try freshContext(),
            runtime: RuntimeStore(),
            stream: { _, _, _, _, _ in textStream("正常回答") },
            defaults: defaults,
            titleGenerationRunner: { _, _, _ in
                titleCalls.increment()
                return "标题"
            },
            followUpRunner: { _, _, _ in
                followCalls.increment()
                return "[\"追问\"]"
            }
        )
        store.reload()
        await store.send("测试开关")
        #expect(titleCalls.value == 0)
        #expect(followCalls.value == 0)
        #expect(store.followUpSuggestions.isEmpty)
    }

    // MARK: - 夹具

    private func freshContext() throws -> ModelContext {
        let context = try TestStore.freshContext()
        for summary in try context.fetch(FetchDescriptor<ChatContextSummary>()) {
            context.delete(summary)
        }
        try context.save()
        return context
    }

    private func isolatedDefaults() throws -> UserDefaults {
        let defaults = try #require(UserDefaults(suiteName: "local-chat-c5-\(UUID().uuidString)"))
        KimiConversationStore.startNew(in: defaults)
        return defaults
    }

    private func samplePair(in cid: UUID) -> [KimiChatMessage] {
        [
            KimiChatMessage(role: .user, content: "问题内容", createdAt: Date(timeIntervalSince1970: 10), conversationID: cid),
            KimiChatMessage(role: .assistant, content: "回答内容", createdAt: Date(timeIntervalSince1970: 20), conversationID: cid),
        ]
    }

    private func textStream(_ text: String) -> AsyncThrowingStream<LlmStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            continuation.yield(.textDelta(text))
            continuation.yield(.done(LlmStreamDone()))
            continuation.finish()
        }
    }

    private func waitUntil(
        timeout: TimeInterval = 3,
        _ condition: @MainActor () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            try await _Concurrency.Task.sleep(for: .milliseconds(15))
        }
        #expect(condition(), "等待条件超时")
    }
}

// MARK: - Markdown 导出

@Suite("Markdown 导出与文件名清洗")
struct LocalChatMarkdownExportTests {
    @Test("过滤 failure、frontmatter 转义与计数、剥离停止后缀、附件与思考折叠")
    func markdownFormatAndFiltering() throws {
        let t1 = Date(timeIntervalSince1970: 100)
        let t2 = Date(timeIntervalSince1970: 200)
        let t3 = Date(timeIntervalSince1970: 300)
        let user = KimiChatMessage(role: .user, content: "帮我看看这张图", createdAt: t1)
        user.attachments = [
            ChatAttachment(kind: .image, fileName: "示意图.png"),
            ChatAttachment(kind: .textFile, fileName: "数据.csv"),
        ]
        let assistant = KimiChatMessage(
            role: .assistant,
            content: "这是部分回答\n\n（已停止）",
            reasoning: "  先分析结构再下结论  ",
            createdAt: t2,
            wasStopped: true
        )
        let legacyStopped = KimiChatMessage(
            role: .assistant,
            content: "老格式停止后缀（已停止）",
            createdAt: t3
        )
        let failure = KimiChatMessage(role: .failure, content: "网络连接失败请重试", createdAt: Date(timeIntervalSince1970: 400))
        let blankUser = KimiChatMessage(role: .user, content: "   ", createdAt: Date(timeIntervalSince1970: 450))

        let md = ChatMarkdownExporter.markdown(
            title: "我的 \"测试\" 对话",
            messages: [user, assistant, failure, legacyStopped, blankUser],
            includeReasoning: true
        )

        #expect(md.contains("---\ntitle: \"我的 \\\"测试\\\" 对话\"\n"))
        #expect(md.contains("\n---\n\n# 我的 \"测试\" 对话\n"))
        #expect(!md.contains("网络连接失败请重试"), "failure 行被过滤")
        #expect(!md.contains("## 用户\n\n   "), "空白文本消息不出空段落")
        #expect(md.contains("message_count: 3\n"), "非 failure 且非空文本共 3 条")
        #expect(md.contains("## 用户\n\n帮我看看这张图"))
        #expect(md.contains("示意图.png") && md.contains("数据.csv"), "附件文件名有标注")
        #expect(md.contains("这是部分回答"))
        #expect(!md.contains("这是部分回答\n\n（已停止）"), "尾部旧停止后缀已剥离")
        #expect(!md.contains("老格式停止后缀（已停止）"))
        #expect(md.contains("老格式停止后缀"))
        #expect(md.contains("*（本轮已手动停止）*"))
        #expect(md.contains("<details><summary>思考过程</summary>\n\n先分析结构再下结论\n\n</details>"))

        let exportedLine = try #require(md.components(separatedBy: .newlines).first { $0.hasPrefix("exported_at: ") })
        let rawDate = exportedLine
            .replacingOccurrences(of: "exported_at: ", with: "")
            .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        #expect(ISO8601DateFormatter().date(from: rawDate) != nil, "exported_at 是合法 ISO8601")

        // 不带思考版本
        let noReasoning = ChatMarkdownExporter.markdown(
            title: "无思考",
            messages: [user, assistant],
            includeReasoning: false
        )
        #expect(!noReasoning.contains("<details>"))
        #expect(!noReasoning.contains("先分析结构再下结论"))

        // 无思考文本的助手消息即使有 includeReasoning 也不出空 details
        let noThinkMsg = KimiChatMessage(role: .assistant, content: "直接回答", reasoning: "  ")
        let noThinkMD = ChatMarkdownExporter.markdown(title: "t", messages: [noThinkMsg], includeReasoning: true)
        #expect(!noThinkMD.contains("<details>"))
    }

    @Test("临时 .md 文件非法字符清洗、空标题回退 chat 且磁盘内容一致")
    func writeTemporaryFile() throws {
        let fm = FileManager.default
        let markdown = "# 标题\n\n正文 \"引号\" 与中文\n"

        let url1 = try ChatMarkdownExporter.writeTemporaryMarkdownFile(
            title: "a/b\\c:d*e?f\"g<h>i|j\n换行",
            markdown: markdown
        )
        defer { try? fm.removeItem(at: url1.deletingLastPathComponent()) }

        #expect(url1.pathExtension == "md")
        for bad in ["/", "\\", ":", "*", "?", "\"", "<", ">", "|", "\n"] {
            #expect(!url1.lastPathComponent.dropLast(3).contains(bad), "文件名含非法字符 \(bad)：\(url1.lastPathComponent)")
        }
        let readBack = try String(contentsOf: url1, encoding: .utf8)
        #expect(readBack == markdown)

        let url2 = try ChatMarkdownExporter.writeTemporaryMarkdownFile(title: " /\\:*?\"<>|\n ", markdown: "空标题测试")
        defer { try? fm.removeItem(at: url2.deletingLastPathComponent()) }
        #expect(url2.lastPathComponent == "chat.md")
        #expect(try String(contentsOf: url2, encoding: .utf8) == "空标题测试")

        // 同名标题两次写入不互相覆盖
        let dup1 = try ChatMarkdownExporter.writeTemporaryMarkdownFile(title: "同名", markdown: "第一份")
        let dup2 = try ChatMarkdownExporter.writeTemporaryMarkdownFile(title: "同名", markdown: "第二份")
        defer {
            try? fm.removeItem(at: dup1.deletingLastPathComponent())
            try? fm.removeItem(at: dup2.deletingLastPathComponent())
        }
        #expect(dup1 != dup2)
        #expect(try String(contentsOf: dup1, encoding: .utf8) == "第一份")
        #expect(try String(contentsOf: dup2, encoding: .utf8) == "第二份")
    }
}

// MARK: - 追问建议解析与防竞态

@MainActor
@Suite("本地 Chat 追问建议 chips", .serialized)
struct LocalChatFollowUpTests {
    @Test("解析器容错：标准数组、围栏、散文、超长/空条过滤、非法返回空、最多 3 条")
    func parseTolerance() {
        #expect(FollowUpSuggester.parse("[\"继续讲讲原理\", \"给我一个例子\"]") == ["继续讲讲原理", "给我一个例子"])
        #expect(FollowUpSuggester.parse("```json\n[\"第一点\", \"第二点\"]\n```") == ["第一点", "第二点"])
        #expect(FollowUpSuggester.parse("当然可以！以下是建议：\n[\"追问一\", \"追问二\", \"追问三\", \"追问四\"]\n希望有帮助") == ["追问一", "追问二", "追问三"])
        #expect(FollowUpSuggester.parse("[\"  有空白  \", \"\", \"   \", \"\(String(repeating: "长", count: 45))\", \"有效条\"]") == ["有空白", "有效条"])
        #expect(FollowUpSuggester.parse("[]") == [])
        #expect(FollowUpSuggester.parse("不是 JSON 数组") == [])
        #expect(FollowUpSuggester.parse("{\"suggestion\":\"x\"}") == [])
        #expect(FollowUpSuggester.parse("[\"未闭合\"") == [])
        #expect(FollowUpSuggester.parse("[1, 2, 3]") == [])
        #expect(FollowUpSuggester.parse("") == [])
    }

    @Test("prompt 只带最近 2 轮且各截 600 字、跳过 failure")
    func promptOnlyLastTwoRounds() {
        let cid = UUID()
        var messages: [KimiChatMessage] = []
        for round in 1...4 {
            messages.append(KimiChatMessage(role: .user, content: "第\(round)轮用户标记-" + String(repeating: "问", count: 700), conversationID: cid))
            if round == 2 {
                messages.append(KimiChatMessage(role: .failure, content: "错误信息不该进 prompt", conversationID: cid))
            }
            messages.append(KimiChatMessage(role: .assistant, content: "第\(round)轮助手标记-" + String(repeating: "答", count: 700), conversationID: cid))
        }

        let prompt = FollowUpSuggester.userPrompt(messages: messages)
        #expect(!prompt.contains("第1轮用户标记"))
        #expect(!prompt.contains("第1轮助手标记"))
        #expect(!prompt.contains("第2轮用户标记"))
        #expect(prompt.contains("第3轮用户标记"))
        #expect(prompt.contains("第3轮助手标记"))
        #expect(prompt.contains("第4轮用户标记"))
        #expect(prompt.contains("第4轮助手标记"))
        #expect(!prompt.contains("错误信息不该进 prompt"))
        // 单段文本截断到 600 字：包含 600 个「问」连续前缀（考虑标记前缀长度），且不含完整 700 连字
        #expect(!prompt.contains(String(repeating: "问", count: 690)))
        #expect(prompt.contains(String(repeating: "问", count: 500)))
    }

    @Test("8–10 秒超时机制对不响应取消的 gate 也能及时返回")
    func timeoutFiresWithoutCooperativeChild() async throws {
        let gate = ContinuationGate()
        let start = Date()
        do {
            _ = try await ChatLightRequest.runWithTimeout(seconds: 0.15) {
                await gate.wait()
                return "迟到结果"
            }
            Issue.record("应当超时抛错")
        } catch {
            #expect(Date().timeIntervalSince(start) < 1.5, "超时不等待挂死的子任务")
        }
        gate.release()
    }

    @Test("新一轮 send、切会话、stop、手动清空后，迟到的建议绝不写回也不清掉更新的建议")
    func lateSuggestionsDiscardedByTokenAndGeneration() async throws {
        let defaults = try isolatedDefaults()
        let context = try freshContext()
        let followGate = MultiContinuationGate()
        let store = ChatStore(
            modelContext: context,
            runtime: RuntimeStore(),
            stream: { _, _, _, _, _ in textStream("回答完毕") },
            defaults: defaults,
            titleGenerationRunner: { _, _, _ in "标题" },
            followUpRunner: { _, _, _ in
                await followGate.waitNext()
            }
        )
        store.reload()

        // 1. 首轮完成后 follow-up 请求 #0 卡在 gate 上
        await store.send("第一问")
        try await waitUntil { followGate.startedCount == 1 }

        // 2. 新 send 立即清空并取消旧 suggest；第二轮完成后开启请求 #1
        await store.send("第二问")
        try await waitUntil { followGate.startedCount == 2 }
        #expect(store.followUpSuggestions.isEmpty)

        // 3. 请求 #1（第二轮的 suggest，索引 1）先返回新建议
        followGate.release(at: 1, with: "[\"第二轮的新建议\"]")
        try await waitUntil { store.followUpSuggestions == ["第二轮的新建议"] }

        // 4. 请求 #0（第一轮迟到的 suggest，索引 0）迟到返回旧建议：既不得覆盖新建议，也不得清空新建议
        followGate.release(at: 0, with: "[\"第一轮迟到的旧建议\"]")
        try await flushMainActor()
        #expect(store.followUpSuggestions == ["第二轮的新建议"], "迟到旧结果被丢弃且不误清新 chips")

        // 5. 切会话时进行中的 suggest 被取消，迟到结果丢弃
        let otherID = UUID()
        let otherMessages = KimiChatMessage(role: .user, content: "别的会话消息", conversationID: otherID)
        context.insert(otherMessages)
        try context.save()

        await store.send("第三问")
        try await waitUntil { followGate.startedCount == 3 }
        store.switchTo(otherID)
        #expect(store.followUpSuggestions.isEmpty)
        followGate.release(at: 2, with: "[\"切会话后迟到建议\"]")
        try await flushMainActor()
        #expect(store.followUpSuggestions.isEmpty)

        // 6. stop() 清空并取消进行中 suggest
        store.switchTo(otherID) // noop
        store.startNewConversation()
        await store.send("第四问")
        try await waitUntil { followGate.startedCount == 4 }
        // 新一轮生成完成后再制造一个慢 suggest：直接手动塞入？不行，重新发一轮触发慢请求：
        // 先让 #3 返回正常 chips，再验证手动清空与 stop 对下一轮的建议有效
        followGate.release(at: 3, with: "[\"正常建议\"]")
        try await waitUntil { store.followUpSuggestions == ["正常建议"] }

        // 7. 手动清空：结果尚未回来就清空，迟到结果不会把 chips 带回来
        await store.send("第五问")
        try await waitUntil { followGate.startedCount == 5 }
        store.clearFollowUpSuggestions()
        followGate.release(at: 4, with: "[\"手动清空后迟到建议\"]")
        try await flushMainActor()
        #expect(store.followUpSuggestions.isEmpty)

        // 8. stop()：suggest 在飞时调 stop，迟到结果被丢弃
        await store.send("第六问")
        try await waitUntil { followGate.startedCount == 6 }
        store.stop()
        #expect(store.followUpSuggestions.isEmpty)
        followGate.release(at: 5, with: "[\"stop后迟到建议\"]")
        try await flushMainActor()
        #expect(store.followUpSuggestions.isEmpty)
    }

    @Test("chip 草稿注入不覆盖已有输入且菜单/Host 默认参数编译兼容")
    func draftMergeAndBackwardCompatibleInit() {
        #expect(ChatComposerHost.mergedDraft(current: "", injected: "继续展开") == "继续展开")
        #expect(ChatComposerHost.mergedDraft(current: "   ", injected: "继续展开") == "继续展开")
        #expect(ChatComposerHost.mergedDraft(current: "我已有的草稿", injected: "继续展开") == "我已有的草稿\n继续展开")
        #expect(ChatComposerHost.mergedDraft(current: "草稿", injected: "") == "草稿")

        // 现有调用方不传任何新参数也能构造
        _ = ConversationActionMenu(
            isPinned: false,
            speechEnabled: false,
            onTogglePin: {},
            onRename: {},
            onDelete: {},
            onToggleSpeech: {}
        ) {
            Text("菜单")
        }
        _ = ConversationActionMenu(
            isPinned: true,
            speechEnabled: true,
            onTogglePin: {},
            onRename: {},
            onDelete: {},
            onToggleSpeech: {},
            onCompactContext: { _ in }
        ) {
            Text("菜单带 C1")
        }
        _ = ChatComposerHost(store: nil, modelTitle: "K3", keyboardVisible: false)
    }

    // MARK: - 夹具

    private func freshContext() throws -> ModelContext {
        let context = try TestStore.freshContext()
        for summary in try context.fetch(FetchDescriptor<ChatContextSummary>()) {
            context.delete(summary)
        }
        try context.save()
        return context
    }

    private func isolatedDefaults() throws -> UserDefaults {
        let defaults = try #require(UserDefaults(suiteName: "local-chat-c5-followup-\(UUID().uuidString)"))
        KimiConversationStore.startNew(in: defaults)
        return defaults
    }

    private func flushMainActor() async {
        for _ in 0..<5 {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                _Concurrency.Task { @MainActor in c.resume() }
            }
        }
    }

    private func waitUntil(
        timeout: TimeInterval = 3,
        _ condition: @MainActor () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            try await _Concurrency.Task.sleep(for: .milliseconds(15))
        }
        #expect(condition(), "等待条件超时")
    }

    private func textStream(_ text: String) -> AsyncThrowingStream<LlmStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            continuation.yield(.textDelta(text))
            continuation.yield(.done(LlmStreamDone()))
            continuation.finish()
        }
    }
}

// MARK: - 测试控制工具（不依赖裸 sleep 碰运气）

@MainActor
private final class ContinuationGate {
    private var continuations: [CheckedContinuation<Void, Never>] = []
    private(set) var waitingCount = 0

    func wait() async {
        waitingCount += 1
        await withCheckedContinuation { continuation in
            continuations.append(continuation)
        }
    }

    func waitReturning<T>(_ value: T) async -> T {
        await wait()
        return value
    }

    func release() {
        guard !continuations.isEmpty else { return }
        continuations.removeFirst().resume()
    }
}

/// 按调用顺序编号（0, 1, 2...）挂起，可精确释放任意一次调用；不响应取消。
@MainActor
private final class MultiContinuationGate {
    private var continuations: [Int: CheckedContinuation<String, Never>] = [:]
    private(set) var startedCount = 0

    func waitNext() async -> String {
        let index = startedCount
        startedCount += 1
        return await withCheckedContinuation { continuation in
            continuations[index] = continuation
        }
    }

    func release(at index: Int, with value: String) {
        guard let cont = continuations.removeValue(forKey: index) else { return }
        cont.resume(returning: value)
    }
}

@MainActor
private final class RunnerBox {
    var system: String?
    var prompt: String?
    var sessionID: UUID?
    var callCount = 0
}

@MainActor
private final class LockedCounter {
    private(set) var value = 0
    func increment() { value += 1 }
}

/// 吐出一段正文后挂住直到流被取消，用于稳定模拟用户手动停止。
@MainActor
private final class StreamSuspendGate {
    private var continuation: AsyncThrowingStream<LlmStreamEvent, Error>.Continuation?

    func makeStream() -> AsyncThrowingStream<LlmStreamEvent, Error> {
        AsyncThrowingStream { cont in
            self.continuation = cont
            cont.yield(.textDelta("已流出的半截正文"))
            cont.onTermination = { _ in }
        }
    }

    func finish() {
        continuation?.finish()
        continuation = nil
    }
}
